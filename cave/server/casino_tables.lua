-- cave/server/casino_tables.lua
-- Authoritative European Roulette payouts + Phone-to-Monitor CaveCasino pairing grants.

local Protocol = require("cave.shared.protocol")
local Storage = require("cave.shared.storage")
local config = require("cave.shared.config")

local CasinoTables = {}

local RED_NUMS = {
    [1] = true, [3] = true, [5] = true, [7] = true, [9] = true, [12] = true,
    [14] = true, [16] = true, [18] = true, [19] = true, [21] = true, [23] = true,
    [25] = true, [27] = true, [30] = true, [32] = true, [34] = true, [36] = true,
}

function CasinoTables.isRed(n)
    return RED_NUMS[n] == true
end

function CasinoTables.computeRouletteStake(payload, minBet, maxBet)
    local bets = payload and payload.bets
    if type(bets) ~= "table" or #bets == 0 then
        local singleAmt = math.floor(tonumber(payload and payload.bet) or 0)
        if singleAmt < minBet or singleAmt > maxBet then
            return 0, "Bet " .. minBet .. ".." .. maxBet .. " CC"
        end
        return singleAmt, nil
    end
    if #bets > 24 then
        return 0, "Max 24 roulette spots"
    end
    local total = 0
    for i = 1, #bets do
        local b = bets[i]
        local amt = math.floor(tonumber(b and b.bet) or 0)
        if amt < minBet or amt > maxBet then
            return 0, "Each bet " .. minBet .. ".." .. maxBet .. " CC"
        end
        total = total + amt
    end
    if total < minBet or total > maxBet then
        return 0, "Total bet " .. minBet .. ".." .. maxBet .. " CC"
    end
    return total, nil
end

local function evalRouletteBet(kind, pick, n)
    kind = tostring(kind or "red"):lower()
    if kind == "red" then
        return (n > 0 and RED_NUMS[n] == true) and 2 or 0
    elseif kind == "black" then
        return (n > 0 and not RED_NUMS[n]) and 2 or 0
    elseif kind == "even" then
        return (n > 0 and (n % 2) == 0) and 2 or 0
    elseif kind == "odd" then
        return (n > 0 and (n % 2) == 1) and 2 or 0
    elseif kind == "low" then
        return (n >= 1 and n <= 18) and 2 or 0
    elseif kind == "high" then
        return (n >= 19 and n <= 36) and 2 or 0
    elseif kind == "dozen1" then
        return (n >= 1 and n <= 12) and 3 or 0
    elseif kind == "dozen2" then
        return (n >= 13 and n <= 24) and 3 or 0
    elseif kind == "dozen3" then
        return (n >= 25 and n <= 36) and 3 or 0
    elseif kind == "col1" then
        return (n > 0 and (n % 3) == 1) and 3 or 0
    elseif kind == "col2" then
        return (n > 0 and (n % 3) == 2) and 3 or 0
    elseif kind == "col3" then
        return (n > 0 and (n % 3) == 0) and 3 or 0
    elseif kind == "straight" then
        local target = math.floor(tonumber(pick) or -1)
        return (target >= 0 and target <= 36 and target == n) and 36 or 0
    end
    return 0
end

function CasinoTables.spinRoulette(payload)
    local n = math.random(0, 36)
    local color = (n == 0) and "GREEN" or (RED_NUMS[n] and "RED" or "BLACK")
    local bets = payload and payload.bets
    local totalStake = 0
    local totalPayout = 0

    if type(bets) == "table" and #bets > 0 then
        for i = 1, #bets do
            local b = bets[i]
            local amt = math.floor(tonumber(b and b.bet) or 0)
            if amt > 0 then
                totalStake = totalStake + amt
                local mult = evalRouletteBet(b.kind, b.pick, n)
                totalPayout = totalPayout + math.floor(amt * mult)
            end
        end
    else
        local amt = math.floor(tonumber(payload and payload.bet) or 0)
        totalStake = amt
        local mult = evalRouletteBet(payload and payload.kind or payload.mode, payload and payload.pick, n)
        totalPayout = math.floor(amt * mult)
    end

    local delta = totalPayout - totalStake
    local msgText
    if delta > 0 then
        msgText = tostring(n) .. " " .. color .. "! Won +" .. tostring(delta) .. " CC"
    elseif totalPayout > 0 then
        msgText = tostring(n) .. " " .. color .. " (Returned " .. tostring(totalPayout) .. ")"
    else
        msgText = tostring(n) .. " " .. color .. " - House wins"
    end

    return totalPayout, {
        number = n,
        color = color:lower(),
        totalStake = totalStake,
        totalPayout = totalPayout,
    }, msgText
end

function CasinoTables.newState()
    return {
        kiosks = {},       -- kioskID -> { kioskID, name, stations = { [side] = {...} }, updatedAt }
        grantsByToken = {},-- token -> { token, username, lower, kioskID, side, phoneID, createdAt, lastUsedAt, bjHand, recentReqMap, recentReqOrder }
        phoneGrant = {},   -- lower -> token
    }
end

local function genToken()
    local hex = "0123456789abcdef"
    local out = {}
    for i = 1, 16 do
        local r = math.random(1, 16)
        out[i] = hex:sub(r, r)
    end
    return "tg_" .. table.concat(out)
end

local function pruneExpired(st, nowMs)
    nowMs = nowMs or Storage.nowEpoch()
    for kid, k in pairs(st.kiosks) do
        if (nowMs - (k.updatedAt or 0)) > 120000 then
            st.kiosks[kid] = nil
        end
    end
    for tok, g in pairs(st.grantsByToken) do
        if (nowMs - (g.lastUsedAt or g.createdAt or 0)) > 900000 then
            st.grantsByToken[tok] = nil
            if st.phoneGrant[g.lower] == tok then st.phoneGrant[g.lower] = nil end
        end
    end
end

function CasinoTables.registerKiosk(st, kioskID, payload, nowMs)
    if type(kioskID) ~= "number" or type(payload) ~= "table" then return end
    nowMs = nowMs or Storage.nowEpoch()
    pruneExpired(st, nowMs)
    local rawStations = payload.stations
    if type(rawStations) ~= "table" then return end
    local stations = {}
    for i = 1, #rawStations do
        local s = rawStations[i]
        if type(s) == "table" and type(s.side) == "string" and s.side ~= "" then
            stations[s.side] = {
                side = s.side,
                code = tostring(s.code or "0000"),
                game = tostring(s.game or "lobby"),
                label = tostring(s.label or s.side),
                size = tostring(s.size or ""),
                linkedUser = s.linkedUser,
            }
        end
    end
    st.kiosks[kioskID] = {
        kioskID = kioskID,
        name = tostring(payload.name or ("Table #" .. tostring(kioskID))),
        stations = stations,
        updatedAt = nowMs,
    }
end

function CasinoTables.listTables(st, nowMs)
    nowMs = nowMs or Storage.nowEpoch()
    pruneExpired(st, nowMs)
    local list = {}
    for kid, k in pairs(st.kiosks) do
        for side, s in pairs(k.stations or {}) do
            local linkedUser = nil
            for _, g in pairs(st.grantsByToken) do
                if g.kioskID == kid and g.side == side then
                    linkedUser = g.username
                    break
                end
            end
            list[#list + 1] = {
                kioskID = kid,
                kioskName = k.name,
                side = side,
                code = s.code,
                game = s.game,
                label = s.label,
                size = s.size,
                linkedUser = linkedUser or s.linkedUser,
            }
        end
    end
    table.sort(list, function(a, b)
        if a.kioskID ~= b.kioskID then return a.kioskID < b.kioskID end
        return a.side < b.side
    end)
    return list
end

local function revokeGrant(st, tok, ops, reason)
    local g = tok and st.grantsByToken[tok] or nil
    if not g then return end
    st.grantsByToken[tok] = nil
    if st.phoneGrant[g.lower] == tok then st.phoneGrant[g.lower] = nil end
    local k = st.kiosks[g.kioskID]
    if k and k.stations and k.stations[g.side] then
        k.stations[g.side].linkedUser = nil
    end
    if ops then
        local note = Protocol.makeEnvelope("casino_table_wallet", {
            linked = false,
            kioskID = g.kioskID,
            side = g.side,
            username = g.username,
            grantToken = tok,
            message = reason or "Disconnected",
        }, { success = true })
        ops.sendNet(g.kioskID, note)
        if g.phoneID then ops.sendNet(g.phoneID, note) end
    end
end

function CasinoTables.handleTableList(st, senderID, session, msg, ops)
    local list = CasinoTables.listTables(st, Storage.nowEpoch())
    local lower = session.username:lower()
    local curTok = st.phoneGrant[lower]
    local curGrant = curTok and st.grantsByToken[curTok] or nil
    local canCoins = ops.canAccessCoins(session)
    local bal = canCoins and ops.ensureCoinWallet(session.username) or 0
    ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("casino_table_list", {
        tables = list,
        canCoins = canCoins,
        ccBalance = bal,
        activeLink = curGrant and {
            kioskID = curGrant.kioskID,
            side = curGrant.side,
            grantToken = curGrant.token,
            balance = bal,
            canCoins = canCoins,
        } or nil,
    }, { requestID = msg.requestID, success = true }))
end

function CasinoTables.linkPhone(st, senderID, session, payload, msg, ops, nowMs)
    nowMs = nowMs or Storage.nowEpoch()
    pruneExpired(st, nowMs)
    local targetKiosk = tonumber(payload.kioskID)
    local targetSide = payload.side and tostring(payload.side) or nil
    local pin = payload.code and tostring(payload.code) or nil

    local foundK, foundS = nil, nil
    if targetKiosk and targetSide and st.kiosks[targetKiosk] and st.kiosks[targetKiosk].stations[targetSide] then
        foundK = st.kiosks[targetKiosk]
        foundS = foundK.stations[targetSide]
    elseif pin and pin ~= "" then
        for _, k in pairs(st.kiosks) do
            for _, s in pairs(k.stations or {}) do
                if s.code == pin then
                    foundK = k; foundS = s; break
                end
            end
            if foundS then break end
        end
    end

    if not foundK or not foundS then
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("casino_link_result", {
            linked = false,
            message = "Table offline or code expired",
        }, { requestID = msg.requestID, success = false }))
        return
    end

    if pin and pin ~= "" and foundS.code ~= pin then
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("casino_link_result", {
            linked = false,
            message = "Wrong table code",
        }, { requestID = msg.requestID, success = false }))
        return
    end

    local lower = session.username:lower()
    if st.phoneGrant[lower] then
        revokeGrant(st, st.phoneGrant[lower], ops, "Switched table")
    end
    for tok, g in pairs(st.grantsByToken) do
        if g.kioskID == foundK.kioskID and g.side == foundS.side then
            revokeGrant(st, tok, ops, session.username .. " took seat")
            break
        end
    end

    local tok = genToken()
    local grant = {
        token = tok,
        username = session.username,
        lower = lower,
        kioskID = foundK.kioskID,
        side = foundS.side,
        phoneID = senderID,
        createdAt = nowMs,
        lastUsedAt = nowMs,
        bjHand = nil,
        recentReqMap = {},
        recentReqOrder = {},
    }
    st.grantsByToken[tok] = grant
    st.phoneGrant[lower] = tok
    foundS.linkedUser = session.username

    local canCoins = ops.canAccessCoins(session)
    local bal = canCoins and ops.ensureCoinWallet(session.username) or 0
    local walletMsg = Protocol.makeEnvelope("casino_table_wallet", {
        linked = true,
        kioskID = foundK.kioskID,
        side = foundS.side,
        username = session.username,
        balance = bal,
        canCoins = canCoins,
        grantToken = tok,
        message = session.username .. " linked wallet!",
    }, { success = true })
    ops.sendNet(foundK.kioskID, walletMsg)

    ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("casino_link_result", {
        linked = true,
        kioskID = foundK.kioskID,
        side = foundS.side,
        tableLabel = foundS.label,
        game = foundS.game,
        username = session.username,
        balance = bal,
        canCoins = canCoins,
        grantToken = tok,
        message = "Linked to " .. foundS.side .. " (" .. foundS.label .. ")",
    }, { requestID = msg.requestID, success = true }))
    ops.pushLog("Table link: " .. session.username .. " -> #" .. foundK.kioskID .. ":" .. foundS.side)
end

function CasinoTables.unlink(st, senderID, session, payload, msg, ops)
    local tok = payload and payload.grantToken
    if not tok and session then
        tok = st.phoneGrant[session.username:lower()]
    end
    local g = tok and st.grantsByToken[tok] or nil
    if g and (senderID == g.kioskID or (session and session.username:lower() == g.lower)) then
        revokeGrant(st, tok, ops, "Wallet unlinked")
    end
    ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("casino_link_result", {
        linked = false,
        message = "Disconnected from table",
    }, { requestID = msg.requestID, success = true }))
end

function CasinoTables.resolveDelegatedSession(st, senderID, payload)
    local tok = payload and payload.tableGrant
    if type(tok) ~= "string" then return nil, nil end
    local g = st.grantsByToken[tok]
    if not g or g.kioskID ~= senderID then return nil, nil end
    if payload.tableSide and payload.tableSide ~= g.side then return nil, nil end
    g.lastUsedAt = Storage.nowEpoch()
    local delSess = {
        username = g.username,
        computerID = senderID,
        connected = true,
        status = "AVAILABLE",
        bjHand = g.bjHand,
        recentReqMap = g.recentReqMap,
        recentReqOrder = g.recentReqOrder,
    }
    return delSess, g
end

function CasinoTables.syncWalletPush(st, grant, ops, lastDelta, lastMsg)
    if not grant or not st.grantsByToken[grant.token] then return end
    local canCoins = ops.canAccessCoins({ username = grant.username })
    local bal = canCoins and ops.ensureCoinWallet(grant.username) or 0
    local msg = Protocol.makeEnvelope("casino_table_wallet", {
        linked = true,
        kioskID = grant.kioskID,
        side = grant.side,
        username = grant.username,
        balance = bal,
        canCoins = canCoins,
        grantToken = grant.token,
        delta = lastDelta,
        message = lastMsg or ("Balance: " .. tostring(bal) .. " CC"),
    }, { success = true })
    if grant.phoneID then ops.sendNet(grant.phoneID, msg) end
end

return CasinoTables

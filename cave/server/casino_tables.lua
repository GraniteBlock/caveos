-- cave/server/casino_tables.lua
-- Authoritative European Roulette payouts + Phone-to-Monitor CaveTable pairing grants.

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
        local singleAmt = Storage.safeInt(payload and payload.bet, minBet, maxBet)
        if not singleAmt then
            return 0, "Bet C$" .. minBet .. "..C$" .. maxBet
        end
        return singleAmt, nil
    end
    if #bets > 24 then
        return 0, "Max 24 roulette spots"
    end
    local total = 0
    for i = 1, #bets do
        local b = bets[i]
        local amt = Storage.safeInt(b and b.bet, minBet, maxBet)
        if not amt then
            return 0, "Each bet C$" .. minBet .. "..C$" .. maxBet
        end
        total = total + amt
        if total > maxBet then
            return 0, "Total bet C$" .. minBet .. "..C$" .. maxBet
        end
    end
    if total < minBet or total > maxBet then
        return 0, "Total bet C$" .. minBet .. "..C$" .. maxBet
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
        local target = Storage.safeInt(pick, 0, 36)
        return (target ~= nil and target == n) and 36 or 0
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
            local amt = Storage.safeInt(b and b.bet, 1, 10000000) or 0
            if amt > 0 then
                totalStake = totalStake + amt
                local mult = evalRouletteBet(b.kind, b.pick, n)
                totalPayout = totalPayout + math.floor(amt * mult)
            end
        end
    else
        local amt = Storage.safeInt(payload and payload.bet, 1, 10000000) or 0
        totalStake = amt
        local mult = evalRouletteBet(payload and payload.kind or payload.mode, payload and payload.pick, n)
        totalPayout = math.floor(amt * mult)
    end

    local delta = totalPayout - totalStake
    local msgText
    if delta > 0 then
        msgText = tostring(n) .. " " .. color .. "! Won +C$" .. tostring(delta)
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

function CasinoTables.playCraps(bet, payload)
    local mode = tostring(payload and payload.mode or "pass"):lower()
    local d1, d2 = math.random(1, 6), math.random(1, 6)
    local sum = d1 + d2
    local rolls = { { d1, d2 } }
    local mult = 0
    local msgText = ""

    if mode == "pass" or mode == "dont_pass" then
        if sum == 7 or sum == 11 then
            if mode == "pass" then
                mult = 2
                msgText = "Natural " .. sum .. "! Pass wins +C$" .. bet
            else
                msgText = "Natural " .. sum .. " - Don't Pass loses"
            end
        elseif sum == 2 or sum == 3 or sum == 12 then
            if mode == "pass" then
                msgText = "Craps " .. sum .. "! Pass loses"
            elseif sum == 12 then
                mult = 1
                msgText = "Boxcars 12 Push! Returned"
            else
                mult = 2
                msgText = "Craps " .. sum .. "! Don't Pass +C$" .. bet
            end
        else
            local point = sum
            while #rolls < 40 do
                local r1, r2 = math.random(1, 6), math.random(1, 6)
                rolls[#rolls + 1] = { r1, r2 }
                local rs = r1 + r2
                d1, d2, sum = r1, r2, rs
                if rs == point then
                    if mode == "pass" then
                        mult = 2
                        msgText = "Hit Pt " .. point .. " in " .. #rolls .. "r! +C$" .. bet
                    else
                        msgText = "Pt " .. point .. " made - Don't Pass loses"
                    end
                    break
                elseif rs == 7 then
                    if mode == "dont_pass" then
                        mult = 2
                        msgText = "Seven-Out! Don't Pass +C$" .. bet
                    else
                        msgText = "Seven-Out off Pt " .. point .. " - Lost"
                    end
                    break
                end
            end
        end
    elseif mode == "field" then
        if sum == 2 or sum == 12 then
            mult = 3
            msgText = "FIELD " .. sum .. "! 3x +C$" .. (bet * 2)
        elseif sum == 3 or sum == 4 or sum == 9 or sum == 10 or sum == 11 then
            mult = 2
            msgText = "FIELD " .. sum .. "! +C$" .. bet
        else
            msgText = "Rolled " .. sum .. " - Field loses"
        end
    elseif mode == "seven" then
        if sum == 7 then
            mult = 5
            msgText = "LUCKY 7! 5x +C$" .. (bet * 4)
        else
            msgText = "Rolled " .. sum .. " - Not 7"
        end
    elseif mode == "any_craps" then
        if sum == 2 or sum == 3 or sum == 12 then
            mult = 8
            msgText = "CRAPS " .. sum .. "! 8x +C$" .. (bet * 7)
        else
            msgText = "Rolled " .. sum .. " - No Craps"
        end
    elseif mode == "doubles" then
        if d1 == d2 then
            mult = 6
            msgText = "HARD " .. d1 .. "+" .. d2 .. "! 6x +C$" .. (bet * 5)
        else
            msgText = d1 .. "+" .. d2 .. " - Not doubles"
        end
    elseif mode == "low" then
        if sum <= 6 then mult = 2; msgText = "UNDER 7 (" .. sum .. ")! +C$" .. bet
        else msgText = "Rolled " .. sum .. " - Lost" end
    elseif mode == "high" then
        if sum >= 8 then mult = 2; msgText = "OVER 7 (" .. sum .. ")! +C$" .. bet
        else msgText = "Rolled " .. sum .. " - Lost" end
    elseif mode == "exact" then
        local pick = Storage.safeInt(payload and payload.pick, 2, 12) or 7
        if sum == pick then
            local exMult = (pick == 2 or pick == 12) and 30 or ((pick == 3 or pick == 11) and 15 or ((pick == 4 or pick == 10) and 10 or ((pick == 5 or pick == 9) and 8 or ((pick == 6 or pick == 8) and 6 or 5))))
            mult = exMult
            msgText = "EXACT " .. sum .. "! " .. exMult .. "x +C$" .. (bet * (exMult - 1))
        else
            msgText = "Rolled " .. sum .. " - Wanted " .. pick
        end
    end

    return math.floor(bet * mult), {
        d1 = d1, d2 = d2, sum = sum, mode = mode, rolls = rolls,
    }, msgText
end

function CasinoTables.playChuck(bet, payload)
    local mode = tostring(payload and payload.mode or "num"):lower()
    local pick = Storage.safeInt(payload and payload.pick, 1, 6) or 6
    local d1, d2, d3 = math.random(1, 6), math.random(1, 6), math.random(1, 6)
    local sum = d1 + d2 + d3
    local isTriple = (d1 == d2 and d2 == d3)
    local mult = 0
    local msgText = ""

    if mode == "num" then
        local hits = (d1 == pick and 1 or 0) + (d2 == pick and 1 or 0) + (d3 == pick and 1 or 0)
        if hits == 3 then mult = 6; msgText = "TRIPLE " .. pick .. "s! 6x +C$" .. (bet * 5)
        elseif hits == 2 then mult = 3; msgText = "TWO " .. pick .. "s! 3x +C$" .. (bet * 2)
        elseif hits == 1 then mult = 2; msgText = "ONE " .. pick .. "! 2x +C$" .. bet
        else msgText = d1 .. "-" .. d2 .. "-" .. d3 .. " No " .. pick .. "s" end
    elseif mode == "triple" then
        if isTriple then mult = 20; msgText = "TRIPLE " .. d1 .. "! 20x +C$" .. (bet * 19)
        else msgText = d1 .. "-" .. d2 .. "-" .. d3 .. " No triple" end
    elseif mode == "low" then
        if (not isTriple) and sum <= 10 then mult = 2; msgText = "LOW " .. sum .. "! +C$" .. bet
        else msgText = "Sum " .. sum .. (isTriple and " (Triple!)" or "") .. " - Lost" end
    elseif mode == "high" then
        if (not isTriple) and sum >= 11 then mult = 2; msgText = "HIGH " .. sum .. "! +C$" .. bet
        else msgText = "Sum " .. sum .. (isTriple and " (Triple!)" or "") .. " - Lost" end
    end

    return math.floor(bet * mult), {
        dice = { d1, d2, d3 }, sum = sum, mode = mode, pick = pick,
    }, msgText
end

function CasinoTables.newState()
    return {
        kiosks = {},       -- kioskID -> { kioskID, name, stations = { [side] = {...} }, updatedAt }
        grantsByToken = {},-- token -> { token, username, lower, kioskID, side, phoneID, createdAt, lastUsedAt, bjHand, recentReqMap, recentReqOrder }
        phoneGrant = {},   -- lower -> token
        stationGrant = {}, -- "kioskID:side" -> token (strict 1-to-1 wallet per station)
        linkFailures = {}, -- tostring(senderID) -> { count, lockedUntil }
    }
end

local function stationKey(kioskID, side)
    return tostring(kioskID) .. ":" .. tostring(side)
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

local function ensureMaps(st)
    if not st.stationGrant then
        st.stationGrant = {}
        for tok, g in pairs(st.grantsByToken or {}) do
            st.stationGrant[stationKey(g.kioskID, g.side)] = tok
        end
    end
end

local function clearGrantMaps(st, tok, g)
    if not g then return end
    st.grantsByToken[tok] = nil
    if st.phoneGrant[g.lower] == tok then st.phoneGrant[g.lower] = nil end
    local sk = stationKey(g.kioskID, g.side)
    if st.stationGrant and st.stationGrant[sk] == tok then st.stationGrant[sk] = nil end
    local k = st.kiosks[g.kioskID]
    if k and k.stations and k.stations[g.side] then
        k.stations[g.side].linkedUser = nil
    end
end

local function revokeGrant(st, tok, ops, reason)
    ensureMaps(st)
    local g = tok and st.grantsByToken[tok] or nil
    if not g then return end
    clearGrantMaps(st, tok, g)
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

local function pruneExpired(st, nowMs, ops)
    ensureMaps(st)
    nowMs = nowMs or Storage.nowEpoch()
    for kid, k in pairs(st.kiosks) do
        if (nowMs - (k.updatedAt or 0)) > 120000 then
            st.kiosks[kid] = nil
            local deadToks = {}
            for tok, g in pairs(st.grantsByToken) do
                if g.kioskID == kid then deadToks[#deadToks + 1] = tok end
            end
            for i = 1, #deadToks do revokeGrant(st, deadToks[i], ops, "Table went offline") end
        end
    end
    local expired = {}
    for tok, g in pairs(st.grantsByToken) do
        if (nowMs - (g.lastUsedAt or g.createdAt or 0)) > 900000 then
            expired[#expired + 1] = tok
        end
    end
    for i = 1, #expired do
        revokeGrant(st, expired[i], ops, "Session expired")
    end
end

function CasinoTables.registerKiosk(st, kioskID, payload, nowMs, ops)
    if type(kioskID) ~= "number" or type(payload) ~= "table" then return end
    ensureMaps(st)
    nowMs = nowMs or Storage.nowEpoch()
    pruneExpired(st, nowMs, ops)
    local rawStations = payload.stations
    if type(rawStations) ~= "table" then return end
    local stations = {}
    for i = 1, #rawStations do
        local s = rawStations[i]
        if type(s) == "table" and type(s.side) == "string" and s.side ~= "" then
            local sk = stationKey(kioskID, s.side)
            local activeTok = st.stationGrant[sk]
            local activeG = activeTok and st.grantsByToken[activeTok] or nil
            stations[s.side] = {
                side = s.side,
                code = tostring(s.code or "0000"),
                game = tostring(s.game or "lobby"),
                label = tostring(s.label or s.side),
                size = tostring(s.size or ""),
                linkedUser = activeG and activeG.username or nil,
            }
        end
    end
    local detachedToks = {}
    for tok, g in pairs(st.grantsByToken) do
        if g.kioskID == kioskID and not stations[g.side] then
            detachedToks[#detachedToks + 1] = tok
        end
    end
    for i = 1, #detachedToks do
        revokeGrant(st, detachedToks[i], ops, "Monitor detached")
    end
    st.kiosks[kioskID] = {
        kioskID = kioskID,
        name = tostring(payload.name or ("CaveTable #" .. tostring(kioskID))),
        stations = stations,
        updatedAt = nowMs,
    }
end

function CasinoTables.listTables(st, nowMs)
    ensureMaps(st)
    nowMs = nowMs or Storage.nowEpoch()
    pruneExpired(st, nowMs)
    local list = {}
    for kid, k in pairs(st.kiosks) do
        for side, s in pairs(k.stations or {}) do
            local sk = stationKey(kid, side)
            local tok = st.stationGrant[sk]
            local g = tok and st.grantsByToken[tok] or nil
            list[#list + 1] = {
                kioskID = kid,
                kioskName = k.name,
                side = side,
                code = "????",
                game = s.game,
                label = s.label,
                size = s.size,
                linkedUser = g and g.username or nil,
            }
        end
    end
    table.sort(list, function(a, b)
        if a.kioskID ~= b.kioskID then return a.kioskID < b.kioskID end
        return a.side < b.side
    end)
    return list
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
    ensureMaps(st)
    nowMs = nowMs or Storage.nowEpoch()
    pruneExpired(st, nowMs, ops)
    st.linkFailures = st.linkFailures or {}
    local fk = tostring(senderID)
    local fi = st.linkFailures[fk]
    if fi and fi.lockedUntil and nowMs < fi.lockedUntil then
        local waitSec = math.ceil((fi.lockedUntil - nowMs) / 1000)
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("casino_link_result", {
            linked = false,
            message = "Too many PIN tries. Wait " .. tostring(waitSec) .. "s",
        }, { requestID = msg.requestID, success = false }))
        return
    end
    local targetKiosk = Storage.safeInt(payload.kioskID, 0, 2000000000)
    local targetSide = payload.side and tostring(payload.side) or nil
    local pin = payload.code and tostring(payload.code) or nil

    local foundK, foundS = nil, nil
    if targetKiosk and targetSide and st.kiosks[targetKiosk] and st.kiosks[targetKiosk].stations[targetSide] then
        foundK = st.kiosks[targetKiosk]
        foundS = foundK.stations[targetSide]
    elseif pin and pin ~= "" and pin ~= "????" then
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
        local cnt = (fi and fi.count or 0) + 1
        st.linkFailures[fk] = (cnt >= 5) and { count = 0, lockedUntil = nowMs + 15000 } or { count = cnt, lockedUntil = nil }
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("casino_link_result", {
            linked = false,
            message = "Table offline or code expired",
        }, { requestID = msg.requestID, success = false }))
        return
    end

    if not pin or pin == "" or pin == "????" or foundS.code ~= pin then
        local cnt = (fi and fi.count or 0) + 1
        st.linkFailures[fk] = (cnt >= 5) and { count = 0, lockedUntil = nowMs + 15000 } or { count = cnt, lockedUntil = nil }
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("casino_link_result", {
            linked = false,
            message = (not pin or pin == "" or pin == "????") and "Enter 4-digit table code" or "Wrong table code",
        }, { requestID = msg.requestID, success = false }))
        return
    end
    st.linkFailures[fk] = nil

    local lower = session.username:lower()
    local sk = stationKey(foundK.kioskID, foundS.side)
    local existingTok = st.stationGrant[sk]
    local existingGrant = existingTok and st.grantsByToken[existingTok] or nil
    if existingGrant and existingGrant.lower ~= lower then
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("casino_link_result", {
            linked = false,
            message = "In use by " .. tostring(existingGrant.username),
        }, { requestID = msg.requestID, success = false }))
        return
    end

    if st.phoneGrant[lower] and st.phoneGrant[lower] ~= existingTok then
        revokeGrant(st, st.phoneGrant[lower], ops, "Switched table")
    end
    if existingTok and st.grantsByToken[existingTok] then
        clearGrantMaps(st, existingTok, st.grantsByToken[existingTok])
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
    st.stationGrant[sk] = tok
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
    ensureMaps(st)
    local tok = payload and payload.grantToken
    if not tok and session then
        tok = st.phoneGrant[session.username:lower()]
    end
    local g = tok and st.grantsByToken[tok] or nil
    if g and (senderID == g.kioskID or (session and session.username:lower() == g.lower)) then
        revokeGrant(st, tok, ops, "Wallet unlinked")
    end
    if session then
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("casino_link_result", {
            linked = false,
            message = "Disconnected from table",
        }, { requestID = msg.requestID, success = true }))
    end
end

function CasinoTables.revokeByUser(st, username, ops, reason)
    if not st then return end
    ensureMaps(st)
    local lower = tostring(username or ""):lower()
    if lower == "" then return end
    local tok = st.phoneGrant[lower]
    if tok then
        revokeGrant(st, tok, ops, reason or "Revoked")
    end
end

function CasinoTables.resolveDelegatedSession(st, senderID, payload)
    local tok = payload and payload.tableGrant
    if type(tok) ~= "string" then return nil, nil end
    local g = st.grantsByToken[tok]
    if not g or g.kioskID ~= senderID then return nil, nil end
    if payload.tableSide and payload.tableSide ~= g.side then return nil, nil end
    local k = st.kiosks[g.kioskID]
    if not k or not k.stations or not k.stations[g.side] then return nil, nil end
    g.lastUsedAt = Storage.nowEpoch()
    local delSess = {
        sessionID = "grant_" .. g.token,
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
        message = lastMsg or ("Balance: C$" .. tostring(bal)),
    }, { success = true })
    if grant.phoneID then ops.sendNet(grant.phoneID, msg) end
end

return CasinoTables

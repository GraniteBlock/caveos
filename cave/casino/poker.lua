-- cave/casino/poker.lua
-- Responsive touchscreen-only Poker for CaveTable Monitors + Private Pocket Phone Hands!
-- Supports:
--   1. Table Poker (1+ Monitors sharing the public felt table, while connected Phones hold private Hole Cards!)
--   2. Hub Online Poker (cave.server.poker multiplayer across monitors & Pocket Phones)

local MonitorUI = require("cave.casino.ui")
local Protocol = require("cave.shared.protocol")
local Transport = require("cave.shared.transport")

local CasinoPoker = {}

local RANKS = { "2", "3", "4", "5", "6", "7", "8", "9", "T", "J", "Q", "K", "A" }
local SUITS = { "S", "H", "D", "C" }
local RANK_VAL = {
    ["2"] = 2, ["3"] = 3, ["4"] = 4, ["5"] = 5, ["6"] = 6, ["7"] = 7, ["8"] = 8,
    ["9"] = 9, ["T"] = 10, ["J"] = 11, ["Q"] = 12, ["K"] = 13, ["A"] = 14,
}
local CAT_NAMES = {
    "High Card", "Pair", "Two Pair", "3 Kind", "Straight",
    "Flush", "Full House", "4 Kind", "Str Flush",
}

local function packScore(cat, t1, t2, t3, t4, t5)
    return (((((cat * 15 + (t1 or 0)) * 15 + (t2 or 0)) * 15 + (t3 or 0)) * 15 + (t4 or 0)) * 15 + (t5 or 0))
end

local function eval5(cards)
    local rv, counts, isFlush = {}, {}, true
    local s0 = cards[1]:sub(2, 2)
    for i = 1, 5 do
        local c = cards[i]; local v = RANK_VAL[c:sub(1, 1)] or 2
        rv[i] = v; counts[v] = (counts[v] or 0) + 1
        if c:sub(2, 2) ~= s0 then isFlush = false end
    end
    table.sort(rv, function(a, b) return a > b end)
    local groups = {}
    for v, cnt in pairs(counts) do groups[#groups + 1] = { v = v, c = cnt } end
    table.sort(groups, function(a, b) if a.c ~= b.c then return a.c > b.c end return a.v > b.v end)
    local isStr, strHi = false, 0
    if #groups == 5 then
        if rv[1] - rv[5] == 4 then isStr = true; strHi = rv[1]
        elseif rv[1] == 14 and rv[2] == 5 and rv[3] == 4 and rv[4] == 3 and rv[5] == 2 then isStr = true; strHi = 5 end
    end
    if isFlush and isStr then return packScore(9, strHi), CAT_NAMES[9]
    elseif groups[1].c == 4 then return packScore(8, groups[1].v, groups[2].v), CAT_NAMES[8]
    elseif groups[1].c == 3 and groups[2] and groups[2].c == 2 then return packScore(7, groups[1].v, groups[2].v), CAT_NAMES[7]
    elseif isFlush then return packScore(6, rv[1], rv[2], rv[3], rv[4], rv[5]), CAT_NAMES[6]
    elseif isStr then return packScore(5, strHi), CAT_NAMES[5]
    elseif groups[1].c == 3 then return packScore(4, groups[1].v, groups[2].v, groups[3].v), CAT_NAMES[4]
    elseif groups[1].c == 2 and groups[2] and groups[2].c == 2 then return packScore(3, groups[1].v, groups[2].v, groups[3].v), CAT_NAMES[3]
    elseif groups[1].c == 2 then return packScore(2, groups[1].v, groups[2].v, groups[3].v, groups[4].v), CAT_NAMES[2]
    else return packScore(1, rv[1], rv[2], rv[3], rv[4], rv[5]), CAT_NAMES[1] end
end

function CasinoPoker.evalHand(cards)
    if type(cards) ~= "table" or #cards < 5 then
        if type(cards) == "table" and #cards == 2 then
            local v1, v2 = RANK_VAL[cards[1]:sub(1, 1)] or 0, RANK_VAL[cards[2]:sub(1, 1)] or 0
            if v1 == v2 and v1 > 0 then return packScore(2, v1), "Pocket Pair" end
            return packScore(1, math.max(v1, v2)), "High Card"
        end
        return 0, ""
    end
    local n, bestSc, bestNm = #cards, -1, "High Card"
    for a = 1, n - 4 do
        for b = a + 1, n - 3 do
            for c = b + 1, n - 2 do
                for d = c + 1, n - 1 do
                    for e = d + 1, n do
                        local sc, nm = eval5({ cards[a], cards[b], cards[c], cards[d], cards[e] })
                        if sc > bestSc then bestSc = sc; bestNm = nm end
                    end
                end
            end
        end
    end
    return bestSc, bestNm
end

function CasinoPoker.newLocalTable()
    return {
        sb = 5,
        bb = 10,
        street = "waiting",
        pot = 0,
        currentBet = 0,
        minRaise = 10,
        community = {},
        deck = {},
        seats = {}, -- { id, side, phoneID, name, stack, hole, betRound, totalHandBet, folded, allIn, hasActed, sittingOut, rankName }
        dealerSeat = 1,
        turnSeat = nil,
        handNum = 0,
        lastAction = "Link 2+ Phones (#code) or use Monitors",
    }
end

local function makeDeck()
    local d = {}
    for _, s in ipairs(SUITS) do for _, r in ipairs(RANKS) do d[#d + 1] = r .. s end end
    for i = #d, 2, -1 do local j = math.random(1, i); d[i], d[j] = d[j], d[i] end
    return d
end

local function findSeat(lp, side, phoneID)
    for i = 1, #lp.seats do
        local s = lp.seats[i]
        if phoneID and s.phoneID == phoneID then return s, i end
        if (not phoneID) and side and s.side == side and not s.phoneID then return s, i end
    end
    return nil, nil
end

function CasinoPoker.syncLocalSeats(lp, kState)
    local activeKeys = {}
    for side, st in pairs(kState.stations or {}) do
        if st.mode == "table_poker" then
            local phones = st.tablePlayers or {}
            if #phones > 0 then
                for _, tp in ipairs(phones) do
                    local key = "p:" .. tostring(tp.phoneID)
                    activeKeys[key] = { side = side, phoneID = tp.phoneID, name = tostring(tp.username or "Player") }
                end
            else
                local key = "m:" .. tostring(side)
                local wName = (st.wallet and st.wallet.linked and st.wallet.username) or ("Seat " .. MonitorUI.sideTag(side))
                activeKeys[key] = { side = side, phoneID = nil, name = wName }
            end
        end
    end

    for i = #lp.seats, 1, -1 do
        local s = lp.seats[i]
        local info = s.id and activeKeys[s.id] or nil
        if not info then
            if lp.street ~= "waiting" and lp.street ~= "showdown" then
                s.folded = true; s.sittingOut = true
            else
                table.remove(lp.seats, i)
            end
        else
            s.name = info.name
            s.side = info.side
            activeKeys[s.id] = nil
        end
    end

    for key, info in pairs(activeKeys) do
        if #lp.seats < 6 then
            lp.seats[#lp.seats + 1] = {
                id = key,
                side = info.side,
                phoneID = info.phoneID,
                name = info.name,
                stack = 500,
                hole = {},
                betRound = 0,
                totalHandBet = 0,
                folded = (lp.street ~= "waiting" and lp.street ~= "showdown"),
                allIn = false,
                hasActed = false,
                sittingOut = (lp.street ~= "waiting" and lp.street ~= "showdown"),
            }
        end
    end
end

local function countLocalActive(lp)
    local funded, inHand, canAct = 0, 0, 0
    for i = 1, #lp.seats do
        local s = lp.seats[i]
        if s.stack > 0 then funded = funded + 1 end
        if not s.folded and not s.sittingOut then
            inHand = inHand + 1
            if not s.allIn and s.stack > 0 then canAct = canAct + 1 end
        end
    end
    return funded, inHand, canAct
end

local function nextLocalSeat(lp, fromIdx, pred)
    local n = #lp.seats
    if n == 0 then return nil end
    local idx = fromIdx or 0
    for step = 1, n do
        local c = ((idx + step - 1) % n) + 1
        if pred(lp.seats[c], c) then return c end
    end
    return nil
end

local function resolveLocalShowdown(lp)
    local inHand = {}
    for i = 1, #lp.seats do
        local s = lp.seats[i]
        if not s.folded and not s.sittingOut then inHand[#inHand + 1] = s end
    end
    lp.street = "showdown"; lp.turnSeat = nil
    if #inHand == 1 then
        inHand[1].stack = inHand[1].stack + lp.pot
        lp.lastAction = inHand[1].name .. " won " .. lp.pot .. " CH!"
        lp.pot = 0; return
    end
    local bestSc, winners = -1, {}
    for i = 1, #inHand do
        local s = inHand[i]
        local seven = { s.hole[1], s.hole[2] }
        for k = 1, #lp.community do seven[#seven + 1] = lp.community[k] end
        local sc, nm = CasinoPoker.evalHand(seven)
        s.rankName = nm
        if sc > bestSc then bestSc = sc; winners = { s }
        elseif sc == bestSc then winners[#winners + 1] = s end
    end
    local share = math.floor(lp.pot / #winners); local names = {}
    for i = 1, #winners do winners[i].stack = winners[i].stack + share; names[#names + 1] = winners[i].name end
    lp.lastAction = table.concat(names, ",") .. " won " .. lp.pot .. " (" .. (winners[1].rankName or "") .. ")"
    lp.pot = 0
end

local function advanceLocalTurn(lp)
    local _, inHand, _ = countLocalActive(lp)
    if inHand <= 1 then resolveLocalShowdown(lp); return end
    local allDone = true
    for i = 1, #lp.seats do
        local s = lp.seats[i]
        if not s.folded and not s.sittingOut and not s.allIn and s.stack > 0 then
            if not s.hasActed or s.betRound < lp.currentBet then allDone = false; break end
        end
    end
    if allDone then
        for i = 1, #lp.seats do lp.seats[i].betRound = 0; lp.seats[i].hasActed = false end
        lp.currentBet = 0; lp.minRaise = lp.bb
        if lp.street == "preflop" then
            lp.street = "flop"
            for _ = 1, 3 do lp.community[#lp.community + 1] = table.remove(lp.deck) end
        elseif lp.street == "flop" then
            lp.street = "turn"; lp.community[#lp.community + 1] = table.remove(lp.deck)
        elseif lp.street == "turn" then
            lp.street = "river"; lp.community[#lp.community + 1] = table.remove(lp.deck)
        else resolveLocalShowdown(lp); return end
        local _, _, canAct = countLocalActive(lp)
        if canAct <= 1 then
            while lp.street ~= "river" do
                if lp.street == "flop" then lp.street = "turn"; lp.community[#lp.community + 1] = table.remove(lp.deck)
                elseif lp.street == "turn" then lp.street = "river"; lp.community[#lp.community + 1] = table.remove(lp.deck)
                else break end
            end
            resolveLocalShowdown(lp); return
        end
        lp.turnSeat = nextLocalSeat(lp, lp.dealerSeat, function(s) return not s.folded and not s.sittingOut and not s.allIn and s.stack > 0 end)
        return
    end
    lp.turnSeat = nextLocalSeat(lp, lp.turnSeat, function(s)
        return not s.folded and not s.sittingOut and not s.allIn and s.stack > 0 and (not s.hasActed or s.betRound < lp.currentBet)
    end)
end

local function startLocalHand(lp)
    local funded = 0
    for i = 1, #lp.seats do
        local s = lp.seats[i]
        if s.stack > 0 then
            funded = funded + 1; s.sittingOut = false; s.folded = false; s.allIn = false
            s.hole = {}; s.betRound = 0; s.totalHandBet = 0; s.hasActed = false; s.rankName = nil
        else
            s.sittingOut = true; s.folded = true
        end
    end
    if funded < 2 then lp.lastAction = "Need 2+ funded seats"; return end
    lp.handNum = lp.handNum + 1; lp.deck = makeDeck(); lp.community = {}; lp.pot = 0
    lp.dealerSeat = nextLocalSeat(lp, lp.dealerSeat, function(s) return not s.sittingOut end) or 1
    local sbIdx = (funded == 2) and lp.dealerSeat or nextLocalSeat(lp, lp.dealerSeat, function(s) return not s.sittingOut end)
    local bbIdx = nextLocalSeat(lp, sbIdx, function(s) return not s.sittingOut end)
    local function post(si, amt)
        local s = lp.seats[si]; local put = math.min(s.stack, amt)
        s.stack = s.stack - put; s.betRound = s.betRound + put; s.totalHandBet = s.totalHandBet + put; lp.pot = lp.pot + put
        if s.stack == 0 then s.allIn = true end
    end
    post(sbIdx, lp.sb); post(bbIdx, lp.bb)
    for _ = 1, 2 do
        for i = 1, #lp.seats do
            if not lp.seats[i].sittingOut then lp.seats[i].hole[#lp.seats[i].hole + 1] = table.remove(lp.deck) end
        end
    end
    lp.street = "preflop"; lp.currentBet = lp.bb; lp.minRaise = lp.bb
    lp.turnSeat = nextLocalSeat(lp, bbIdx, function(s) return not s.sittingOut and not s.allIn and s.stack > 0 end)
    lp.lastAction = "Hand #" .. lp.handNum .. " Blinds " .. lp.sb .. "/" .. lp.bb
end

function CasinoPoker.buildPrivateSnapshot(lp, seat)
    local all = { seat.hole and seat.hole[1], seat.hole and seat.hole[2] }
    for k = 1, #(lp.community or {}) do all[#all + 1] = lp.community[k] end
    local _, rk = CasinoPoker.evalHand(#all >= 2 and all or {})
    local isTurn = (lp.street ~= "waiting" and lp.street ~= "showdown") and (lp.seats[lp.turnSeat] == seat)
    local toCall = math.max(0, math.min(seat.stack, (lp.currentBet or 0) - (seat.betRound or 0)))
    local cur = lp.seats[lp.turnSeat]
    return {
        game = "table_poker",
        street = lp.street,
        pot = lp.pot,
        sb = lp.sb,
        bb = lp.bb,
        currentBet = lp.currentBet,
        minRaise = lp.minRaise,
        community = lp.community,
        hole = seat.hole or {},
        rankName = rk or "",
        stack = seat.stack,
        betRound = seat.betRound,
        folded = seat.folded,
        allIn = seat.allIn,
        isMyTurn = isTurn,
        turnName = cur and cur.name or "",
        toCall = toCall,
        canDeal = ((lp.street == "waiting" or lp.street == "showdown") and #lp.seats >= 2),
        lastAction = lp.lastAction,
    }
end

function CasinoPoker.drawPokerTable(st, kState, snap, isLocal)
    MonitorUI.drawBackground(st, colors.green)
    MonitorUI.drawHeader(st, isLocal and "Table Poker" or "Hub Poker")
    local w, h = st.w, st.h
    if not snap then
        MonitorUI.centerAt(st, 1, math.floor(h / 2), w, "Connecting...", colors.yellow, colors.green)
        return
    end

    local seats = snap.seats or {}
    local perRow = (w >= 30) and 3 or ((w >= 20) and 2 or 1)
    local seatCount = math.min(6, #seats)
    local seatRows = (seatCount == 0) and 0 or math.ceil(seatCount / perRow)
    local seatH = (h >= 18) and 2 or 1
    local seatTop = (h >= 14) and 4 or 3
    if seatCount > 0 then
        local cols = math.min(perRow, seatCount)
        local colW = math.max(6, math.floor((w - 2) / math.max(1, cols)))
        for i = 1, seatCount do
            local s = seats[i]
            local r = math.floor((i - 1) / perRow)
            local c = (i - 1) % perRow
            local sx = 2 + c * colW
            local sy = seatTop + r * seatH
            local bw = math.min(colW - 1, w - sx + 1)
            if bw >= 3 and sy <= h - 4 then
                local bg = s.isTurn and colors.lime or colors.black
                local fg = s.isTurn and colors.black or (s.folded and colors.gray or colors.white)
                local lbl = (s.isDealer and "D:" or "") .. tostring(s.name or s.username):sub(1, math.max(1, bw - 2))
                MonitorUI.fillRect(st, sx, sy, bw, 1, bg); MonitorUI.writeAt(st, sx, sy, lbl, fg, bg)
                if seatH >= 2 and sy + 1 <= h - 4 then
                    local sub = s.allIn and "ALL-IN" or (s.folded and "FOLD" or (tostring(s.stack) .. (s.betRound > 0 and ("(" .. s.betRound .. ")") or "")))
                    MonitorUI.fillRect(st, sx, sy + 1, bw, 1, colors.gray); MonitorUI.writeAt(st, sx, sy + 1, sub:sub(1, bw), colors.yellow, colors.gray)
                end
            end
        end
    end

    local isWait = (snap.street == "waiting" or snap.street == "showdown")
    local actRows = (isWait or (snap.isMyTurn and not snap.phonesHoldCards)) and 2 or 1
    local statY = h - actRows
    local cw, ch = MonitorUI.cardDims(st)
    if (5 * cw + 4) > w then cw = math.max(2, math.floor((w - 4) / 5)); ch = math.min(ch, 2) end
    local boardY = math.min(statY - 2, seatTop + seatRows * seatH + ((h >= 16) and 1 or 0))
    local potBannerW = math.min(w - 2, 28)
    local potBannerX = math.max(1, math.floor((w - potBannerW) / 2) + 1)
    MonitorUI.fillRect(st, potBannerX, boardY, potBannerW, 1, colors.black)
    MonitorUI.centerAt(st, potBannerX, boardY, potBannerW, string.format("POT:%d  [%s]", tonumber(snap.pot or 0), tostring(snap.street):upper()), colors.yellow, colors.black)

    local cardsY = boardY + 1
    local availCardH = math.max(1, statY - cardsY - 1)
    if ch > availCardH then ch = availCardH end
    local cx0 = math.max(1, math.floor((w - (5 * cw + 4)) / 2) + 1)
    if (5 * cw + 8) <= w and ch >= 3 and (cardsY + ch + 1) <= statY then
        MonitorUI.drawDoubleBox(st, cx0 - 2, cardsY - 1, 5 * cw + 8, ch + 2, colors.yellow, colors.green)
    end
    for i = 1, 5 do
        local cx = cx0 + (i - 1) * (cw + 1)
        if cx + cw - 1 <= w then
            MonitorUI.drawCard(st, cx, cardsY, (snap.community and snap.community[i]) or "__")
        end
    end

    local myY = cardsY + ch + ((h >= 18) and 1 or 0)
    if myY < statY then
        if snap.phonesHoldCards then
            MonitorUI.centerAt(st, 1, myY, w, "Private Hole Cards on Phones!", colors.cyan, colors.green)
        else
            local hole = snap.myHole or {}
            local showCards = (st.pokerPeek == true)
            MonitorUI.writeAt(st, 2, myY, "HOLE:", colors.white, colors.green)
            if #hole == 2 then
                MonitorUI.drawCard(st, 8, myY, showCards and hole[1] or "??")
                MonitorUI.drawCard(st, 8 + cw + 1, myY, showCards and hole[2] or "??")
                local px = 8 + (cw + 1) * 2 + 1
                if px + 5 <= w then
                    MonitorUI.addBtn(st, px, myY, math.min(7, w - px + 1), 1, colors.cyan, colors.black, showCards and "HIDE" or "PEEK", "pk_toggle_peek", nil)
                end
            else
                MonitorUI.writeAt(st, 8, myY, "-- --", colors.lightGray, colors.green)
            end
        end
    end

    MonitorUI.fillRect(st, 1, statY, w, 1, colors.black)
    MonitorUI.centerAt(st, 1, statY, w, tostring(snap.lastAction or ""), colors.yellow, colors.black)

    if isWait then
        if #seats >= 2 then
            MonitorUI.addBtn(st, 2, h - 1, math.max(8, w - 2), 1, colors.lime, colors.black, "DEAL NEXT HAND", isLocal and "lpk_deal" or "opk_deal", nil)
        else
            MonitorUI.centerAt(st, 1, h - 1, w, "Link 2+ Phones (#" .. tostring(st.code) .. ")", colors.yellow, colors.green)
        end
        MonitorUI.btnRow(st, h, 1, {
            { bg = colors.cyan, fg = colors.black, l = isLocal and "+500 CH" or "REBUY", a = isLocal and "lpk_rebuy" or "opk_rebuy" },
            { bg = colors.red, fg = colors.white, l = "LEAVE", a = isLocal and "nav_modes" or "opk_leave" },
        })
    elseif snap.isMyTurn and not snap.phonesHoldCards then
        local toCall = math.floor(tonumber(snap.toCall) or 0); local myStack = math.floor(tonumber(snap.myStack) or 0)
        local actPrefix = isLocal and "lpk_" or "opk_"
        MonitorUI.btnRow(st, h - 1, 1, {
            { bg = colors.red, fg = colors.white, l = "FOLD", a = actPrefix .. "fold" },
            { bg = colors.lime, fg = colors.black, l = toCall == 0 and "CHECK" or ("CALL " .. toCall), a = actPrefix .. "call" },
            { bg = colors.orange, fg = colors.black, l = "ALL " .. myStack, a = actPrefix .. "allin" },
        })
        local potAmt = math.max(snap.bb or 10, math.floor((snap.pot or 20) / 2))
        local minTarget = math.max((snap.currentBet or 0) + (snap.minRaise or snap.bb or 10), snap.bb or 10)
        MonitorUI.btnRow(st, h, 1, {
            { bg = colors.yellow, fg = colors.black, l = "MIN " .. minTarget, a = actPrefix .. "bet", d = minTarget },
            { bg = colors.yellow, fg = colors.black, l = "1/2P " .. potAmt, a = actPrefix .. "bet", d = math.max(minTarget, potAmt) },
            { bg = colors.cyan, fg = colors.black, l = "CUSTOM", a = actPrefix .. "bet_custom", d = minTarget },
        })
    else
        MonitorUI.centerAt(st, 1, h, w, "Turn: " .. tostring(snap.turnName or "...") .. " (Act on Phone)", colors.white, colors.gray)
    end
end

function CasinoPoker.drawLocalPoker(st, kState)
    local lp = kState.localPoker
    CasinoPoker.syncLocalSeats(lp, kState)
    local hasPhones = (#(st.tablePlayers or {}) > 0)
    local mySeat, myIdx = nil, nil
    if not hasPhones then mySeat, myIdx = findSeat(lp, st.side, nil) end
    local seatsOut = {}
    for i = 1, #lp.seats do
        local s = lp.seats[i]
        seatsOut[i] = {
            name = s.name, stack = s.stack, betRound = s.betRound, folded = s.folded, allIn = s.allIn,
            isDealer = (lp.dealerSeat == i), isTurn = (lp.turnSeat == i and lp.street ~= "waiting" and lp.street ~= "showdown"),
        }
    end
    local toCall = mySeat and math.max(0, math.min(mySeat.stack, (lp.currentBet or 0) - (mySeat.betRound or 0))) or 0
    CasinoPoker.drawPokerTable(st, kState, {
        street = lp.street, pot = lp.pot, bb = lp.bb, currentBet = lp.currentBet, minRaise = lp.minRaise,
        community = lp.community, seats = seatsOut, myHole = mySeat and mySeat.hole or {},
        myStack = mySeat and mySeat.stack or 0, toCall = toCall,
        isMyTurn = (lp.turnSeat == myIdx and lp.street ~= "waiting" and lp.street ~= "showdown"),
        turnName = (lp.turnSeat and lp.seats[lp.turnSeat]) and lp.seats[lp.turnSeat].name or "",
        lastAction = lp.lastAction,
        phonesHoldCards = hasPhones,
    }, true)
end

function CasinoPoker.handleLocalAction(st, kState, action, data, phoneID)
    local lp = kState.localPoker
    local seat, sIdx = findSeat(lp, st.side, phoneID)
    if action == "lpk_deal" then
        startLocalHand(lp); return
    elseif action == "lpk_rebuy" and seat then
        if lp.street == "waiting" or lp.street == "showdown" or seat.folded or seat.sittingOut then
            seat.stack = seat.stack + 500; lp.lastAction = seat.name .. " +500 CH"
        end
        return
    end
    if not seat or lp.turnSeat ~= sIdx or lp.street == "waiting" or lp.street == "showdown" then return end
    local toCall = math.max(0, (lp.currentBet or 0) - (seat.betRound or 0))
    if action == "lpk_fold" then
        seat.folded = true; seat.hasActed = true; lp.lastAction = seat.name .. " folded"; advanceLocalTurn(lp)
    elseif action == "lpk_call" then
        local put = math.min(seat.stack, toCall)
        seat.stack = seat.stack - put; seat.betRound = seat.betRound + put; seat.totalHandBet = seat.totalHandBet + put; lp.pot = lp.pot + put
        seat.hasActed = true; if seat.stack == 0 then seat.allIn = true end
        lp.lastAction = seat.name .. (put == 0 and " checked" or (" called " .. put)); advanceLocalTurn(lp)
    elseif action == "lpk_allin" or action == "lpk_bet" then
        local target = (action == "lpk_allin") and (seat.betRound + seat.stack) or math.floor(tonumber(data) or 0)
        target = math.min(seat.betRound + seat.stack, math.max(target, lp.currentBet))
        local needed = math.max(0, target - seat.betRound)
        seat.stack = seat.stack - needed; seat.betRound = seat.betRound + needed; seat.totalHandBet = seat.totalHandBet + needed; lp.pot = lp.pot + needed
        seat.hasActed = true; if seat.stack == 0 then seat.allIn = true end
        if seat.betRound > lp.currentBet then
            local diff = seat.betRound - lp.currentBet; lp.currentBet = seat.betRound
            if diff >= lp.minRaise then
                lp.minRaise = diff
                for i = 1, #lp.seats do if i ~= sIdx and not lp.seats[i].folded and not lp.seats[i].allIn then lp.seats[i].hasActed = false end end
            end
        end
        lp.lastAction = seat.name .. " to " .. seat.betRound; advanceLocalTurn(lp)
    end
end

function CasinoPoker.drawOnlinePoker(st, kState, net)
    if not (st.wallet and st.wallet.linked and st.wallet.grantToken) then
        MonitorUI.drawBackground(st, colors.green); MonitorUI.drawHeader(st, "Hub Poker")
        local w, h = st.w, st.h
        MonitorUI.centerAt(st, 1, 5, w, "Link your CaveOS phone first!", colors.yellow, colors.green)
        MonitorUI.centerAt(st, 1, 7, w, "Phone: Tables -> #" .. tostring(st.code), colors.white, colors.green)
        MonitorUI.addBtn(st, 3, math.min(h - 1, 10), math.max(10, w - 4), 2, colors.blue, colors.white, "TRY LOCAL TABLE POKER", "pick_game", "table_poker")
        return
    end
    local op = st.onlinePoker
    if op.snap then
        local s = op.snap; local myLower = tostring(st.wallet.username):lower(); local myHole, myStack = {}, 0; local seatsOut = {}
        for i = 1, #(s.seats or {}) do
            local pt = s.seats[i]
            if tostring(pt.username):lower() == myLower then myHole = pt.hole or {}; myStack = pt.stack or 0 end
            seatsOut[i] = { name = pt.username, stack = pt.stack, betRound = pt.betRound, folded = pt.folded, allIn = pt.allIn, isDealer = pt.isDealer, isTurn = pt.isTurn }
        end
        CasinoPoker.drawPokerTable(st, kState, {
            street = s.street, pot = s.pot, bb = s.bb, currentBet = s.currentBet, minRaise = s.minRaise,
            community = s.community, seats = seatsOut, myHole = myHole, myStack = myStack,
            toCall = s.toCall, isMyTurn = (tostring(s.turnUser or ""):lower() == myLower),
            turnName = s.turnUser, lastAction = s.lastAction, phonesHoldCards = false,
        }, false)
        return
    end
    MonitorUI.drawBackground(st, colors.green); MonitorUI.drawHeader(st, "Hub Poker Lobby")
    local w, h = st.w, st.h; local tables = kState.onlinePokerTables or {}; local cur = (st.wallet.canCoins) and "C$" or "CH"
    local bw = math.max(8, math.floor((w - 5) / 2))
    MonitorUI.addBtn(st, 2, 4, bw, 1, colors.lime, colors.black, "+ NEW TABLE (" .. cur .. ")", "opk_create", cur)
    MonitorUI.addBtn(st, 3 + bw, 4, w - (3 + bw), 1, colors.cyan, colors.black, "REFRESH", "opk_refresh", nil)
    if #tables == 0 then
        MonitorUI.centerAt(st, 1, 7, w, "No Hub Poker tables open yet.", colors.lightGray, colors.green)
    else
        for i = 1, math.min(#tables, h - 6) do
            local t = tables[i]
            MonitorUI.addBtn(st, 2, 5 + i, w - 2, 1, colors.black, colors.white,
                string.format("%s %s %d/%d (%d/6)", tostring(t.name):sub(1, 9), t.currency, t.sb, t.bb, t.players or 0), "opk_join", t)
        end
    end
end

function CasinoPoker.sendHubPoker(st, net, msgType, payload)
    if not net or not net.serverID or not st.wallet or not st.wallet.grantToken then return end
    payload = payload or {}; payload.tableGrant = st.wallet.grantToken; payload.tableSide = st.side
    Transport.send(net.serverID, Protocol.makeEnvelope(msgType, payload))
end

return CasinoPoker

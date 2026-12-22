-- cave/server/poker.lua
-- Authoritative 2-6 player Texas Hold'em Poker engine for Cave Home Server.
-- Supports Experimental CaveCoins (CC) escrow and Practice Chips (CH) tables.

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")
local Protocol = require("cave.shared.protocol")
local Sessions = require("cave.server.sessions")

local Poker = {}

local RANKS = { "2", "3", "4", "5", "6", "7", "8", "9", "T", "J", "Q", "K", "A" }
local SUITS = { "S", "H", "D", "C" }
local RANK_VAL = {
    ["2"] = 2, ["3"] = 3, ["4"] = 4, ["5"] = 5, ["6"] = 6, ["7"] = 7, ["8"] = 8,
    ["9"] = 9, ["T"] = 10, ["J"] = 11, ["Q"] = 12, ["K"] = 13, ["A"] = 14,
}
local CAT_NAMES = {
    [1] = "High Card",
    [2] = "Pair",
    [3] = "Two Pair",
    [4] = "3 Kind",
    [5] = "Straight",
    [6] = "Flush",
    [7] = "Full House",
    [8] = "4 Kind",
    [9] = "Str Flush",
}

local function packScore(cat, t1, t2, t3, t4, t5)
    return (((((cat * 15 + (t1 or 0)) * 15 + (t2 or 0)) * 15 + (t3 or 0)) * 15 + (t4 or 0)) * 15 + (t5 or 0))
end

local function eval5(cards)
    local rv = {}
    local counts = {}
    local isFlush = true
    local s0 = cards[1]:sub(2, 2)
    for i = 1, 5 do
        local c = cards[i]
        local v = RANK_VAL[c:sub(1, 1)] or 2
        rv[i] = v
        counts[v] = (counts[v] or 0) + 1
        if c:sub(2, 2) ~= s0 then isFlush = false end
    end
    table.sort(rv, function(a, b) return a > b end)

    local groups = {}
    for v, cnt in pairs(counts) do
        groups[#groups + 1] = { v = v, c = cnt }
    end
    table.sort(groups, function(a, b)
        if a.c ~= b.c then return a.c > b.c end
        return a.v > b.v
    end)

    local isStraight = false
    local straightHigh = 0
    if #groups == 5 then
        if rv[1] - rv[5] == 4 then
            isStraight = true
            straightHigh = rv[1]
        elseif rv[1] == 14 and rv[2] == 5 and rv[3] == 4 and rv[4] == 3 and rv[5] == 2 then
            isStraight = true
            straightHigh = 5
        end
    end

    if isFlush and isStraight then
        return packScore(9, straightHigh), CAT_NAMES[9]
    elseif groups[1].c == 4 then
        return packScore(8, groups[1].v, groups[2].v), CAT_NAMES[8]
    elseif groups[1].c == 3 and groups[2] and groups[2].c == 2 then
        return packScore(7, groups[1].v, groups[2].v), CAT_NAMES[7]
    elseif isFlush then
        return packScore(6, rv[1], rv[2], rv[3], rv[4], rv[5]), CAT_NAMES[6]
    elseif isStraight then
        return packScore(5, straightHigh), CAT_NAMES[5]
    elseif groups[1].c == 3 then
        return packScore(4, groups[1].v, groups[2].v, groups[3].v), CAT_NAMES[4]
    elseif groups[1].c == 2 and groups[2] and groups[2].c == 2 then
        return packScore(3, groups[1].v, groups[2].v, groups[3].v), CAT_NAMES[3]
    elseif groups[1].c == 2 then
        return packScore(2, groups[1].v, groups[2].v, groups[3].v, groups[4].v), CAT_NAMES[2]
    else
        return packScore(1, rv[1], rv[2], rv[3], rv[4], rv[5]), CAT_NAMES[1]
    end
end

function Poker.evalHand(cards)
    if type(cards) ~= "table" or #cards < 5 then
        if type(cards) == "table" and #cards == 2 then
            local v1 = RANK_VAL[cards[1]:sub(1, 1)] or 0
            local v2 = RANK_VAL[cards[2]:sub(1, 1)] or 0
            if v1 == v2 and v1 > 0 then return packScore(2, v1), "Pocket Pair" end
            return packScore(1, math.max(v1, v2)), "High Card"
        end
        return 0, ""
    end
    local n = #cards
    local bestScore = -1
    local bestName = "High Card"
    for a = 1, n - 4 do
        for b = a + 1, n - 3 do
            for c = b + 1, n - 2 do
                for d = c + 1, n - 1 do
                    for e = d + 1, n do
                        local sc, nm = eval5({ cards[a], cards[b], cards[c], cards[d], cards[e] })
                        if sc > bestScore then
                            bestScore = sc
                            bestName = nm
                        end
                    end
                end
            end
        end
    end
    return bestScore, bestName
end

local function makeDeck()
    local d = {}
    for _, s in ipairs(SUITS) do
        for _, r in ipairs(RANKS) do
            d[#d + 1] = r .. s
        end
    end
    for i = #d, 2, -1 do
        local j = math.random(1, i)
        d[i], d[j] = d[j], d[i]
    end
    return d
end

function Poker.newState()
    return {
        nextId = 1,
        tables = {},
        order = {},
    }
end

local function findSeat(tbl, lowerName)
    for i = 1, #tbl.seats do
        if tbl.seats[i] and tbl.seats[i].lower == lowerName then
            return tbl.seats[i], i
        end
    end
    return nil, nil
end

local function findTableForUser(state, lowerName)
    for i = 1, #state.order do
        local tid = state.order[i]
        local tbl = state.tables[tid]
        if tbl then
            local seat, idx = findSeat(tbl, lowerName)
            if seat then return tbl, seat, idx end
        end
    end
    return nil, nil, nil
end

local function countActive(tbl)
    local total = #tbl.seats
    local funded = 0
    local inHand = 0
    local canAct = 0
    for i = 1, total do
        local s = tbl.seats[i]
        if s.stack > 0 then funded = funded + 1 end
        if not s.folded and not s.sittingOut then
            inHand = inHand + 1
            if not s.allIn and s.stack > 0 then
                canAct = canAct + 1
            end
        end
    end
    return total, funded, inHand, canAct
end

local function nextSeatIndex(tbl, fromIdx, predicate)
    local n = #tbl.seats
    if n == 0 then return nil end
    local idx = fromIdx or 0
    for step = 1, n do
        local check = ((idx + step - 1) % n) + 1
        local s = tbl.seats[check]
        if s and predicate(s, check) then
            return check
        end
    end
    return nil
end

local function depositCoins(username, amt, reason, ops)
    local safeAmt = Storage.safeInt(amt, 1, 100000000)
    if not safeAmt then return end
    local lower = username:lower()
    local cur = ops.ensureCoinWallet(username)
    ops.coinsState.balances[lower] = cur + safeAmt
    ops.pushCoinTx("Poker", username, safeAmt, reason or "Cashout")
    ops.saveCoins()
end

local function withdrawCoins(username, amt, reason, ops)
    local safeAmt = Storage.safeInt(amt, 1, 100000000)
    if not safeAmt then return false, "Invalid amount" end
    local lower = username:lower()
    local cur = ops.ensureCoinWallet(username)
    if cur < safeAmt then return false, "Not enough CaveCoins (C$" .. cur .. ")" end
    ops.coinsState.balances[lower] = cur - safeAmt
    ops.pushCoinTx(username, "Poker", safeAmt, reason or "Buy-in")
    ops.saveCoins()
    return true
end

local function buildSnapshot(tbl, viewerLower, ops)
    local seatsOut = {}
    local viewerSeat = findSeat(tbl, viewerLower)
    local inHandCount = 0
    for i = 1, #tbl.seats do
        if not tbl.seats[i].folded and not tbl.seats[i].sittingOut then
            inHandCount = inHandCount + 1
        end
    end
    local revealAll = (tbl.street == "showdown" and inHandCount >= 2)
    for i = 1, #tbl.seats do
        local s = tbl.seats[i]
        local showCards = (s.lower == viewerLower) or (revealAll and not s.folded and not s.sittingOut)
        local holeOut = {}
        if #s.hole == 2 then
            if showCards then
                holeOut = { s.hole[1], s.hole[2] }
            else
                holeOut = { "??", "??" }
            end
        end
        local rankLabel = ""
        if showCards and #s.hole == 2 then
            local allCards = { s.hole[1], s.hole[2] }
            for k = 1, #tbl.community do allCards[#allCards + 1] = tbl.community[k] end
            local _, nm = Poker.evalHand(allCards)
            rankLabel = nm
        end
        seatsOut[#seatsOut + 1] = {
            seatIdx = i,
            username = s.username,
            stack = s.stack,
            betRound = s.betRound,
            totalHandBet = s.totalHandBet,
            folded = s.folded,
            allIn = s.allIn,
            sittingOut = s.sittingOut,
            isDealer = (tbl.dealerSeat == i),
            isTurn = (tbl.turnSeat == i and tbl.street ~= "waiting" and tbl.street ~= "showdown"),
            hole = holeOut,
            rankName = rankLabel,
        }
    end
    local turnSeatObj = tbl.turnSeat and tbl.seats[tbl.turnSeat] or nil
    local viewerToCall = 0
    if viewerSeat and not viewerSeat.folded and not viewerSeat.allIn and not viewerSeat.sittingOut then
        viewerToCall = math.max(0, math.min(viewerSeat.stack, (tbl.currentBet or 0) - (viewerSeat.betRound or 0)))
    end
    local ccBal = nil
    if tbl.currency == "CC" and ops and ops.coinsState then
        ccBal = math.floor(tonumber(ops.coinsState.balances[viewerLower]) or 0)
    end
    return {
        id = tbl.id,
        name = tbl.name,
        currency = tbl.currency,
        sb = tbl.sb,
        bb = tbl.bb,
        minBuy = tbl.minBuy,
        maxBuy = tbl.maxBuy,
        street = tbl.street,
        pot = tbl.pot,
        currentBet = tbl.currentBet,
        minRaise = tbl.minRaise,
        dealerSeat = tbl.dealerSeat,
        turnSeat = tbl.turnSeat,
        turnUser = turnSeatObj and turnSeatObj.username or nil,
        toCall = viewerToCall,
        community = tbl.community,
        seats = seatsOut,
        handNum = tbl.handNum,
        lastAction = tbl.lastAction or "",
        lastWinners = tbl.lastWinners or {},
        ccBalance = ccBal,
        viewerSeated = (viewerSeat ~= nil),
        viewerStack = viewerSeat and viewerSeat.stack or 0,
    }
end

local function broadcastTable(tbl, sessions, ops, msgOverride)
    for i = 1, #tbl.seats do
        local s = tbl.seats[i]
        local delivered = false
        local sess = Sessions.findByUsername(sessions, s.username)
        local snap = buildSnapshot(tbl, s.lower, ops)
        if msgOverride then snap.lastAction = msgOverride end
        if s.tableSide then snap.tableSide = s.tableSide end
        if s.computerID then
            ops.sendNet(s.computerID, Protocol.makeEnvelope("poker_state", snap, { success = true }))
            delivered = true
        end
        if sess and sess.connected and sess.computerID and (not delivered or sess.computerID ~= s.computerID) then
            ops.sendNet(sess.computerID, Protocol.makeEnvelope("poker_state", snap, { success = true }))
        end
    end
end

local function postBlind(tbl, seatIdx, amt)
    local s = tbl.seats[seatIdx]
    if not s or s.stack <= 0 then return 0 end
    local put = math.min(s.stack, amt)
    s.stack = s.stack - put
    s.betRound = s.betRound + put
    s.totalHandBet = s.totalHandBet + put
    tbl.pot = tbl.pot + put
    if s.stack == 0 then s.allIn = true end
    return put
end

local function resolveShowdown(tbl)
    local inHand = {}
    for i = 1, #tbl.seats do
        local s = tbl.seats[i]
        if not s.folded and not s.sittingOut then
            inHand[#inHand + 1] = s
        end
    end
    tbl.street = "showdown"
    tbl.turnSeat = nil

    if #inHand == 1 then
        local w = inHand[1]
        w.stack = w.stack + tbl.pot
        tbl.lastWinners = { { username = w.username, amount = tbl.pot, hand = "Opponents folded" } }
        tbl.lastAction = w.username .. " wins +" .. tbl.pot .. " " .. tbl.currency
        return
    end

    -- Side pots from each player's totalHandBet
    local levelsMap = {}
    local levels = {}
    for i = 1, #tbl.seats do
        local thb = tbl.seats[i].totalHandBet or 0
        if thb > 0 and not levelsMap[thb] then
            levelsMap[thb] = true
            levels[#levels + 1] = thb
        end
    end
    table.sort(levels)

    local payouts = {}
    local handNames = {}
    local scores = {}
    for i = 1, #inHand do
        local s = inHand[i]
        local allCards = { s.hole[1], s.hole[2] }
        for k = 1, #tbl.community do allCards[#allCards + 1] = tbl.community[k] end
        local sc, nm = Poker.evalHand(allCards)
        scores[s.lower] = sc
        handNames[s.lower] = nm
    end

    local prev = 0
    for lIdx, lvl in ipairs(levels) do
        local slice = 0
        local contenders = {}
        for i = 1, #tbl.seats do
            local s = tbl.seats[i]
            local thb = s.totalHandBet or 0
            if thb > prev then
                slice = slice + (math.min(thb, lvl) - prev)
            end
            if not s.folded and not s.sittingOut and thb >= lvl then
                contenders[#contenders + 1] = s
            end
        end
        for _, db in ipairs(tbl.deadBets or {}) do
            if db > prev then
                if lIdx == #levels and db > lvl then
                    slice = slice + (db - prev)
                else
                    slice = slice + (math.min(db, lvl) - prev)
                end
            end
        end
        if slice > 0 and #contenders > 0 then
            local bestSc = -1
            for _, c in ipairs(contenders) do
                if scores[c.lower] > bestSc then bestSc = scores[c.lower] end
            end
            local tied = {}
            for _, c in ipairs(contenders) do
                if scores[c.lower] == bestSc then tied[#tied + 1] = c end
            end
            local share = math.floor(slice / #tied)
            local rem = slice - share * #tied
            -- Sort tied clockwise from dealerSeat + 1 for odd chip rule
            local nSeats = #tbl.seats
            table.sort(tied, function(a, b)
                local da = ((a.seatIdx - (tbl.dealerSeat or 1) - 1) % nSeats)
                local db = ((b.seatIdx - (tbl.dealerSeat or 1) - 1) % nSeats)
                return da < db
            end)
            for idx, w in ipairs(tied) do
                local won = share + (idx <= rem and 1 or 0)
                w.stack = w.stack + won
                payouts[w.lower] = (payouts[w.lower] or 0) + won
            end
        end
        prev = lvl
    end

    local winnersList = {}
    local parts = {}
    for i = 1, #tbl.seats do
        local s = tbl.seats[i]
        local amt = payouts[s.lower] or 0
        if amt > 0 then
            winnersList[#winnersList + 1] = { username = s.username, amount = amt, hand = handNames[s.lower] or "Best" }
            parts[#parts + 1] = s.username .. " +" .. amt .. " (" .. (handNames[s.lower] or "") .. ")"
        end
    end
    tbl.lastWinners = winnersList
    tbl.lastAction = #parts > 0 and table.concat(parts, ", ") or "Showdown complete"
end

local function dealNextStreet(tbl)
    for i = 1, #tbl.seats do
        tbl.seats[i].betRound = 0
        tbl.seats[i].hasActed = false
    end
    tbl.currentBet = 0
    tbl.minRaise = tbl.bb

    if tbl.street == "preflop" then
        tbl.street = "flop"
        for _ = 1, 3 do tbl.community[#tbl.community + 1] = table.remove(tbl.deck) end
    elseif tbl.street == "flop" then
        tbl.street = "turn"
        tbl.community[#tbl.community + 1] = table.remove(tbl.deck)
    elseif tbl.street == "turn" then
        tbl.street = "river"
        tbl.community[#tbl.community + 1] = table.remove(tbl.deck)
    elseif tbl.street == "river" then
        resolveShowdown(tbl)
        return
    end

    local _, _, inHand, canAct = countActive(tbl)
    if inHand <= 1 then
        resolveShowdown(tbl)
        return
    end
    if canAct <= 1 then
        -- Run out remaining board to showdown
        while tbl.street ~= "river" do
            if tbl.street == "flop" then
                tbl.street = "turn"
                tbl.community[#tbl.community + 1] = table.remove(tbl.deck)
            elseif tbl.street == "turn" then
                tbl.street = "river"
                tbl.community[#tbl.community + 1] = table.remove(tbl.deck)
            end
        end
        resolveShowdown(tbl)
        return
    end

    tbl.turnSeat = nextSeatIndex(tbl, tbl.dealerSeat, function(s)
        return not s.folded and not s.sittingOut and not s.allIn and s.stack > 0
    end)
end

local function advanceTurn(tbl)
    local _, _, inHand = countActive(tbl)
    if inHand <= 1 then
        resolveShowdown(tbl)
        return
    end
    -- Check if betting round is finished
    local allDone = true
    for i = 1, #tbl.seats do
        local s = tbl.seats[i]
        if not s.folded and not s.sittingOut and not s.allIn and s.stack > 0 then
            if not s.hasActed or s.betRound < tbl.currentBet then
                allDone = false
                break
            end
        end
    end
    if allDone then
        dealNextStreet(tbl)
        return
    end
    tbl.turnSeat = nextSeatIndex(tbl, tbl.turnSeat, function(s)
        return not s.folded and not s.sittingOut and not s.allIn and s.stack > 0 and (not s.hasActed or s.betRound < tbl.currentBet)
    end)
    if not tbl.turnSeat then
        dealNextStreet(tbl)
    end
end

local function startHand(tbl)
    local activeFunded = {}
    for i = 1, #tbl.seats do
        local s = tbl.seats[i]
        s.seatIdx = i
        if s.stack > 0 then
            s.sittingOut = false
            s.folded = false
            s.allIn = false
            s.hole = {}
            s.betRound = 0
            s.totalHandBet = 0
            s.hasActed = false
            activeFunded[#activeFunded + 1] = i
        else
            s.sittingOut = true
            s.folded = true
            s.allIn = false
            s.hole = {}
            s.betRound = 0
            s.totalHandBet = 0
            s.hasActed = true
        end
    end
    if #activeFunded < 2 then
        return false, "Need 2+ funded players"
    end

    tbl.handNum = (tbl.handNum or 0) + 1
    tbl.deck = makeDeck()
    tbl.community = {}
    tbl.pot = 0
    tbl.deadBets = {}
    tbl.currentBet = tbl.bb
    tbl.minRaise = tbl.bb
    tbl.street = "preflop"
    tbl.lastWinners = {}

    tbl.dealerSeat = nextSeatIndex(tbl, tbl.dealerSeat or 0, function(s) return not s.sittingOut end)
    local sbIdx, bbIdx
    if #activeFunded == 2 then
        sbIdx = tbl.dealerSeat
        bbIdx = nextSeatIndex(tbl, sbIdx, function(s) return not s.sittingOut end)
    else
        sbIdx = nextSeatIndex(tbl, tbl.dealerSeat, function(s) return not s.sittingOut end)
        bbIdx = nextSeatIndex(tbl, sbIdx, function(s) return not s.sittingOut end)
    end

    local sbPosted = postBlind(tbl, sbIdx, tbl.sb)
    local bbPosted = postBlind(tbl, bbIdx, tbl.bb)
    tbl.currentBet = math.max(sbPosted, bbPosted, tbl.bb)

    -- Deal 2 cards each
    for _ = 1, 2 do
        for i = 1, #tbl.seats do
            local s = tbl.seats[i]
            if not s.sittingOut then
                s.hole[#s.hole + 1] = table.remove(tbl.deck)
            end
        end
    end

    local _, _, _, canAct = countActive(tbl)
    if canAct <= 1 then
        -- Deal board immediately to showdown
        while #tbl.community < 5 do
            tbl.community[#tbl.community + 1] = table.remove(tbl.deck)
        end
        tbl.street = "river"
        resolveShowdown(tbl)
        return true
    end

    tbl.turnSeat = nextSeatIndex(tbl, bbIdx, function(s)
        return not s.sittingOut and not s.allIn and s.stack > 0
    end)
    tbl.lastAction = "Hand #" .. tbl.handNum .. " (Blinds " .. tbl.sb .. "/" .. tbl.bb .. ")"
    return true
end

function Poker.buildList(state)
    local out = {}
    for i = 1, #state.order do
        local tbl = state.tables[state.order[i]]
        if tbl then
            out[#out + 1] = {
                id = tbl.id,
                name = tbl.name,
                currency = tbl.currency,
                sb = tbl.sb,
                bb = tbl.bb,
                minBuy = tbl.minBuy,
                maxBuy = tbl.maxBuy,
                players = #tbl.seats,
                maxPlayers = 6,
                street = tbl.street,
            }
        end
    end
    return out
end

local function removeSeatFromTable(state, tbl, seatIdx, refundReason, sessions, ops)
    local s = tbl.seats[seatIdx]
    if not s then return 0 end
    local payout = s.stack or 0
    if tbl.currency == "CC" and payout > 0 and ops then
        depositCoins(s.username, payout, refundReason or "Cashout", ops)
    end
    if tbl.street ~= "waiting" and tbl.street ~= "showdown" and (s.totalHandBet or 0) > 0 then
        tbl.deadBets = tbl.deadBets or {}
        tbl.deadBets[#tbl.deadBets + 1] = s.totalHandBet
    end
    local wasTurn = (tbl.turnSeat == seatIdx)
    s.folded = true
    s.sittingOut = true
    table.remove(tbl.seats, seatIdx)
    for i = 1, #tbl.seats do tbl.seats[i].seatIdx = i end

    if #tbl.seats == 0 then
        state.tables[tbl.id] = nil
        for i = 1, #state.order do
            if state.order[i] == tbl.id then table.remove(state.order, i); break end
        end
        return payout
    end

    if tbl.dealerSeat then
        if tbl.dealerSeat > seatIdx then tbl.dealerSeat = tbl.dealerSeat - 1 end
        if tbl.dealerSeat > #tbl.seats or tbl.dealerSeat < 1 then tbl.dealerSeat = 1 end
    end
    if tbl.turnSeat and tbl.turnSeat > seatIdx then tbl.turnSeat = tbl.turnSeat - 1 end

    if tbl.street ~= "waiting" and tbl.street ~= "showdown" then
        local _, _, inHand = countActive(tbl)
        if inHand <= 1 then
            resolveShowdown(tbl)
        elseif wasTurn then
            tbl.turnSeat = ((seatIdx - 1) % #tbl.seats)
            advanceTurn(tbl)
        end
    end
    broadcastTable(tbl, sessions, ops, s.username .. " left table")
    return payout
end

function Poker.leaveOrCashout(state, username, reason, sessions, ops)
    if type(username) ~= "string" or username == "" then return 0 end
    local lower = username:lower()
    local tbl, _, seatIdx = findTableForUser(state, lower)
    if not tbl or not seatIdx then return 0 end
    return removeSeatFromTable(state, tbl, seatIdx, reason or "Cashout", sessions, ops)
end

function Poker.refundAll(state, ops)
    for i = #state.order, 1, -1 do
        local tbl = state.tables[state.order[i]]
        if tbl and tbl.currency == "CC" then
            for j = 1, #tbl.seats do
                local s = tbl.seats[j]
                local refund = (s.stack or 0) + (tbl.street ~= "waiting" and tbl.street ~= "showdown" and (s.totalHandBet or 0) or 0)
                if refund > 0 and ops then
                    depositCoins(s.username, refund, "Server shutdown", ops)
                    s.stack = 0
                    s.totalHandBet = 0
                end
            end
        end
    end
end

function Poker.handleMessage(state, senderID, session, msg, sessions, ops)
    local mtype = msg.type
    local p = type(msg.payload) == "table" and msg.payload or {}
    local lower = session.username:lower()

    if mtype == "poker_list_request" then
        local curTbl = findTableForUser(state, lower)
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("poker_list", {
            tables = Poker.buildList(state),
            canCoins = ops.canAccessCoins(session),
            ccBalance = ops.canAccessCoins(session) and ops.ensureCoinWallet(session.username) or 0,
            activeTableID = curTbl and curTbl.id or nil,
        }, { requestID = msg.requestID, success = true }))
        return
    end

    if mtype == "poker_create" then
        local curTbl = findTableForUser(state, lower)
        if curTbl then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("poker_state", buildSnapshot(curTbl, lower, ops), {
                requestID = msg.requestID, success = true,
            }))
            return
        end
        if #state.order >= 8 then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "poker_full", "Max 8 Poker tables open"))
            return
        end
        local curr = (tostring(p.currency or "CH"):upper() == "CC") and "CC" or "CH"
        if curr == "CC" and not ops.canAccessCoins(session) then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "coins_locked", "Experimental Mode locked for CaveCoins"))
            return
        end
        local sb = Storage.safeInt(p.sb ~= nil and p.sb or 5, 1, 5000)
        if not sb then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "bad_blinds", "Blinds 1..5000"))
            return
        end
        local bb = sb * 2
        local minBuy = bb * 10
        local maxBuy = bb * 100
        local buyIn = Storage.safeInt(p.buyIn ~= nil and p.buyIn or (bb * 40), minBuy, maxBuy)
        if not buyIn then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "bad_buyin", "Buy-in " .. minBuy .. ".." .. maxBuy))
            return
        end
        if curr == "CC" then
            local okW, errW = withdrawCoins(session.username, buyIn, "Poker buy-in", ops)
            if not okW then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "no_coins", errW))
                return
            end
        end
        local tid = "pk_" .. tostring(state.nextId)
        local tNum = state.nextId
        state.nextId = state.nextId + 1
        local tbl = {
            id = tid,
            name = "Table #" .. tNum,
            currency = curr,
            sb = sb,
            bb = bb,
            minBuy = minBuy,
            maxBuy = maxBuy,
            street = "waiting",
            pot = 0,
            deadBets = {},
            currentBet = 0,
            minRaise = bb,
            community = {},
            deck = {},
            seats = {
                {
                    seatIdx = 1,
                    username = session.username,
                    lower = lower,
                    sessionID = session.sessionID,
                    computerID = senderID,
                    tableSide = p.tableSide,
                    stack = buyIn,
                    hole = {},
                    betRound = 0,
                    totalHandBet = 0,
                    folded = false,
                    allIn = false,
                    hasActed = false,
                    sittingOut = false,
                }
            },
            dealerSeat = 1,
            turnSeat = nil,
            handNum = 0,
            lastAction = session.username .. " opened table",
            lastWinners = {},
        }
        state.tables[tid] = tbl
        state.order[#state.order + 1] = tid
        ops.pushLog("Poker " .. tbl.name .. " (" .. curr .. " " .. sb .. "/" .. bb .. ") by " .. session.username)
        local snap = buildSnapshot(tbl, lower, ops)
        snap.tableSide = p.tableSide
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("poker_state", snap, {
            requestID = msg.requestID, success = true,
        }))
        return
    end

    if mtype == "poker_join" then
        local tid = tostring(p.tableID or "")
        local tbl = state.tables[tid]
        if not tbl then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "not_found", "Table not found"))
            return
        end
        local curTbl = findTableForUser(state, lower)
        if curTbl then
            if curTbl.id == tid then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("poker_state", buildSnapshot(curTbl, lower, ops), {
                    requestID = msg.requestID, success = true,
                }))
                return
            end
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "already_seated", "Leave current table first"))
            return
        end
        if #tbl.seats >= 6 then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "table_full", "Table is full (6/6)"))
            return
        end
        if tbl.currency == "CC" and not ops.canAccessCoins(session) then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "coins_locked", "Experimental Mode locked for CaveCoins"))
            return
        end
        local buyIn = Storage.safeInt(p.buyIn ~= nil and p.buyIn or (tbl.bb * 40), tbl.minBuy, tbl.maxBuy)
        if not buyIn then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "bad_buyin", "Buy-in " .. tbl.minBuy .. ".." .. tbl.maxBuy))
            return
        end
        if tbl.currency == "CC" then
            local okW, errW = withdrawCoins(session.username, buyIn, "Poker buy-in", ops)
            if not okW then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "no_coins", errW))
                return
            end
        end
        local midHand = (tbl.street ~= "waiting" and tbl.street ~= "showdown")
        tbl.seats[#tbl.seats + 1] = {
            seatIdx = #tbl.seats + 1,
            username = session.username,
            lower = lower,
            sessionID = session.sessionID,
            computerID = senderID,
            tableSide = p.tableSide,
            stack = buyIn,
            hole = {},
            betRound = 0,
            totalHandBet = 0,
            folded = midHand,
            allIn = false,
            hasActed = midHand,
            sittingOut = midHand,
        }
        tbl.lastAction = session.username .. " joined (" .. buyIn .. " " .. tbl.currency .. ")"
        local snap = buildSnapshot(tbl, lower, ops)
        snap.tableSide = p.tableSide
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("poker_state", snap, {
            requestID = msg.requestID, success = true,
        }))
        broadcastTable(tbl, sessions, ops)
        return
    end

    if mtype == "poker_leave" then
        local paid = Poker.leaveOrCashout(state, session.username, "Cashout", sessions, ops)
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("poker_list", {
            tables = Poker.buildList(state),
            canCoins = ops.canAccessCoins(session),
            ccBalance = ops.canAccessCoins(session) and ops.ensureCoinWallet(session.username) or 0,
            cashedOut = paid,
        }, { requestID = msg.requestID, success = true }))
        return
    end

    -- Following actions require being seated
    local tbl, seat, seatIdx = findTableForUser(state, lower)
    if not tbl or not seat then
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "not_seated", "Not seated at a Poker table"))
        return
    end

    if mtype == "poker_start" then
        if tbl.street ~= "waiting" and tbl.street ~= "showdown" then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("poker_state", buildSnapshot(tbl, lower, ops), {
                requestID = msg.requestID, success = true,
            }))
            return
        end
        local okH, errH = startHand(tbl)
        if not okH then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "cannot_start", errH))
            return
        end
        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("poker_state", buildSnapshot(tbl, lower, ops), {
            requestID = msg.requestID, success = true,
        }))
        broadcastTable(tbl, sessions, ops)
        return
    end

    if mtype == "poker_action" then
        local act = tostring(p.action or "state"):lower()
        if act == "state" then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("poker_state", buildSnapshot(tbl, lower, ops), {
                requestID = msg.requestID, success = true,
            }))
            return
        elseif act == "rebuy" then
            if tbl.street ~= "waiting" and tbl.street ~= "showdown" and not seat.folded and not seat.sittingOut then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "in_hand", "Finish hand before rebuy"))
                return
            end
            local add = Storage.safeInt(p.amount ~= nil and p.amount or (tbl.bb * 20), tbl.minBuy, tbl.maxBuy)
            if not add or (seat.stack + add) > tbl.maxBuy then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "bad_rebuy", "Total stack max " .. tbl.maxBuy))
                return
            end
            if tbl.currency == "CC" then
                local okW, errW = withdrawCoins(session.username, add, "Poker rebuy", ops)
                if not okW then
                    ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "no_coins", errW))
                    return
                end
            end
            seat.stack = seat.stack + add
            tbl.lastAction = seat.username .. " rebought +" .. add .. " " .. tbl.currency
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("poker_state", buildSnapshot(tbl, lower, ops), {
                requestID = msg.requestID, success = true,
            }))
            broadcastTable(tbl, sessions, ops)
            return
        end

        if tbl.street == "waiting" or tbl.street == "showdown" then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "no_hand", "Start a hand first"))
            return
        end
        if tbl.turnSeat ~= seatIdx then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "not_your_turn", "Wait for your turn"))
            return
        end

        local toCall = math.max(0, (tbl.currentBet or 0) - (seat.betRound or 0))

        if act == "fold" then
            seat.folded = true
            seat.hasActed = true
            tbl.lastAction = seat.username .. " folded"
            advanceTurn(tbl)
        elseif act == "check" then
            if toCall > 0 then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "must_call", "Must call " .. toCall))
                return
            end
            seat.hasActed = true
            tbl.lastAction = seat.username .. " checked"
            advanceTurn(tbl)
        elseif act == "call" then
            local put = math.min(seat.stack, toCall)
            seat.stack = seat.stack - put
            seat.betRound = seat.betRound + put
            seat.totalHandBet = seat.totalHandBet + put
            tbl.pot = tbl.pot + put
            seat.hasActed = true
            if seat.stack == 0 then seat.allIn = true end
            tbl.lastAction = seat.username .. (seat.allIn and (" ALL-IN " .. put) or (" called " .. put))
            advanceTurn(tbl)
        elseif act == "bet" or act == "raise" or act == "allin" then
            local targetBet
            if act == "allin" then
                targetBet = seat.betRound + seat.stack
            else
                targetBet = Storage.safeInt(p.amount, 0, 100000000) or 0
            end
            if targetBet <= seat.betRound then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "bad_bet", "Bet must exceed " .. seat.betRound))
                return
            end
            local needed = targetBet - seat.betRound
            if needed > seat.stack then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "no_stack", "Max total bet: " .. (seat.betRound + seat.stack)))
                return
            end
            local isAllIn = (needed == seat.stack)
            if not isAllIn and targetBet < (tbl.currentBet + tbl.minRaise) and targetBet > tbl.currentBet then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "min_raise", "Min raise to " .. (tbl.currentBet + tbl.minRaise)))
                return
            end
            if targetBet < tbl.currentBet and not isAllIn then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "must_call", "Min bet to " .. tbl.currentBet))
                return
            end

            seat.stack = seat.stack - needed
            seat.betRound = seat.betRound + needed
            seat.totalHandBet = seat.totalHandBet + needed
            tbl.pot = tbl.pot + needed
            seat.hasActed = true
            if isAllIn then seat.allIn = true end

            local verb = (tbl.currentBet == 0) and "bet " or "raised to "
            if targetBet > tbl.currentBet then
                local raiseDiff = targetBet - tbl.currentBet
                tbl.currentBet = targetBet
                if raiseDiff >= tbl.minRaise then
                    tbl.minRaise = raiseDiff
                    for i = 1, #tbl.seats do
                        if i ~= seatIdx and not tbl.seats[i].folded and not tbl.seats[i].allIn then
                            tbl.seats[i].hasActed = false
                        end
                    end
                end
            end
            tbl.lastAction = seat.username .. (isAllIn and (" ALL-IN " .. seat.betRound) or (" " .. verb .. seat.betRound))
            advanceTurn(tbl)
        else
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "unknown_act", "Unknown poker action"))
            return
        end

        ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("poker_state", buildSnapshot(tbl, lower, ops), {
            requestID = msg.requestID, success = true,
        }))
        broadcastTable(tbl, sessions, ops)
        return
    end
end

return Poker

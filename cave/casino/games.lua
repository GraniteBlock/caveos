-- cave/casino/games.lua
-- Responsive touchscreen-only table games for CaveCasino multi-monitor stations.
-- Supports Hub CaveCoins (CC via Phone Table Link) and Practice Chips (CH).

local MonitorUI = require("cave.casino.ui")

local CasinoGames = {}

local RANKS = { "A", "2", "3", "4", "5", "6", "7", "8", "9", "T", "J", "Q", "K" }
local SUITS = { "S", "H", "D", "C" }
local RED_NUMS = {
    [1] = true, [3] = true, [5] = true, [7] = true, [9] = true, [12] = true,
    [14] = true, [16] = true, [18] = true, [19] = true, [21] = true, [23] = true,
    [25] = true, [27] = true, [30] = true, [32] = true, [34] = true, [36] = true,
}
local WHEEL_ORDER = {
    0, 32, 15, 19, 4, 21, 2, 25, 17, 34, 6, 27, 13, 36, 11, 30, 8, 23, 10,
    5, 24, 16, 33, 1, 20, 14, 31, 9, 22, 18, 29, 7, 28, 12, 35, 3, 26,
}
local function wheelIndexOf(num)
    for i = 1, #WHEEL_ORDER do if WHEEL_ORDER[i] == num then return i end end
    return 1
end
local SLOT_REEL = {
    "7", "D",
    "G", "G", "C", "C",
    "B", "B", "B", "L", "L", "L", "A", "A", "A",
    "K", "K", "K", "K", "M", "M", "M", "M", "P", "P", "P", "P",
}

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

local function bjValue(hand)
    local total, aces = 0, 0
    for i = 1, #hand do
        local r = hand[i]:sub(1, 1)
        if r == "A" then aces = aces + 1; total = total + 11
        elseif r == "T" or r == "J" or r == "Q" or r == "K" then total = total + 10
        else total = total + (tonumber(r) or 0) end
    end
    while total > 21 and aces > 0 do
        total = total - 10
        aces = aces - 1
    end
    return total
end

function CasinoGames.isCoinsActive(st)
    return st.wallet and st.wallet.linked and st.wallet.canCoins == true and type(st.wallet.grantToken) == "string"
end

function CasinoGames.getBalance(st)
    if CasinoGames.isCoinsActive(st) then
        return math.floor(tonumber(st.wallet.balance) or 0)
    end
    return math.floor(tonumber(st.chips) or 0)
end

function CasinoGames.getCurrencyTag(st)
    return CasinoGames.isCoinsActive(st) and "CC" or "CH"
end

function CasinoGames.pushFeed(kState, st, msg)
    if not kState or not msg or msg == "" then return end
    local who = (st.wallet and st.wallet.linked and st.wallet.username) or ("Seat " .. MonitorUI.sideTag(st.side))
    kState.feed = kState.feed or {}
    table.insert(kState.feed, 1, { who = who, msg = tostring(msg), game = st.mode })
    while #kState.feed > 8 do table.remove(kState.feed) end
end

local function evalRouletteBet(kind, pick, n)
    if kind == "red" then return (n > 0 and RED_NUMS[n]) and 2 or 0
    elseif kind == "black" then return (n > 0 and not RED_NUMS[n]) and 2 or 0
    elseif kind == "even" then return (n > 0 and n % 2 == 0) and 2 or 0
    elseif kind == "odd" then return (n > 0 and n % 2 == 1) and 2 or 0
    elseif kind == "low" then return (n >= 1 and n <= 18) and 2 or 0
    elseif kind == "high" then return (n >= 19 and n <= 36) and 2 or 0
    elseif kind == "dozen1" then return (n >= 1 and n <= 12) and 3 or 0
    elseif kind == "dozen2" then return (n >= 13 and n <= 24) and 3 or 0
    elseif kind == "dozen3" then return (n >= 25 and n <= 36) and 3 or 0
    elseif kind == "straight" then return (tonumber(pick) == n) and 36 or 0 end
    return 0
end

-- ====================
-- 1. LOBBY MENU
-- ====================
function CasinoGames.drawLobby(st, kState)
    MonitorUI.drawBackground(st, colors.green)
    MonitorUI.drawHeader(st, "CaveCasino " .. MonitorUI.sideTag(st.side), { hideModes = true })

    local w, h = st.w, st.h
    local monCount = 0
    for _ in pairs(kState.stations or {}) do monCount = monCount + 1 end

    local tiles = {
        { id = "table_uno", title = "TABLE UNO", sub = "Phone Hands!", bg = colors.red, fg = colors.yellow },
        { id = "table_gofish", title = "GO FISH", sub = "Phone Hands!", bg = colors.lightBlue, fg = colors.black },
        { id = "table_liars", title = "LIARS DICE", sub = "Phone Cups!", bg = colors.purple, fg = colors.yellow },
        { id = "table_poker", title = "TABLE POKER", sub = "Phone + Monitors", bg = colors.blue, fg = colors.white },
        { id = "table_c4", title = "CONNECT 4", sub = "2P or vs Bot", bg = colors.red, fg = colors.white },
        { id = "shutbox", title = "SHUT THE BOX", sub = "1-9 Dice Tiles", bg = colors.brown, fg = colors.yellow },
        { id = "memory", title = "MEMORY MATCH", sub = "4x4 Card Pairs", bg = colors.magenta, fg = colors.white },
        { id = "mancala", title = "MANCALA", sub = "Sow Seeds", bg = colors.orange, fg = colors.black },
        { id = "pigdice", title = "PIG DICE 100", sub = "Race to 100", bg = colors.lime, fg = colors.black },
        { id = "farkle", title = "FARKLE 6d6", sub = "Lock & Bank", bg = colors.cyan, fg = colors.black },
        { id = "yacht", title = "YACHT 5d6", sub = "5-Dice Card", bg = colors.lightBlue, fg = colors.black },
        { id = "craps", title = "CRAPS 2d6", sub = "Pass/Field/7", bg = colors.orange, fg = colors.black },
        { id = "chuck", title = "CHUCK 3d6", sub = "Triple Cage", bg = colors.brown, fg = colors.yellow },
        { id = "poker3", title = "3-CARD PK", sub = "vs Dealer", bg = colors.gray, fg = colors.white },
        { id = "roulette", title = "ROULETTE", sub = "0-36 Felt Table", bg = colors.red, fg = colors.white },
        { id = "blackjack", title = "BLACKJACK", sub = "Beat 21 (3:2)", bg = colors.black, fg = colors.white },
        { id = "table_bj", title = "SHARED 21", sub = monCount > 1 and (monCount .. " Mon Shoe") or "Multi-Mon Shoe", bg = colors.brown, fg = colors.white },
        { id = "poker_online", title = "HUB POKER", sub = "World CC/CH", bg = colors.blue, fg = colors.yellow },
        { id = "slots", title = "SLOTS", sub = "777 = 15x Win", bg = colors.magenta, fg = colors.yellow },
        { id = "dice", title = "DICE HI-LO", sub = "1d8 (2x / 5x)", bg = colors.lightGray, fg = colors.black },
        { id = "coinflip", title = "COIN FLIP", sub = "Heads / Tails", bg = colors.yellow, fg = colors.black },
        { id = "marquee", title = "MARQUEE", sub = "Live Board/Feed", bg = colors.white, fg = colors.black },
    }

    local bannerY = 3
    local pCnt = #(st.tablePlayers or {})
    if pCnt > 0 then
        MonitorUI.centerAt(st, 1, bannerY, w, string.format("%d Phone(s) Linked | Code #%s", pCnt, tostring(st.code)), colors.lime, colors.green)
    else
        MonitorUI.centerAt(st, 1, bannerY, w, string.format("Phone: CaveOS > Tables > #%s", tostring(st.code)), colors.yellow, colors.green)
    end

    local cols = (w >= 54) and 4 or ((w >= 34) and 3 or ((w >= 22) and 2 or 1))
    local topY = 5
    local bh = (h >= 22) and 3 or ((h >= 15) and 2 or 1)
    local rowStep = bh + (bh >= 2 and 1 or 0)
    local maxRows = math.max(1, math.floor((h - topY - 1 + (bh >= 2 and 1 or 0)) / rowStep))
    local perPage = math.max(1, cols * maxRows)
    local totalPages = math.max(1, math.ceil(#tiles / perPage))
    local page = math.max(1, math.min(totalPages, tonumber(st.lobbyPage) or 1))
    st.lobbyPage = page

    local startIdx = (page - 1) * perPage + 1
    local endIdx = math.min(#tiles, startIdx + perPage - 1)
    local gapX = (w >= 40) and 2 or 1
    local bw = math.max(8, math.floor((w - 2 - (cols - 1) * gapX) / cols))
    local gridW = cols * bw + (cols - 1) * gapX
    local startX = math.max(1, math.floor((w - gridW) / 2) + 1)

    for idx = startIdx, endIdx do
        local slot = idx - startIdx
        local t = tiles[idx]
        local col = slot % cols
        local row = math.floor(slot / cols)
        local x = startX + col * (bw + gapX)
        local y = topY + row * rowStep
        if y + bh - 1 <= h - (totalPages > 1 and 1 or 0) then
            MonitorUI.addBtn(st, x, y, bw, bh, t.bg, t.fg, t.title, "pick_game", t.id)
            if bh >= 3 and bw >= 12 then
                MonitorUI.centerAt(st, x, y + 2, bw, t.sub, colors.lightGray, t.bg)
            end
        end
    end

    if totalPages > 1 then
        local half = math.max(6, math.floor((w - 5) / 2))
        MonitorUI.addBtn(st, 2, h, half, 1, colors.gray, colors.white, "<< PREV", "lobby_prev", totalPages)
        MonitorUI.addBtn(st, 3 + half, h, w - (3 + half), 1, colors.yellow, colors.black, string.format("MORE (%d/%d) >>", page, totalPages), "lobby_next", totalPages)
    end
end

-- ====================
-- 2. BLACKJACK (SOLO OR SHARED MULTI-MONITOR)
-- ====================
function CasinoGames.drawBlackjack(st, kState, isShared)
    local seat = isShared and (kState.multiBj.seats[st.side]) or st.bj
    if not seat then
        kState.multiBj.seats[st.side] = { active = false, bet = 25, hand = {}, doubled = false, status = "Place bet & join" }
        seat = kState.multiBj.seats[st.side]
    end
    MonitorUI.drawBackground(st, colors.green)
    MonitorUI.drawHeader(st, isShared and "Shared 21 Shoe" or "Blackjack 21")

    local w, h = st.w, st.h
    local bal = CasinoGames.getBalance(st)
    local cur = CasinoGames.getCurrencyTag(st)
    local cw, ch = MonitorUI.cardDims(st)

    local dealerCards = isShared and (kState.multiBj.dealer or {}) or (seat.dealer or {})
    local dealerHide = isShared and (kState.multiBj.roundActive == true) or (seat.active == true)
    local dVal = (#dealerCards > 0 and not dealerHide) and (" (" .. bjValue(dealerCards) .. ")") or ""
    MonitorUI.writeAt(st, 2, 4, "DEALER" .. dVal, colors.yellow, colors.green)
    for i = 1, #dealerCards do
        local c = (dealerHide and i == 2) and "??" or dealerCards[i]
        MonitorUI.drawCard(st, 2 + (i - 1) * (cw + 1), 5, c)
    end

    local py = 5 + ch + 1
    local pCards = isShared and (seat.hand or {}) or (seat.player or {})
    local pVal = (#pCards > 0) and (" (" .. bjValue(pCards) .. ")") or ""
    MonitorUI.writeAt(st, 2, py, "YOU" .. pVal .. "  Bet:" .. tostring(seat.bet or 25) .. cur, colors.white, colors.green)
    for i = 1, #pCards do
        MonitorUI.drawCard(st, 2 + (i - 1) * (cw + 1), py + 1, pCards[i])
    end

    local statusY = math.min(h - 4, py + 1 + ch + 1)
    MonitorUI.fillRect(st, 1, statusY, w, 1, colors.black)
    MonitorUI.centerAt(st, 1, statusY, w, tostring(seat.status or "Tap chips & DEAL"), seat.lastWon and colors.lime or colors.yellow, colors.black)

    local isPlaying = isShared and (kState.multiBj.roundActive and seat.inRound and seat.turnActive) or seat.active
    if isPlaying then
        local btnY = math.min(h - 1, statusY + 2)
        local bh = (st.tier == "large" and h >= 24) and 2 or 1
        local b3 = math.max(5, math.floor((w - 5) / 3))
        MonitorUI.addBtn(st, 2, btnY, b3, bh, colors.lime, colors.black, "HIT", "bj_hit", isShared)
        MonitorUI.addBtn(st, 3 + b3, btnY, b3, bh, colors.orange, colors.black, "STAND", "bj_stand", isShared)
        if #pCards == 2 and not seat.doubled and bal >= (seat.bet or 0) then
            MonitorUI.addBtn(st, 4 + b3 * 2, btnY, w - (4 + b3 * 2), bh, colors.cyan, colors.black, "2X DBL", "bj_dbl", isShared)
        end
    else
        local rackY = math.max(statusY + 1, h - ((st.tier == "large") and 4 or 2))
        MonitorUI.drawChipRack(st, rackY, seat.bet or 25, bal)
        local dealLabel = isShared and "JOIN & DEAL ROUND" or ("DEAL (" .. tostring(seat.bet or 25) .. " " .. cur .. ")")
        MonitorUI.addBtn(st, 2, h, math.max(8, w - 2), 1, colors.lime, colors.black, dealLabel, "bj_deal", isShared)
    end
end

function CasinoGames.handleBlackjackAction(st, kState, net, action, isShared)
    if isShared then
        local mb = kState.multiBj
        local seat = mb.seats[st.side]
        if action == "bj_deal" then
            local bet = math.max(1, math.floor(seat.bet or 25))
            if st.chips < bet then seat.status = "Need " .. bet .. " CH (+CHIPS)"; return end
            if not mb.roundActive then
                mb.deck = makeDeck()
                mb.dealer = { table.remove(mb.deck), table.remove(mb.deck) }
                mb.roundActive = true
                for side, s in pairs(mb.seats) do
                    local stObj = kState.stations[side]
                    if stObj and stObj.mode == "table_bj" and stObj.chips >= (s.bet or 25) then
                        local sBet = math.max(1, math.floor(s.bet or 25))
                        stObj.chips = stObj.chips - sBet
                        s.hand = { table.remove(mb.deck), table.remove(mb.deck) }
                        s.inRound = true; s.turnActive = (bjValue(s.hand) < 21); s.doubled = false
                        s.status = s.turnActive and "Your turn: HIT/STAND" or "21! Standing"; s.lastWon = false
                    else
                        s.inRound = false; s.turnActive = false
                    end
                end
            elseif not seat.inRound then
                st.chips = st.chips - bet
                seat.hand = { table.remove(mb.deck), table.remove(mb.deck) }
                seat.inRound = true; seat.turnActive = (bjValue(seat.hand) < 21); seat.doubled = false
                seat.status = "Joined round!"
            end
        elseif action == "bj_hit" and seat.turnActive then
            seat.hand[#seat.hand + 1] = table.remove(mb.deck)
            local v = bjValue(seat.hand)
            if v > 21 then seat.turnActive = false; seat.status = "Bust! (" .. v .. ")"
            elseif v == 21 then seat.turnActive = false; seat.status = "21! Waiting dealer" end
        elseif action == "bj_dbl" and seat.turnActive and #seat.hand == 2 and st.chips >= seat.bet then
            st.chips = st.chips - seat.bet; seat.bet = seat.bet * 2; seat.doubled = true
            seat.hand[#seat.hand + 1] = table.remove(mb.deck); seat.turnActive = false
            local v = bjValue(seat.hand)
            seat.status = (v > 21) and ("Bust (" .. v .. ")") or ("Doubled: " .. v)
        elseif action == "bj_stand" and seat.turnActive then
            seat.turnActive = false; seat.status = "Standing at " .. bjValue(seat.hand)
        end

        if mb.roundActive then
            local anyWaiting = false
            for _, s in pairs(mb.seats) do if s.inRound and s.turnActive then anyWaiting = true; break end end
            if not anyWaiting then
                while bjValue(mb.dealer) < 17 do mb.dealer[#mb.dealer + 1] = table.remove(mb.deck) end
                local dv = bjValue(mb.dealer); mb.roundActive = false
                for side, s in pairs(mb.seats) do
                    local stObj = kState.stations[side]
                    if s.inRound and stObj then
                        local pv = bjValue(s.hand)
                        if pv > 21 then s.status = "Bust! Lost " .. s.bet .. " CH"
                        elseif #s.hand == 2 and pv == 21 and not (#mb.dealer == 2 and dv == 21) then
                            local pay = math.floor(s.bet * 2.5); stObj.chips = stObj.chips + pay; s.status = "BLACKJACK! +" .. (pay - s.bet) .. " CH"; s.lastWon = true
                        elseif dv > 21 or pv > dv then
                            stObj.chips = stObj.chips + s.bet * 2; s.status = "WIN vs " .. dv .. "! +" .. s.bet .. " CH"; s.lastWon = true
                        elseif pv == dv then stObj.chips = stObj.chips + s.bet; s.status = "Push (" .. dv .. ")"
                        else s.status = "Dealer " .. dv .. " wins" end
                        s.inRound = false
                    end
                end
                CasinoGames.pushFeed(kState, st, "Shared 21 Dealer: " .. tostring(dv))
            end
        end
        return
    end

    local bj = st.bj
    if CasinoGames.isCoinsActive(st) and net and net.serverID then
        local act = (action == "bj_deal" and "deal") or (action == "bj_hit" and "hit") or (action == "bj_stand" and "stand") or "double"
        local Transport = require("cave.shared.transport")
        local Protocol = require("cave.shared.protocol")
        Transport.send(net.serverID, Protocol.makeEnvelope("blackjack_action", {
            action = act, bet = bj.bet, tableGrant = st.wallet.grantToken, tableSide = st.side,
        }))
        bj.status = "Dealing..."
        return
    end

    if action == "bj_deal" then
        local bet = math.max(1, math.floor(bj.bet or 25))
        if st.chips < bet then bj.status = "Need " .. bet .. " CH (+CHIPS)"; return end
        st.chips = st.chips - bet
        bj.deck = makeDeck()
        bj.player = { table.remove(bj.deck), table.remove(bj.deck) }
        bj.dealer = { table.remove(bj.deck), table.remove(bj.deck) }
        bj.active = true; bj.doubled = false; bj.lastWon = false; bj.status = "Tap HIT or STAND"
        local pv, dv = bjValue(bj.player), bjValue(bj.dealer)
        if pv == 21 and dv == 21 then bj.active = false; st.chips = st.chips + bet; bj.status = "Push! Both 21"
        elseif pv == 21 then
            local pay = math.floor(bet * 2.5); bj.active = false; st.chips = st.chips + pay; bj.lastWon = true
            bj.status = "BLACKJACK! +" .. (pay - bet) .. " CH"; CasinoGames.pushFeed(kState, st, bj.status)
        elseif dv == 21 then bj.active = false; bj.status = "Dealer Blackjack!" end
    elseif action == "bj_hit" and bj.active then
        bj.player[#bj.player + 1] = table.remove(bj.deck)
        local pv = bjValue(bj.player)
        if pv > 21 then bj.active = false; bj.status = "Bust! (" .. pv .. ")"
        elseif pv == 21 then
            while bjValue(bj.dealer) < 17 do bj.dealer[#bj.dealer + 1] = table.remove(bj.deck) end
            local dv = bjValue(bj.dealer); bj.active = false
            if dv > 21 or dv < 21 then st.chips = st.chips + bj.bet * 2; bj.lastWon = true; bj.status = "21! Won +" .. bj.bet .. " CH"; CasinoGames.pushFeed(kState, st, bj.status)
            else st.chips = st.chips + bj.bet; bj.status = "Push at 21" end
        end
    elseif action == "bj_dbl" and bj.active and #bj.player == 2 and not bj.doubled then
        if st.chips < bj.bet then bj.status = "Need " .. bj.bet .. " CH"; return end
        st.chips = st.chips - bj.bet; bj.bet = bj.bet * 2; bj.doubled = true
        bj.player[#bj.player + 1] = table.remove(bj.deck); bj.active = false
        local pv = bjValue(bj.player)
        if pv > 21 then bj.status = "Bust on Double!"
        else
            while bjValue(bj.dealer) < 17 do bj.dealer[#bj.dealer + 1] = table.remove(bj.deck) end
            local dv = bjValue(bj.dealer)
            if dv > 21 or pv > dv then st.chips = st.chips + bj.bet * 2; bj.lastWon = true; bj.status = "WIN! +" .. bj.bet .. " CH"; CasinoGames.pushFeed(kState, st, bj.status)
            elseif pv == dv then st.chips = st.chips + bj.bet; bj.status = "Push (" .. dv .. ")"
            else bj.status = "Dealer " .. dv .. " wins" end
        end
    elseif action == "bj_stand" and bj.active then
        bj.active = false
        while bjValue(bj.dealer) < 17 do bj.dealer[#bj.dealer + 1] = table.remove(bj.deck) end
        local pv, dv = bjValue(bj.player), bjValue(bj.dealer)
        if dv > 21 or pv > dv then st.chips = st.chips + bj.bet * 2; bj.lastWon = true; bj.status = "WIN! +" .. bj.bet .. " CH"; CasinoGames.pushFeed(kState, st, bj.status)
        elseif pv == dv then st.chips = st.chips + bj.bet; bj.status = "Push (" .. dv .. ")"
        else bj.status = "Dealer " .. dv .. " wins" end
    end
end

-- ====================
-- 3. ROULETTE (0-36 EUROPEAN FELT TABLE)
-- ====================
local function countRouletteTotal(rl)
    local t = 0
    for i = 1, #(rl.bets or {}) do t = t + (rl.bets[i].bet or 0) end
    return t
end

function CasinoGames.drawRoulette(st)
    local rl = st.roulette
    MonitorUI.drawBackground(st, colors.green)
    MonitorUI.drawHeader(st, "Roulette (0-36)")
    local w, h = st.w, st.h
    local cur = CasinoGames.getCurrencyTag(st)

    local resBg = colors.black
    local activeNum = rl.spin and WHEEL_ORDER[rl.spin.idx] or rl.lastNum
    if activeNum ~= nil then
        resBg = (activeNum == 0) and colors.lime or (RED_NUMS[activeNum] and colors.red or colors.black)
    end
    local resFg = (resBg == colors.lime) and colors.black or colors.white
    MonitorUI.fillRect(st, 1, 3, w, 1, resBg)
    if rl.spin then
        local sp = rl.spin
        local spinStatus = string.format("WHEEL SPINNING >> [ %d ] <<", WHEEL_ORDER[sp.idx] or 0)
        MonitorUI.centerAt(st, 1, 3, w, spinStatus, resFg, resBg)
    else
        MonitorUI.centerAt(st, 1, 3, w, rl.status or "Tap spots to bet, then SPIN", resFg, resBg)
    end

    -- Animated Wheel Strip on row 4 when spinning or when room allows
    local slotsVis = (w >= 44) and 9 or ((w >= 30) and 7 or 5)
    local halfV = math.floor(slotsVis / 2)
    local centerIdx = rl.spin and rl.spin.idx or wheelIndexOf(rl.lastNum or 0)
    local slotW = (w >= 40) and 4 or 3
    local stripW = slotsVis * slotW
    local sx0 = math.max(1, math.floor((w - stripW) / 2) + 1)
    for k = -halfV, halfV do
        local wi = ((centerIdx - 1 + k) % #WHEEL_ORDER) + 1
        local pNum = WHEEL_ORDER[wi]
        local pBg = (pNum == 0) and colors.lime or (RED_NUMS[pNum] and colors.red or colors.black)
        local pFg = (k == 0) and colors.yellow or ((pBg == colors.lime) and colors.black or colors.white)
        local lbl = (k == 0) and ("*" .. tostring(pNum) .. "*") or tostring(pNum)
        MonitorUI.fillRect(st, sx0 + (k + halfV) * slotW, 4, slotW, 1, pBg)
        MonitorUI.centerAt(st, sx0 + (k + halfV) * slotW, 4, slotW, lbl, pFg, pBg)
    end

    local gridBottom = 5
    if w >= 42 and h >= 19 then
        local gy = 5
        local cellW = (w >= 58) and 4 or 3
        local gx0 = math.max(2, math.floor((w - (3 + 12 * cellW)) / 2) + 1)
        MonitorUI.addBtn(st, gx0, gy, 3, 3, colors.lime, colors.black, "0", rl.spin and nil or "rl_add", { kind = "straight", pick = 0 })
        for col = 0, 11 do
            for row = 0, 2 do
                local n = col * 3 + (3 - row)
                local nx = gx0 + 3 + col * cellW
                local ny = gy + row
                local bg = RED_NUMS[n] and colors.red or colors.black
                local isHit = (rl.spin == nil and rl.lastNum == n) or (rl.spin and WHEEL_ORDER[rl.spin.idx] == n)
                local tag = isHit and (">" .. n) or tostring(n)
                if not isHit then
                    for b = 1, #rl.bets do
                        if rl.bets[b].kind == "straight" and rl.bets[b].pick == n then tag = "*" .. n; break end
                    end
                end
                MonitorUI.addBtn(st, nx, ny, cellW, 1, isHit and colors.yellow or bg, isHit and colors.black or colors.white, tag, rl.spin and nil or "rl_add", { kind = "straight", pick = n })
            end
        end
        local dy = gy + 3
        local dw = math.floor((12 * cellW) / 3)
        MonitorUI.addBtn(st, gx0 + 3, dy, dw, 1, colors.gray, colors.white, "1-12(3x)", rl.spin and nil or "rl_add", { kind = "dozen1" })
        MonitorUI.addBtn(st, gx0 + 3 + dw, dy, dw, 1, colors.gray, colors.white, "13-24", rl.spin and nil or "rl_add", { kind = "dozen2" })
        MonitorUI.addBtn(st, gx0 + 3 + dw * 2, dy, (12 * cellW) - dw * 2, 1, colors.gray, colors.white, "25-36", rl.spin and nil or "rl_add", { kind = "dozen3" })
        gridBottom = dy + 1
    else
        local cy = 5
        local dw = math.max(5, math.floor((w - 5) / 3))
        MonitorUI.addBtn(st, 2, cy, dw, 1, colors.gray, colors.white, "1-12", rl.spin and nil or "rl_add", { kind = "dozen1" })
        MonitorUI.addBtn(st, 3 + dw, cy, dw, 1, colors.gray, colors.white, "13-24", rl.spin and nil or "rl_add", { kind = "dozen2" })
        MonitorUI.addBtn(st, 4 + dw * 2, cy, w - (4 + dw * 2), 1, colors.gray, colors.white, "25-36", rl.spin and nil or "rl_add", { kind = "dozen3" })
        gridBottom = cy + 1
    end

    local outY = math.min(h - 4, gridBottom + 1)
    local outs = {
        { l = "1-18", k = "low", bg = colors.gray, fg = colors.white },
        { l = "EVEN", k = "even", bg = colors.gray, fg = colors.white },
        { l = "RED", k = "red", bg = colors.red, fg = colors.white },
        { l = "BLK", k = "black", bg = colors.black, fg = colors.white },
        { l = "ODD", k = "odd", bg = colors.gray, fg = colors.white },
        { l = "19-36", k = "high", bg = colors.gray, fg = colors.white },
    }
    local ow = math.max(3, math.floor((w - 2) / #outs) - 1)
    local ox = math.max(1, math.floor((w - (#outs * ow + #outs - 1)) / 2) + 1)
    for i = 1, #outs do
        local o = outs[i]
        MonitorUI.addBtn(st, ox, outY, ow, (st.tier == "large") and 2 or 1, o.bg, o.fg, o.l, rl.spin and nil or "rl_add", { kind = o.k })
        ox = ox + ow + 1
    end

    local chipY = math.max(outY + ((st.tier == "large") and 2 or 1), h - 2)
    local units = { 5, 25, 100, 500 }
    local ux = 2
    local uw = (w >= 38) and 5 or 4
    for i = 1, #units do
        local u = units[i]
        local sel = (rl.chip == u)
        if ux + uw <= w then
            MonitorUI.addBtn(st, ux, chipY, uw, 1, sel and colors.yellow or colors.gray, sel and colors.black or colors.white, tostring(u), rl.spin and nil or "rl_chip", u)
        end
        ux = ux + uw + 1
    end
    local total = countRouletteTotal(rl)
    MonitorUI.writeAt(st, math.min(w - 10, ux + 1), chipY, string.format("Bet:%d%s", total, cur), colors.yellow, colors.green)

    local third = math.max(4, math.floor((w - 4) / 3))
    MonitorUI.addBtn(st, 2, h, third, 1, colors.orange, colors.black, "CLEAR", rl.spin and nil or "rl_clear", nil)
    MonitorUI.addBtn(st, 3 + third, h, third, 1, colors.cyan, colors.black, "REBET", rl.spin and nil or "rl_rebet", nil)
    MonitorUI.addBtn(st, 4 + third * 2, h, w - (4 + third * 2), 1, rl.spin and colors.gray or colors.lime, colors.black, rl.spin and "SPIN..." or "SPIN!", rl.spin and nil or "rl_spin", nil)
end

function CasinoGames.stepRouletteAnim(st, kState)
    local rl = st.roulette
    local sp = rl and rl.spin
    if not sp then return false, 0 end
    if sp.target ~= nil and sp.step >= sp.maxSteps then
        rl.spin = nil
        rl.lastNum = sp.target
        if not sp.isCoins and sp.pendingPay and sp.pendingPay > 0 then
            st.chips = st.chips + sp.pendingPay
        end
        rl.status = tostring(sp.pendingMsg or "")
        if sp.won then CasinoGames.pushFeed(kState, st, rl.status) end
        return true, 0
    end
    sp.step = sp.step + 1
    sp.idx = (sp.idx % #WHEEL_ORDER) + 1
    if sp.target == nil and sp.step > 14 then
        sp.step = 10 -- keep coasting smoothly until hub result lands
    end
    local delay = 0.06
    if sp.step >= sp.maxSteps - 2 then delay = 0.22
    elseif sp.step >= sp.maxSteps - 6 then delay = 0.14
    elseif sp.step >= sp.maxSteps - 11 then delay = 0.09 end
    return true, delay
end

function CasinoGames.handleRouletteAction(st, kState, net, action, data)
    local rl = st.roulette
    if rl.spin then return end
    if action == "rl_chip" then
        rl.chip = data
    elseif action == "rl_clear" then
        rl.bets = {}; rl.status = "Bets cleared"
    elseif action == "rl_rebet" and #(rl.lastBets or {}) > 0 then
        rl.bets = {}
        for i = 1, #rl.lastBets do local b = rl.lastBets[i]; rl.bets[i] = { kind = b.kind, pick = b.pick, bet = b.bet } end
        rl.status = "Rebet " .. countRouletteTotal(rl) .. " " .. CasinoGames.getCurrencyTag(st)
    elseif action == "rl_add" and type(data) == "table" then
        local total = countRouletteTotal(rl); local add = rl.chip or 5; local bal = CasinoGames.getBalance(st)
        if total + add > bal then rl.status = "Need more " .. CasinoGames.getCurrencyTag(st); return end
        local merged = false
        for i = 1, #rl.bets do
            if rl.bets[i].kind == data.kind and rl.bets[i].pick == data.pick then rl.bets[i].bet = rl.bets[i].bet + add; merged = true; break end
        end
        if not merged then
            if #rl.bets >= 24 then rl.status = "Max 24 spots"; return end
            rl.bets[#rl.bets + 1] = { kind = data.kind, pick = data.pick, bet = add }
        end
        rl.status = "+" .. add .. " on " .. tostring(data.pick or data.kind):upper() .. " (Tot:" .. (total + add) .. ")"
    elseif action == "rl_spin" then
        local total = countRouletteTotal(rl)
        if total <= 0 then rl.status = "Tap table spots first"; return end
        if total > CasinoGames.getBalance(st) then rl.status = "Not enough " .. CasinoGames.getCurrencyTag(st); return end
        rl.lastBets = {}
        for i = 1, #rl.bets do rl.lastBets[i] = { kind = rl.bets[i].kind, pick = rl.bets[i].pick, bet = rl.bets[i].bet } end
        if CasinoGames.isCoinsActive(st) and net and net.serverID then
            local Transport = require("cave.shared.transport"); local Protocol = require("cave.shared.protocol")
            Transport.send(net.serverID, Protocol.makeEnvelope("casino_bet_request", {
                game = "roulette", bets = rl.bets, tableGrant = st.wallet.grantToken, tableSide = st.side,
            }))
            rl.spin = { target = nil, idx = wheelIndexOf(rl.lastNum or 0), step = 0, maxSteps = 22, isCoins = true }
            rl.status = "Spinning wheel..."; return
        end
        st.chips = st.chips - total
        local n = math.random(0, 36)
        local col = (n == 0) and "GREEN" or (RED_NUMS[n] and "RED" or "BLACK")
        local pay = 0
        for i = 1, #rl.bets do pay = pay + math.floor(rl.bets[i].bet * evalRouletteBet(rl.bets[i].kind, rl.bets[i].pick, n)) end
        local delta = pay - total
        local finalMsg
        if delta > 0 then finalMsg = n .. " " .. col .. "! +" .. delta .. " CH"
        elseif pay > 0 then finalMsg = n .. " " .. col .. " (Even)"
        else finalMsg = n .. " " .. col .. " - House" end
        local steps = 20
        local tIdx = wheelIndexOf(n)
        local sIdx = ((tIdx - 1 - steps) % #WHEEL_ORDER) + 1
        rl.spin = {
            target = n, idx = sIdx, step = 0, maxSteps = steps,
            isCoins = false, pendingPay = pay, won = (delta > 0), pendingMsg = finalMsg,
        }
        rl.status = "Spinning wheel..."
    end
end

-- ====================
-- 4. SLOTS / DICE HI-LO / COIN FLIP
-- ====================
function CasinoGames.drawSimpleGame(st)
    local mode = st.mode
    local titles = { slots = "Lucky Slots", dice = "Dice Hi-Lo (1d8)", coinflip = "Coin Flip" }
    MonitorUI.drawBackground(st, colors.green)
    MonitorUI.drawHeader(st, titles[mode] or "Table")
    local w, h = st.w, st.h
    local bal = CasinoGames.getBalance(st); local cur = CasinoGames.getCurrencyTag(st); local gs = st[mode]

    if mode == "slots" then
        local reels = gs.reels or { "7", "D", "7" }
        local rw = math.max(3, math.min(9, math.floor((w - 8) / 3))); local rh = (st.tier == "large") and 3 or 1
        local rx0 = math.max(2, math.floor((w - (rw * 3 + 4)) / 2) + 1); local ry = (st.tier == "large") and 5 or 4
        for i = 1, 3 do
            local sym = reels[i]; local fg = (sym == "7") and colors.red or ((sym == "D") and colors.cyan or colors.black)
            MonitorUI.fillRect(st, rx0 + (i - 1) * (rw + 2), ry, rw, rh, colors.white)
            MonitorUI.centerAt(st, rx0 + (i - 1) * (rw + 2), ry + math.floor((rh - 1) / 2), rw, sym, fg, colors.white)
        end
        MonitorUI.centerAt(st, 1, ry + rh + 1, w, "777=15x | DDD=10x | 3x=6x | Pair=2x", colors.lightGray, colors.green)
        MonitorUI.fillRect(st, 1, ry + rh + 2, w, 1, colors.black)
        MonitorUI.centerAt(st, 1, ry + rh + 2, w, tostring(gs.status or "Tap SPIN"), gs.won and colors.lime or colors.yellow, colors.black)
        MonitorUI.drawChipRack(st, math.max(ry + rh + 3, h - ((st.tier == "large") and 4 or 2)), gs.bet, bal)
        MonitorUI.addBtn(st, 2, h, math.max(8, w - 2), 1, colors.yellow, colors.black, "SPIN SLOTS (" .. gs.bet .. " " .. cur .. ")", "spin_slots", nil)
    elseif mode == "dice" then
        local roll = gs.roll or "?"; local bw = (st.tier == "large") and 7 or 5; local bh = (st.tier == "large") and 3 or 1
        MonitorUI.fillRect(st, math.floor((w - bw) / 2) + 1, 4, bw, bh, colors.white)
        MonitorUI.centerAt(st, math.floor((w - bw) / 2) + 1, 4 + math.floor((bh - 1) / 2), bw, tostring(roll), colors.black, colors.white)
        local sy = 4 + bh + 1; MonitorUI.fillRect(st, 1, sy, w, 1, colors.black)
        MonitorUI.centerAt(st, 1, sy, w, tostring(gs.status or "Pick LOW / HIGH / Exact #"), gs.won and colors.lime or colors.yellow, colors.black)
        local py = sy + 2; local half = math.max(6, math.floor((w - 5) / 2))
        MonitorUI.addBtn(st, 2, py, half, 1, colors.lightBlue, colors.black, "LOW 1-4 (2x)", "roll_dice", { mode = "low" })
        MonitorUI.addBtn(st, 3 + half, py, w - (3 + half), 1, colors.orange, colors.black, "HIGH 5-8 (2x)", "roll_dice", { mode = "high" })
        local ey = py + 2
        if ey <= h - 2 then
            local nw = math.max(2, math.floor((w - 9) / 8)); local nx = math.max(2, math.floor((w - (nw * 8 + 7)) / 2) + 1)
            for n = 1, 8 do MonitorUI.addBtn(st, nx, ey, nw, 1, colors.gray, colors.white, tostring(n), "roll_dice", { mode = "exact", pick = n }); nx = nx + nw + 1 end
        end
        MonitorUI.drawChipRack(st, h - ((st.tier == "large") and 1 or 0), gs.bet, bal)
    else
        local face = gs.face or "HEADS"; local cw = math.min(16, math.max(7, math.floor(w / 3))); local ch = (st.tier == "large") and 3 or 1
        MonitorUI.fillRect(st, math.floor((w - cw) / 2) + 1, 4, cw, ch, colors.yellow)
        MonitorUI.centerAt(st, math.floor((w - cw) / 2) + 1, 4 + math.floor((ch - 1) / 2), cw, face, colors.black, colors.yellow)
        local sy = 4 + ch + 1; MonitorUI.fillRect(st, 1, sy, w, 1, colors.black)
        MonitorUI.centerAt(st, 1, sy, w, tostring(gs.status or "Tap HEADS or TAILS"), gs.won and colors.lime or colors.yellow, colors.black)
        MonitorUI.drawChipRack(st, math.max(sy + 2, h - ((st.tier == "large") and 3 or 2)), gs.bet, bal)
        local half = math.max(6, math.floor((w - 5) / 2))
        MonitorUI.addBtn(st, 2, h, half, 1, colors.yellow, colors.black, "FLIP HEADS", "flip_coin", "heads")
        MonitorUI.addBtn(st, 3 + half, h, w - (3 + half), 1, colors.orange, colors.black, "FLIP TAILS", "flip_coin", "tails")
    end
end

function CasinoGames.handleSimpleAction(st, kState, net, action, data)
    local gs = st[st.mode]; local bet = math.max(1, math.floor(gs and gs.bet or 25)); local bal = CasinoGames.getBalance(st)
    if bet > bal then gs.status = "Need " .. bet .. " " .. CasinoGames.getCurrencyTag(st); return end
    if CasinoGames.isCoinsActive(st) and net and net.serverID then
        local Transport = require("cave.shared.transport"); local Protocol = require("cave.shared.protocol")
        local req = { bet = bet, tableGrant = st.wallet.grantToken, tableSide = st.side }
        if action == "spin_slots" then req.game = "slots"
        elseif action == "roll_dice" then req.game = "dice"; req.mode = data.mode; req.pick = data.pick
        elseif action == "flip_coin" then req.game = "coinflip"; req.pick = data end
        Transport.send(net.serverID, Protocol.makeEnvelope("casino_bet_request", req))
        gs.status = "Playing..."; return
    end
    st.chips = st.chips - bet
    local mult = 0
    if action == "spin_slots" then
        local r1, r2, r3 = SLOT_REEL[math.random(1, #SLOT_REEL)], SLOT_REEL[math.random(1, #SLOT_REEL)], SLOT_REEL[math.random(1, #SLOT_REEL)]
        gs.reels = { r1, r2, r3 }
        if r1 == "7" and r2 == "7" and r3 == "7" then mult = 15; gs.status = "JACKPOT 777! +" .. (bet * 14) .. " CH"
        elseif r1 == "D" and r2 == "D" and r3 == "D" then mult = 10; gs.status = "DIAMONDS! +" .. (bet * 9) .. " CH"
        elseif r1 == r2 and r2 == r3 then mult = 6; gs.status = "TRIPLE " .. r1 .. "! +" .. (bet * 5) .. " CH"
        elseif r1 == r2 or r2 == r3 or r1 == r3 then mult = 2; gs.status = "PAIR! +" .. bet .. " CH"
        else gs.status = r1 .. " " .. r2 .. " " .. r3 .. " - No match" end
    elseif action == "roll_dice" then
        local roll = math.random(1, 8); gs.roll = roll
        if data.mode == "low" and roll <= 4 then mult = 2; gs.status = "Rolled " .. roll .. " LOW! +" .. bet .. " CH"
        elseif data.mode == "high" and roll >= 5 then mult = 2; gs.status = "Rolled " .. roll .. " HIGH! +" .. bet .. " CH"
        elseif data.mode == "exact" and data.pick == roll then mult = 5; gs.status = "EXACT " .. roll .. "! +" .. (bet * 4) .. " CH"
        else gs.status = "Rolled " .. roll .. " - House" end
    elseif action == "flip_coin" then
        local landed = (math.random(1, 2) == 1) and "heads" or "tails"; gs.face = landed:upper()
        if landed == data then mult = 2; gs.status = landed:upper() .. "! +" .. bet .. " CH"
        else gs.status = landed:upper() .. " - Lost" end
    end
    local pay = math.floor(bet * mult); st.chips = st.chips + pay; gs.won = (pay > bet)
    if gs.won then CasinoGames.pushFeed(kState, st, gs.status) end
end

-- ====================
-- 5. LIVE CASINO MARQUEE
-- ====================
function CasinoGames.drawMarquee(st, kState)
    MonitorUI.drawBackground(st, colors.black)
    MonitorUI.drawHeader(st, "LIVE CASINO BOARD")
    local w, h = st.w, st.h
    local y = 4
    local lp = kState.localPoker
    if lp and lp.street ~= "waiting" then
        MonitorUI.fillRect(st, 2, y, math.max(8, w - 2), 1, colors.green)
        MonitorUI.centerAt(st, 2, y, math.max(8, w - 2), string.format("TABLE POKER [%s] POT:%d CH", tostring(lp.street):upper(), tonumber(lp.pot or 0)), colors.yellow, colors.green)
        y = y + 1
        local cw = MonitorUI.cardDims(st)
        for i = 1, 5 do
            local cx = 2 + (i - 1) * (cw + 1)
            if cx + cw <= w then MonitorUI.drawCard(st, cx, y, (lp.community and lp.community[i]) or "__") end
        end
        y = y + (st.tier == "large" and 4 or (st.tier == "medium" and 3 or 2))
    end
    if y <= h - 2 then
        MonitorUI.writeAt(st, 2, y, "CONNECTED MONITORS:", colors.cyan, colors.black)
        y = y + 1
        for side, other in pairs(kState.stations or {}) do
            if y > h - 2 then break end
            local who = (other.wallet and other.wallet.linked and other.wallet.username) or (#(other.tablePlayers or {}) .. "P")
            local line = string.format(" %-5s %-11s #%s %s", MonitorUI.sideTag(side), tostring(other.mode):sub(1, 11), tostring(other.code), tostring(who):sub(1, 8))
            MonitorUI.writeAt(st, 1, y, line:sub(1, w), colors.white, colors.black)
            y = y + 1
        end
    end
    local feed = kState.feed or {}
    if y + 1 <= h and #feed > 0 then
        y = y + 1
        MonitorUI.writeAt(st, 2, y, "RECENT ACTION:", colors.yellow, colors.black); y = y + 1
        for i = 1, #feed do
            if y > h then break end
            local f = feed[i]
            MonitorUI.writeAt(st, 1, y, string.format(" %s: %s", tostring(f.who):sub(1, 9), tostring(f.msg)):sub(1, w), colors.lime, colors.black)
            y = y + 1
        end
    end
end

return CasinoGames

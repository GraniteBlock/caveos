-- cave/casino/games.lua
-- Responsive touchscreen-only table games for CaveTable multi-monitor stations.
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
    return CasinoGames.isCoinsActive(st) and "C$" or "CH"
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
-- 1. LOBBY MENU (CATEGORIZED, TOUCH-FIRST UX)
-- ====================
function CasinoGames.drawLobby(st, kState)
    MonitorUI.drawBackground(st, colors.green)
    MonitorUI.drawHeader(st, "CaveTable " .. MonitorUI.sideTag(st.side), { hideModes = true })

    local w, h = st.w, st.h
    local monCount = 0
    for _ in pairs(kState.stations or {}) do monCount = monCount + 1 end

    local allTiles = {
        { id = "table_uno", cat = "party", badge = "PHONE", title = "TABLE UNO", sub = "Private Hands", bg = colors.red, fg = colors.yellow },
        { id = "caveopoly", cat = "party", badge = "LIVE", title = "CAVEOPOLY", sub = "32-Tile Live", bg = colors.lime, fg = colors.black },
        { id = "table_gofish", cat = "cards", badge = "PHONE", title = "GO FISH", sub = "Private Hands", bg = colors.lightBlue, fg = colors.black },
        { id = "table_liars", cat = "dice", badge = "PHONE", title = "LIARS DICE", sub = "Secret Cups", bg = colors.purple, fg = colors.yellow },
        { id = "table_poker", cat = "cards", badge = "MULTI", title = "TABLE POKER", sub = "Phone + Mons", bg = colors.blue, fg = colors.white },
        { id = "table_c4", cat = "party", badge = "2P/AI", title = "CONNECT 4", sub = "2P or vs Bot", bg = colors.red, fg = colors.white },
        { id = "shutbox", cat = "party", badge = "SOLO", title = "SHUT THE BOX", sub = "1-9 Dice Tiles", bg = colors.brown, fg = colors.yellow },
        { id = "memory", cat = "party", badge = "SOLO", title = "MEMORY MATCH", sub = "4x4 Pairs", bg = colors.magenta, fg = colors.white },
        { id = "mancala", cat = "party", badge = "2P/AI", title = "MANCALA", sub = "Sow Seeds", bg = colors.orange, fg = colors.black },
        { id = "pigdice", cat = "dice", badge = "RACE", title = "PIG DICE 100", sub = "First to 100", bg = colors.lime, fg = colors.black },
        { id = "farkle", cat = "dice", badge = "6d6", title = "FARKLE 6d6", sub = "Lock & Bank", bg = colors.cyan, fg = colors.black },
        { id = "yacht", cat = "dice", badge = "5d6", title = "YACHT 5d6", sub = "Score Card", bg = colors.lightBlue, fg = colors.black },
        { id = "craps", cat = "casino", badge = "C$/CH", title = "CRAPS 2d6", sub = "Pass/Field/7", bg = colors.orange, fg = colors.black },
        { id = "chuck", cat = "casino", badge = "C$/CH", title = "CHUCK 3d6", sub = "Triple Cage", bg = colors.brown, fg = colors.yellow },
        { id = "poker3", cat = "cards", badge = "C$/CH", title = "3-CARD PK", sub = "vs Dealer", bg = colors.gray, fg = colors.white },
        { id = "roulette", cat = "casino", badge = "C$/CH", title = "ROULETTE", sub = "0-36 Wheel", bg = colors.red, fg = colors.white },
        { id = "blackjack", cat = "cards", badge = "C$/CH", title = "BLACKJACK", sub = "Beat 21 (3:2)", bg = colors.black, fg = colors.white },
        { id = "table_bj", cat = "cards", badge = "MULTI", title = "SHARED 21", sub = monCount > 1 and (monCount .. " Mon Shoe") or "Multi-Mon", bg = colors.brown, fg = colors.white },
        { id = "poker_online", cat = "cards", badge = "HUB", title = "HUB POKER", sub = "World C$/CH", bg = colors.blue, fg = colors.yellow },
        { id = "slots", cat = "casino", badge = "C$/CH", title = "SLOTS", sub = "777 = 15x", bg = colors.magenta, fg = colors.yellow },
        { id = "dice", cat = "dice", badge = "C$/CH", title = "DICE HI-LO", sub = "1d8 (2x/5x)", bg = colors.lightGray, fg = colors.black },
        { id = "coinflip", cat = "casino", badge = "C$/CH", title = "COIN FLIP", sub = "Heads/Tails", bg = colors.yellow, fg = colors.black },
        { id = "marquee", cat = "party", badge = "INFO", title = "MARQUEE", sub = "Live Feed", bg = colors.white, fg = colors.black },
    }

    local activeCat = st.lobbyCat or "all"
    local showCats = (h >= 12 and w >= 24)
    local tiles = {}
    for i = 1, #allTiles do
        if activeCat == "all" or allTiles[i].cat == activeCat then
            tiles[#tiles + 1] = allTiles[i]
        end
    end

    if showCats then
        local catItems = {
            { id = "all", l = w >= 42 and "ALL (23)" or "ALL" },
            { id = "party", l = "PARTY" },
            { id = "cards", l = "CARDS" },
            { id = "dice", l = "DICE" },
            { id = "casino", l = "CASINO" },
        }
        local rowItems = {}
        for i = 1, #catItems do
            local isAct = (catItems[i].id == activeCat)
            rowItems[#rowItems + 1] = {
                bg = isAct and colors.yellow or colors.gray,
                fg = isAct and colors.black or colors.white,
                l = catItems[i].l,
                a = "lobby_cat",
                d = catItems[i].id,
            }
        end
        MonitorUI.btnRow(st, 3, 1, rowItems, (w >= 34) and 1 or 0, (w >= 26) and 1 or 0)
    else
        local pCnt = #(st.tablePlayers or {})
        if pCnt > 0 then
            MonitorUI.centerAt(st, 1, 3, w, string.format("%d Phone(s) | #%s", pCnt, tostring(st.code)), colors.lime, colors.green)
        else
            MonitorUI.centerAt(st, 1, 3, w, string.format("Tables > #%s", tostring(st.code)), colors.yellow, colors.green)
        end
    end

    local cols = (w >= 54) and 4 or ((w >= 34) and 3 or ((w >= 22) and 2 or 1))
    local topY = showCats and 5 or 4
    local bh = (h >= 22) and 3 or ((h >= 15) and 2 or 1)
    local rowStep = bh + (bh >= 2 and 1 or 0)
    local bottomReserve = 1
    local maxRows = math.max(1, math.floor((h - topY - bottomReserve + (bh >= 2 and 1 or 0)) / rowStep))
    local perPage = math.max(1, cols * maxRows)
    local totalPages = math.max(1, math.ceil(#tiles / perPage))
    local page = math.max(1, math.min(totalPages, tonumber(st.lobbyPage) or 1))
    st.lobbyPage = page

    local startIdx = (page - 1) * perPage + 1
    local endIdx = math.min(#tiles, startIdx + perPage - 1)
    local gapX = (w >= 40) and 2 or 1
    local bw = math.max(6, math.floor((w - 2 - (cols - 1) * gapX) / cols))
    if cols * bw + (cols - 1) * gapX > w then
        gapX = 0
        bw = math.max(4, math.floor(w / cols))
    end
    local gridW = cols * bw + (cols - 1) * gapX
    local startX = math.max(1, math.floor((w - gridW) / 2) + 1)

    for idx = startIdx, endIdx do
        local slot = idx - startIdx
        local t = tiles[idx]
        local col = slot % cols
        local row = math.floor(slot / cols)
        local x = startX + col * (bw + gapX)
        local y = topY + row * rowStep
        if y + bh - 1 <= h - bottomReserve then
            MonitorUI.fillRect(st, x, y, bw, bh, t.bg)
            local titleY = (bh >= 3) and y or (y + math.floor((bh - 1) / 2))
            MonitorUI.centerAt(st, x, titleY, bw, t.title, t.fg, t.bg)
            if bh >= 3 and bw >= 12 then
                MonitorUI.centerAt(st, x, y + 1, bw, t.sub, colors.white == t.bg and colors.gray or (t.fg == colors.black and colors.gray or colors.lightGray), t.bg)
                MonitorUI.centerAt(st, x, y + 2, bw, "[" .. t.badge .. "]", t.fg, t.bg)
            elseif bh == 2 and bw >= 10 then
                MonitorUI.centerAt(st, x, y + 1, bw, t.sub, t.fg == colors.black and colors.gray or colors.lightGray, t.bg)
            end
            st.hits[#st.hits + 1] = {
                x1 = x, y1 = y, x2 = x + bw - 1, y2 = y + bh - 1,
                action = "pick_game", data = t.id,
            }
        end
    end

    if totalPages > 1 then
        MonitorUI.btnRow(st, h, 1, {
            { bg = colors.gray, fg = colors.white, l = "<< PREV", a = "lobby_prev", d = totalPages },
            { bg = colors.yellow, fg = colors.black, l = string.format("PG %d/%d >>", page, totalPages), a = "lobby_next", d = totalPages },
        })
    elseif h >= 10 then
        local players = st.tablePlayers or {}
        if #players > 0 then
            local names = {}
            for i = 1, math.min(3, #players) do names[#names + 1] = tostring(players[i].username or "P"):sub(1, 8) end
            local suffix = #players > 3 and (" +" .. (#players - 3)) or ""
            MonitorUI.centerAt(st, 1, h, w, "Linked: " .. table.concat(names, ", ") .. suffix .. " | Tap any game", colors.lime, colors.green)
        else
            MonitorUI.centerAt(st, 1, h, w, "Tap any game | Phones: Tables > #" .. tostring(st.code), colors.yellow, colors.green)
        end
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
    local rackH = MonitorUI.chipRackHeight(st)
    local actH = (st.tier == "large" and h >= 24) and 2 or 1
    local bottomReserve = rackH + actH + ((h >= 16) and 2 or 1)
    local maxCardH = math.max(1, math.floor((h - 4 - bottomReserve) / 2))
    if ch > maxCardH then ch = maxCardH end

    local dealerCards = isShared and (kState.multiBj.dealer or {}) or (seat.dealer or {})
    local dealerHide = isShared and (kState.multiBj.roundActive == true) or (seat.active == true)
    local dVal = (#dealerCards > 0 and not dealerHide) and (" (" .. bjValue(dealerCards) .. ")") or ""
    local dLabelY = (h >= 13) and 4 or 3
    MonitorUI.fillRect(st, 2, dLabelY, math.min(w - 2, 18), 1, colors.black)
    MonitorUI.writeAt(st, 3, dLabelY, "DEALER" .. dVal, colors.yellow, colors.black)
    for i = 1, #dealerCards do
        local cx = 2 + (i - 1) * (cw + 1)
        if cx + cw - 1 <= w then
            local c = (dealerHide and i == 2) and "??" or dealerCards[i]
            MonitorUI.drawCard(st, cx, dLabelY + 1, c)
        end
    end

    local py = dLabelY + 1 + ch + ((h >= 15) and 1 or 0)
    local pCards = isShared and (seat.hand or {}) or (seat.player or {})
    local pVal = (#pCards > 0) and (" (" .. bjValue(pCards) .. ")") or ""
    local youBg = (seat.lastWon and colors.yellow) or colors.black
    local youFg = (seat.lastWon and colors.black) or colors.lime
    MonitorUI.fillRect(st, 2, py, math.min(w - 2, 26), 1, youBg)
    MonitorUI.writeAt(st, 3, py, "YOU" .. pVal .. "  Bet:" .. tostring(seat.bet or 25) .. cur, youFg, youBg)
    for i = 1, #pCards do
        local cx = 2 + (i - 1) * (cw + 1)
        if cx + cw - 1 <= w then
            MonitorUI.drawCard(st, cx, py + 1, pCards[i], seat.lastWon and colors.yellow or colors.white)
        end
    end

    local isPlaying = isShared and (kState.multiBj.roundActive and seat.inRound and seat.turnActive) or seat.active
    local actY = h - actH + 1
    local statusY = isPlaying and math.min(actY - 1, math.max(py + 1 + ch, h - actH - 1)) or math.min(actY - rackH - 1, math.max(py + 1 + ch, h - actH - rackH - 1))
    local sBg = seat.lastWon and colors.yellow or colors.black
    local sFg = seat.lastWon and colors.black or colors.yellow
    MonitorUI.fillRect(st, 1, statusY, w, 1, sBg)
    MonitorUI.centerAt(st, 1, statusY, w, tostring(seat.status or "Tap chips & DEAL"), sFg, sBg)

    if isPlaying then
        local btns = {
            { bg = colors.lime, fg = colors.black, l = "HIT", a = "bj_hit", d = isShared },
            { bg = colors.orange, fg = colors.black, l = "STAND", a = "bj_stand", d = isShared },
        }
        if #pCards == 2 and not seat.doubled and bal >= (seat.bet or 0) then
            btns[#btns + 1] = { bg = colors.cyan, fg = colors.black, l = "2X DBL", a = "bj_dbl", d = isShared }
        end
        MonitorUI.btnRow(st, actY, actH, btns)
    else
        local rackY = math.max(statusY + 1, actY - rackH)
        MonitorUI.drawChipRack(st, rackY, seat.bet or 25, bal)
        local dealLabel = isShared and "JOIN & DEAL ROUND" or ("DEAL (" .. tostring(seat.bet or 25) .. " " .. cur .. ")")
        MonitorUI.addBtn(st, 2, actY, math.max(8, w - 2), actH, colors.lime, colors.black, dealLabel, "bj_deal", isShared)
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

local BLIT_HEX = {
    [colors.white] = "0", [colors.orange] = "1", [colors.magenta] = "2", [colors.lightBlue] = "3",
    [colors.yellow] = "4", [colors.lime] = "5", [colors.pink] = "6", [colors.gray] = "7",
    [colors.lightGray] = "8", [colors.cyan] = "9", [colors.purple] = "a", [colors.blue] = "b",
    [colors.brown] = "c", [colors.green] = "d", [colors.red] = "e", [colors.black] = "f",
}

local function rlHasBet(rl, kind, pick)
    local bets = rl.bets or {}
    for i = 1, #bets do
        if bets[i].kind == kind and (pick == nil or bets[i].pick == pick) then
            return true, bets[i].bet
        end
    end
    return false, 0
end

local function drawRouletteWheel(st, x0, y0, charW, charH, activeIdx, spinObj)
    local mon = st.mon
    local wheelN = #WHEEL_ORDER
    local pw = charW * 2
    local ph = charH * 3
    local pcx = (pw + 1) * 0.5
    local pcy = (ph + 1) * 0.5
    local R = math.min(pw, ph) * 0.5 - 0.35
    local isSpinning = (spinObj ~= nil)
    local spinStep = isSpinning and (spinObj.step or 0) or 0
    local maxSteps = isSpinning and math.max(1, spinObj.maxSteps or 24) or 1
    local tProg = isSpinning and (spinStep / maxSteps) or 1
    -- Ball orbits opposite direction around track and locks onto 12 o'clock (ang = 0) when stopped
    local ballAng = isSpinning and (((-spinStep * 0.68) % (math.pi * 2))) or 0
    local function angDiff(a, b)
        local d = (a - b) % (math.pi * 2)
        if d > math.pi then d = d - math.pi * 2 end
        return math.abs(d)
    end
    local function pocketColor(num)
        if num == 0 then return colors.lime end
        return RED_NUMS[num] and colors.red or colors.black
    end

    local atan2 = math.atan2 or math.atan
    if mon.blit then
        local function samplePx(px, py)
            local dx = px - pcx
            local dy = py - pcy
            local dist = math.sqrt(dx * dx + dy * dy)
            local rn = dist / R
            if rn > 1.0 then return colors.green end
            local ang = atan2(dy, dx) + math.pi * 0.5
            if ang < 0 then ang = ang + math.pi * 2 end

            -- 12 o'clock pointer notch in outer rim
            if rn > 0.87 and angDiff(ang, 0) < 0.14 then
                return colors.yellow
            end
            -- Outer mahogany bowl + gold brass studs
            if rn > 0.88 then
                local stud = math.abs(((ang * 12) / (math.pi * 2)) % 1 - 0.5)
                if rn > 0.91 and rn < 0.97 and stud > 0.44 then
                    return colors.yellow
                end
                return colors.brown
            end
            -- Ball track with glowing white ball & fading yellow/orange trail
            if rn > 0.74 then
                local bDist = angDiff(ang, ballAng)
                if bDist < (isSpinning and 0.16 or 0.22) then
                    return colors.white
                elseif isSpinning and bDist < 0.42 then
                    local trailCheck = ((ang - ballAng) % (math.pi * 2))
                    if trailCheck < 0.42 then return colors.yellow end
                elseif isSpinning and bDist < 0.68 then
                    local trailCheck = ((ang - ballAng) % (math.pi * 2))
                    if trailCheck < 0.68 then return colors.orange end
                end
                return (rn > 0.83) and colors.gray or colors.lightGray
            end
            -- 37-pocket European rotating ring
            if rn > 0.40 then
                local slotF = (ang / (math.pi * 2)) * wheelN
                local slotOff = math.floor(slotF + 0.5) % wheelN
                local wi = ((activeIdx - 1 + slotOff) % wheelN) + 1
                local pNum = WHEEL_ORDER[wi]
                local isActive = (wi == activeIdx)
                -- Highlight the active/winning pocket with crisp gold edges
                if isActive and (rn > 0.68 or rn < 0.46) then
                    return (isSpinning or tProg < 1) and colors.yellow or colors.white
                end
                if isActive and not isSpinning then
                    return (pNum == 0) and colors.lime or (RED_NUMS[pNum] and colors.red or colors.yellow)
                end
                return pocketColor(pNum)
            end
            -- Gold brass rotating inner spokes ring
            if rn > 0.30 then
                local spokePhase = ((ang + spinStep * 0.25) / (math.pi * 2)) * 8
                local frac = spokePhase - math.floor(spokePhase)
                return (frac < 0.48) and colors.yellow or colors.orange
            end
            -- Dark walnut hub interior
            return (rn > 0.25) and colors.brown or colors.black
        end

        for row = 0, charH - 1 do
            local chars = {}
            local fgs = {}
            local bgs = {}
            for col = 0, charW - 1 do
                local px0 = col * 2 + 1
                local py0 = row * 3 + 1
                local p1 = samplePx(px0, py0)
                local p2 = samplePx(px0 + 1, py0)
                local p3 = samplePx(px0, py0 + 1)
                local p4 = samplePx(px0 + 1, py0 + 1)
                local p5 = samplePx(px0, py0 + 2)
                local p6 = samplePx(px0 + 1, py0 + 2)
                local cBg = p6
                -- Pick most frequent pixel color != cBg as foreground
                local counts = {}
                local ps = { p1, p2, p3, p4, p5 }
                local cFg, bestCnt = cBg, 0
                for k = 1, 5 do
                    local c = ps[k]
                    if c ~= cBg then
                        counts[c] = (counts[c] or 0) + 1
                        if counts[c] > bestCnt then bestCnt = counts[c]; cFg = c end
                    end
                end
                local mask = 0
                if cFg ~= cBg then
                    if p1 ~= cBg then mask = mask + 1 end
                    if p2 ~= cBg then mask = mask + 2 end
                    if p3 ~= cBg then mask = mask + 4 end
                    if p4 ~= cBg then mask = mask + 8 end
                    if p5 ~= cBg then mask = mask + 16 end
                end
                chars[col + 1] = string.char(128 + mask)
                fgs[col + 1] = BLIT_HEX[cFg] or "0"
                bgs[col + 1] = BLIT_HEX[cBg] or "d"
            end
            if y0 + row >= 1 and y0 + row <= st.h and x0 >= 1 then
                local line = table.concat(chars)
                local fgLine = table.concat(fgs)
                local bgLine = table.concat(bgs)
                local maxLen = st.w - x0 + 1
                if maxLen > 0 then
                    if #line > maxLen then
                        line = line:sub(1, maxLen); fgLine = fgLine:sub(1, maxLen); bgLine = bgLine:sub(1, maxLen)
                    end
                    mon.setCursorPos(x0, y0 + row)
                    mon.blit(line, fgLine, bgLine)
                end
            end
        end
    else
        -- Safe non-blit fallback ring
        local cx = x0 + math.floor(charW / 2)
        local cy = y0 + math.floor(charH / 2)
        local rx = math.max(4, math.floor(charW / 2) - 1)
        local ry = math.max(2, math.floor(charH / 2) - 1)
        MonitorUI.fillRect(st, x0, y0, charW, charH, colors.brown)
        for k = 0, 15 do
            local ang = (k / 16) * math.pi * 2 - math.pi / 2
            local px = math.floor(cx + math.cos(ang) * rx + 0.5)
            local py = math.floor(cy + math.sin(ang) * ry + 0.5)
            local wi = ((activeIdx - 1 + math.floor(k * wheelN / 16)) % wheelN) + 1
            local pNum = WHEEL_ORDER[wi]
            local pBg = pocketColor(pNum)
            MonitorUI.fillRect(st, px, py, 2, 1, (k == 0) and colors.yellow or pBg)
        end
    end

    -- Crisp center hub readout showing active pocket number & color
    local curNum = WHEEL_ORDER[activeIdx] or 0
    local hubBg = pocketColor(curNum)
    local hubFg = (hubBg == colors.lime) and colors.black or colors.white
    local midY = y0 + math.floor(charH / 2)
    local midX = x0 + math.floor(charW / 2)
    local badgeW = math.min(charW - 4, 6)
    if badgeW < 4 then badgeW = 4 end
    local bx = midX - math.floor(badgeW / 2)
    MonitorUI.fillRect(st, bx, midY, badgeW, 1, hubBg)
    MonitorUI.centerAt(st, bx, midY, badgeW, isSpinning and (">" .. curNum .. "<") or ("[" .. curNum .. "]"), colors.yellow, hubBg)
    if charH >= 9 then
        local cLbl = (curNum == 0) and "GRN" or (RED_NUMS[curNum] and "RED" or "BLK")
        MonitorUI.centerAt(st, bx, midY + 1, badgeW, cLbl, (hubBg == colors.lime) and colors.lime or hubFg, colors.black)
    end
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
        local spinStatus = string.format("* SPINNING *  >>  [ %d ]  <<  * SPINNING *", WHEEL_ORDER[sp.idx] or 0)
        MonitorUI.centerAt(st, 1, 3, w, spinStatus, colors.yellow, resBg)
    else
        MonitorUI.centerAt(st, 1, 3, w, rl.status or "Tap spots to bet, then SPIN", resFg, resBg)
    end

    local total = countRouletteTotal(rl)
    local centerIdx = rl.spin and rl.spin.idx or wheelIndexOf(rl.lastNum or 0)
    local gridStartY = 5

    -- Reserve bottom controls first so the circular wheel scales cleanly to fill upper space
    local actH = (st.tier == "large" and h >= 26) and 2 or 1
    local actY = h - actH + 1
    local chipY = actY - ((h >= 20) and 2 or 1)
    local outH = (st.tier == "large" and h >= 26) and 2 or 1
    local outY = chipY - outH - ((h >= 22) and 1 or 0)
    local boardH = (w >= 42) and 4 or 1

    -- True geometrically circular European wheel on large/medium monitors!
    if w >= 46 and (outY - boardH - 5) >= 7 then
        local availWheelH = outY - boardH - 5
        local charH = math.min(13, math.max(7, availWheelH))
        if charH % 2 == 0 then charH = charH - 1 end
        local charW = math.floor(charH * 1.5 + 0.5)
        if charW > math.floor(w * 0.44) then
            charW = math.floor(w * 0.44)
            charH = math.max(7, math.floor(charW / 1.5))
            if charH % 2 == 0 then charH = charH - 1 end
        end
        local wx = 2
        local wy = 4 + math.floor((availWheelH - charH) / 2)
        drawRouletteWheel(st, wx, wy, charW, charH, centerIdx, rl.spin)

        local infoX = wx + charW + 2
        local infoW = w - infoX
        if infoW >= 14 then
            local boxH = math.min(charH, 11)
            local boxY = wy + math.floor((charH - boxH) / 2)
            MonitorUI.fillRect(st, infoX, boxY, infoW, boxH, colors.black)
            MonitorUI.drawDoubleBox(st, infoX, boxY, infoW, boxH, colors.yellow, colors.black)

            local numCol = (activeNum == nil) and "READY" or ((activeNum == 0) and "GREEN" or (RED_NUMS[activeNum] and "RED" or "BLACK"))
            local bTxt = (activeNum ~= nil) and (tostring(activeNum) .. "  " .. numCol) or "PLACE BETS"
            MonitorUI.fillRect(st, infoX + 1, boxY + 1, infoW - 2, 1, resBg)
            MonitorUI.centerAt(st, infoX + 1, boxY + 1, infoW - 2, bTxt, rl.spin and colors.yellow or resFg, resBg)

            if boxY + 3 < boxY + boxH - 1 then
                MonitorUI.writeAt(st, infoX + 2, boxY + 3, string.format("SPOTS: %-2d  TOT: %d%s", #(rl.bets or {}), total, cur), colors.yellow, colors.black)
            end
            if boxY + 4 < boxY + boxH - 1 then
                MonitorUI.writeAt(st, infoX + 2, boxY + 4, string.format("CHIP:  %d%s", rl.chip or 5, cur), colors.white, colors.black)
            end

            -- Spinning neighbor wheel ticker strip
            if boxY + 6 < boxY + boxH - 1 then
                local slotW = 3
                local stripCnt = math.max(3, math.min(9, math.floor((infoW - 2) / slotW)))
                if stripCnt % 2 == 0 then stripCnt = stripCnt - 1 end
                local halfV = math.floor(stripCnt / 2)
                local sx0 = infoX + 1 + math.floor(((infoW - 2) - stripCnt * slotW) / 2)
                for k = -halfV, halfV do
                    local wi = ((centerIdx - 1 + k) % #WHEEL_ORDER) + 1
                    local pNum = WHEEL_ORDER[wi]
                    local pBg = (pNum == 0) and colors.lime or (RED_NUMS[pNum] and colors.red or colors.black)
                    local pFg = (k == 0) and colors.yellow or ((pBg == colors.lime) and colors.black or colors.white)
                    local sx = sx0 + (k + halfV) * slotW
                    MonitorUI.fillRect(st, sx, boxY + 6, slotW, 1, pBg)
                    MonitorUI.centerAt(st, sx, boxY + 6, slotW, (k == 0) and ("*" .. pNum) or tostring(pNum), pFg, pBg)
                end
            end

            -- Recent spin history pills
            if boxY + 8 < boxY + boxH - 1 then
                local hist = rl.history or {}
                MonitorUI.writeAt(st, infoX + 2, boxY + 8, "LAST:", colors.lightGray, colors.black)
                local hx = infoX + 8
                for hi = 1, math.min(#hist, 8) do
                    if hx + 2 > infoX + infoW - 2 then break end
                    local hn = hist[hi]
                    local hBg = (hn == 0) and colors.lime or (RED_NUMS[hn] and colors.red or colors.gray)
                    local hFg = (hBg == colors.lime) and colors.black or colors.white
                    MonitorUI.fillRect(st, hx, boxY + 8, 2, 1, hBg)
                    MonitorUI.centerAt(st, hx, boxY + 8, 2, tostring(hn), hFg, hBg)
                    hx = hx + 3
                end
            end
        end
        gridStartY = wy + charH + 1
        if gridStartY > outY - boardH then gridStartY = math.max(4, outY - boardH) end
    else
        -- Animated Wheel Strip on row 4 for compact monitors
        local slotsVis = (w >= 44) and 9 or ((w >= 30) and 7 or 5)
        local halfV = math.floor(slotsVis / 2)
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
        gridStartY = 5
    end

    if w >= 42 and (outY - gridStartY) >= 4 then
        local gy = gridStartY
        local cellW = (w >= 58) and 4 or 3
        local gx0 = math.max(2, math.floor((w - (3 + 12 * cellW)) / 2) + 1)
        local hasZero = rlHasBet(rl, "straight", 0)
        local zeroHit = (rl.spin == nil and rl.lastNum == 0) or (rl.spin and WHEEL_ORDER[rl.spin.idx] == 0)
        MonitorUI.addBtn(st, gx0, gy, 3, 3, zeroHit and colors.yellow or colors.lime, colors.black, hasZero and "*0" or "0", rl.spin and nil or "rl_add", { kind = "straight", pick = 0 })
        for col = 0, 11 do
            for row = 0, 2 do
                local n = col * 3 + (3 - row)
                local nx = gx0 + 3 + col * cellW
                local ny = gy + row
                local bg = RED_NUMS[n] and colors.red or colors.black
                local isHit = (rl.spin == nil and rl.lastNum == n) or (rl.spin and WHEEL_ORDER[rl.spin.idx] == n)
                local hasB = rlHasBet(rl, "straight", n)
                local tag = isHit and (">" .. n) or (hasB and ("*" .. n) or tostring(n))
                local btnBg = isHit and colors.yellow or (hasB and colors.cyan or bg)
                local btnFg = (isHit or hasB) and colors.black or colors.white
                MonitorUI.addBtn(st, nx, ny, cellW, 1, btnBg, btnFg, tag, rl.spin and nil or "rl_add", { kind = "straight", pick = n })
            end
        end
        local dy = gy + 3
        local dw = math.floor((12 * cellW) / 3)
        local d1 = rlHasBet(rl, "dozen1")
        local d2 = rlHasBet(rl, "dozen2")
        local d3 = rlHasBet(rl, "dozen3")
        MonitorUI.addBtn(st, gx0 + 3, dy, dw, 1, d1 and colors.yellow or colors.gray, d1 and colors.black or colors.white, d1 and "*1-12*" or "1-12(3x)", rl.spin and nil or "rl_add", { kind = "dozen1" })
        MonitorUI.addBtn(st, gx0 + 3 + dw, dy, dw, 1, d2 and colors.yellow or colors.gray, d2 and colors.black or colors.white, d2 and "*13-24*" or "13-24", rl.spin and nil or "rl_add", { kind = "dozen2" })
        MonitorUI.addBtn(st, gx0 + 3 + dw * 2, dy, (12 * cellW) - dw * 2, 1, d3 and colors.yellow or colors.gray, d3 and colors.black or colors.white, d3 and "*25-36*" or "25-36", rl.spin and nil or "rl_add", { kind = "dozen3" })
    else
        local cy = math.min(outY - 1, gridStartY)
        if cy >= 5 then
            local d1, d2, d3 = rlHasBet(rl, "dozen1"), rlHasBet(rl, "dozen2"), rlHasBet(rl, "dozen3")
            MonitorUI.btnRow(st, cy, 1, {
                { bg = d1 and colors.yellow or colors.gray, fg = d1 and colors.black or colors.white, l = d1 and "*1-12" or "1-12", a = rl.spin and nil or "rl_add", d = { kind = "dozen1" } },
                { bg = d2 and colors.yellow or colors.gray, fg = d2 and colors.black or colors.white, l = d2 and "*13-24" or "13-24", a = rl.spin and nil or "rl_add", d = { kind = "dozen2" } },
                { bg = d3 and colors.yellow or colors.gray, fg = d3 and colors.black or colors.white, l = d3 and "*25-36" or "25-36", a = rl.spin and nil or "rl_add", d = { kind = "dozen3" } },
            })
        end
    end

    if outY >= 5 then
        local function outItem(kind, longL, shortL, baseBg, baseFg)
            local active = rlHasBet(rl, kind)
            local lbl = (w >= 34) and longL or shortL
            if active then lbl = "*" .. lbl end
            return {
                l = lbl, a = rl.spin and nil or "rl_add", d = { kind = kind },
                bg = active and colors.yellow or baseBg, fg = active and colors.black or baseFg,
            }
        end
        local outs = {
            outItem("low", "1-18", "LO", colors.gray, colors.white),
            outItem("even", "EVEN", "EV", colors.gray, colors.white),
            outItem("red", (w >= 28) and "RED" or "R", "R", colors.red, colors.white),
            outItem("black", (w >= 28) and "BLK" or "B", "B", colors.black, colors.white),
            outItem("odd", "ODD", "OD", colors.gray, colors.white),
            outItem("high", "19-36", "HI", colors.gray, colors.white),
        }
        MonitorUI.btnRow(st, outY, outH, outs, (w >= 28) and 1 or 0, (w >= 22) and 1 or 0)
    end

    local units = { 5, 25, 100, 500 }
    local ux = 2
    local uw = (w >= 42) and 5 or ((w >= 28) and 4 or 3)
    for i = 1, #units do
        local u = units[i]
        local sel = (rl.chip == u)
        if ux + uw - 1 <= w - ((w >= 28) and 10 or 0) then
            MonitorUI.addBtn(st, ux, chipY, uw, 1, sel and colors.yellow or colors.gray, sel and colors.black or colors.white, tostring(u), rl.spin and nil or "rl_chip", u)
        end
        ux = ux + uw + 1
    end
    if w >= 28 then
        MonitorUI.writeAt(st, math.min(w - 11, ux + 1), chipY, string.format("Bet:%d%s", total, cur), colors.yellow, colors.green)
    end

    MonitorUI.btnRow(st, actY, actH, {
        { bg = colors.orange, fg = colors.black, l = "CLEAR", a = rl.spin and nil or "rl_clear" },
        { bg = colors.cyan, fg = colors.black, l = "REBET", a = rl.spin and nil or "rl_rebet" },
        { bg = rl.spin and colors.gray or colors.lime, fg = colors.black, l = rl.spin and "SPIN..." or "SPIN!", a = rl.spin and nil or "rl_spin" },
    })
end

function CasinoGames.stepRouletteAnim(st, kState)
    local rl = st.roulette
    local sp = rl and rl.spin
    if not sp then return false, 0 end
    if sp.target ~= nil and sp.step >= sp.maxSteps then
        rl.spin = nil
        rl.lastNum = sp.target
        rl.history = rl.history or {}
        table.insert(rl.history, 1, sp.target)
        while #rl.history > 10 do table.remove(rl.history) end
        if not sp.isCoins and sp.pendingPay and sp.pendingPay > 0 then
            st.chips = st.chips + sp.pendingPay
        end
        rl.status = tostring(sp.pendingMsg or "")
        if sp.won then CasinoGames.pushFeed(kState, st, rl.status) end
        return true, 0
    end
    sp.step = sp.step + 1
    sp.idx = (sp.idx % #WHEEL_ORDER) + 1
    if sp.target == nil and sp.step > 16 then
        sp.step = 11 -- keep coasting smoothly until hub result lands
    end
    local delay = 0.05
    if sp.step >= sp.maxSteps - 2 then delay = 0.24
    elseif sp.step >= sp.maxSteps - 5 then delay = 0.16
    elseif sp.step >= sp.maxSteps - 9 then delay = 0.11
    elseif sp.step >= sp.maxSteps - 14 then delay = 0.075 end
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
    local rackH = MonitorUI.chipRackHeight(st)

    if mode == "slots" then
        local reels = gs.reels or { "7", "D", "7" }
        local syms = { "7", "D", "*", "B", "A", "K" }
        local function neighborSym(sym, offset)
            local idx = 1
            for k = 1, #syms do if syms[k] == sym then idx = k; break end end
            return syms[((idx - 1 + offset) % #syms) + 1]
        end
        local function symColor(sym)
            if sym == "7" then return colors.red
            elseif sym == "D" then return colors.cyan
            elseif sym == "*" then return colors.orange
            elseif sym == "B" then return colors.purple
            else return colors.black end
        end

        local spinH = (h >= 24) and 2 or 1
        local spinY = h - spinH + 1
        local rackY = spinY - rackH - ((h >= 20) and 1 or 0)
        local statusY = rackY - 1 - ((h >= 20) and 1 or 0)
        local payY = statusY - 1
        local topY = (h >= 14) and 4 or 3
        if h >= 14 then
            MonitorUI.centerAt(st, 1, 3, w, string.format("LUCKY SLOTS   BET: %d %s", gs.bet, cur), colors.yellow, colors.green)
        end

        local availH = math.max(1, payY - topY)
        local showFrame = (availH >= 5 and w >= 20)
        local innerMaxH = showFrame and (availH - 2) or availH
        local rh = math.max(1, math.min(7, innerMaxH))
        if rh > 1 and rh % 2 == 0 then rh = rh - 1 end
        local gap = (w >= 40) and 3 or ((w >= 24) and 2 or 1)
        local sidePad = showFrame and 6 or 4
        local rw = math.max(3, math.min(15, math.floor((w - sidePad - gap * 2) / 3)))
        local groupW = rw * 3 + gap * 2
        local rx0 = math.max(1, math.floor((w - groupW) / 2) + 1)
        local ry = topY + math.floor((availH - rh) / 2)
        if ry < topY then ry = topY end

        if showFrame then
            local fx = math.max(1, rx0 - 2)
            local fw = math.min(w - fx + 1, groupW + 4)
            local fy = math.max(topY, ry - 1)
            local fh = math.min(payY - fy, rh + 2)
            MonitorUI.fillRect(st, fx, fy, fw, fh, colors.black)
            MonitorUI.drawBox(st, fx, fy, fw, fh, colors.yellow, colors.black)
        end

        local midRow = ry + math.floor((rh - 1) / 2)
        if rx0 > 1 then MonitorUI.writeAt(st, rx0 - 1, midRow, ">", colors.yellow, showFrame and colors.black or colors.green) end
        if rx0 + groupW <= w then MonitorUI.writeAt(st, rx0 + groupW, midRow, "<", colors.yellow, showFrame and colors.black or colors.green) end

        for i = 1, 3 do
            local sym = tostring(reels[i] or "7")
            local rx = rx0 + (i - 1) * (rw + gap)
            MonitorUI.fillRect(st, rx, ry, rw, rh, colors.white)
            if rh >= 3 then
                local above = neighborSym(sym, -1)
                local below = neighborSym(sym, 1)
                MonitorUI.centerAt(st, rx, ry, rw, above, colors.gray, colors.lightGray)
                MonitorUI.centerAt(st, rx, midRow, rw, (rw >= 7) and ("[" .. sym .. "]") or sym, symColor(sym), colors.white)
                MonitorUI.centerAt(st, rx, ry + rh - 1, rw, below, colors.gray, colors.lightGray)
                if rh >= 5 then
                    MonitorUI.fillRect(st, rx, midRow - 1, rw, 1, colors.white)
                    MonitorUI.fillRect(st, rx, midRow + 1, rw, 1, colors.white)
                    MonitorUI.centerAt(st, rx, ry + 1, rw, "---", colors.lightGray, colors.white)
                    MonitorUI.centerAt(st, rx, ry + rh - 2, rw, "---", colors.lightGray, colors.white)
                end
            else
                MonitorUI.centerAt(st, rx, ry, rw, sym, symColor(sym), colors.white)
            end
        end

        local payTxt = (w >= 38) and "777=15x | DDD=10x | 3x=6x | Pair=2x" or ((w >= 24) and "7=15x D=10x 3=6x 2=2x" or "777:15x 2x:2x")
        if payY >= topY + 1 then
            MonitorUI.centerAt(st, 1, payY, w, payTxt, colors.lightGray, colors.green)
        end
        MonitorUI.fillRect(st, 1, statusY, w, 1, colors.black)
        MonitorUI.centerAt(st, 1, statusY, w, tostring(gs.status or "Tap SPIN"), gs.won and colors.lime or colors.yellow, colors.black)
        MonitorUI.drawChipRack(st, rackY, gs.bet, bal)
        MonitorUI.addBtn(st, (w >= 20) and 2 or 1, spinY, math.max(8, w - ((w >= 20) and 2 or 0)), spinH, colors.yellow, colors.black, "SPIN SLOTS (" .. gs.bet .. " " .. cur .. ")", "spin_slots", nil)
    elseif mode == "dice" then
        local roll = gs.roll or "?"
        local rackY = h - rackH + 1
        local exactRows = (w >= 28) and 1 or 2
        local exactTop = rackY - exactRows - ((h >= 18) and 1 or 0)
        local lohiY = exactTop - ((h >= 14) and 2 or 1)
        local statusY = lohiY - ((h >= 16) and 2 or 1)
        local dieTop = (h >= 14) and 4 or 3
        local availH = math.max(1, statusY - dieTop - ((h >= 15) and 1 or 0))
        local bh = math.max(1, math.min(5, availH))
        local bw = math.max(5, math.min(13, bh * 2 + 3))
        if bh >= 3 then bh = math.min(bh, 5) end
        local dx = math.floor((w - bw) / 2) + 1
        local dy = dieTop + math.floor((availH - bh) / 2)

        if h >= 14 then
            MonitorUI.centerAt(st, 1, 3, w, string.format("DICE HI-LO   BET: %d %s", gs.bet, cur), colors.yellow, colors.green)
        end
        MonitorUI.fillRect(st, dx, dy, bw, bh, colors.white)
        if bh >= 3 and bw >= 5 then MonitorUI.drawDoubleBox(st, dx, dy, bw, bh, colors.black, colors.white) end
        if bh >= 5 and bw >= 9 and type(roll) == "number" then
            -- Crisp die pip art for 1..8
            local cx = dx + math.floor(bw / 2)
            local cy = dy + math.floor(bh / 2)
            if roll % 2 == 1 or roll == 7 then MonitorUI.writeAt(st, cx, cy, "o", colors.red, colors.white) end
            if roll >= 2 then
                MonitorUI.writeAt(st, dx + 2, dy + 1, "o", colors.black, colors.white)
                MonitorUI.writeAt(st, dx + bw - 3, dy + bh - 2, "o", colors.black, colors.white)
            end
            if roll >= 4 then
                MonitorUI.writeAt(st, dx + bw - 3, dy + 1, "o", colors.black, colors.white)
                MonitorUI.writeAt(st, dx + 2, dy + bh - 2, "o", colors.black, colors.white)
            end
            if roll >= 6 then
                MonitorUI.writeAt(st, dx + 2, cy, "o", colors.black, colors.white)
                MonitorUI.writeAt(st, dx + bw - 3, cy, "o", colors.black, colors.white)
            end
            if roll == 8 then
                MonitorUI.writeAt(st, cx, dy + 1, "o", colors.black, colors.white)
                MonitorUI.writeAt(st, cx, dy + bh - 2, "o", colors.black, colors.white)
            end
        else
            MonitorUI.centerAt(st, dx, dy + math.floor((bh - 1) / 2), bw, tostring(roll), colors.black, colors.white)
        end

        MonitorUI.fillRect(st, 1, statusY, w, 1, colors.black)
        MonitorUI.centerAt(st, 1, statusY, w, tostring(gs.status or "Pick LOW / HIGH / Exact #"), gs.won and colors.lime or colors.yellow, colors.black)
        MonitorUI.btnRow(st, lohiY, 1, {
            { bg = colors.lightBlue, fg = colors.black, l = "LOW 1-4 (2x)", a = "roll_dice", d = { mode = "low" } },
            { bg = colors.orange, fg = colors.black, l = "HIGH 5-8 (2x)", a = "roll_dice", d = { mode = "high" } },
        })
        if exactRows == 1 then
            local nums = {}
            for n = 1, 8 do
                nums[n] = { bg = colors.gray, fg = colors.white, l = tostring(n), a = "roll_dice", d = { mode = "exact", pick = n } }
            end
            MonitorUI.btnRow(st, exactTop, 1, nums, 1, 1)
        else
            local top4, bot4 = {}, {}
            for n = 1, 4 do
                top4[n] = { bg = colors.gray, fg = colors.white, l = tostring(n), a = "roll_dice", d = { mode = "exact", pick = n } }
                bot4[n] = { bg = colors.gray, fg = colors.white, l = tostring(n + 4), a = "roll_dice", d = { mode = "exact", pick = n + 4 } }
            end
            MonitorUI.btnRow(st, exactTop, 1, top4, 1, 1)
            MonitorUI.btnRow(st, exactTop + 1, 1, bot4, 1, 1)
        end
        MonitorUI.drawChipRack(st, rackY, gs.bet, bal)
    else
        local face = gs.face or "HEADS"
        local actH = (h >= 24) and 2 or 1
        local actY = h - actH + 1
        local rackY = actY - rackH - ((h >= 20) and 1 or 0)
        local statusY = rackY - 1 - ((h >= 18) and 1 or 0)
        local coinTop = (h >= 14) and 4 or 3
        local availH = math.max(1, statusY - coinTop - ((h >= 15) and 1 or 0))
        local ch = math.max(1, math.min(5, availH))
        local cw = math.min(20, math.max(7, math.floor(w / 2.5)))
        local cx = math.floor((w - cw) / 2) + 1
        local cy = coinTop + math.floor((availH - ch) / 2)

        if h >= 14 then
            MonitorUI.centerAt(st, 1, 3, w, string.format("COIN FLIP   BET: %d %s", gs.bet, cur), colors.yellow, colors.green)
        end
        MonitorUI.fillRect(st, cx, cy, cw, ch, colors.yellow)
        if ch >= 3 and cw >= 7 then MonitorUI.drawBox(st, cx, cy, cw, ch, colors.orange, colors.yellow) end
        MonitorUI.centerAt(st, cx, cy + math.floor((ch - 1) / 2), cw, face, colors.black, colors.yellow)
        MonitorUI.fillRect(st, 1, statusY, w, 1, colors.black)
        MonitorUI.centerAt(st, 1, statusY, w, tostring(gs.status or "Tap HEADS or TAILS"), gs.won and colors.lime or colors.yellow, colors.black)
        MonitorUI.drawChipRack(st, rackY, gs.bet, bal)
        MonitorUI.btnRow(st, actY, actH, {
            { bg = colors.yellow, fg = colors.black, l = "FLIP HEADS", a = "flip_coin", d = "heads" },
            { bg = colors.orange, fg = colors.black, l = "FLIP TAILS", a = "flip_coin", d = "tails" },
        })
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
-- 5. LIVE TABLE MARQUEE
-- ====================
function CasinoGames.drawMarquee(st, kState)
    MonitorUI.drawBackground(st, colors.black)
    MonitorUI.drawHeader(st, "LIVE TABLE BOARD")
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

-- ====================
-- CAVEOPOLY LIVE MIRRORING BOARD (32-TILE 9x9 RING)
-- ====================
local OPOLY_COL = {
    lime = colors.lime, brown = colors.brown, yellow = colors.yellow,
    gray = colors.gray, cyan = colors.cyan, white = colors.white,
    green = colors.green, orange = colors.orange, red = colors.red,
    purple = colors.purple, magenta = colors.magenta, lightBlue = colors.lightBlue,
}
local OPOLY_PERIM = {}
for x = 0, 8 do OPOLY_PERIM[#OPOLY_PERIM + 1] = { x, 0 } end
for y = 1, 8 do OPOLY_PERIM[#OPOLY_PERIM + 1] = { 8, y } end
for x = 7, 0, -1 do OPOLY_PERIM[#OPOLY_PERIM + 1] = { x, 8 } end
for y = 7, 1, -1 do OPOLY_PERIM[#OPOLY_PERIM + 1] = { 0, y } end

local function opolyIsLight(bg)
    return bg == colors.white or bg == colors.yellow or bg == colors.lime
        or bg == colors.orange or bg == colors.cyan or bg == colors.lightBlue
end

function CasinoGames.drawCaveopoly(st, kState, net)
    MonitorUI.drawBackground(st, colors.black)
    MonitorUI.drawHeader(st, "Caveopoly Live", { showCode = false })
    local w, h = st.w, st.h
    local op = st.opoly or { rooms = {}, snap = nil }
    local snap = op.snap

    if not snap then
        MonitorUI.centerAt(st, 1, 3, w, "LIVE 32-TILE BOARDS", colors.lime, colors.black)
        local rooms = kState.opolyRooms or op.rooms or {}
        if not net or not net.serverID then
            MonitorUI.centerAt(st, 1, 6, w, "Hub Offline", colors.red, colors.black)
            MonitorUI.centerAt(st, 1, 7, w, "Start Hub server to mirror", colors.gray, colors.black)
        elseif #rooms == 0 then
            MonitorUI.centerAt(st, 1, 6, w, "No active boards yet.", colors.lightGray, colors.black)
            MonitorUI.centerAt(st, 1, 8, w, "Open Caveopoly on a Phone!", colors.yellow, colors.black)
        else
            for i = 1, math.min(#rooms, h - 7) do
                local r = rooms[i]
                local y = 4 + i
                local lbl = string.format(" %s (%d/4) %s Pot:$%d", tostring(r.name):sub(1, 14), r.players or 1, tostring(r.phase):upper():sub(1, 4), r.pot or 0)
                MonitorUI.fillRect(st, 2, y, w - 2, 1, r.hasAuction and colors.orange or colors.gray)
                MonitorUI.writeAt(st, 2, y, lbl:sub(1, w - 2), r.hasAuction and colors.black or colors.white, r.hasAuction and colors.orange or colors.gray)
                st.hits[#st.hits + 1] = { x1 = 2, y1 = y, x2 = w - 1, y2 = y, action = "opoly_watch", data = r.id }
            end
        end
        MonitorUI.btnRow(st, h, 1, {
            { bg = colors.lime, fg = colors.black, l = "REFRESH", a = "opoly_refresh" },
            { bg = colors.gray, fg = colors.white, l = "LOBBY", a = "nav_modes" },
        })
        return
    end

    -- Active mirrored 32-tile 9x9 perimeter board
    local tiles = snap.tiles or {}
    local players = snap.players or {}
    local rowStep = (h >= 22) and 2 or 1
    local cw = math.max(3, math.min(6, math.floor((w - 2) / 9)))
    local ox = math.max(1, math.floor((w - cw * 9) / 2) + 1)
    local oy = 3

    for i = 1, 32 do
        local t = tiles[i]
        local pc = OPOLY_PERIM[i]
        if t and pc then
            local tx = ox + pc[1] * cw
            local ty = oy + pc[2] * rowStep
            local bg = OPOLY_COL[t.color] or colors.gray
            local fg = opolyIsLight(bg) and colors.black or colors.white
            local toks = ""
            for pi = 1, #players do
                if not players[pi].bankrupt and players[pi].pos == i then
                    toks = toks .. tostring(players[pi].token or pi)
                end
            end
            local l1 = (toks ~= "") and toks or tostring(t.code or "?"):sub(1, cw)
            if t.owner and #l1 < cw then
                local mk = (t.houses or 0) >= 5 and "H" or ((t.houses or 0) > 0 and tostring(t.houses) or tostring(t.owner))
                l1 = l1:sub(1, cw - 1) .. mk
            end
            if #l1 < cw then l1 = l1 .. string.rep(" ", cw - #l1) end
            MonitorUI.writeAt(st, tx, ty, l1:sub(1, cw), t.mort and colors.red or fg, bg)
            if rowStep == 2 and ty + 1 < h then
                local l2 = ""
                if t.owner then
                    l2 = "P" .. t.owner .. ((t.houses or 0) >= 5 and "H" or ((t.houses or 0) > 0 and ("*" .. t.houses) or ""))
                elseif (t.price or 0) > 0 then
                    l2 = "$" .. tostring(t.price)
                end
                if #l2 < cw then l2 = l2 .. string.rep(" ", cw - #l2) end
                MonitorUI.writeAt(st, tx, ty + 1, l2:sub(1, cw), colors.yellow, t.owner and colors.gray or colors.black)
            end
        end
    end

    -- Center board info
    local cx = ox + cw
    local cy = oy + rowStep
    local midW = cw * 7
    local curP = players[snap.turn]
    local dStr = (snap.dice and snap.dice[1] and snap.dice[1] > 0) and (snap.dice[1] .. "+" .. snap.dice[2]) or "Ready"

    if snap.phase == "ended" then
        MonitorUI.centerAt(st, cx, cy, midW, "WINNER: " .. tostring(snap.winner or "?"), colors.black, colors.yellow)
        local stList = snap.standings or {}
        for i = 1, math.min(4, #stList) do
            local r = stList[i]
            MonitorUI.centerAt(st, cx, cy + 1 + i, midW, string.format("#%d %-8s $%d H%d", r.rank, tostring(r.username):sub(1, 8), r.net or 0, r.hotels or 0), i == 1 and colors.lime or colors.white, colors.black)
        end
    elseif snap.auction then
        local a = snap.auction
        MonitorUI.centerAt(st, cx, cy, midW, "AUCTION: " .. tostring(a.name):sub(1, midW - 10), colors.black, colors.orange)
        MonitorUI.centerAt(st, cx, cy + 2, midW, string.format("HIGH BID: $%d (%s)", a.highBid or 0, tostring(a.highName):sub(1, 10)), colors.yellow, colors.black)
        local logs = snap.log or {}
        if logs[#logs] then MonitorUI.centerAt(st, cx, cy + 4, midW, logs[#logs]:sub(1, midW - 2), colors.lightGray, colors.black) end
    else
        MonitorUI.centerAt(st, cx, cy, midW, "CAVEOPOLY 32 #" .. tostring(snap.roomID) .. "  Pot $" .. tostring(snap.pot or 0), colors.lime, colors.black)
        MonitorUI.centerAt(st, cx, cy + 1, midW, "Dice: " .. dStr .. "   Phase: " .. tostring(snap.phase):upper(), colors.yellow, colors.black)
        if curP then
            MonitorUI.centerAt(st, cx, cy + 2, midW, "Turn: " .. tostring(curP.username):sub(1, 14), colors.white, colors.black)
        end
        for i = 1, math.min(4, #players) do
            local pl = players[i]
            if cy + 3 + i < oy + 8 * rowStep then
                local line = pl.bankrupt and ("X " .. tostring(pl.username):sub(1, 8) .. " OUT")
                    or string.format("%s%d %-8s $%-4d P%d H%d", (i == snap.turn) and ">" or " ", i, tostring(pl.username):sub(1, 8), pl.cash or 0, pl.props or 0, pl.hotels or 0)
                MonitorUI.centerAt(st, cx, cy + 3 + i, midW, line, pl.bankrupt and colors.red or ((i == snap.turn) and colors.lime or colors.lightGray), colors.black)
            end
        end
        local trCount = #(snap.trades or {})
        if trCount > 0 and cy + 8 < oy + 8 * rowStep then
            MonitorUI.centerAt(st, cx, cy + 8, midW, trCount .. " Active Trade(s)", colors.cyan, colors.black)
        end
    end

    local logs = snap.log or {}
    if logs[#logs] and h >= 13 then
        MonitorUI.centerAt(st, 1, h - 1, w, "> " .. tostring(logs[#logs]):sub(1, w - 3), colors.yellow, colors.black)
    end
    MonitorUI.btnRow(st, h, 1, {
        { bg = colors.cyan, fg = colors.black, l = "BOARDS", a = "opoly_switch" },
        { bg = colors.gray, fg = colors.white, l = "LOBBY", a = "nav_modes" },
    })
end

return CasinoGames

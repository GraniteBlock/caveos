-- cave/apps/blackjack.lua
-- Classic Blackjack (21) for CaveOS (26x20).
-- Plays server-authoritative CaveCoins when Hub Experimental Mode is unlocked,
-- or local Practice Chips when offline/locked. Supports Hit, Stand, Double Down.

local config = require("cave.shared.config")
local ClientNet = require("cave.chess.client_net")
local Storage = require("cave.shared.storage")
local Notify = require("cave.os.notify")

local BlackjackApp = {}

local STATS_PATH = "/cave_data/blackjack_stats.tbl"
local CHIPS_PATH = "/cave_data/casino_chips.tbl"
local BETS = { 5, 10, 25, 50, 100, 250 }

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function makeDeck()
    local suits = { "S", "H", "D", "C" }
    local ranks = { "A", "2", "3", "4", "5", "6", "7", "8", "9", "T", "J", "Q", "K" }
    local d = {}
    for _, s in ipairs(suits) do
        for _, r in ipairs(ranks) do
            d[#d + 1] = r .. s
        end
    end
    for i = #d, 2, -1 do
        local j = math.random(1, i)
        d[i], d[j] = d[j], d[i]
    end
    return d
end

local function handValue(hand)
    local total = 0
    local aces = 0
    for i = 1, #hand do
        local r = tostring(hand[i]):sub(1, 1)
        if r == "A" then total = total + 11; aces = aces + 1
        elseif r == "T" or r == "J" or r == "Q" or r == "K" then total = total + 10
        else total = total + (tonumber(r) or 0) end
    end
    while total > 21 and aces > 0 do total = total - 10; aces = aces - 1 end
    return total
end

local function drawCards(y, cards, highlightWin)
    local x = 2
    for i = 1, #cards do
        local code = tostring(cards[i])
        local isHidden = (code == "??")
        local r = code:sub(1, 1)
        local s = code:sub(2, 2)
        if r == "T" then r = "10" end
        local isRed = (s == "H" or s == "D")
        local bg = isHidden and colors.blue or (highlightWin and colors.yellow or colors.white)
        local fg = isHidden and colors.lightBlue or (isRed and colors.red or colors.black)
        local trim = (bg == colors.white) and colors.lightGray or colors.orange
        if isHidden then
            term.setBackgroundColor(colors.blue)
            term.setTextColor(colors.lightBlue)
            term.setCursorPos(x, y);     term.write("/#\\")
            term.setTextColor(colors.yellow)
            term.setCursorPos(x, y + 1); term.write("|*|")
            term.setTextColor(colors.lightBlue)
            term.setCursorPos(x, y + 2); term.write("\\#/")
        else
            term.setBackgroundColor(bg)
            term.setCursorPos(x, y)
            term.setTextColor(fg); term.write(r)
            if #r == 1 then term.setTextColor(trim); term.write(" .") else term.setTextColor(trim); term.write(" ") end
            term.setCursorPos(x, y + 1)
            term.setTextColor(trim); term.write("|")
            term.setTextColor(fg); term.write(s)
            term.setTextColor(trim); term.write("|")
            term.setCursorPos(x, y + 2)
            term.setTextColor(trim); term.write(". ")
            term.setTextColor(fg); term.write(s)
        end
        x = x + 4
        if x > 23 then break end
    end
end

local function waitReply(net, msgType, timeoutSec)
    local t = os.startTimer(timeoutSec or 3.5)
    while true do
        local ev, a, b = os.pullEvent()
        if ev == "timer" and a == t then return nil end
        if ev == "rednet_message" and a == net.serverID and type(b) == "table" and b.type == msgType then
            return b
        end
    end
end

function BlackjackApp.run(settings, theme)
    local stats = Storage.loadTable(STATS_PATH, { wins = 0, losses = 0, pushes = 0, bjs = 0 })
    local chipData = Storage.loadTable(CHIPS_PATH, { chips = 250, wins = 0, losses = 0 })
    local net = ClientNet.new()
    local useCoins = false
    local coinBal = 0

    if ClientNet.ensureModem() then
        local ok = ClientNet.connectAndJoin(net, settings.username, 2.5, settings.authToken)
        if ok then
            ClientNet.send(net, "coins_state_request", {})
            local r = waitReply(net, "coins_state", 2.5)
            if r and r.payload and type(r.payload.balance) == "number" then
                useCoins = true
                coinBal = math.floor(r.payload.balance)
            end
        end
    end

    local minBet = (config.casino and config.casino.minBet) or 1
    local maxBet = (config.casino and config.casino.maxBet) or 100000
    local betIdx = 2
    local bet = BETS[betIdx]
    local st = { active = false, player = {}, dealer = {}, playerVal = 0, dealerVal = 0, message = "Press Enter to Deal!" }
    local localDeck = {}
    local localHand = nil

    local function unit() return useCoins and "C$" or "CH" end
    local function getBal() return useCoins and coinBal or math.floor(chipData.chips) end

    local function askCustomBet()
        local w, h = term.getSize()
        local bal = getBal()
        local u = unit()
        local mMax = useCoins and maxBet or 1000000
        local cap = math.max(minBet, math.min(mMax, bal > 0 and bal or mMax))
        local status = ""
        while true do
            term.setBackgroundColor(colors.green); term.clear()
            writePad(1, " Custom Blackjack Bet", colors.black, colors.yellow)
            writePad(3, " Bal: " .. bal .. " " .. u, colors.lime, colors.green)
            writePad(4, " Range: " .. minBet .. ".." .. cap .. " " .. u, colors.white, colors.green)
            writePad(6, string.rep(" ", w), colors.white, colors.gray)
            writePad(8, " Type amount or 'max'", colors.white, colors.green)
            if status ~= "" then writePad(10, " " .. status, colors.red, colors.green) end
            writePad(h, " Enter=Set  Empty=Cancel", colors.white, colors.gray)
            Notify.setInputBusy(true)
            term.setCursorPos(2, 6)
            term.setTextColor(colors.white)
            term.setBackgroundColor(colors.gray)
            term.setCursorBlink(true)
            local raw = read(nil, nil, nil, tostring(bet))
            term.setCursorBlink(false)
            Notify.setInputBusy(false)
            if not raw then return end
            local clean = raw:gsub("^%s+", ""):gsub("%s+$", ""):lower()
            if clean == "" then return end
            if clean == "max" or clean == "all" or clean == "allin" then
                if bal < minBet then
                    status = "Not enough " .. u
                else
                    bet = math.min(mMax, math.floor(bal))
                    return
                end
            else
                local n = tonumber(clean)
                if not n or math.floor(n) ~= n then
                    status = "Enter a whole number"
                elseif n < minBet then
                    status = "Min bet is " .. minBet .. " " .. u
                elseif n > mMax then
                    status = "Max bet is " .. mMax .. " " .. u
                elseif bal <= 0 or n > bal then
                    status = "Not enough " .. u
                else
                    bet = n
                    return
                end
            end
        end
    end

    local function recordOutcome(outcome)
        if outcome == "blackjack" then stats.wins = stats.wins + 1; stats.bjs = stats.bjs + 1
        elseif outcome == "win" then stats.wins = stats.wins + 1
        elseif outcome == "push" then stats.pushes = stats.pushes + 1
        elseif outcome == "lose" or outcome == "bust" then stats.losses = stats.losses + 1 end
        Storage.saveTable(STATS_PATH, stats)
    end

    local function localFinish(outcome, mult, msgTxt)
        localHand.active = false
        local payout = math.floor(localHand.bet * mult)
        chipData.chips = chipData.chips + payout
        Storage.saveTable(CHIPS_PATH, chipData)
        recordOutcome(outcome)
        st = {
            active = false,
            bet = localHand.bet,
            player = localHand.player,
            dealer = localHand.dealer,
            playerVal = handValue(localHand.player),
            dealerVal = handValue(localHand.dealer),
            canDouble = false,
            outcome = outcome,
            message = msgTxt,
        }
    end

    local function sendAction(act)
        if useCoins then
            ClientNet.send(net, "blackjack_action", { action = act, bet = bet })
            local r = waitReply(net, "blackjack_state", 3.5)
            if r and r.payload then
                if r.payload.locked then
                    useCoins = false
                else
                    if type(r.payload.balance) == "number" then coinBal = math.floor(r.payload.balance) end
                    st = r.payload
                    if not st.active and st.outcome then recordOutcome(st.outcome) end
                    return
                end
            else
                st.message = "Hub timeout"
                return
            end
        end

        -- Local Practice Chips engine
        if act == "deal" then
            if chipData.chips < bet then
                st.message = "Not enough CH! [R] Refill"
                return
            end
            chipData.chips = chipData.chips - bet
            Storage.saveTable(CHIPS_PATH, chipData)
            localDeck = makeDeck()
            localHand = {
                active = true,
                bet = bet,
                doubled = false,
                player = { table.remove(localDeck), table.remove(localDeck) },
                dealer = { table.remove(localDeck), table.remove(localDeck) },
            }
            local pv = handValue(localHand.player)
            local dv = handValue(localHand.dealer)
            if pv == 21 and dv == 21 then localFinish("push", 1, "Push! Both 21")
            elseif pv == 21 then localFinish("blackjack", 2.5, "BLACKJACK! 3:2 Win")
            elseif dv == 21 then localFinish("lose", 0, "Dealer Blackjack!")
            else
                st = {
                    active = true,
                    bet = bet,
                    player = localHand.player,
                    dealer = { localHand.dealer[1], "??" },
                    playerVal = pv,
                    dealerVal = handValue({ localHand.dealer[1] }),
                    canDouble = true,
                    message = "Hit / Stand / Double",
                }
            end
        elseif act == "hit" and localHand and localHand.active then
            localHand.player[#localHand.player + 1] = table.remove(localDeck)
            local pv = handValue(localHand.player)
            if pv > 21 then localFinish("bust", 0, "Bust! Over 21")
            elseif pv == 21 then
                while handValue(localHand.dealer) < 17 do localHand.dealer[#localHand.dealer + 1] = table.remove(localDeck) end
                local dv = handValue(localHand.dealer)
                if dv > 21 or dv < 21 then localFinish("win", 2, "21! You Win!")
                else localFinish("push", 1, "Push at 21!") end
            else
                st.player = localHand.player; st.playerVal = pv; st.canDouble = false
            end
        elseif act == "stand" and localHand and localHand.active then
            while handValue(localHand.dealer) < 17 do localHand.dealer[#localHand.dealer + 1] = table.remove(localDeck) end
            local pv = handValue(localHand.player)
            local dv = handValue(localHand.dealer)
            if dv > 21 then localFinish("win", 2, "Dealer bust! Win!")
            elseif pv > dv then localFinish("win", 2, "Beat " .. dv .. "! Win!")
            elseif pv < dv then localFinish("lose", 0, "Dealer " .. dv .. " wins")
            else localFinish("push", 1, "Push!") end
        elseif act == "double" and localHand and localHand.active and #localHand.player == 2 and not localHand.doubled then
            if chipData.chips < localHand.bet then
                st.message = "Need " .. localHand.bet .. " CH"
                return
            end
            chipData.chips = chipData.chips - localHand.bet
            localHand.bet = localHand.bet * 2
            localHand.doubled = true
            Storage.saveTable(CHIPS_PATH, chipData)
            localHand.player[#localHand.player + 1] = table.remove(localDeck)
            local pv = handValue(localHand.player)
            if pv > 21 then localFinish("bust", 0, "Bust on Double!")
            else
                while handValue(localHand.dealer) < 17 do localHand.dealer[#localHand.dealer + 1] = table.remove(localDeck) end
                local dv = handValue(localHand.dealer)
                if dv > 21 then localFinish("win", 2, "Dealer bust! Win!")
                elseif pv > dv then localFinish("win", 2, "Beat " .. dv .. "! Win!")
                elseif pv < dv then localFinish("lose", 0, "Dealer " .. dv .. " wins")
                else localFinish("push", 1, "Push!") end
            end
        end
    end

    while true do
        local _, h = term.getSize()
        term.setBackgroundColor(colors.green); term.clear()
        writePad(1, " Blackjack  " .. getBal() .. unit(), colors.black, colors.yellow)
        writePad(2, string.format(" Bet:%d%s  W:%d L:%d BJ:%d", bet, unit(), stats.wins, stats.losses, stats.bjs), colors.white, colors.gray)

        writePad(4, " Dealer (" .. tostring(st.dealerVal or 0) .. "):", colors.white, colors.green)
        if st.dealer and #st.dealer > 0 then drawCards(5, st.dealer, false) end

        local isWin = (st.outcome == "win" or st.outcome == "blackjack")
        writePad(9, " You (" .. tostring(st.playerVal or 0) .. "):", isWin and colors.black or colors.yellow, isWin and colors.yellow or colors.green)
        if st.player and #st.player > 0 then drawCards(10, st.player, isWin) end

        local mBg = isWin and colors.yellow or ((st.outcome == "lose" or st.outcome == "bust") and colors.black or colors.green)
        local mFg = isWin and colors.black or ((st.outcome == "lose" or st.outcome == "bust") and colors.red or colors.yellow)
        writePad(14, " " .. tostring(st.message or ""), mFg, mBg)

        if st.active then
            writePad(16, " [H]Hit [S]Stand" .. (st.canDouble and " [D]2x" or ""), colors.black, colors.lime)
            writePad(h, " Play your hand   [Q]Exit", colors.white, colors.gray)
        else
            writePad(16, " [Ent]Deal [B]Bet [C]Cust", colors.black, colors.yellow)
            if not useCoins and chipData.chips < 10 then
                writePad(17, " [R] Free +100 Chips", colors.lime, colors.green)
            end
            writePad(h, " [B]Bet [C]Cust   [Q]Exit", colors.white, colors.gray)
        end
        Notify.drawBanner(term, theme)

        local ev, a, b, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "q" then
                if useCoins then ClientNet.disconnect(net) end
                return
            elseif st.active then
                if ch == "h" then sendAction("hit")
                elseif ch == "s" then sendAction("stand")
                elseif ch == "d" and st.canDouble then sendAction("double") end
            else
                if ch == "b" then betIdx = (betIdx % #BETS) + 1; bet = BETS[betIdx]
                elseif ch == "c" then askCustomBet()
                elseif ch == "r" and not useCoins and chipData.chips < 10 then
                    chipData.chips = chipData.chips + 100
                    Storage.saveTable(CHIPS_PATH, chipData)
                    st.message = "Refilled +100 CH!"
                end
            end
        elseif ev == "key" then
            if a == keys.escape then
                if useCoins then ClientNet.disconnect(net) end
                return
            elseif a == keys.enter and not st.active then
                sendAction("deal")
            end
        elseif ev == "mouse_click" then
            if c == 2 and not st.active then
                askCustomBet()
            elseif c == 16 then
                if st.active then
                    if b <= 7 then sendAction("hit")
                    elseif b <= 16 then sendAction("stand")
                    elseif st.canDouble then sendAction("double") end
                else
                    if b <= 10 then sendAction("deal")
                    elseif b <= 17 then betIdx = (betIdx % #BETS) + 1; bet = BETS[betIdx]
                    else askCustomBet() end
                end
            elseif c == 17 and not st.active and not useCoins and chipData.chips < 10 then
                chipData.chips = chipData.chips + 100; Storage.saveTable(CHIPS_PATH, chipData); st.message = "Refilled +100 CH!"
            elseif c == h then
                if not st.active and b <= 7 then
                    betIdx = (betIdx % #BETS) + 1; bet = BETS[betIdx]
                elseif not st.active and b <= 15 then
                    askCustomBet()
                elseif b >= 18 then
                    if useCoins then ClientNet.disconnect(net) end
                    return
                end
            end
        end
    end
end

return BlackjackApp

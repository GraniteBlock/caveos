-- cave/apps/casino.lua
-- CaveTable for CaveOS (26x20).
-- Plays with REAL CaveCoins (CC) when Hub Experimental Mode is unlocked,
-- or local Practice Chips (CH) automatically when offline or locked.
-- Games: Coin Flip, Dice & Hi-Lo, 3-Reel Slots, plus quick link to Blackjack.

local config = require("cave.shared.config")
local ClientNet = require("cave.chess.client_net")
local Storage = require("cave.shared.storage")
local Notify = require("cave.os.notify")

local CasinoApp = {}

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

local function loadChips()
    local d = Storage.loadTable(CHIPS_PATH, { chips = (config.casino and config.casino.defaultChips) or 250, wins = 0, losses = 0 })
    if type(d.chips) ~= "number" then d.chips = 250 end
    if type(d.wins) ~= "number" then d.wins = 0 end
    if type(d.losses) ~= "number" then d.losses = 0 end
    return d
end

local function saveChips(d)
    Storage.saveTable(CHIPS_PATH, d)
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

local function askCustomBet(currentBet, bal, unit, minBet, maxBet, theme)
    local w, h = term.getSize()
    local status = ""
    local cap = math.max(minBet, math.min(maxBet, bal > 0 and bal or maxBet))
    while true do
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Custom Bet", colors.black, colors.yellow)
        writePad(3, " Bal: " .. bal .. " " .. unit, colors.lime, theme.interface.background)
        writePad(4, " Range: " .. minBet .. ".." .. cap .. " " .. unit, theme.interface.muted, theme.interface.background)
        writePad(6, string.rep(" ", w), theme.interface.text, theme.interface.panel)
        writePad(8, " Type amount or 'max'", theme.interface.muted, theme.interface.background)
        if status ~= "" then
            writePad(10, " " .. status, colors.red, theme.interface.background)
        end
        writePad(h, " Enter=Set  Empty=Cancel", theme.interface.muted, theme.interface.panel)
        Notify.setInputBusy(true)
        term.setCursorPos(2, 6)
        term.setTextColor(theme.interface.text)
        term.setBackgroundColor(theme.interface.panel)
        term.setCursorBlink(true)
        local raw = read(nil, nil, nil, tostring(currentBet))
        term.setCursorBlink(false)
        Notify.setInputBusy(false)
        if not raw then return nil end
        local clean = raw:gsub("^%s+", ""):gsub("%s+$", ""):lower()
        if clean == "" then return nil end
        if clean == "max" or clean == "all" or clean == "allin" then
            if bal < minBet then
                status = "Not enough " .. unit
            else
                return math.min(maxBet, math.floor(bal))
            end
        else
            local n = tonumber(clean)
            if not n or math.floor(n) ~= n then
                status = "Enter a whole number"
            elseif n < minBet then
                status = "Min bet is " .. minBet .. " " .. unit
            elseif n > maxBet then
                status = "Max bet is " .. maxBet .. " " .. unit
            elseif bal > 0 and n > bal then
                status = "Only have " .. bal .. " " .. unit
            elseif bal <= 0 then
                status = "Not enough " .. unit
            else
                return n
            end
        end
    end
end

local function playCoinFlip(ctx, theme)
    local pick = "heads"
    local resultMsg = "Pick Heads or Tails"
    local landed = "?"
    while true do
        local _, h = term.getSize()
        local bal = ctx.getBalance()
        local unit = ctx.unit()
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Coin Flip  " .. bal .. unit, colors.black, colors.yellow)
        writePad(3, " Bet: " .. ctx.bet .. unit .. " (2x) [C]Edit", theme.interface.accent, theme.interface.background)

        writePad(6, "        +-------+", colors.yellow, theme.interface.background)
        writePad(7, "        |   " .. (landed == "heads" and "H" or (landed == "tails" and "T" or "?")) .. "   |", colors.yellow, theme.interface.background)
        writePad(8, "        +-------+", colors.yellow, theme.interface.background)

        writePad(11, "  [1] Heads " .. (pick == "heads" and "<--" or ""), pick == "heads" and colors.lime or theme.interface.text, theme.interface.background)
        writePad(12, "  [2] Tails " .. (pick == "tails" and "<--" or ""), pick == "tails" and colors.lime or theme.interface.text, theme.interface.background)
        writePad(14, "  [Enter] FLIP!", colors.black, colors.lime)
        writePad(16, "  " .. resultMsg, colors.yellow, theme.interface.background)
        writePad(h, " [B]Bet [C]Cust [Q]Back", theme.interface.text, theme.interface.panel)

        local ev, a, b, c = os.pullEvent()
        local doFlip = false
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "1" then pick = "heads"
            elseif ch == "2" then pick = "tails"
            elseif ch == "b" then ctx.cycleBet()
            elseif ch == "c" then ctx.customBet()
            elseif ch == "q" then return end
        elseif ev == "key" then
            if a == keys.enter or a == keys.space then doFlip = true
            elseif a == keys.escape then return end
        elseif ev == "mouse_click" then
            if c == 3 then ctx.customBet()
            elseif c == 11 then pick = "heads"
            elseif c == 12 then pick = "tails"
            elseif c == 14 then doFlip = true
            elseif c == h then
                if b <= 7 then ctx.cycleBet()
                elseif b <= 15 then ctx.customBet()
                elseif b >= 17 then return end
            end
        end
        if doFlip then
            if ctx.bet > ctx.getBalance() then
                resultMsg = "Not enough " .. unit
            else
                for i = 1, 5 do
                    landed = (i % 2 == 0) and "heads" or "tails"
                    writePad(7, "        |   " .. (landed == "heads" and "H" or "T") .. "   |", colors.orange, theme.interface.background)
                    os.sleep(0.06)
                end
                local res = ctx.placeBet({ game = "coinflip", bet = ctx.bet, pick = pick })
                if res then
                    landed = (res.detail and res.detail.landed) or landed
                    resultMsg = tostring(res.message or "")
                end
            end
        end
    end
end

local function playDice(ctx, theme)
    local mode = "high"
    local pickNum = 8
    local roll = "?"
    local resultMsg = "LOW 1-4 | HI 5-8 | EXACT"
    while true do
        local _, h = term.getSize()
        local bal = ctx.getBalance()
        local unit = ctx.unit()
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Dice Roll  " .. bal .. unit, colors.black, colors.cyan)
        writePad(3, " Bet: " .. ctx.bet .. " " .. unit .. " [C]Edit", theme.interface.accent, theme.interface.background)

        writePad(5, "         +-----+", colors.white, theme.interface.background)
        writePad(6, "         |  " .. tostring(roll) .. "  |", colors.white, theme.interface.background)
        writePad(7, "         +-----+", colors.white, theme.interface.background)

        writePad(9,  " [1] LOW 1-4 (2x)" .. (mode == "low" and " *" or ""), mode == "low" and colors.lime or theme.interface.text, theme.interface.background)
        writePad(10, " [2] HIGH 5-8 (2x)" .. (mode == "high" and " *" or ""), mode == "high" and colors.lime or theme.interface.text, theme.interface.background)
        writePad(11, " [3] EXACT #" .. pickNum .. " (5x)" .. (mode == "exact" and " *" or ""), mode == "exact" and colors.lime or theme.interface.text, theme.interface.background)
        writePad(12, "     [N] Change number", theme.interface.muted, theme.interface.background)
        writePad(14, "  [Enter] ROLL!", colors.black, colors.lime)
        writePad(16, "  " .. resultMsg, colors.yellow, theme.interface.background)
        writePad(h, " [B]Bet [C]Cust [Q]Back", theme.interface.text, theme.interface.panel)

        local ev, a, b, c = os.pullEvent()
        local doRoll = false
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "1" then mode = "low"
            elseif ch == "2" then mode = "high"
            elseif ch == "3" then mode = "exact"
            elseif ch == "n" then pickNum = (pickNum % 8) + 1; mode = "exact"
            elseif ch == "b" then ctx.cycleBet()
            elseif ch == "c" then ctx.customBet()
            elseif ch == "q" then return end
        elseif ev == "key" then
            if a == keys.enter or a == keys.space then doRoll = true
            elseif a == keys.escape then return end
        elseif ev == "mouse_click" then
            if c == 3 then ctx.customBet()
            elseif c == 9 then mode = "low"
            elseif c == 10 then mode = "high"
            elseif c == 11 then mode = "exact"
            elseif c == 12 then pickNum = (pickNum % 8) + 1; mode = "exact"
            elseif c == 14 then doRoll = true
            elseif c == h then
                if b <= 7 then ctx.cycleBet()
                elseif b <= 15 then ctx.customBet()
                elseif b >= 17 then return end
            end
        end
        if doRoll then
            if ctx.bet > ctx.getBalance() then
                resultMsg = "Not enough " .. unit
            else
                for _ = 1, 5 do
                    writePad(6, "         |  " .. tostring(math.random(1, 8)) .. "  |", colors.yellow, theme.interface.background)
                    os.sleep(0.06)
                end
                local res = ctx.placeBet({ game = "dice", bet = ctx.bet, mode = mode, pick = pickNum })
                if res then
                    roll = (res.detail and res.detail.roll) or roll
                    resultMsg = tostring(res.message or "")
                end
            end
        end
    end
end

local function playSlots(ctx, theme)
    local reels = { "7", "D", "7" }
    local resultMsg = "777=15x DDD=10x 3x=6x 2x"
    local syms = { "7", "D", "G", "C", "B", "L", "A", "K", "M", "P" }
    while true do
        local _, h = term.getSize()
        local bal = ctx.getBalance()
        local unit = ctx.unit()
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Lucky Slots " .. bal .. unit, colors.black, colors.magenta)
        writePad(3, " Bet: " .. ctx.bet .. " " .. unit .. " [C]Edit", theme.interface.accent, theme.interface.background)

        writePad(6, "   +---+ +---+ +---+", colors.yellow, theme.interface.background)
        writePad(7, "   | " .. reels[1] .. " | | " .. reels[2] .. " | | " .. reels[3] .. " |", colors.white, theme.interface.background)
        writePad(8, "   +---+ +---+ +---+", colors.yellow, theme.interface.background)

        writePad(10, " 777:15x DDD:10x 3x:6x", theme.interface.muted, theme.interface.background)
        writePad(11, " Any Pair: 2x", theme.interface.muted, theme.interface.background)
        writePad(13, "   [Enter] SPIN!", colors.black, colors.lime)
        writePad(16, " " .. resultMsg, colors.yellow, theme.interface.background)
        writePad(h, " [B]Bet [C]Cust [Q]Back", theme.interface.text, theme.interface.panel)

        local ev, a, b, c = os.pullEvent()
        local doSpin = false
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "b" then ctx.cycleBet()
            elseif ch == "c" then ctx.customBet()
            elseif ch == "q" then return end
        elseif ev == "key" then
            if a == keys.enter or a == keys.space then doSpin = true
            elseif a == keys.escape then return end
        elseif ev == "mouse_click" then
            if c == 3 then ctx.customBet()
            elseif c == 13 then doSpin = true
            elseif c == h then
                if b <= 7 then ctx.cycleBet()
                elseif b <= 15 then ctx.customBet()
                elseif b >= 17 then return end
            end
        end
        if doSpin then
            if ctx.bet > ctx.getBalance() then
                resultMsg = "Not enough " .. unit
            else
                for _ = 1, 6 do
                    local a1 = syms[math.random(1, #syms)]
                    local a2 = syms[math.random(1, #syms)]
                    local a3 = syms[math.random(1, #syms)]
                    writePad(7, "   | " .. a1 .. " | | " .. a2 .. " | | " .. a3 .. " |", colors.orange, theme.interface.background)
                    os.sleep(0.06)
                end
                local res = ctx.placeBet({ game = "slots", bet = ctx.bet })
                if res then
                    if res.detail and res.detail.reels then reels = res.detail.reels end
                    resultMsg = tostring(res.message or "")
                end
            end
        end
    end
end

function CasinoApp.run(settings, theme)
    local chipData = loadChips()
    local net = ClientNet.new()
    local useCoins = false
    local coinBal = 0

    -- Try Hub for real CaveCoins if Experimental Mode is unlocked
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
    local ctx = {
        bet = BETS[betIdx],
        unit = function() return useCoins and "C$" or "CH" end,
        getBalance = function() return useCoins and coinBal or math.floor(chipData.chips) end,
    }
    ctx.cycleBet = function()
        betIdx = (betIdx % #BETS) + 1
        ctx.bet = BETS[betIdx]
    end
    ctx.customBet = function()
        local chosen = askCustomBet(ctx.bet, ctx.getBalance(), ctx.unit(), minBet, useCoins and maxBet or 1000000, theme)
        if chosen then
            ctx.bet = chosen
        end
    end

    ctx.placeBet = function(req)
        local bet = math.floor(tonumber(req.bet) or 0)
        if bet < minBet then
            return { message = "Min bet is " .. minBet .. " " .. ctx.unit() }
        end
        if useCoins then
            ClientNet.send(net, "casino_bet_request", req)
            local r = waitReply(net, "casino_bet_result", 3.5)
            if r and r.payload then
                if r.payload.locked then
                    useCoins = false
                elseif type(r.payload.balance) == "number" then
                    coinBal = math.floor(r.payload.balance)
                    return r.payload
                end
            else
                return { message = "Hub timeout" }
            end
        end
        -- Local Practice Chips fallback
        if bet > chipData.chips then
            return { message = "Need " .. bet .. " CH" }
        end
        local game = req.game
        local mult = 0
        local detail = {}
        local msg = "No luck"
        if game == "coinflip" then
            local landed = (math.random(1, 2) == 1) and "heads" or "tails"
            detail.landed = landed
            if landed == req.pick then mult = 2; msg = landed:upper() .. "! +" .. bet .. " CH"
            else msg = landed:upper() .. "! -" .. bet .. " CH" end
        elseif game == "dice" then
            local roll = math.random(1, 8)
            detail.roll = roll
            if req.mode == "low" and roll <= 4 then mult = 2; msg = "Roll " .. roll .. " +" .. bet .. " CH"
            elseif req.mode == "high" and roll >= 5 then mult = 2; msg = "Roll " .. roll .. " +" .. bet .. " CH"
            elseif req.mode == "exact" and req.pick == roll then mult = 5; msg = "EXACT " .. roll .. "! +" .. (bet * 4) .. " CH"
            else msg = "Roll " .. roll .. " -" .. bet .. " CH" end
        elseif game == "slots" then
            local reel = {
                "7", "D",
                "G", "G", "C", "C",
                "B", "B", "B", "L", "L", "L", "A", "A", "A",
                "K", "K", "K", "K", "M", "M", "M", "M", "P", "P", "P", "P",
            }
            local r1 = reel[math.random(1, #reel)]
            local r2 = reel[math.random(1, #reel)]
            local r3 = reel[math.random(1, #reel)]
            detail.reels = { r1, r2, r3 }
            if r1 == "7" and r2 == "7" and r3 == "7" then mult = 15; msg = "JACKPOT! +" .. (bet * 14) .. " CH"
            elseif r1 == "D" and r2 == "D" and r3 == "D" then mult = 10; msg = "DIAMONDS! +" .. (bet * 9) .. " CH"
            elseif r1 == r2 and r2 == r3 then mult = 6; msg = "TRIPLE " .. r1 .. "! +" .. (bet * 5) .. " CH"
            elseif r1 == r2 or r2 == r3 or r1 == r3 then mult = 2; msg = "PAIR! +" .. bet .. " CH"
            else msg = r1 .. " " .. r2 .. " " .. r3 .. " No match" end
        end
        local delta = math.floor(bet * mult) - bet
        chipData.chips = math.max(0, chipData.chips + delta)
        if delta > 0 then chipData.wins = chipData.wins + 1 else chipData.losses = chipData.losses + 1 end
        saveChips(chipData)
        return { detail = detail, message = msg, delta = delta }
    end

    local status = ""
    while true do
        local _, h = term.getSize()
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " CaveTable", colors.black, colors.yellow)
        local modeLbl = useCoins and "REAL CaveCoins" or "Practice Chips"
        writePad(2, " Mode: " .. modeLbl, useCoins and colors.lime or colors.lightBlue, theme.interface.background)
        writePad(3, " Bal: " .. ctx.getBalance() .. " " .. ctx.unit() .. " | Bet:" .. ctx.bet, colors.yellow, theme.interface.background)

        writePad(5,  " [1] Coin Flip   (2x)", theme.interface.text, theme.interface.background)
        writePad(7,  " [2] Dice Hi-Lo  (2x/5x)", theme.interface.text, theme.interface.background)
        writePad(9,  " [3] Lucky Slots (15x!)", theme.interface.text, theme.interface.background)
        writePad(11, " [4] Blackjack   (3:2)", theme.interface.accent, theme.interface.background)
        writePad(12, " [5] Poker      (Multi)", colors.lime, theme.interface.background)
        writePad(13, " [6] Dice & Family >", colors.cyan, theme.interface.background)
        writePad(15, " [B] Bet:" .. ctx.bet .. "  [C] Custom", theme.interface.muted, theme.interface.background)
        if not useCoins and chipData.chips < 10 then
            writePad(17, " [R] Free +100 Chips!", colors.lime, theme.interface.background)
        end
        if status ~= "" then writePad(h - 1, " " .. status, colors.lime, theme.interface.background) end
        writePad(h, " [B]Bet [C]Cust [Q]Exit", theme.interface.text, theme.interface.panel)
        Notify.drawBanner(term, theme)

        local ev, a, b, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "1" then playCoinFlip(ctx, theme)
            elseif ch == "2" then playDice(ctx, theme)
            elseif ch == "3" then playSlots(ctx, theme)
            elseif ch == "4" then
                if useCoins then ClientNet.disconnect(net) end
                local okB, BjApp = pcall(require, "cave.apps.blackjack")
                if okB and BjApp then BjApp.run(settings, theme) end
                return
            elseif ch == "5" then
                if useCoins then ClientNet.disconnect(net) end
                local okP, PokerApp = pcall(require, "cave.apps.poker")
                if okP and PokerApp then PokerApp.run(settings, theme) end
                return
            elseif ch == "6" then
                local okD, DiceApp = pcall(require, "cave.apps.casino_dice")
                if okD and DiceApp then DiceApp.run(ctx, theme, chipData, saveChips) end
            elseif ch == "b" then ctx.cycleBet()
            elseif ch == "c" then ctx.customBet()
            elseif ch == "r" and not useCoins and chipData.chips < 10 then
                chipData.chips = chipData.chips + 100
                saveChips(chipData)
                status = "Refilled +100 CH!"
            elseif ch == "q" then
                if useCoins then ClientNet.disconnect(net) end
                return
            end
        elseif ev == "key" and a == keys.escape then
            if useCoins then ClientNet.disconnect(net) end
            return
        elseif ev == "mouse_click" then
            if c == 3 then ctx.customBet()
            elseif c == 5 then playCoinFlip(ctx, theme)
            elseif c == 7 then playDice(ctx, theme)
            elseif c == 9 then playSlots(ctx, theme)
            elseif c == 11 then
                if useCoins then ClientNet.disconnect(net) end
                local okB, BjApp = pcall(require, "cave.apps.blackjack")
                if okB and BjApp then BjApp.run(settings, theme) end
                return
            elseif c == 12 then
                if useCoins then ClientNet.disconnect(net) end
                local okP, PokerApp = pcall(require, "cave.apps.poker")
                if okP and PokerApp then PokerApp.run(settings, theme) end
                return
            elseif c == 13 then
                local okD, DiceApp = pcall(require, "cave.apps.casino_dice")
                if okD and DiceApp then DiceApp.run(ctx, theme, chipData, saveChips) end
            elseif c == 15 then
                if b <= 13 then ctx.cycleBet() else ctx.customBet() end
            elseif c == 17 and not useCoins and chipData.chips < 10 then
                chipData.chips = chipData.chips + 100; saveChips(chipData); status = "Refilled +100 CH!"
            elseif c == h then
                if b <= 7 then ctx.cycleBet()
                elseif b <= 15 then ctx.customBet()
                elseif b >= 17 then
                    if useCoins then ClientNet.disconnect(net) end
                    return
                end
            end
        end
    end
end

return CasinoApp

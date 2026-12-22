-- cave/apps/casino_dice.lua
-- Mobile 26x20 Dice & Family Tabletop Arcade for CaveOS Phones.
-- Craps & Chuck-a-Luck support CaveCoins (CC) or Practice Chips (CH).
-- Farkle & Mini-Yacht use Practice Chips (CH). Shut the Box & Pig Dice are free family fun!

local CasinoDiceApp = {}

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    if fg then term.setTextColor(fg) end
    if bg then term.setBackgroundColor(bg) end
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function scoreFarkleSet(diceList)
    if #diceList == 0 then return 0, false end
    local counts = { 0, 0, 0, 0, 0, 0 }
    for _, v in ipairs(diceList) do counts[v] = (counts[v] or 0) + 1 end
    local nonZero, pairsCnt = 0, 0
    for f = 1, 6 do
        if counts[f] > 0 then nonZero = nonZero + 1 end
        if counts[f] == 2 then pairsCnt = pairsCnt + 1 end
    end
    if #diceList == 6 and (nonZero == 6 or pairsCnt == 3) then return 1500, true end
    local score, used = 0, 0
    for f = 1, 6 do
        local c = counts[f]
        if c >= 3 then
            local base = (f == 1) and 1000 or (f * 100)
            local mult = (c == 3) and 1 or ((c == 4) and 2 or ((c == 5) and 4 or 8))
            score = score + base * mult; used = used + c
        else
            if f == 1 then score = score + c * 100; used = used + c
            elseif f == 5 then score = score + c * 50; used = used + c end
        end
    end
    return score, (score > 0 and used == #diceList)
end

local YACHT_CATS = {
    { id = "k3", name = "3-Kind" }, { id = "k4", name = "4-Kind" },
    { id = "fh", name = "FullHs(25)" }, { id = "ss", name = "SmStr(30)" },
    { id = "ls", name = "LgStr(40)" }, { id = "ya", name = "YACHT(50)" },
    { id = "ch", name = "Chance" },
}

local function scoreYachtCat(dice, catId)
    local cnt, sum = { 0, 0, 0, 0, 0, 0 }, 0
    for _, v in ipairs(dice) do cnt[v] = (cnt[v] or 0) + 1; sum = sum + v end
    local maxC, has2, has3 = 0, false, false
    for f = 1, 6 do
        if cnt[f] > maxC then maxC = cnt[f] end
        if cnt[f] == 2 then has2 = true elseif cnt[f] == 3 then has3 = true end
    end
    if catId == "k3" then return (maxC >= 3) and sum or 0
    elseif catId == "k4" then return (maxC >= 4) and sum or 0
    elseif catId == "fh" then return ((has3 and has2) or maxC == 5) and 25 or 0
    elseif catId == "ss" then
        local c1 = cnt[1]>0 and cnt[2]>0 and cnt[3]>0 and cnt[4]>0
        local c2 = cnt[2]>0 and cnt[3]>0 and cnt[4]>0 and cnt[5]>0
        local c3 = cnt[3]>0 and cnt[4]>0 and cnt[5]>0 and cnt[6]>0
        return (c1 or c2 or c3) and 30 or 0
    elseif catId == "ls" then
        local c1 = cnt[1]==1 and cnt[2]==1 and cnt[3]==1 and cnt[4]==1 and cnt[5]==1
        local c2 = cnt[2]==1 and cnt[3]==1 and cnt[4]==1 and cnt[5]==1 and cnt[6]==1
        return (c1 or c2) and 40 or 0
    elseif catId == "ya" then return (maxC == 5) and 50 or 0
    else return sum end
end

local function hasShutBoxMove(open, sum)
    local function dfs(idx, rem)
        if rem == 0 then return true end
        if rem < 0 or idx > 9 then return false end
        if open[idx] and dfs(idx + 1, rem - idx) then return true end
        return dfs(idx + 1, rem)
    end
    return dfs(1, sum)
end

local function playCraps(ctx, theme, chipData, saveChips)
    local mode = "pass"
    local d1, d2 = "?", "?"
    local msg = "Pick bet mode & Roll 2d6"
    local modes = {
        { id = "pass", lbl = "[1] PASS LINE (2x)" },
        { id = "dont_pass", lbl = "[2] DONT PASS (2x)" },
        { id = "field", lbl = "[3] FIELD (2/3x)" },
        { id = "seven", lbl = "[4] ANY 7 (5x)" },
        { id = "any_craps", lbl = "[5] CRAPS 2/3/12 (8x)" },
        { id = "doubles", lbl = "[6] DOUBLES (6x)" },
    }
    while true do
        local _, h = term.getSize()
        local bal, unit = ctx.getBalance(), ctx.unit()
        term.setBackgroundColor(colors.green); term.clear()
        writePad(1, " Craps 2d6   " .. bal .. unit, colors.black, colors.orange)
        writePad(3, " Bet:" .. ctx.bet .. unit .. "  [C]Edit", colors.yellow, colors.green)
        writePad(5, string.format("     [%s]   [%s]", tostring(d1), tostring(d2)), colors.white, colors.green)
        for i, m in ipairs(modes) do
            local sel = (mode == m.id)
            writePad(6 + i, " " .. m.lbl .. (sel and " *" or ""), sel and colors.black or colors.white, sel and colors.yellow or colors.green)
        end
        writePad(14, "  [Enter] ROLL 2d6!", colors.black, colors.lime)
        writePad(16, " " .. msg, colors.yellow, colors.black)
        writePad(h, " [B]Bet [C]Cust [Q]Back", colors.white, colors.gray)

        local ev, a, b, c = os.pullEvent()
        local doRoll = false
        if ev == "char" then
            local ch = tostring(a):lower()
            local n = tonumber(ch)
            if n and modes[n] then mode = modes[n].id
            elseif ch == "b" then ctx.cycleBet()
            elseif ch == "c" then ctx.customBet()
            elseif ch == "q" then return end
        elseif ev == "key" then
            if a == keys.enter or a == keys.space then doRoll = true elseif a == keys.escape then return end
        elseif ev == "mouse_click" then
            if c >= 7 and c <= 12 then mode = modes[c - 6].id
            elseif c == 3 then ctx.customBet()
            elseif c == 14 then doRoll = true
            elseif c == h then
                if b <= 7 then ctx.cycleBet() elseif b <= 15 then ctx.customBet() elseif b >= 17 then return end
            end
        end
        if doRoll then
            if ctx.bet > ctx.getBalance() then msg = "Need " .. ctx.bet .. " " .. unit
            elseif unit == "CC" or unit == "C$" then
                local res = ctx.placeBet({ game = "craps", bet = ctx.bet, mode = mode })
                if res then d1 = (res.detail and res.detail.d1) or d1; d2 = (res.detail and res.detail.d2) or d2; msg = tostring(res.message or "") end
            else
                local bet = ctx.bet; chipData.chips = chipData.chips - bet
                local r1, r2 = math.random(1, 6), math.random(1, 6); local sum = r1 + r2; local mult = 0
                if mode == "pass" then
                    if sum == 7 or sum == 11 then mult = 2
                    elseif sum ~= 2 and sum ~= 3 and sum ~= 12 then
                        local pt = sum; for _ = 1, 30 do local x, y = math.random(1, 6), math.random(1, 6); r1, r2, sum = x, y, x + y; if sum == pt then mult = 2; break elseif sum == 7 then break end end
                    end
                elseif mode == "dont_pass" then
                    if sum == 2 or sum == 3 then mult = 2 elseif sum == 12 then mult = 1
                    elseif sum ~= 7 and sum ~= 11 then
                        local pt = sum; for _ = 1, 30 do local x, y = math.random(1, 6), math.random(1, 6); r1, r2, sum = x, y, x + y; if sum == 7 then mult = 2; break elseif sum == pt then break end end
                    end
                elseif mode == "field" then mult = (sum == 2 or sum == 12) and 3 or ((sum == 3 or sum == 4 or sum == 9 or sum == 10 or sum == 11) and 2 or 0)
                elseif mode == "seven" then mult = (sum == 7) and 5 or 0
                elseif mode == "any_craps" then mult = (sum == 2 or sum == 3 or sum == 12) and 8 or 0
                elseif mode == "doubles" then mult = (r1 == r2) and 6 or 0 end
                d1, d2 = r1, r2
                local pay = math.floor(bet * mult); chipData.chips = chipData.chips + pay; saveChips(chipData)
                msg = (pay > bet) and (r1 .. "+" .. r2 .. "=" .. sum .. " +" .. (pay - bet) .. "CH") or (r1 .. "+" .. r2 .. "=" .. sum .. " Lost")
            end
        end
    end
end

local function playChuck(ctx, theme, chipData, saveChips)
    local mode, pick = "num", 6
    local dice = { "?", "?", "?" }
    local msg = "Pick 1-6 or LOW/HIGH/TRIPLE"
    while true do
        local _, h = term.getSize()
        local bal, unit = ctx.getBalance(), ctx.unit()
        term.setBackgroundColor(colors.green); term.clear()
        writePad(1, " Chuck-a-Luck " .. bal .. unit, colors.black, colors.brown)
        writePad(3, " Bet:" .. ctx.bet .. unit .. "  [C]Edit", colors.yellow, colors.green)
        writePad(5, string.format("   [%s]   [%s]   [%s]", tostring(dice[1]), tostring(dice[2]), tostring(dice[3])), colors.white, colors.green)
        writePad(7, " [1..6] Num:#" .. pick .. (mode == "num" and " *" or ""), mode == "num" and colors.black or colors.white, mode == "num" and colors.yellow or colors.green)
        writePad(9, " [L] LOW<=10 (2x)" .. (mode == "low" and " *" or ""), mode == "low" and colors.black or colors.white, mode == "low" and colors.yellow or colors.green)
        writePad(10, " [H] HIGH>=11(2x)" .. (mode == "high" and " *" or ""), mode == "high" and colors.black or colors.white, mode == "high" and colors.yellow or colors.green)
        writePad(11, " [T] TRIPLE (20x)" .. (mode == "triple" and " *" or ""), mode == "triple" and colors.black or colors.white, mode == "triple" and colors.yellow or colors.green)
        writePad(14, "  [Enter] ROLL CAGE!", colors.black, colors.lime)
        writePad(16, " " .. msg, colors.yellow, colors.black)
        writePad(h, " [B]Bet [C]Cust [Q]Back", colors.white, colors.gray)

        local ev, a, b, c = os.pullEvent()
        local doRoll = false
        if ev == "char" then
            local ch = tostring(a):lower()
            local n = tonumber(ch)
            if n and n >= 1 and n <= 6 then mode = "num"; pick = n
            elseif ch == "l" then mode = "low" elseif ch == "h" then mode = "high" elseif ch == "t" then mode = "triple"
            elseif ch == "b" then ctx.cycleBet() elseif ch == "c" then ctx.customBet() elseif ch == "q" then return end
        elseif ev == "key" then
            if a == keys.enter or a == keys.space then doRoll = true elseif a == keys.escape then return end
        elseif ev == "mouse_click" then
            if c == 3 then ctx.customBet()
            elseif c == 7 then mode = "num"; pick = (pick % 6) + 1
            elseif c == 9 then mode = "low" elseif c == 10 then mode = "high" elseif c == 11 then mode = "triple"
            elseif c == 14 then doRoll = true
            elseif c == h then if b <= 7 then ctx.cycleBet() elseif b <= 15 then ctx.customBet() elseif b >= 17 then return end end
        end
        if doRoll then
            if ctx.bet > ctx.getBalance() then msg = "Need " .. ctx.bet .. " " .. unit
            elseif unit == "CC" or unit == "C$" then
                local res = ctx.placeBet({ game = "chuck", bet = ctx.bet, mode = mode, pick = pick })
                if res then dice = (res.detail and res.detail.dice) or dice; msg = tostring(res.message or "") end
            else
                local bet = ctx.bet; chipData.chips = chipData.chips - bet
                local d1, d2, d3 = math.random(1, 6), math.random(1, 6), math.random(1, 6); dice = { d1, d2, d3 }
                local trp = (d1 == d2 and d2 == d3); local sum = d1 + d2 + d3; local mult = 0
                if mode == "num" then local hits = (d1==pick and 1 or 0)+(d2==pick and 1 or 0)+(d3==pick and 1 or 0); mult = (hits==3 and 6) or (hits==2 and 3) or (hits==1 and 2) or 0
                elseif mode == "triple" then mult = trp and 20 or 0
                elseif mode == "low" then mult = (not trp and sum <= 10) and 2 or 0
                elseif mode == "high" then mult = (not trp and sum >= 11) and 2 or 0 end
                local pay = math.floor(bet * mult); chipData.chips = chipData.chips + pay; saveChips(chipData)
                msg = (pay > bet) and (d1.."-"..d2.."-"..d3.." WIN +"..(pay-bet).."CH") or (d1.."-"..d2.."-"..d3.." Lost")
            end
        end
    end
end

local function playFarkle(ctx, chipData, saveChips)
    local active, turn, bank, turnPts = false, 1, 0, 0
    local dice, held, locked = { 1, 5, 2, 3, 4, 6 }, {}, {}
    local msg = "1500+=2x 2500+=3x (CH)"
    local function rollFree()
        local avail = {}
        for i = 1, 6 do if not locked[i] then dice[i] = math.random(1, 6); held[i] = false; avail[#avail + 1] = dice[i] end end
        if scoreFarkleSet(avail) == 0 then
            turnPts = 0; locked = {}; held = {}; turn = turn + 1
            if turn > 5 then
                active = false
                local m = (bank >= 3500 and 5) or (bank >= 2500 and 3) or (bank >= 1500 and 2) or 0
                local pay = ctx.bet * m; chipData.chips = chipData.chips + pay; saveChips(chipData)
                msg = (pay > 0) and ("DONE " .. bank .. "! +" .. pay .. "CH") or ("FARKLED END! " .. bank)
            else
                msg = "FARKLE! Turn " .. turn; rollFree()
            end
        else msg = "Toggle [1-6], Roll or Bank" end
    end
    while true do
        local _, h = term.getSize()
        term.setBackgroundColor(colors.green); term.clear()
        writePad(1, " Farkle 6d6  " .. math.floor(chipData.chips) .. "CH", colors.black, colors.cyan)
        writePad(3, string.format(" T:%d/5 Bank:%d Hand:+%d", turn, bank, turnPts), colors.yellow, colors.green)
        for i = 1, 6 do
            local tag = locked[i] and "LOCK" or (held[i] and "HOLD" or "    ")
            local bg = locked[i] and colors.lime or (held[i] and colors.yellow or colors.green)
            local fg = (locked[i] or held[i]) and colors.black or colors.white
            writePad(4 + i, string.format(" [%d] Die=%d  %s", i, dice[i], tag), fg, bg)
        end
        local sel = {}; for i = 1, 6 do if held[i] and not locked[i] then sel[#sel + 1] = dice[i] end end
        local selPts, selOk = scoreFarkleSet(sel)
        writePad(12, " Selected: +" .. selPts .. (selOk and " OK" or ""), selOk and colors.lime or colors.lightGray, colors.green)
        if active then
            writePad(14, " [R]ROLL REST  [K]BANK!", colors.black, colors.lime)
        else
            writePad(14, " [Ent] START (" .. ctx.bet .. " CH)", colors.black, colors.lime)
        end
        writePad(16, " " .. msg, colors.yellow, colors.black)
        writePad(h, active and " [1-6]Hold [Q]Back" or " [B]Bet [Q]Back", colors.white, colors.gray)
        local ev, a, b, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower(); local n = tonumber(ch)
            if ch == "q" then return
            elseif not active and ch == "b" then ctx.cycleBet()
            elseif active and n and n >= 1 and n <= 6 and not locked[n] then held[n] = not held[n]
            elseif active and ch == "r" and selOk and selPts > 0 then
                turnPts = turnPts + selPts
                local allL = true; for i = 1, 6 do if held[i] then locked[i] = true; held[i] = false end; if not locked[i] then allL = false end end
                if allL then locked = {} end
                rollFree()
            elseif active and ch == "k" and (turnPts + (selOk and selPts or 0)) > 0 then
                local add = turnPts + (selOk and selPts or 0); bank = bank + add; turnPts = 0; locked = {}; held = {}; turn = turn + 1
                if turn > 5 then
                    active = false; local m = (bank >= 3500 and 5) or (bank >= 2500 and 3) or (bank >= 1500 and 2) or 0
                    local pay = ctx.bet * m; chipData.chips = chipData.chips + pay; saveChips(chipData)
                    msg = (pay > 0) and ("BANKED " .. bank .. "! +" .. pay .. "CH") or ("End " .. bank .. " (<1500)")
                else rollFree(); msg = "Banked +" .. add end
            end
        elseif ev == "key" then
            if a == keys.escape then return
            elseif a == keys.enter and not active then
                if chipData.chips < ctx.bet then msg = "Need " .. ctx.bet .. " CH"
                else chipData.chips = chipData.chips - ctx.bet; saveChips(chipData); active = true; turn = 1; bank = 0; turnPts = 0; locked = {}; rollFree() end
            end
        elseif ev == "mouse_click" then
            if c >= 5 and c <= 10 and active and not locked[c - 4] then held[c - 4] = not held[c - 4]
            elseif c == 14 then
                if not active then
                    if chipData.chips < ctx.bet then msg = "Need " .. ctx.bet .. " CH"
                    else chipData.chips = chipData.chips - ctx.bet; saveChips(chipData); active = true; turn = 1; bank = 0; turnPts = 0; locked = {}; rollFree() end
                elseif b <= 13 and selOk and selPts > 0 then
                    turnPts = turnPts + selPts
                    local allL = true; for i = 1, 6 do if held[i] then locked[i] = true; held[i] = false end; if not locked[i] then allL = false end end
                    if allL then locked = {} end
                    rollFree()
                elseif b > 13 and (turnPts + (selOk and selPts or 0)) > 0 then
                    local add = turnPts + (selOk and selPts or 0); bank = bank + add; turnPts = 0; locked = {}; held = {}; turn = turn + 1
                    if turn > 5 then
                        active = false; local m = (bank >= 3500 and 5) or (bank >= 2500 and 3) or (bank >= 1500 and 2) or 0
                        local pay = ctx.bet * m; chipData.chips = chipData.chips + pay; saveChips(chipData)
                        msg = (pay > 0) and ("BANKED " .. bank .. "! +" .. pay .. "CH") or ("End " .. bank .. " (<1500)")
                    else rollFree(); msg = "Banked +" .. add end
                end
            elseif c == h then if b >= 18 then return elseif not active and b <= 8 then ctx.cycleBet() end end
        end
    end
end

local function playYacht(ctx, chipData, saveChips)
    local active, rollsLeft, dice, held, scores = false, 2, { 1, 2, 3, 4, 5 }, {}, {}
    local msg = "120+=2x 165+=3x (CH)"
    local function pickCat(id)
        if not active or scores[id] then return end
        scores[id] = scoreYachtCat(dice, id)
        local cnt, tot = 0, 0; for _, v in pairs(scores) do cnt = cnt + 1; tot = tot + v end
        if cnt >= #YACHT_CATS then
            active = false
            local m = (tot >= 210 and 6) or (tot >= 165 and 3) or (tot >= 120 and 2) or 0
            local pay = ctx.bet * m; chipData.chips = chipData.chips + pay; saveChips(chipData)
            msg = (pay > 0) and ("YACHT " .. tot .. "! +" .. pay .. "CH") or ("Total " .. tot .. " (<120)")
        else held = {}; rollsLeft = 2; for i = 1, 5 do dice[i] = math.random(1, 6) end; msg = "Scored " .. scores[id] .. "! Next" end
    end
    while true do
        local _, h = term.getSize()
        local tot = 0; for _, v in pairs(scores) do tot = tot + v end
        term.setBackgroundColor(colors.green); term.clear()
        writePad(1, " Mini-Yacht " .. math.floor(chipData.chips) .. "CH", colors.black, colors.lightBlue)
        writePad(3, " Total:" .. tot .. " | Rolls:" .. rollsLeft, colors.yellow, colors.green)
        local dStr = " "
        for i = 1, 5 do dStr = dStr .. (held[i] and ("*" .. dice[i] .. "* ") or ("[" .. dice[i] .. "] ")) end
        writePad(5, dStr, colors.white, colors.black)
        writePad(6, " Tap/1-5 Hold Dice", colors.lightGray, colors.green)
        for i, cat in ipairs(YACHT_CATS) do
            local done = scores[cat.id]
            local lbl = done and (cat.name .. ": " .. done) or ("[" .. string.char(96 + i) .. "]" .. cat.name .. " (" .. scoreYachtCat(dice, cat.id) .. ")")
            writePad(7 + i, " " .. lbl, done and colors.lightGray or colors.black, done and colors.gray or colors.cyan)
        end
        writePad(16, active and (" [R] ROLL UNHELD (" .. rollsLeft .. ")") or (" [Ent] START (" .. ctx.bet .. "CH)"), colors.black, colors.lime)
        writePad(18, " " .. msg, colors.yellow, colors.black)
        writePad(h, active and " [1-5]Hold [Q]Back" or " [B]Bet [Q]Back", colors.white, colors.gray)
        local ev, a, b, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower(); local n = tonumber(ch)
            if ch == "q" then return
            elseif not active and ch == "b" then ctx.cycleBet()
            elseif active and n and n >= 1 and n <= 5 then held[n] = not held[n]
            elseif active and ch == "r" and rollsLeft > 0 then
                for i = 1, 5 do if not held[i] then dice[i] = math.random(1, 6) end end; rollsLeft = rollsLeft - 1
            elseif active and ch >= "a" and ch <= "g" then pickCat(YACHT_CATS[string.byte(ch) - 96].id) end
        elseif ev == "key" then
            if a == keys.escape then return
            elseif a == keys.enter and not active then
                if chipData.chips < ctx.bet then msg = "Need " .. ctx.bet .. " CH"
                else chipData.chips = chipData.chips - ctx.bet; saveChips(chipData); active = true; scores = {}; held = {}; rollsLeft = 2; for i = 1, 5 do dice[i] = math.random(1, 6) end; msg = "Hold dice or score!" end
            end
        elseif ev == "mouse_click" then
            if c == 5 and active then local di = math.min(5, math.max(1, math.floor((b - 1) / 4) + 1)); held[di] = not held[di]
            elseif c >= 8 and c <= 14 and active then pickCat(YACHT_CATS[c - 7].id)
            elseif c == 16 then
                if not active then
                    if chipData.chips < ctx.bet then msg = "Need " .. ctx.bet .. " CH"
                    else chipData.chips = chipData.chips - ctx.bet; saveChips(chipData); active = true; scores = {}; held = {}; rollsLeft = 2; for i = 1, 5 do dice[i] = math.random(1, 6) end; msg = "Hold dice or score!" end
                elseif rollsLeft > 0 then for i = 1, 5 do if not held[i] then dice[i] = math.random(1, 6) end end; rollsLeft = rollsLeft - 1 end
            elseif c == h then if b >= 18 then return elseif not active and b <= 8 then ctx.cycleBet() end end
        end
    end
end

local function playShutBox()
    local players, pScores, turnIdx = 1, { nil, nil }, 1
    local open = { true, true, true, true, true, true, true, true, true }
    local picked, d1, d2, rolled, msg = {}, 0, 0, false, "Tap ROLL [R] to start!"
    while true do
        local _, h = term.getSize()
        term.setBackgroundColor(colors.brown); term.clear()
        writePad(1, " Shut the Box (" .. players .. "P)", colors.black, colors.orange)
        local pSum = 0; for i = 1, 9 do if picked[i] then pSum = pSum + i end end
        writePad(3, " P1:" .. tostring(pScores[1] or "-") .. (players == 2 and (" P2:" .. tostring(pScores[2] or "-")) or "") .. " [M]1P/2P", colors.yellow, colors.brown)
        for i = 1, 9 do
            local act = open[i]
            local bg = not act and colors.black or (picked[i] and colors.yellow or colors.lime)
            writePad(4 + i, string.format("   [%d]  %s", i, act and (picked[i] and "SELECTED" or "OPEN") or "SHUT"), act and colors.black or colors.gray, bg)
        end
        local dSum = d1 + d2
        writePad(15, rolled and (" Dice:" .. d1 .. "+" .. d2 .. "=" .. dSum .. " Pick:" .. pSum) or " Press [R] ROLL 2d6", colors.white, colors.brown)
        local canShut = rolled and pSum == dSum and dSum > 0
        writePad(17, rolled and (canShut and " [Ent]SHUT!   [E]END" or " [1-9]Pick    [E]END") or " [R] ROLL DICE!", colors.black, canShut and colors.lime or colors.yellow)
        writePad(19, " " .. msg, colors.yellow, colors.black)
        writePad(h, " [N]NewGame      [Q]Back", colors.white, colors.gray)
        local ev, a, b, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower(); local n = tonumber(ch)
            if ch == "q" then return
            elseif ch == "m" then players = (players == 1) and 2 or 1; pScores = { nil, nil }; turnIdx = 1; open = {true,true,true,true,true,true,true,true,true}; picked = {}; rolled = false
            elseif ch == "n" then pScores = { nil, nil }; turnIdx = 1; open = {true,true,true,true,true,true,true,true,true}; picked = {}; rolled = false; msg = "Fresh Box!"
            elseif ch == "r" and not rolled then
                d1 = math.random(1, 6); d2 = (open[7] or open[8] or open[9]) and math.random(1, 6) or 0
                rolled = true; picked = {}; msg = hasShutBoxMove(open, d1 + d2) and ("Match " .. (d1 + d2)) or "No move! Press [E] End"
            elseif n and n >= 1 and n <= 9 and rolled and open[n] then picked[n] = not picked[n]
            elseif ch == "e" and rolled then
                local rem = 0; for i = 1, 9 do if open[i] then rem = rem + i end end
                pScores[turnIdx] = rem; rolled = false; picked = {}
                if turnIdx < players then turnIdx = 2; open = {true,true,true,true,true,true,true,true,true}; msg = "P2's turn! [R] Roll"
                else msg = (players == 2) and (pScores[1] <= pScores[2] and "P1 WINS!" or "P2 WINS!") or ("Final score: " .. rem) end
            end
        elseif ev == "key" then
            if a == keys.escape then return
            elseif a == keys.enter and canShut then
                for i = 1, 9 do if picked[i] then open[i] = false; picked[i] = false end end
                rolled = false
                local rem = 0; for i = 1, 9 do if open[i] then rem = rem + i end end
                msg = (rem == 0) and "SHUT THE BOX (0)!!" or ("Shut! " .. rem .. " left - [R] Roll")
            end
        elseif ev == "mouse_click" then
            if c == 3 then players = (players == 1) and 2 or 1; pScores = { nil, nil }; turnIdx = 1; open = {true,true,true,true,true,true,true,true,true}; picked = {}; rolled = false
            elseif c >= 5 and c <= 13 and rolled and open[c - 4] then picked[c - 4] = not picked[c - 4]
            elseif c == 17 then
                if not rolled then
                    d1 = math.random(1, 6); d2 = (open[7] or open[8] or open[9]) and math.random(1, 6) or 0
                    rolled = true; picked = {}; msg = hasShutBoxMove(open, d1 + d2) and ("Match " .. (d1 + d2)) or "No move! Tap END"
                elseif b <= 13 and canShut then
                    for i = 1, 9 do if picked[i] then open[i] = false; picked[i] = false end end
                    rolled = false; local rem = 0; for i = 1, 9 do if open[i] then rem = rem + i end end
                    msg = (rem == 0) and "SHUT THE BOX (0)!!" or ("Shut! " .. rem .. " left - Roll")
                elseif b > 13 then
                    local rem = 0; for i = 1, 9 do if open[i] then rem = rem + i end end
                    pScores[turnIdx] = rem; rolled = false; picked = {}
                    if turnIdx < players then turnIdx = 2; open = {true,true,true,true,true,true,true,true,true}; msg = "P2's turn! Roll"
                    else msg = (players == 2) and (pScores[1] <= pScores[2] and "P1 WINS!" or "P2 WINS!") or ("Score: " .. rem) end
                end
            elseif c == h then if b <= 10 then pScores = { nil, nil }; turnIdx = 1; open = {true,true,true,true,true,true,true,true,true}; picked = {}; rolled = false elseif b >= 18 then return end end
        end
    end
end

local function playPigDice()
    local vsBot, p1, p2, turn, pot, roll, over, msg = true, 0, 0, 1, 0, "?", false, "Race to 100! [R]Roll [H]Hold"
    local function runBot()
        local bPot = 0
        while bPot < 18 and (p2 + bPot) < 100 do
            local d = math.random(1, 6); roll = d
            if d == 1 then turn = 1; pot = 0; msg = "Bot rolled 1 (PIG)! Your turn"; return end
            bPot = bPot + d
        end
        p2 = p2 + bPot
        if p2 >= 100 then over = true; msg = "BOT WINS (" .. p2 .. ")!" else turn = 1; pot = 0; msg = "Bot held +" .. bPot .. " -> P1 turn" end
    end
    while true do
        local _, h = term.getSize()
        term.setBackgroundColor(colors.green); term.clear()
        writePad(1, " Pig Dice 100", colors.black, colors.lime)
        writePad(3, " Mode: " .. (vsBot and "1P vs Bot" or "2P Couch") .. " [M]", colors.yellow, colors.green)
        writePad(5, " P1 Score:  " .. p1 .. "/100", turn == 1 and colors.black or colors.white, turn == 1 and colors.yellow or colors.green)
        writePad(7, (vsBot and " Bot Score: " or " P2 Score:  ") .. p2 .. "/100", turn == 2 and colors.black or colors.white, turn == 2 and colors.yellow or colors.green)
        writePad(10, "  Die: [" .. tostring(roll) .. "]  Pot: +" .. pot, colors.white, colors.black)
        writePad(13, " [R] ROLL 1d6   [H] HOLD", colors.black, colors.lime)
        writePad(16, " " .. msg, colors.yellow, colors.black)
        writePad(h, " [N]NewGame      [Q]Back", colors.white, colors.gray)
        local ev, a, b, c = os.pullEvent()
        local doRoll, doHold = false, false
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "q" then return
            elseif ch == "m" then vsBot = not vsBot; p1, p2, turn, pot, over = 0, 0, 1, 0, false; msg = "Switched mode!"
            elseif ch == "n" then p1, p2, turn, pot, over = 0, 0, 1, 0, false; msg = "New Race to 100!"
            elseif ch == "r" and not over then doRoll = true
            elseif ch == "h" and not over and pot > 0 then doHold = true end
        elseif ev == "key" and a == keys.escape then return
        elseif ev == "mouse_click" then
            if c == 3 then vsBot = not vsBot; p1, p2, turn, pot, over = 0, 0, 1, 0, false
            elseif c == 13 and not over then if b <= 14 then doRoll = true else if pot > 0 then doHold = true end end
            elseif c == h then if b <= 10 then p1, p2, turn, pot, over = 0, 0, 1, 0, false elseif b >= 18 then return end end
        end
        if doRoll then
            local d = math.random(1, 6); roll = d
            if d == 1 then
                pot = 0; msg = (turn == 1 and "P1" or "P2") .. " rolled 1 (PIG)!"
                turn = (turn == 1) and 2 or 1
                if vsBot and turn == 2 then runBot() end
            else pot = pot + d; msg = "Rolled " .. d .. "! Pot: +" .. pot end
        elseif doHold then
            if turn == 1 then p1 = p1 + pot else p2 = p2 + pot end
            if p1 >= 100 or p2 >= 100 then over = true; msg = (p1 >= 100 and "P1" or "P2") .. " WINS THE RACE!"
            else pot = 0; turn = (turn == 1) and 2 or 1; if vsBot and turn == 2 then runBot() else msg = "P" .. turn .. "'s turn!" end end
        end
    end
end

function CasinoDiceApp.run(ctx, theme, chipData, saveChips)
    while true do
        local _, h = term.getSize()
        term.setBackgroundColor(theme.interface.background); term.clear()
        writePad(1, " Dice & Family Tables", colors.black, colors.cyan)
        writePad(2, " Bal:" .. ctx.getBalance() .. ctx.unit() .. " Bet:" .. ctx.bet, colors.yellow, theme.interface.background)
        writePad(4,  " [1] Craps (2d6)    " .. ctx.unit(), theme.interface.text, theme.interface.background)
        writePad(6,  " [2] Chuck-a-Luck   " .. ctx.unit(), theme.interface.text, theme.interface.background)
        writePad(8,  " [3] Farkle (6d6)   CH", theme.interface.text, theme.interface.background)
        writePad(10, " [4] Mini-Yacht     CH", theme.interface.text, theme.interface.background)
        writePad(12, " [5] Shut the Box (1-9)", colors.lime, theme.interface.background)
        writePad(14, " [6] Pig Dice 100 (Free)", colors.lime, theme.interface.background)
        writePad(h,  " [B]Bet [C]Cust [Q]Back", theme.interface.text, theme.interface.panel)

        local ev, a, b, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "1" then playCraps(ctx, theme, chipData, saveChips)
            elseif ch == "2" then playChuck(ctx, theme, chipData, saveChips)
            elseif ch == "3" then playFarkle(ctx, chipData, saveChips)
            elseif ch == "4" then playYacht(ctx, chipData, saveChips)
            elseif ch == "5" then playShutBox()
            elseif ch == "6" then playPigDice()
            elseif ch == "b" then ctx.cycleBet()
            elseif ch == "c" then ctx.customBet()
            elseif ch == "q" then return end
        elseif ev == "key" and a == keys.escape then
            return
        elseif ev == "mouse_click" then
            if c == 4 then playCraps(ctx, theme, chipData, saveChips)
            elseif c == 6 then playChuck(ctx, theme, chipData, saveChips)
            elseif c == 8 then playFarkle(ctx, chipData, saveChips)
            elseif c == 10 then playYacht(ctx, chipData, saveChips)
            elseif c == 12 then playShutBox()
            elseif c == 14 then playPigDice()
            elseif c == h then if b <= 7 then ctx.cycleBet() elseif b <= 15 then ctx.customBet() elseif b >= 17 then return end end
        end
    end
end

return CasinoDiceApp

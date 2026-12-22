-- cave/casino/dice_tables.lua
-- Expanded Tabletop & Dice Games for CaveTable Monitors (+ Phone Liar's Dice cups!).
-- Includes: Liar's Dice (multiplayer), Craps (2d6), Chuck-a-Luck (3d6),
-- Farkle (6d6 push-your-luck), Yacht (5d6 scorecard), and 3-Card Poker.

local MonitorUI = require("cave.casino.ui")
local CasinoGames = require("cave.casino.games")
local Protocol = require("cave.shared.protocol")
local Transport = require("cave.shared.transport")

local DiceTables = {}

local RANKS = { "2", "3", "4", "5", "6", "7", "8", "9", "T", "J", "Q", "K", "A" }
local SUITS = { "S", "H", "D", "C" }
local RVAL = { ["2"]=2, ["3"]=3, ["4"]=4, ["5"]=5, ["6"]=6, ["7"]=7, ["8"]=8, ["9"]=9, ["T"]=10, ["J"]=11, ["Q"]=12, ["K"]=13, ["A"]=14 }

function DiceTables.initStationFields(st)
    st.craps = { bet = 25, mode = "pass", pick = 7, d1 = nil, d2 = nil, won = false, status = "Pick PASS / FIELD / 7 & ROLL" }
    st.chuck = { bet = 25, mode = "num", pick = 6, dice = { 6, 6, 6 }, won = false, status = "Tap 1-6 or TRIPLE & ROLL" }
    st.farkle = {
        bet = 25, active = false, turn = 1, maxTurns = 5, bank = 0, turnPts = 0,
        dice = { 1, 5, 2, 3, 4, 6 }, held = {}, locked = {}, status = "Bet & START (Reach 1500+ in 5T)", won = false,
    }
    st.yacht = {
        bet = 25, active = false, rollsLeft = 3, dice = { 1, 2, 3, 4, 5 }, held = {},
        scores = {}, status = "Bet & START (120+=2x, 165+=3x)", won = false,
    }
    st.poker3 = { bet = 25, active = false, player = {}, dealer = {}, status = "Tap DEAL (3-Card vs Dealer)", won = false }
    st.liars = {
        started = false, winner = nil, seats = {}, turnIdx = 1, bidQty = 1, bidFace = 2,
        draftQty = 1, draftFace = 2, reveal = nil, peek = false, lastAction = "Connect Phones (#code) or +SEAT",
    }
end

local function drawDie(st, x, y, val, selected, bw, bh)
    bw = bw or ((st.tier == "large") and 5 or 3)
    bh = bh or ((st.tier == "large") and 3 or 1)
    local bg = selected and colors.yellow or colors.white
    local fg = selected and colors.black or colors.black
    MonitorUI.fillRect(st, x, y, bw, bh, bg)
    local txt = tostring(val or "?")
    MonitorUI.centerAt(st, x, y + math.floor((bh - 1) / 2), bw, txt, fg, bg)
end

-- ====================
-- 1. LIAR'S DICE (MULTIPLAYER + PHONE CUPS)
-- ====================
function DiceTables.syncLiarsSeats(ld, st)
    if ld.started then return end
    local kept, seen = {}, {}
    for _, tp in ipairs(st.tablePlayers or {}) do
        local key = "p:" .. tostring(tp.phoneID)
        if not seen[key] then
            seen[key] = true
            kept[#kept + 1] = { id = key, name = tostring(tp.username or "Player"), phoneID = tp.phoneID, dice = {}, count = 5 }
        end
    end
    for idx, s in ipairs(ld.seats or {}) do
        if not s.phoneID then
            local sid = s.id or ("m:" .. tostring(idx))
            s.id = sid
            if not seen[sid] and #kept < 4 then
                seen[sid] = true
                kept[#kept + 1] = s
            end
        end
    end
    local pad = 1
    while #kept < 4 do
        local sId = "m:" .. tostring(pad)
        if not seen[sId] then
            seen[sId] = true
            kept[#kept + 1] = { id = sId, name = "Seat " .. tostring(#kept + 1), phoneID = nil, dice = {}, count = 5 }
        end
        pad = pad + 1
        if pad > 8 then break end
    end
    ld.seats = kept
end

local function rollAllLiars(ld)
    for _, s in ipairs(ld.seats) do
        s.dice = {}
        for i = 1, (s.count or 0) do s.dice[i] = math.random(1, 6) end
    end
    ld.bidQty = 0; ld.bidFace = 2
    ld.draftQty = 1; ld.draftFace = 2
end

local function nextAliveSeat(ld, fromIdx)
    local n = #ld.seats
    if n == 0 then return 1 end
    for step = 1, n do
        local idx = ((fromIdx - 1 + step) % n) + 1
        if (ld.seats[idx].count or 0) > 0 then return idx end
    end
    return 1
end

function DiceTables.buildLiarsPrivate(ld, seat)
    local isTurn = ld.started and (ld.seats[ld.turnIdx] == seat)
    local cur = ld.seats[ld.turnIdx]
    return {
        game = "table_liars",
        started = ld.started,
        winner = ld.winner,
        dice = seat.dice or {},
        diceCount = seat.count or 0,
        bidQty = ld.bidQty,
        bidFace = ld.bidFace,
        draftQty = ld.draftQty,
        draftFace = ld.draftFace,
        isMyTurn = isTurn,
        turnName = cur and cur.name or "",
        lastAction = ld.lastAction,
    }
end

function DiceTables.drawLiars(st)
    local ld = st.liars
    DiceTables.syncLiarsSeats(ld, st)
    MonitorUI.drawBackground(st, colors.green)
    MonitorUI.drawHeader(st, "Liar's Dice (1s Wild)")
    local w, h = st.w, st.h

    local seats = ld.seats
    local seatStartY = (h >= 14) and 4 or 3
    local seatRowsUsed = 1
    if #seats == 0 then
        MonitorUI.centerAt(st, 1, seatStartY, w, "Link Phones (#" .. tostring(st.code) .. ") or +SEAT", colors.yellow, colors.green)
    else
        local perRow = (w >= 34) and 4 or ((w >= 20) and 2 or 1)
        local count = math.min(8, #seats)
        local cw = math.max(5, math.floor((w - 2) / math.max(1, math.min(perRow, count))))
        seatRowsUsed = math.min(2, math.ceil(count / perRow))
        for i = 1, count do
            local s = seats[i]
            local row = math.floor((i - 1) / perRow)
            local col = (i - 1) % perRow
            if row < seatRowsUsed then
                local sx = 2 + col * cw
                local sy = seatStartY + row
                local bw = math.min(cw - 1, w - sx + 1)
                if bw >= 3 and sy <= h - 4 then
                    local isT = ld.started and (ld.turnIdx == i)
                    local bg = isT and colors.yellow or ((s.count == 0) and colors.gray or colors.black)
                    local fg = isT and colors.black or ((s.count == 0) and colors.lightGray or colors.white)
                    local lbl = string.format("%s[%dd]", tostring(s.name):sub(1, math.max(1, bw - 4)), s.count or 0)
                    MonitorUI.fillRect(st, sx, sy, bw, 1, bg)
                    MonitorUI.centerAt(st, sx, sy, bw, lbl, fg, bg)
                end
            end
        end
    end

    local statY = math.max(seatStartY + seatRowsUsed + 1, h - 2)
    local bidY = seatStartY + seatRowsUsed + ((h >= 16) and 1 or 0)
    if bidY < statY then
        if ld.bidQty > 0 then
            local boxH = (bidY + 1 < statY) and 2 or 1
            MonitorUI.fillRect(st, 2, bidY, math.max(8, w - 2), boxH, colors.black)
            MonitorUI.centerAt(st, 2, bidY, math.max(8, w - 2), string.format("BID: %d x [%d]s (1s Wild)", ld.bidQty, ld.bidFace), colors.yellow, colors.black)
            if boxH == 2 then
                MonitorUI.centerAt(st, 2, bidY + 1, math.max(8, w - 2), "Draft: " .. ld.draftQty .. " x " .. ld.draftFace .. "s", colors.cyan, colors.black)
            end
        else
            MonitorUI.centerAt(st, 1, bidY, w, ld.started and ("Draft: " .. ld.draftQty .. " x " .. ld.draftFace .. "s") or "2+ Players Roll 5 Secret Dice", colors.white, colors.green)
        end
    end

    local midY = bidY + ((ld.bidQty > 0 and bidY + 1 < statY) and 2 or 1) + ((h >= 18) and 1 or 0)
    if midY < statY then
        if ld.reveal then
            MonitorUI.centerAt(st, 1, midY, w, ld.reveal, colors.lime, colors.black)
        elseif ld.started then
            local cur = seats[ld.turnIdx]
            if cur and not cur.phoneID then
                local dw = (w >= 24) and 3 or 2
                local step = dw + 1
                local gx = math.max(1, math.floor((w - (#cur.dice * step - 1)) / 2) + 1)
                for i = 1, #cur.dice do
                    local dx = gx + (i - 1) * step
                    if dx + dw - 1 <= w then
                        drawDie(st, dx, midY, ld.peek and cur.dice[i] or "?", false, dw, 1)
                    end
                end
                if midY + 1 < statY then
                    MonitorUI.addBtn(st, math.max(2, math.floor(w / 2) - 5), midY + 1, math.min(10, w - 2), 1, colors.cyan, colors.black, ld.peek and "HIDE" or "PEEK", "ld_peek", nil)
                end
            else
                MonitorUI.centerAt(st, 1, midY, w, "Cups hidden on Phones!", colors.cyan, colors.green)
            end
        end
    end

    MonitorUI.fillRect(st, 1, statY, w, 1, colors.black)
    MonitorUI.centerAt(st, 1, statY, w, tostring(ld.lastAction or ""), ld.winner and colors.lime or colors.yellow, colors.black)

    if not ld.started then
        MonitorUI.btnRow(st, h, 1, {
            { bg = colors.cyan, fg = colors.black, l = "+ SEAT", a = "ld_join_local" },
            { bg = (#seats >= 2) and colors.lime or colors.gray, fg = colors.black, l = "START ROLL", a = "ld_start" },
        })
    else
        MonitorUI.btnRow(st, h, 1, {
            { bg = colors.gray, fg = colors.white, l = (w >= 24) and "-QTY" or "-", a = "ld_qdown" },
            { bg = colors.gray, fg = colors.white, l = (w >= 24) and "+QTY" or "+", a = "ld_qup" },
            { bg = colors.lightBlue, fg = colors.black, l = "F:" .. ld.draftFace, a = "ld_fup" },
            { bg = colors.lime, fg = colors.black, l = "BID", a = "ld_bid" },
            { bg = ld.bidQty > 0 and colors.red or colors.gray, fg = colors.white, l = (w >= 24) and "LIAR!" or "!", a = "ld_liar" },
        })
    end
end

function DiceTables.handleLiarsAction(st, action, data, phoneID)
    local ld = st.liars
    if action == "ld_join_local" then
        if ld.started or #ld.seats >= 8 then return end
        local idx = #ld.seats + 1
        ld.seats[idx] = { id = "m:" .. idx, name = "Seat " .. idx, phoneID = nil, dice = {}, count = 5 }
        ld.lastAction = "Seat " .. idx .. " joined!"
        return
    elseif action == "ld_start" then
        if #ld.seats < 2 then ld.lastAction = "Need 2+ seats!"; return end
        for i = 1, #ld.seats do ld.seats[i].count = 5 end
        ld.started = true; ld.winner = nil; ld.reveal = nil; ld.turnIdx = 1; ld.peek = false
        rollAllLiars(ld)
        ld.lastAction = "Cups rolled! Turn: " .. ld.seats[1].name
        return
    elseif not ld.started then return end

    local cur = ld.seats[ld.turnIdx]
    if phoneID and cur.phoneID ~= phoneID then return end

    if action == "ld_peek" then ld.peek = not ld.peek
    elseif action == "ld_qup" then ld.draftQty = math.min(40, (ld.draftQty or 1) + 1)
    elseif action == "ld_qdown" then ld.draftQty = math.max(1, (ld.draftQty or 1) - 1)
    elseif action == "ld_fup" then ld.draftFace = (ld.draftFace % 6) + 1
    elseif action == "ld_bid" then
        local q, f = tonumber(data and data.qty) or ld.draftQty, tonumber(data and data.face) or ld.draftFace
        if q < ld.bidQty or (q == ld.bidQty and f <= ld.bidFace) then
            ld.lastAction = "Bid must exceed " .. ld.bidQty .. "x" .. ld.bidFace; return
        end
        ld.bidQty = q; ld.bidFace = f; ld.reveal = nil; ld.peek = false
        ld.draftQty = q; ld.draftFace = (f < 6) and (f + 1) or f
        ld.turnIdx = nextAliveSeat(ld, ld.turnIdx)
        ld.lastAction = cur.name .. " bid " .. q .. "x" .. f .. "s -> " .. ld.seats[ld.turnIdx].name
    elseif action == "ld_liar" and ld.bidQty > 0 then
        local total = 0
        for _, s in ipairs(ld.seats) do
            for _, d in ipairs(s.dice or {}) do
                if d == ld.bidFace or d == 1 then total = total + 1 end
            end
        end
        local prevIdx = ld.turnIdx
        for step = #ld.seats - 1, 1, -1 do
            local idx = ((ld.turnIdx - 1 + step) % #ld.seats) + 1
            if (ld.seats[idx].count or 0) > 0 then prevIdx = idx; break end
        end
        local loserIdx = (total >= ld.bidQty) and ld.turnIdx or prevIdx
        local loser = ld.seats[loserIdx]
        loser.count = math.max(0, (loser.count or 1) - 1)
        ld.reveal = string.format("REVEAL: Found %d x [%d] (bid %d)! %s -1 die", total, ld.bidFace, ld.bidQty, loser.name)
        local alive, survivor = 0, nil
        for _, s in ipairs(ld.seats) do if (s.count or 0) > 0 then alive = alive + 1; survivor = s end end
        if alive <= 1 then
            ld.started = false; ld.winner = survivor and survivor.name or "None"
            ld.lastAction = ld.winner .. " WINS LIAR'S DICE!"
        else
            rollAllLiars(ld); ld.peek = false
            ld.turnIdx = (loser.count > 0) and loserIdx or nextAliveSeat(ld, loserIdx)
            ld.lastAction = loser.name .. " lost a die (" .. loser.count .. " left)"
        end
    end
end

-- ====================
-- 2. CRAPS (2d6 TABLE) & 3. CHUCK-A-LUCK (3d6)
-- ====================
function DiceTables.drawCraps(st)
    local cr = st.craps
    MonitorUI.drawBackground(st, colors.green)
    MonitorUI.drawHeader(st, "Craps (2d6 Table)")
    local w, h = st.w, st.h
    local bal = CasinoGames.getBalance(st); local cur = CasinoGames.getCurrencyTag(st)
    local rackH = MonitorUI.chipRackHeight(st)
    local rackY = h - rackH
    local modesTop = rackY - ((h >= 16) and 4 or 2)
    local sy = modesTop - ((h >= 16) and 2 or 1)
    local dieTop = (h >= 14) and 4 or 3
    local dh = math.max(1, math.min((st.tier == "large") and 3 or 1, sy - dieTop))
    local dw = (dh >= 3) and 7 or 5
    local cx = math.floor(w / 2)
    local dy = dieTop + math.max(0, math.floor((sy - dieTop - dh) / 2))
    drawDie(st, cx - dw - 1, dy, cr.d1 or "?", false, dw, dh)
    drawDie(st, cx + 1, dy, cr.d2 or "?", false, dw, dh)
    MonitorUI.fillRect(st, 1, sy, w, 1, colors.black)
    MonitorUI.centerAt(st, 1, sy, w, tostring(cr.status), cr.won and colors.lime or colors.yellow, colors.black)

    local mRow1 = {
        { l = (w >= 30) and "PASS LINE" or "PASS", a = "cr_mode", d = "pass", bg = (cr.mode == "pass") and colors.yellow or colors.lime, fg = colors.black },
        { l = (w >= 30) and "DONT PASS" or "DONT", a = "cr_mode", d = "dont_pass", bg = (cr.mode == "dont_pass") and colors.yellow or colors.gray, fg = (cr.mode == "dont_pass") and colors.black or colors.white },
        { l = (w >= 30) and "FIELD 2/3x" or "FLD", a = "cr_mode", d = "field", bg = (cr.mode == "field") and colors.yellow or colors.cyan, fg = colors.black },
    }
    local mRow2 = {
        { l = (w >= 30) and "ANY 7 (5x)" or "7(5x)", a = "cr_mode", d = "seven", bg = (cr.mode == "seven") and colors.yellow or colors.red, fg = (cr.mode == "seven") and colors.black or colors.white },
        { l = (w >= 30) and "CRAPS 8x" or "CRP", a = "cr_mode", d = "any_craps", bg = (cr.mode == "any_craps") and colors.yellow or colors.orange, fg = colors.black },
        { l = (w >= 30) and "DOUBLES 6x" or "DBL", a = "cr_mode", d = "doubles", bg = (cr.mode == "doubles") and colors.yellow or colors.purple, fg = (cr.mode == "doubles") and colors.black or colors.white },
    }
    MonitorUI.btnRow(st, modesTop, 1, mRow1, 1, 1)
    MonitorUI.btnRow(st, modesTop + ((h >= 16) and 2 or 1), 1, mRow2, 1, 1)
    MonitorUI.drawChipRack(st, rackY, cr.bet, bal)
    MonitorUI.addBtn(st, 2, h, math.max(8, w - 2), 1, colors.lime, colors.black, string.format("ROLL 2d6 (%d %s on %s)", cr.bet, cur, cr.mode:upper()), "cr_roll", nil)
end

function DiceTables.drawChuck(st)
    local ck = st.chuck
    MonitorUI.drawBackground(st, colors.green)
    MonitorUI.drawHeader(st, "Chuck-a-Luck (3d6)")
    local w, h = st.w, st.h
    local bal = CasinoGames.getBalance(st); local cur = CasinoGames.getCurrencyTag(st)
    local rackH = MonitorUI.chipRackHeight(st)
    local rackY = h - rackH
    local my = rackY - ((h >= 16) and 2 or 1)
    local numRows = (w >= 26) and 1 or 2
    local ny = my - numRows - ((h >= 18) and 1 or 0)
    local sy = ny - ((h >= 15) and 2 or 1)
    local dieTop = (h >= 14) and 4 or 3
    local dh = math.max(1, math.min((st.tier == "large") and 3 or 1, sy - dieTop))
    local dw = (dh >= 3) and 5 or 3
    local sx = math.max(1, math.floor((w - (3 * dw + 4)) / 2) + 1)
    local dy = dieTop + math.max(0, math.floor((sy - dieTop - dh) / 2))
    for i = 1, 3 do drawDie(st, sx + (i - 1) * (dw + 2), dy, ck.dice[i] or "?", false, dw, dh) end

    MonitorUI.fillRect(st, 1, sy, w, 1, colors.black)
    MonitorUI.centerAt(st, 1, sy, w, tostring(ck.status), ck.won and colors.lime or colors.yellow, colors.black)

    if numRows == 1 then
        local nums = {}
        for n = 1, 6 do
            local sel = (ck.mode == "num" and ck.pick == n)
            nums[n] = { l = "#" .. n, a = "ck_num", d = n, bg = sel and colors.yellow or colors.gray, fg = sel and colors.black or colors.white }
        end
        MonitorUI.btnRow(st, ny, 1, nums, 1, 1)
    else
        local t3, b3 = {}, {}
        for n = 1, 3 do
            local s1 = (ck.mode == "num" and ck.pick == n)
            local s2 = (ck.mode == "num" and ck.pick == n + 3)
            t3[n] = { l = "#" .. n, a = "ck_num", d = n, bg = s1 and colors.yellow or colors.gray, fg = s1 and colors.black or colors.white }
            b3[n] = { l = "#" .. (n + 3), a = "ck_num", d = n + 3, bg = s2 and colors.yellow or colors.gray, fg = s2 and colors.black or colors.white }
        end
        MonitorUI.btnRow(st, ny, 1, t3, 1, 1)
        MonitorUI.btnRow(st, ny + 1, 1, b3, 1, 1)
    end
    MonitorUI.btnRow(st, my, 1, {
        { l = (w >= 26) and "LOW<=10" or "LOW", a = "ck_mode", d = "low", bg = ck.mode == "low" and colors.yellow or colors.lightBlue, fg = colors.black },
        { l = (w >= 26) and "HIGH>=11" or "HIGH", a = "ck_mode", d = "high", bg = ck.mode == "high" and colors.yellow or colors.orange, fg = colors.black },
        { l = (w >= 28) and "TRIPLE 20x" or "3x(20)", a = "ck_mode", d = "triple", bg = ck.mode == "triple" and colors.yellow or colors.purple, fg = ck.mode == "triple" and colors.black or colors.white },
    })
    MonitorUI.drawChipRack(st, rackY, ck.bet, bal)
    MonitorUI.addBtn(st, 2, h, math.max(8, w - 2), 1, colors.lime, colors.black, string.format("ROLL CAGE (%d %s)", ck.bet, cur), "ck_roll", nil)
end

-- ====================
-- 4. FARKLE (6d6 PUSH-YOUR-LUCK)
-- ====================
function DiceTables.scoreFarkleSet(diceList)
    if #diceList == 0 then return 0, false end
    local counts = { 0, 0, 0, 0, 0, 0 }
    for _, v in ipairs(diceList) do counts[v] = (counts[v] or 0) + 1 end
    local nonZero, pairsCnt = 0, 0
    for f = 1, 6 do
        if counts[f] > 0 then nonZero = nonZero + 1 end
        if counts[f] == 2 then pairsCnt = pairsCnt + 1 end
    end
    if #diceList == 6 then
        if nonZero == 6 then return 1500, true end
        if pairsCnt == 3 then return 1500, true end
    end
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

function DiceTables.drawFarkle(st)
    local fk = st.farkle
    MonitorUI.drawBackground(st, colors.green)
    MonitorUI.drawHeader(st, "Farkle (6d6)")
    local w, h = st.w, st.h
    local bal = CasinoGames.getBalance(st)
    local rackH = MonitorUI.chipRackHeight(st)

    MonitorUI.centerAt(st, 1, (h >= 14) and 4 or 3, w, string.format("T%d/%d Bank:%d +%d", fk.turn, fk.maxTurns, fk.bank, fk.turnPts), colors.yellow, colors.green)
    local diceTop = (h >= 14) and 6 or 4
    local wrap = (w < 26)
    local dh = (st.tier == "large" and h >= 22) and 3 or 1
    local dw = (dh >= 3) and 5 or 3
    if wrap then
        local row1, row2 = {}, {}
        for i = 1, 3 do
            row1[i] = { l = tostring(fk.dice[i] or "?"), a = "fk_toggle", d = i, bg = fk.locked[i] and colors.lime or (fk.held[i] and colors.yellow or colors.white), fg = colors.black }
            row2[i] = { l = tostring(fk.dice[i + 3] or "?"), a = "fk_toggle", d = i + 3, bg = fk.locked[i + 3] and colors.lime or (fk.held[i + 3] and colors.yellow or colors.white), fg = colors.black }
        end
        MonitorUI.btnRow(st, diceTop, 1, row1, 1, 1)
        MonitorUI.btnRow(st, diceTop + 1, 1, row2, 1, 1)
    else
        local sx = math.max(1, math.floor((w - (6 * dw + 5)) / 2) + 1)
        for i = 1, 6 do
            local bg = fk.locked[i] and colors.lime or (fk.held[i] and colors.yellow or colors.white)
            local dx = sx + (i - 1) * (dw + 1)
            MonitorUI.addBtn(st, dx, diceTop, dw, dh, bg, colors.black, tostring(fk.dice[i] or "?"), "fk_toggle", i)
        end
    end
    local selList = {}
    for i = 1, 6 do if fk.held[i] and not fk.locked[i] then selList[#selList + 1] = fk.dice[i] end end
    local selPts, selValid = DiceTables.scoreFarkleSet(selList)

    local diceBottom = diceTop + (wrap and 2 or dh)
    local sy = fk.active and math.min(h - 2, diceBottom + 1) or math.min(h - rackH - 1, diceBottom + 1)
    MonitorUI.fillRect(st, 1, sy, w, 1, colors.black)
    MonitorUI.centerAt(st, 1, sy, w, tostring(fk.status), fk.won and colors.lime or colors.yellow, colors.black)
    if fk.active then
        if sy + 1 < h then
            MonitorUI.centerAt(st, 1, sy + 1, w, "Sel: +" .. selPts .. (selValid and " (OK)" or ""), selValid and colors.lime or colors.lightGray, colors.green)
        end
        MonitorUI.btnRow(st, h, 1, {
            { bg = (selValid and selPts > 0) and colors.orange or colors.gray, fg = colors.black, l = "ROLL REST", a = "fk_roll" },
            { bg = (fk.turnPts + (selValid and selPts or 0) > 0) and colors.lime or colors.gray, fg = colors.black, l = "BANK PTS", a = "fk_bank" },
        })
    else
        if sy + 1 < h - rackH then
            MonitorUI.centerAt(st, 1, sy + 1, w, "1500+=2x 2500+=3x 3500+=5x", colors.lightGray, colors.green)
        end
        MonitorUI.drawChipRack(st, h - rackH, fk.bet, bal)
        MonitorUI.addBtn(st, 2, h, math.max(8, w - 2), 1, colors.lime, colors.black, "START FARKLE (" .. fk.bet .. " CH)", "fk_start", nil)
    end
end

-- ====================
-- 5. YACHT / YAHTZEE (5d6 SCORECARD)
-- ====================
local YACHT_CATS = {
    { id = "k3", name = "3-Kind" }, { id = "k4", name = "4-Kind" },
    { id = "fh", name = "FullHs(25)" }, { id = "ss", name = "SmStr(30)" },
    { id = "ls", name = "LgStr(40)" }, { id = "ya", name = "YACHT(50)" },
    { id = "ch", name = "Chance" },
}

function DiceTables.scoreYachtCat(dice, catId)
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

function DiceTables.drawYacht(st)
    local yt = st.yacht
    MonitorUI.drawBackground(st, colors.green)
    MonitorUI.drawHeader(st, "Yacht (5d6 Card)")
    local w, h = st.w, st.h
    local rackH = yt.active and 0 or MonitorUI.chipRackHeight(st)
    local tot = 0
    for _, v in pairs(yt.scores) do tot = tot + v end
    MonitorUI.centerAt(st, 1, (h >= 14) and 4 or 3, w, string.format("Total:%d | Rolls:%d", tot, yt.rollsLeft or 0), colors.yellow, colors.green)

    local diceTop = (h >= 14) and 6 or 4
    local dh = (st.tier == "large" and h >= 22) and 2 or 1
    local diceItems = {}
    for i = 1, 5 do
        diceItems[i] = { l = tostring(yt.dice[i]), a = "yt_hold", d = i, bg = yt.held[i] and colors.yellow or colors.white, fg = colors.black }
    end
    MonitorUI.btnRow(st, diceTop, dh, diceItems, 1, math.max(1, math.floor((w - 29) / 2)))

    local cy = diceTop + dh + 1
    local statY = h - rackH - 1
    local bw = math.max(6, math.floor((w - 3) / 2))
    for i = 1, #YACHT_CATS do
        local c = YACHT_CATS[i]; local row = math.floor((i - 1) / 2); local col = (i - 1) % 2
        local by = cy + row; local bx = 2 + col * (bw + 1)
        if by < statY then
            local done = yt.scores[c.id]
            local lbl = done and (c.name .. ":" .. done) or (c.name .. "(" .. DiceTables.scoreYachtCat(yt.dice, c.id) .. ")")
            MonitorUI.addBtn(st, bx, by, math.min(bw, w - bx + 1), 1, done and colors.gray or colors.cyan, done and colors.lightGray or colors.black, lbl, done and nil or "yt_pick", c.id)
        end
    end

    MonitorUI.fillRect(st, 1, statY, w, 1, colors.black)
    MonitorUI.centerAt(st, 1, statY, w, tostring(yt.status), yt.won and colors.lime or colors.yellow, colors.black)
    if yt.active then
        MonitorUI.addBtn(st, 2, h, math.max(8, w - 2), 1, (yt.rollsLeft > 0) and colors.lime or colors.gray, colors.black, "ROLL UNHELD (" .. yt.rollsLeft .. ")", "yt_roll", nil)
    else
        MonitorUI.drawChipRack(st, h - rackH, yt.bet, CasinoGames.getBalance(st))
        MonitorUI.addBtn(st, 2, h, math.max(8, w - 2), 1, colors.lime, colors.black, "START YACHT (" .. yt.bet .. " CH)", "yt_start", nil)
    end
end

-- ====================
-- 6. 3-CARD POKER VS DEALER
-- ====================
local function eval3Card(cards)
    local vals, suits = {}, {}
    for i = 1, 3 do vals[i] = RVAL[cards[i]:sub(1, 1)] or 2; suits[i] = cards[i]:sub(2, 2) end
    table.sort(vals, function(a, b) return a > b end)
    local fl = (suits[1] == suits[2] and suits[2] == suits[3])
    local st = (vals[1] - vals[2] == 1 and vals[2] - vals[3] == 1) or (vals[1] == 14 and vals[2] == 3 and vals[3] == 2)
    local hi = (vals[1] == 14 and vals[2] == 3 and vals[3] == 2) and 3 or vals[1]
    if fl and st then return 6 * 1e6 + hi, "Str Flush", 5
    elseif vals[1] == vals[2] and vals[2] == vals[3] then return 5 * 1e6 + vals[1], "3-Kind", 4
    elseif st then return 4 * 1e6 + hi, "Straight", 2
    elseif fl then return 3 * 1e6 + vals[1] * 225 + vals[2] * 15 + vals[3], "Flush", 1
    elseif vals[1] == vals[2] or vals[2] == vals[3] or vals[1] == vals[3] then
        local pr = (vals[1] == vals[2]) and vals[1] or vals[3]
        return 2 * 1e6 + pr * 15 + (vals[1] + vals[2] + vals[3] - pr * 2), "Pair", 0
    end
    return 1 * 1e6 + vals[1] * 225 + vals[2] * 15 + vals[3], "High", 0
end

function DiceTables.drawPoker3(st)
    local p3 = st.poker3
    MonitorUI.drawBackground(st, colors.green)
    MonitorUI.drawHeader(st, "3-Card Poker")
    local w, h = st.w, st.h
    local cw, ch = MonitorUI.cardDims(st)
    local rackH = p3.active and 0 or MonitorUI.chipRackHeight(st)
    local maxCh = math.max(1, math.floor((h - 6 - rackH) / 2))
    if ch > maxCh then ch = maxCh end
    local dY = (h >= 13) and 4 or 3
    MonitorUI.fillRect(st, 2, dY, math.min(w - 2, 24), 1, colors.black)
    MonitorUI.writeAt(st, 3, dY, "DEALER (Q+ Qualifies)", colors.yellow, colors.black)
    for i = 1, 3 do MonitorUI.drawCard(st, 2 + (i - 1) * (cw + 1), dY + 1, p3.active and "??" or (p3.dealer[i] or "__")) end
    local py = dY + 1 + ch + ((h >= 15) and 1 or 0)
    MonitorUI.fillRect(st, 2, py, math.min(w - 2, 24), 1, p3.won and colors.yellow or colors.black)
    MonitorUI.writeAt(st, 3, py, "YOU  Ante:" .. p3.bet .. " CH", p3.won and colors.black or colors.lime, p3.won and colors.yellow or colors.black)
    for i = 1, 3 do MonitorUI.drawCard(st, 2 + (i - 1) * (cw + 1), py + 1, p3.player[i] or "__", p3.won and colors.yellow or colors.white) end
    local sy = math.min(h - rackH - 1, math.max(py + 1 + ch, h - rackH - 1))
    MonitorUI.fillRect(st, 1, sy, w, 1, p3.won and colors.yellow or colors.black)
    MonitorUI.centerAt(st, 1, sy, w, tostring(p3.status), p3.won and colors.black or colors.yellow, p3.won and colors.yellow or colors.black)
    if p3.active then
        MonitorUI.btnRow(st, h, 1, {
            { bg = colors.lime, fg = colors.black, l = "PLAY (+1x)", a = "p3_play" },
            { bg = colors.red, fg = colors.white, l = "FOLD", a = "p3_fold" },
        })
    else
        MonitorUI.drawChipRack(st, h - rackH, p3.bet, st.chips)
        MonitorUI.addBtn(st, 2, h, math.max(8, w - 2), 1, colors.lime, colors.black, "DEAL ANTE (" .. p3.bet .. " CH)", "p3_deal", nil)
    end
end

function DiceTables.handleAction(st, kState, net, action, data, phoneID)
    local pfx = action:sub(1, 3)
    if pfx == "ld_" then DiceTables.handleLiarsAction(st, action, data, phoneID); return end
    if pfx == "cr_" then
        local cr = st.craps
        if action == "cr_mode" then cr.mode = data; cr.status = "Bet: " .. tostring(data):upper()
        elseif action == "cr_roll" then
            local bet = math.max(1, math.floor(cr.bet or 25))
            if bet > CasinoGames.getBalance(st) then cr.status = "Need " .. bet .. " " .. CasinoGames.getCurrencyTag(st); return end
            if CasinoGames.isCoinsActive(st) and net and net.serverID then
                Transport.send(net.serverID, Protocol.makeEnvelope("casino_bet_request", {
                    game = "craps", bet = bet, mode = cr.mode, pick = cr.pick, tableGrant = st.wallet.grantToken, tableSide = st.side,
                }))
                cr.status = "Rolling 2d6..."; return
            end
            st.chips = st.chips - bet
            local d1, d2 = math.random(1, 6), math.random(1, 6); local sum = d1 + d2; local mult = 0
            if cr.mode == "pass" then
                if sum == 7 or sum == 11 then mult = 2
                elseif sum ~= 2 and sum ~= 3 and sum ~= 12 then
                    local pt = sum
                    for _ = 1, 30 do local a, b = math.random(1, 6), math.random(1, 6); d1, d2, sum = a, b, a + b; if sum == pt then mult = 2; break elseif sum == 7 then break end end
                end
            elseif cr.mode == "dont_pass" then
                if sum == 2 or sum == 3 then mult = 2 elseif sum == 12 then mult = 1
                elseif sum ~= 7 and sum ~= 11 then
                    local pt = sum
                    for _ = 1, 30 do local a, b = math.random(1, 6), math.random(1, 6); d1, d2, sum = a, b, a + b; if sum == 7 then mult = 2; break elseif sum == pt then break end end
                end
            elseif cr.mode == "field" then mult = (sum == 2 or sum == 12) and 3 or ((sum == 3 or sum == 4 or sum == 9 or sum == 10 or sum == 11) and 2 or 0)
            elseif cr.mode == "seven" then mult = (sum == 7) and 5 or 0
            elseif cr.mode == "any_craps" then mult = (sum == 2 or sum == 3 or sum == 12) and 8 or 0
            elseif cr.mode == "doubles" then mult = (d1 == d2) and 6 or 0 end
            cr.d1, cr.d2 = d1, d2
            local pay = math.floor(bet * mult); st.chips = st.chips + pay; cr.won = (pay > bet)
            cr.status = (pay > bet) and string.format("%d+%d=%d! +%d CH", d1, d2, sum, pay - bet) or string.format("%d+%d=%d - Lost", d1, d2, sum)
            if cr.won then CasinoGames.pushFeed(kState, st, cr.status) end
        end
    elseif pfx == "ck_" then
        local ck = st.chuck
        if action == "ck_num" then ck.mode = "num"; ck.pick = data
        elseif action == "ck_mode" then ck.mode = data
        elseif action == "ck_roll" then
            local bet = math.max(1, math.floor(ck.bet or 25))
            if bet > CasinoGames.getBalance(st) then ck.status = "Need " .. bet .. " " .. CasinoGames.getCurrencyTag(st); return end
            if CasinoGames.isCoinsActive(st) and net and net.serverID then
                Transport.send(net.serverID, Protocol.makeEnvelope("casino_bet_request", {
                    game = "chuck", bet = bet, mode = ck.mode, pick = ck.pick, tableGrant = st.wallet.grantToken, tableSide = st.side,
                }))
                ck.status = "Tumbling cage..."; return
            end
            st.chips = st.chips - bet
            local d1, d2, d3 = math.random(1, 6), math.random(1, 6), math.random(1, 6); ck.dice = { d1, d2, d3 }
            local trp = (d1 == d2 and d2 == d3); local sum = d1 + d2 + d3; local mult = 0
            if ck.mode == "num" then local h = (d1==ck.pick and 1 or 0)+(d2==ck.pick and 1 or 0)+(d3==ck.pick and 1 or 0); mult = (h==3 and 6) or (h==2 and 3) or (h==1 and 2) or 0
            elseif ck.mode == "triple" then mult = trp and 20 or 0
            elseif ck.mode == "low" then mult = (not trp and sum <= 10) and 2 or 0
            elseif ck.mode == "high" then mult = (not trp and sum >= 11) and 2 or 0 end
            local pay = math.floor(bet * mult); st.chips = st.chips + pay; ck.won = (pay > bet)
            ck.status = (pay > bet) and string.format("%d-%d-%d WIN +%d CH", d1, d2, d3, pay - bet) or string.format("%d-%d-%d (%d) Lost", d1, d2, d3, sum)
            if ck.won then CasinoGames.pushFeed(kState, st, ck.status) end
        end
    elseif pfx == "fk_" then
        local fk = st.farkle
        local function rollFree()
            local avail = {}
            for i = 1, 6 do if not fk.locked[i] then fk.dice[i] = math.random(1, 6); fk.held[i] = false; avail[#avail + 1] = fk.dice[i] end end
            local maxP = DiceTables.scoreFarkleSet(avail)
            if maxP == 0 then
                fk.turnPts = 0; fk.locked = {}; fk.held = {}; fk.turn = fk.turn + 1
                if fk.turn > fk.maxTurns then
                    fk.active = false
                    local m = (fk.bank >= 3500 and 5) or (fk.bank >= 2500 and 3) or (fk.bank >= 1500 and 2) or 0
                    local pay = fk.bet * m; st.chips = st.chips + pay; fk.won = (pay > 0)
                    fk.status = fk.won and ("DONE " .. fk.bank .. "pts! +" .. pay .. " CH") or ("FARKLED END! Bank:" .. fk.bank)
                else
                    fk.status = "FARKLE! Turn " .. fk.turn .. " rolled"; rollFree()
                end
            else
                fk.status = "Tap scoring dice -> ROLL REST or BANK"
            end
        end
        if action == "fk_start" then
            if st.chips < fk.bet then fk.status = "Need " .. fk.bet .. " CH"; return end
            st.chips = st.chips - fk.bet; fk.active = true; fk.turn = 1; fk.bank = 0; fk.turnPts = 0; fk.locked = {}; fk.won = false; rollFree()
        elseif action == "fk_toggle" and fk.active and not fk.locked[data] then
            fk.held[data] = not fk.held[data]
        elseif action == "fk_roll" and fk.active then
            local sel = {}; for i = 1, 6 do if fk.held[i] and not fk.locked[i] then sel[#sel + 1] = fk.dice[i] end end
            local pts, ok = DiceTables.scoreFarkleSet(sel)
            if ok and pts > 0 then
                fk.turnPts = fk.turnPts + pts
                local allLocked = true
                for i = 1, 6 do if fk.held[i] then fk.locked[i] = true; fk.held[i] = false end; if not fk.locked[i] then allLocked = false end end
                if allLocked then fk.locked = {} end
                rollFree()
            end
        elseif action == "fk_bank" and fk.active then
            local sel = {}; for i = 1, 6 do if fk.held[i] and not fk.locked[i] then sel[#sel + 1] = fk.dice[i] end end
            local pts, ok = DiceTables.scoreFarkleSet(sel)
            local add = fk.turnPts + (ok and pts or 0)
            if add > 0 then
                fk.bank = fk.bank + add; fk.turnPts = 0; fk.locked = {}; fk.held = {}; fk.turn = fk.turn + 1
                if fk.turn > fk.maxTurns then
                    fk.active = false
                    local m = (fk.bank >= 3500 and 5) or (fk.bank >= 2500 and 3) or (fk.bank >= 1500 and 2) or 0
                    local pay = fk.bet * m; st.chips = st.chips + pay; fk.won = (pay > 0)
                    fk.status = fk.won and ("BANKED " .. fk.bank .. "pts! WON " .. pay .. " CH") or ("Finished " .. fk.bank .. "pts (<1500)")
                    if fk.won then CasinoGames.pushFeed(kState, st, fk.status) end
                else
                    rollFree(); fk.status = "Banked +" .. add .. "! Turn " .. fk.turn
                end
            end
        end
    elseif pfx == "yt_" then
        local yt = st.yacht
        if action == "yt_start" then
            if st.chips < yt.bet then yt.status = "Need " .. yt.bet .. " CH"; return end
            st.chips = st.chips - yt.bet; yt.active = true; yt.scores = {}; yt.held = {}; yt.rollsLeft = 2; yt.won = false
            for i = 1, 5 do yt.dice[i] = math.random(1, 6) end
            yt.status = "Tap dice to HOLD, or pick category"
        elseif action == "yt_hold" and yt.active then yt.held[data] = not yt.held[data]
        elseif action == "yt_roll" and yt.active and yt.rollsLeft > 0 then
            for i = 1, 5 do if not yt.held[i] then yt.dice[i] = math.random(1, 6) end end
            yt.rollsLeft = yt.rollsLeft - 1; yt.status = (yt.rollsLeft > 0) and ("Rolls left: " .. yt.rollsLeft) or "Pick a category!"
        elseif action == "yt_pick" and yt.active and not yt.scores[data] then
            yt.scores[data] = DiceTables.scoreYachtCat(yt.dice, data)
            local doneCnt, tot = 0, 0
            for _, v in pairs(yt.scores) do doneCnt = doneCnt + 1; tot = tot + v end
            if doneCnt >= #YACHT_CATS then
                yt.active = false
                local m = (tot >= 210 and 6) or (tot >= 165 and 3) or (tot >= 120 and 2) or 0
                local pay = yt.bet * m; st.chips = st.chips + pay; yt.won = (pay > 0)
                yt.status = yt.won and ("YACHT " .. tot .. "pts! +" .. pay .. " CH") or ("Score " .. tot .. " (<120)")
                if yt.won then CasinoGames.pushFeed(kState, st, yt.status) end
            else
                yt.held = {}; yt.rollsLeft = 2; for i = 1, 5 do yt.dice[i] = math.random(1, 6) end
                yt.status = "Scored " .. yt.scores[data] .. "! Next hand"
            end
        end
    elseif pfx == "p3_" then
        local p3 = st.poker3
        if action == "p3_deal" then
            if st.chips < p3.bet * 2 then p3.status = "Need " .. (p3.bet * 2) .. " CH (Ante+Play)"; return end
            st.chips = st.chips - p3.bet
            local dk = {}; for _, s in ipairs(SUITS) do for _, r in ipairs(RANKS) do dk[#dk + 1] = r .. s end end
            for i = #dk, 2, -1 do local j = math.random(1, i); dk[i], dk[j] = dk[j], dk[i] end
            p3.player = { dk[1], dk[2], dk[3] }; p3.dealer = { dk[4], dk[5], dk[6] }
            p3.active = true; p3.won = false; local _, nm = eval3Card(p3.player); p3.status = "You have " .. nm .. " - PLAY or FOLD"
        elseif action == "p3_fold" and p3.active then
            p3.active = false; p3.status = "Folded (-" .. p3.bet .. " CH)"
        elseif action == "p3_play" and p3.active then
            st.chips = st.chips - p3.bet; p3.active = false
            local ps, pn, bonus = eval3Card(p3.player); local ds, dn = eval3Card(p3.dealer)
            local dHi = math.max(RVAL[p3.dealer[1]:sub(1,1)], RVAL[p3.dealer[2]:sub(1,1)], RVAL[p3.dealer[3]:sub(1,1)])
            local bonusPay = p3.bet * bonus
            if dHi < 12 and ds < 2 * 1e6 then
                local pay = p3.bet * 3 + bonusPay; st.chips = st.chips + pay; p3.won = true
                p3.status = "Dealer No-Qual! +" .. (pay - p3.bet * 2) .. " CH (" .. pn .. ")"
            elseif ps > ds then
                local pay = p3.bet * 4 + bonusPay; st.chips = st.chips + pay; p3.won = true
                p3.status = pn .. " beats " .. dn .. "! +" .. (pay - p3.bet * 2) .. " CH"
            elseif ps == ds then
                local pay = p3.bet * 2 + bonusPay; st.chips = st.chips + pay
                p3.status = "Push (" .. pn .. ")"
            else
                st.chips = st.chips + bonusPay
                p3.status = "Dealer " .. dn .. " wins"
            end
            if p3.won then CasinoGames.pushFeed(kState, st, p3.status) end
        end
    end
end

return DiceTables

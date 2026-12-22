-- cave/casino/family_tables.lua
-- General Family Fun Tabletop Games for CaveTable Touchscreen Monitors (+ Go Fish Phone Hands!).
-- Includes: Go Fish (2-6P Phone/Seat), Connect 4 (2P/Bot), Shut the Box (1-4P 2d6),
-- Memory Match (4x4 1-4P), Mancala (2P/Bot wooden board), and Pig Dice 100 (1-4P/Bot).

local MonitorUI = require("cave.casino.ui")

local FamilyTables = {}

local RANKS = { "A", "2", "3", "4", "5", "6", "7", "8", "9", "T", "J", "Q", "K" }
local SUITS = { "S", "H", "D", "C" }

function FamilyTables.initStationFields(st)
    st.gofish = {
        started = false, deck = {},
        seats = {
            { id = "m:1", name = "Seat 1", hand = {}, books = {} },
            { id = "m:2", name = "Seat 2", hand = {}, books = {} },
            { id = "m:3", name = "Seat 3", hand = {}, books = {} },
            { id = "m:4", name = "Seat 4", hand = {}, books = {} },
        },
        turnIdx = 1, targetIdx = 2,
        selRankIdx = 1, peek = false, winner = nil, lastAction = "4 Seats Ready! Deal Go Fish or Connect",
    }
    st.c4 = {
        board = {}, vsBot = true, turn = 1, winner = 0, lastCol = nil,
        status = "Tap col 1-7 to drop RED disc",
    }
    for r = 1, 6 do st.c4.board[r] = { 0, 0, 0, 0, 0, 0, 0 } end
    st.shutbox = {
        started = false,
        seats = { { name = "P1", total = nil }, { name = "P2", total = nil }, { name = "P3", total = nil }, { name = "P4", total = nil } },
        turnIdx = 1,
        open = { true, true, true, true, true, true, true, true, true },
        picked = {}, d1 = 0, d2 = 0, rolled = false, winner = nil,
        status = "4 Players Ready! Tap START",
    }
    st.memory = {
        started = false, players = { "P1", "P2", "P3", "P4" }, scores = { 0, 0, 0, 0 }, turn = 1,
        cards = {}, matched = {}, pick1 = nil, pick2 = nil, mismatchLock = false,
        flips = 0, status = "Tap START for 4-Player Memory Match",
    }
    st.mancala = {
        pits = { 4,4,4,4,4,4, 0, 4,4,4,4,4,4, 0 },
        vsBot = true, turn = 1, over = false, status = "Tap bottom pit 1-6 to sow",
    }
    st.pig = {
        started = false, vsBot = true, seats = { { name = "P1", score = 0, isBot = false }, { name = "Bot", score = 0, isBot = true } },
        turnIdx = 1, turnPts = 0, lastRoll = nil, winner = nil, status = "Race to 100! Tap ROLL or +PLAYER",
    }
end

-- ====================
-- 1. GO FISH (2-6 PLAYERS + PHONE HANDS)
-- ====================
function FamilyTables.syncGoFishSeats(gf, st)
    if gf.started then return end
    local kept, seen = {}, {}
    for _, tp in ipairs(st.tablePlayers or {}) do
        local key = "p:" .. tostring(tp.phoneID)
        if not seen[key] then
            seen[key] = true
            kept[#kept + 1] = { id = key, name = tostring(tp.username or "Player"), phoneID = tp.phoneID, hand = {}, books = {} }
        end
    end
    for idx, s in ipairs(gf.seats or {}) do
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
            kept[#kept + 1] = { id = sId, name = "Seat " .. tostring(#kept + 1), phoneID = nil, hand = {}, books = {} }
        end
        pad = pad + 1
        if pad > 8 then break end
    end
    gf.seats = kept
end

local function extractGoFishBooks(seat)
    local cnt = {}
    for _, c in ipairs(seat.hand) do
        local r = c:sub(1, 1)
        cnt[r] = (cnt[r] or 0) + 1
    end
    local gained = {}
    for r, n in pairs(cnt) do
        if n >= 4 then
            local rem = {}
            for _, c in ipairs(seat.hand) do
                if c:sub(1, 1) ~= r then rem[#rem + 1] = c end
            end
            seat.hand = rem
            seat.books[#seat.books + 1] = r
            gained[#gained + 1] = r
        end
    end
    table.sort(seat.hand, function(a, b) return a < b end)
    return gained
end

local function getRankCounts(hand)
    local out = {}
    for _, r in ipairs(RANKS) do
        local n = 0
        for _, c in ipairs(hand or {}) do if c:sub(1, 1) == r then n = n + 1 end end
        if n > 0 then out[#out + 1] = { rank = r, count = n } end
    end
    return out
end

local function fixGoFishTarget(gf)
    local n = #gf.seats
    if n < 2 then gf.targetIdx = 1; return end
    if gf.targetIdx == gf.turnIdx or gf.targetIdx < 1 or gf.targetIdx > n or #gf.seats[gf.targetIdx].hand == 0 then
        for step = 1, n - 1 do
            local idx = ((gf.turnIdx - 1 + step) % n) + 1
            if #gf.seats[idx].hand > 0 then gf.targetIdx = idx; return end
        end
        gf.targetIdx = (gf.turnIdx % n) + 1
    end
end

local function finishCheckGoFish(gf)
    local anyCards = false
    for _, s in ipairs(gf.seats) do
        if #s.hand == 0 and #gf.deck > 0 then
            s.hand[1] = table.remove(gf.deck)
            extractGoFishBooks(s)
        end
        if #s.hand > 0 then anyCards = true end
    end
    if (#gf.deck == 0) and (not anyCards) then
        gf.started = false
        local best, wName = -1, "Tie"
        for _, s in ipairs(gf.seats) do
            if #s.books > best then best = #s.books; wName = s.name
            elseif #s.books == best then wName = wName .. "&" .. s.name end
        end
        gf.winner = wName
        gf.lastAction = wName .. " WINS (" .. best .. " Books)!"
        return true
    end
    return false
end

function FamilyTables.buildGoFishPrivate(gf, seat)
    local ranksHeld = getRankCounts(seat.hand)
    local cur = gf.seats[gf.turnIdx]
    local tgt = gf.seats[gf.targetIdx]
    local targets = {}
    for i, s in ipairs(gf.seats) do
        if s ~= seat then
            targets[#targets + 1] = { idx = i, name = s.name, cards = #s.hand, books = #s.books }
        end
    end
    return {
        game = "table_gofish",
        started = gf.started,
        winner = gf.winner,
        hand = seat.hand or {},
        ranks = ranksHeld,
        books = seat.books or {},
        deckLeft = #gf.deck,
        isMyTurn = gf.started and (cur == seat),
        turnName = cur and cur.name or "",
        targetName = tgt and tgt.name or "",
        targetIdx = gf.targetIdx,
        targets = targets,
        lastAction = gf.lastAction,
    }
end

function FamilyTables.drawGoFish(st)
    local gf = st.gofish
    FamilyTables.syncGoFishSeats(gf, st)
    MonitorUI.drawBackground(st, colors.green)
    MonitorUI.drawHeader(st, "Go Fish (Pond:" .. #gf.deck .. ")")
    local w, h = st.w, st.h

    local seats = gf.seats
    local seatStartY = (h >= 14) and 4 or 3
    local seatRowsUsed = 1
    if #seats == 0 then
        MonitorUI.centerAt(st, 1, seatStartY, w, "Link Phones (#" .. tostring(st.code) .. ") or +SEAT", colors.yellow, colors.green)
    else
        local perRow = (w >= 32) and 3 or ((w >= 20) and 2 or 1)
        local count = math.min(6, #seats)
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
                if bw >= 3 and sy <= h - 3 then
                    local isT = gf.started and (gf.turnIdx == i)
                    local isTgt = gf.started and (gf.targetIdx == i) and not isT
                    local bg = isT and colors.yellow or (isTgt and colors.cyan or colors.black)
                    local fg = (isT or isTgt) and colors.black or colors.white
                    local lbl = string.format("%s %dc/%dB", tostring(s.name):sub(1, math.max(1, bw - 6)), #s.hand, #s.books)
                    MonitorUI.addBtn(st, sx, sy, bw, 1, bg, fg, lbl, "gf_pick_tgt", i)
                end
            end
        end
    end

    local statY = math.max(seatStartY + seatRowsUsed + 1, h - 2)
    local midY = seatStartY + seatRowsUsed + ((h >= 16) and 1 or 0)
    if gf.started and midY < statY then
        local cur = seats[gf.turnIdx]
        local tgt = seats[gf.targetIdx]
        MonitorUI.centerAt(st, 1, midY, w, string.format("Turn:%s -> Ask:%s", cur and cur.name or "?", tgt and tgt.name or "?"), colors.white, colors.green)
        if cur and not cur.phoneID then
            local rkList = getRankCounts(cur.hand)
            if gf.selRankIdx > #rkList then gf.selRankIdx = 1 end
            if gf.peek then
                local rx = 2
                for idx, item in ipairs(rkList) do
                    local bw = 5
                    if rx + bw <= w - 1 and midY + 1 < statY then
                        local sel = (idx == gf.selRankIdx)
                        MonitorUI.addBtn(st, rx, midY + 1, bw, 1, sel and colors.yellow or colors.white, colors.black, item.rank .. "x" .. item.count, "gf_rank", idx)
                        rx = rx + bw + 1
                    end
                end
            elseif midY + 1 < statY then
                MonitorUI.centerAt(st, 1, midY + 1, w, "Local: tap PEEK to pick rank", colors.lightBlue, colors.green)
            end
            if midY + 2 < statY then
                MonitorUI.addBtn(st, math.max(2, math.floor(w / 2) - 5), midY + 2, math.min(10, w - 2), 1, colors.cyan, colors.black, gf.peek and "HIDE" or "PEEK", "gf_peek", nil)
            end
        elseif midY + 1 < statY then
            MonitorUI.centerAt(st, 1, midY + 1, w, "Cards on " .. (cur and cur.name or "") .. "'s Phone!", colors.lime, colors.green)
        end
    elseif midY < statY then
        MonitorUI.centerAt(st, 1, midY, w, gf.winner and ("WINNER: " .. gf.winner .. "!") or "Collect 4-of-a-Kind Books!", colors.yellow, colors.green)
    end

    MonitorUI.fillRect(st, 1, statY, w, 1, colors.black)
    MonitorUI.centerAt(st, 1, statY, w, tostring(gf.lastAction), gf.winner and colors.lime or colors.yellow, colors.black)

    if not gf.started then
        MonitorUI.btnRow(st, h, 1, {
            { bg = colors.cyan, fg = colors.black, l = "+ SEAT", a = "gf_join_local" },
            { bg = (#seats >= 2) and colors.lime or colors.gray, fg = colors.black, l = "DEAL GO FISH", a = "gf_start" },
        })
    else
        local cur = seats[gf.turnIdx]
        local rkList = (cur and not cur.phoneID) and getRankCounts(cur.hand) or {}
        local selR = rkList[gf.selRankIdx] and rkList[gf.selRankIdx].rank or "?"
        MonitorUI.btnRow(st, h, 1, {
            { bg = colors.cyan, fg = colors.black, l = "NEXT TGT", a = "gf_tgt" },
            { bg = (cur and not cur.phoneID and gf.peek) and colors.lime or colors.gray, fg = colors.black, l = "ASK " .. selR, a = "gf_ask_local" },
        })
    end
end

-- ====================
-- 2. CONNECT 4 (2P COUCH OR VS BOT)
-- ====================
local function checkC4Win(b, p)
    for r = 1, 6 do
        for c = 1, 4 do if b[r][c]==p and b[r][c+1]==p and b[r][c+2]==p and b[r][c+3]==p then return true end end
    end
    for r = 1, 3 do
        for c = 1, 7 do if b[r][c]==p and b[r+1][c]==p and b[r+2][c]==p and b[r+3][c]==p then return true end end
    end
    for r = 1, 3 do
        for c = 1, 4 do if b[r][c]==p and b[r+1][c+1]==p and b[r+2][c+2]==p and b[r+3][c+3]==p then return true end end
        for c = 4, 7 do if b[r][c]==p and b[r+1][c-1]==p and b[r+2][c-2]==p and b[r+3][c-3]==p then return true end end
    end
    return false
end

local function dropC4Piece(b, col, p)
    for r = 6, 1, -1 do
        if b[r][col] == 0 then b[r][col] = p; return r end
    end
    return nil
end

local function pickC4Bot(b)
    local order = { 4, 3, 5, 2, 6, 1, 7 }
    for _, c in ipairs(order) do
        local r = dropC4Piece(b, c, 2)
        if r then local w = checkC4Win(b, 2); b[r][c] = 0; if w then return c end end
    end
    for _, c in ipairs(order) do
        local r = dropC4Piece(b, c, 1)
        if r then local w = checkC4Win(b, 1); b[r][c] = 0; if w then return c end end
    end
    for _, c in ipairs(order) do if b[1][c] == 0 then return c end end
    return 1
end

function FamilyTables.drawConnect4(st)
    local c4 = st.c4
    MonitorUI.drawBackground(st, colors.black)
    MonitorUI.drawHeader(st, c4.vsBot and "Connect 4 (1P vs Bot)" or "Connect 4 (2P Couch)")
    local w, h = st.w, st.h

    local sy = h - 1
    local availH = math.max(6, sy - 3)
    local cellH = (availH >= 18) and 3 or ((availH >= 12) and 2 or 1)
    local cw = (w >= 46) and 5 or ((w >= 26) and 3 or 2)
    local boardW = 7 * cw
    local boardH = 6 * cellH
    local bx0 = math.max(1, math.floor((w - boardW) / 2) + 1)
    local by0 = 3 + math.max(0, math.floor((availH - boardH) / 2))

    MonitorUI.fillRect(st, bx0, by0, boardW, boardH, colors.blue)
    for c = 1, 7 do
        local cx = bx0 + (c - 1) * cw
        for r = 1, 6 do
            local ry = by0 + (r - 1) * cellH
            local v = c4.board[r][c]
            local bg = (v == 1) and colors.red or ((v == 2) and colors.yellow or colors.black)
            local lbl = (v == 1) and "R" or ((v == 2) and "Y" or " ")
            MonitorUI.addBtn(st, cx, ry, cw - (cw >= 3 and 1 or 0), cellH, bg, colors.white, lbl, "c4_drop", c)
        end
    end

    MonitorUI.fillRect(st, 1, sy, w, 1, colors.gray)
    MonitorUI.centerAt(st, 1, sy, w, c4.status, (c4.winner > 0) and colors.lime or colors.yellow, colors.gray)
    MonitorUI.btnRow(st, h, 1, {
        { bg = colors.cyan, fg = colors.black, l = c4.vsBot and "MODE: 1P BOT" or "MODE: 2P", a = "c4_mode" },
        { bg = colors.lime, fg = colors.black, l = "NEW BOARD", a = "c4_reset" },
    })
end

-- ====================
-- 3. SHUT THE BOX (1-4P CLASSIC 1..9 DICE)
-- ====================
function FamilyTables.hasShutBoxMove(open, sum)
    local function dfs(idx, rem)
        if rem == 0 then return true end
        if rem < 0 or idx > 9 then return false end
        if open[idx] and dfs(idx + 1, rem - idx) then return true end
        return dfs(idx + 1, rem)
    end
    return dfs(1, sum)
end

function FamilyTables.drawShutBox(st)
    local sb = st.shutbox
    MonitorUI.drawBackground(st, colors.brown)
    MonitorUI.drawHeader(st, "Shut the Box (1..9)")
    local w, h = st.w, st.h

    local pLine = ""
    for i, s in ipairs(sb.seats) do
        local sc = s.total and tostring(s.total) or ((sb.started and i == sb.turnIdx) and "*" or "-")
        pLine = pLine .. (i > 1 and " | " or "") .. s.name .. ":" .. sc
    end
    MonitorUI.centerAt(st, 1, (h >= 14) and 4 or 3, w, pLine, colors.yellow, colors.brown)

    local pickedSum = 0
    for i = 1, 9 do if sb.picked[i] then pickedSum = pickedSum + i end end
    local wrap = (w < 28)
    local tilesTop = (h >= 14) and 6 or 4
    local th = (not wrap and h >= 18) and 3 or ((not wrap and h >= 14) and 2 or 1)
    if wrap then
        local r1, r2 = {}, {}
        for i = 1, 5 do
            local isOpen = sb.open[i]
            r1[i] = { l = isOpen and tostring(i) or "X", a = (sb.started and sb.rolled and isOpen) and "sb_tile" or nil, d = i, bg = not isOpen and colors.black or (sb.picked[i] and colors.yellow or colors.lime), fg = not isOpen and colors.gray or colors.black }
        end
        for i = 6, 9 do
            local isOpen = sb.open[i]
            r2[i - 5] = { l = isOpen and tostring(i) or "X", a = (sb.started and sb.rolled and isOpen) and "sb_tile" or nil, d = i, bg = not isOpen and colors.black or (sb.picked[i] and colors.yellow or colors.lime), fg = not isOpen and colors.gray or colors.black }
        end
        MonitorUI.btnRow(st, tilesTop, 1, r1, 1, 1)
        MonitorUI.btnRow(st, tilesTop + 1, 1, r2, 1, 1)
    else
        local items = {}
        for i = 1, 9 do
            local isOpen = sb.open[i]
            items[i] = { l = isOpen and tostring(i) or "X", a = (sb.started and sb.rolled and isOpen) and "sb_tile" or nil, d = i, bg = not isOpen and colors.black or (sb.picked[i] and colors.yellow or colors.lime), fg = not isOpen and colors.gray or colors.black }
        end
        MonitorUI.btnRow(st, tilesTop, th, items, 1, 1)
    end

    local dy = tilesTop + (wrap and 2 or th) + ((h >= 15) and 1 or 0)
    local dSum = (sb.d1 or 0) + (sb.d2 or 0)
    local rollTxt = sb.rolled and string.format("DICE: %d+%d=%d (Sel:%d)", sb.d1, sb.d2, dSum, pickedSum) or "Tap ROLL DICE!"
    local sy = math.max(dy + 1, h - 2)
    if dy < sy then
        MonitorUI.centerAt(st, 1, dy, w, rollTxt, colors.white, colors.brown)
    end
    MonitorUI.fillRect(st, 1, sy, w, 1, colors.black)
    MonitorUI.centerAt(st, 1, sy, w, sb.status, colors.yellow, colors.black)

    if not sb.started then
        MonitorUI.btnRow(st, h, 1, {
            { bg = colors.cyan, fg = colors.black, l = "+P (" .. #sb.seats .. "/4)", a = "sb_addp" },
            { bg = colors.lime, fg = colors.black, l = "START BOX", a = "sb_start" },
        })
    elseif not sb.rolled then
        MonitorUI.addBtn(st, 2, h, math.max(8, w - 2), 1, colors.lime, colors.black, "ROLL DICE", "sb_roll", nil)
    else
        local canShut = (pickedSum == dSum and dSum > 0)
        MonitorUI.btnRow(st, h, 1, {
            { bg = canShut and colors.lime or colors.gray, fg = colors.black, l = "SHUT!", a = "sb_shut" },
            { bg = colors.orange, fg = colors.black, l = "END TURN", a = "sb_end" },
        })
    end
end

-- ====================
-- 4. MEMORY MATCH (4x4 COUCH PARTY)
-- ====================
local MEM_PAIRS = {
    { tag = "SUN", bg = colors.yellow, fg = colors.black },
    { tag = "GEM", bg = colors.cyan, fg = colors.black },
    { tag = "STR", bg = colors.orange, fg = colors.black },
    { tag = "HRT", bg = colors.red, fg = colors.white },
    { tag = "OAK", bg = colors.lime, fg = colors.black },
    { tag = "SEA", bg = colors.blue, fg = colors.white },
    { tag = "CRN", bg = colors.magenta, fg = colors.white },
    { tag = "ICE", bg = colors.lightBlue, fg = colors.black },
}

function FamilyTables.drawMemory(st)
    local mm = st.memory
    MonitorUI.drawBackground(st, colors.green)
    MonitorUI.drawHeader(st, "Memory Match (4x4)")
    local w, h = st.w, st.h

    local scStr = "Flips:" .. mm.flips
    if #mm.players > 1 then
        scStr = ""
        for i, nm in ipairs(mm.players) do
            scStr = scStr .. (i == mm.turn and ">" or "") .. nm .. ":" .. (mm.scores[i] or 0) .. " "
        end
    end
    MonitorUI.centerAt(st, 1, 3, w, scStr, colors.yellow, colors.green)

    local sy = h - 1
    local availH = math.max(4, sy - 4)
    local bh = (availH >= 15) and 3 or ((availH >= 11) and 2 or 1)
    local rowGap = (bh >= 2 and (4 * bh + 3) <= availH) and 1 or 0
    local gridH = 4 * bh + 3 * rowGap
    local gy0 = 4 + math.max(0, math.floor((availH - gridH) / 2))
    local colGap = (w >= 20) and 1 or 0
    local bw = math.max(2, math.min(10, math.floor((w - (colGap * 3) - (colGap == 1 and 2 or 0)) / 4)))
    local gx0 = math.max(1, math.floor((w - (4 * bw + 3 * colGap)) / 2) + 1)

    for i = 1, 16 do
        local row = math.floor((i - 1) / 4); local col = (i - 1) % 4
        local x = gx0 + col * (bw + colGap); local y = gy0 + row * (bh + rowGap)
        local shown = mm.matched[i] or (mm.pick1 == i) or (mm.pick2 == i)
        local p = mm.cards[i] and MEM_PAIRS[mm.cards[i]] or nil
        if shown and p then
            MonitorUI.addBtn(st, x, y, bw, bh, p.bg, p.fg, mm.matched[i] and ("*" .. p.tag) or p.tag, mm.started and "mm_pick" or nil, i)
        else
            MonitorUI.addBtn(st, x, y, bw, bh, colors.blue, colors.lightBlue, "?" .. i, mm.started and "mm_pick" or nil, i)
        end
    end

    MonitorUI.fillRect(st, 1, sy, w, 1, colors.black)
    MonitorUI.centerAt(st, 1, sy, w, mm.status, colors.yellow, colors.black)
    if not mm.started then
        MonitorUI.btnRow(st, h, 1, {
            { bg = colors.cyan, fg = colors.black, l = "+P (" .. #mm.players .. "/4)", a = "mm_addp" },
            { bg = colors.lime, fg = colors.black, l = "DEAL 4x4", a = "mm_start" },
        })
    elseif mm.mismatchLock then
        MonitorUI.addBtn(st, 2, h, math.max(8, w - 2), 1, colors.orange, colors.black, "OK - HIDE & NEXT", "mm_pick", 0)
    else
        MonitorUI.addBtn(st, 2, h, math.max(8, w - 2), 1, colors.gray, colors.white, "RESTART 4x4", "mm_start", nil)
    end
end

-- ====================
-- 5. MANCALA & 6. PIG DICE 100
-- ====================
function FamilyTables.drawMancala(st)
    local mc = st.mancala
    MonitorUI.drawBackground(st, colors.brown)
    MonitorUI.drawHeader(st, mc.vsBot and "Mancala (1P vs Bot)" or "Mancala (2P Couch)")
    local w, h = st.w, st.h
    local storeW = (w >= 34) and 4 or ((w >= 24) and 3 or 2)
    local gap = (w >= 30) and 1 or 0
    local pw = math.max(1, math.floor((w - (storeW * 2) - 7 * gap - ((w >= 26) and 2 or 0)) / 6))
    local totalW = storeW * 2 + 6 * pw + 7 * gap
    local gx0 = math.max(1, math.floor((w - totalW) / 2) + 1)
    local sy = math.min(h - 2, (h >= 16) and 12 or (h - 2))
    local boardTop = (h >= 14) and 5 or 3
    local pitH = (h >= 16) and 2 or 1
    local rowGap = (h >= 14) and 1 or 0
    local boardH = pitH * 2 + rowGap

    MonitorUI.addBtn(st, gx0, boardTop, storeW, boardH, colors.black, colors.cyan, (storeW >= 4 and "P2:" or "") .. mc.pits[14], nil, nil)
    for col = 1, 6 do
        local p2Idx = 14 - col
        local p1Idx = col
        local px = gx0 + storeW + gap + (col - 1) * (pw + gap)
        MonitorUI.addBtn(st, px, boardTop, pw, pitH, (mc.turn == 2 and not mc.vsBot and mc.pits[p2Idx] > 0) and colors.cyan or colors.gray, colors.white, tostring(mc.pits[p2Idx]), "mc_sow", p2Idx)
        MonitorUI.addBtn(st, px, boardTop + pitH + rowGap, pw, pitH, (mc.turn == 1 and mc.pits[p1Idx] > 0) and colors.lime or colors.gray, (mc.turn == 1 and mc.pits[p1Idx] > 0) and colors.black or colors.white, tostring(mc.pits[p1Idx]), "mc_sow", p1Idx)
    end
    MonitorUI.addBtn(st, gx0 + storeW + gap + 6 * (pw + gap), boardTop, storeW, boardH, colors.black, colors.lime, (storeW >= 4 and "P1:" or "") .. mc.pits[7], nil, nil)

    MonitorUI.fillRect(st, 1, sy, w, 1, colors.black)
    MonitorUI.centerAt(st, 1, sy, w, mc.status, colors.yellow, colors.black)
    MonitorUI.btnRow(st, h, 1, {
        { bg = colors.cyan, fg = colors.black, l = mc.vsBot and "MODE: 1P BOT" or "MODE: 2P", a = "mc_mode" },
        { bg = colors.lime, fg = colors.black, l = "NEW BOARD", a = "mc_reset" },
    })
end

function FamilyTables.drawPig(st)
    local pg = st.pig
    MonitorUI.drawBackground(st, colors.green)
    MonitorUI.drawHeader(st, "Pig Dice (First to 100)")
    local w, h = st.w, st.h

    local sy = h - 2
    local dieY = sy - 1
    local rowStep = (h >= 16) and 2 or 1
    local startY = (h >= 14) and 4 or 3
    for i, s in ipairs(pg.seats) do
        local isT = pg.started and (i == pg.turnIdx)
        local row = startY + (i - 1) * rowStep
        if row < dieY then
            local fill = math.min(10, math.floor((s.score / 100) * 10))
            local bar = (w >= 26) and (" [" .. string.rep("#", fill) .. string.rep("-", 10 - fill) .. "]") or ""
            MonitorUI.fillRect(st, 2, row, math.max(8, w - 2), 1, isT and colors.yellow or colors.black)
            MonitorUI.writeAt(st, 3, row, string.format("%-5s %3d/100%s", s.name:sub(1, 5), s.score, bar), isT and colors.black or colors.white, isT and colors.yellow or colors.black)
        end
    end

    if dieY > startY then
        MonitorUI.centerAt(st, 1, dieY, w, string.format("Die:[%s]  Pot:+%d", tostring(pg.lastRoll or "?"), pg.turnPts), colors.white, colors.green)
    end
    MonitorUI.fillRect(st, 1, sy, w, 1, colors.black)
    MonitorUI.centerAt(st, 1, sy, w, pg.status, pg.winner and colors.lime or colors.yellow, colors.black)

    if not pg.started then
        MonitorUI.btnRow(st, h, 1, {
            { bg = colors.cyan, fg = colors.black, l = "+ SEAT", a = "pg_addp" },
            { bg = colors.orange, fg = colors.black, l = pg.vsBot and "BOT:ON" or "BOT:OFF", a = "pg_bot" },
            { bg = colors.lime, fg = colors.black, l = "START", a = "pg_start" },
        })
    else
        MonitorUI.btnRow(st, h, 1, {
            { bg = colors.lime, fg = colors.black, l = "ROLL 1d6", a = "pg_roll" },
            { bg = (pg.turnPts > 0) and colors.yellow or colors.gray, fg = colors.black, l = "HOLD (+" .. pg.turnPts .. ")", a = "pg_hold" },
        })
    end
end

-- ====================
-- DISPATCH HANDLER
-- ====================
function FamilyTables.handleAction(st, kState, action, data, phoneID)
    local pfx = action:sub(1, 3)
    if pfx == "gf_" then
        local gf = st.gofish
        if action == "gf_join_local" and not gf.started and #gf.seats < 6 then
            local idx = #gf.seats + 1
            gf.seats[idx] = { id = "m:" .. idx, name = "Seat " .. idx, phoneID = nil, hand = {}, books = {} }
            gf.lastAction = "Seat " .. idx .. " joined Pond"
        elseif action == "gf_start" then
            if #gf.seats < 2 then gf.lastAction = "Need 2+ seats!"; return end
            gf.deck = {}
            for _, su in ipairs(SUITS) do for _, rk in ipairs(RANKS) do gf.deck[#gf.deck + 1] = rk .. su end end
            for i = #gf.deck, 2, -1 do local j = math.random(1, i); gf.deck[i], gf.deck[j] = gf.deck[j], gf.deck[i] end
            local dealN = (#gf.seats <= 3) and 7 or 5
            for _, s in ipairs(gf.seats) do
                s.hand = {}; s.books = {}
                for _ = 1, dealN do if #gf.deck > 0 then s.hand[#s.hand + 1] = table.remove(gf.deck) end end
                extractGoFishBooks(s)
            end
            gf.started = true; gf.winner = nil; gf.turnIdx = 1; gf.selRankIdx = 1; gf.peek = false
            fixGoFishTarget(gf)
            gf.lastAction = "Dealt! " .. gf.seats[1].name .. "'s turn"
        elseif gf.started then
            local cur = gf.seats[gf.turnIdx]
            if phoneID and cur.phoneID ~= phoneID then return end
            if action == "gf_peek" then gf.peek = not gf.peek
            elseif action == "gf_rank" then gf.selRankIdx = data
            elseif action == "gf_tgt" then
                gf.targetIdx = (gf.targetIdx % #gf.seats) + 1
                if gf.targetIdx == gf.turnIdx then gf.targetIdx = (gf.targetIdx % #gf.seats) + 1 end
            elseif action == "gf_pick_tgt" and data ~= gf.turnIdx and gf.seats[data] then
                gf.targetIdx = data
            elseif action == "gf_ask_local" or action == "gf_ask" then
                local askRank = nil
                local tIdx = gf.targetIdx
                if action == "gf_ask" and type(data) == "table" then
                    askRank = tostring(data.rank or "")
                    if data.targetIdx and gf.seats[data.targetIdx] and data.targetIdx ~= gf.turnIdx then tIdx = data.targetIdx end
                else
                    local rkList = getRankCounts(cur.hand)
                    askRank = rkList[gf.selRankIdx] and rkList[gf.selRankIdx].rank or nil
                end
                local tgt = gf.seats[tIdx]
                if not askRank or askRank == "" or not tgt or tgt == cur then return end
                local matched, remain = {}, {}
                for _, c in ipairs(tgt.hand) do
                    if c:sub(1, 1) == askRank then matched[#matched + 1] = c else remain[#remain + 1] = c end
                end
                if #matched > 0 then
                    tgt.hand = remain
                    for _, c in ipairs(matched) do cur.hand[#cur.hand + 1] = c end
                    local gotBooks = extractGoFishBooks(cur)
                    gf.lastAction = cur.name .. " got " .. #matched .. "x" .. askRank .. " from " .. tgt.name .. (#gotBooks > 0 and (" [BOOK!]") or "")
                else
                    if #gf.deck > 0 then
                        local drawn = table.remove(gf.deck)
                        cur.hand[#cur.hand + 1] = drawn
                        local gotBooks = extractGoFishBooks(cur)
                        if drawn:sub(1, 1) == askRank then
                            gf.lastAction = "GO FISH! " .. cur.name .. " drew " .. askRank .. "! Go again" .. (#gotBooks > 0 and " [BOOK!]" or "")
                        else
                            gf.lastAction = "GO FISH! " .. cur.name .. " drew 1 card"
                            gf.turnIdx = (gf.turnIdx % #gf.seats) + 1
                            gf.peek = false; gf.selRankIdx = 1; fixGoFishTarget(gf)
                        end
                    else
                        gf.lastAction = "Pond empty! Pass turn"
                        gf.turnIdx = (gf.turnIdx % #gf.seats) + 1
                        gf.peek = false; gf.selRankIdx = 1; fixGoFishTarget(gf)
                    end
                end
                finishCheckGoFish(gf)
            end
        end
    elseif pfx == "c4_" then
        local c4 = st.c4
        if action == "c4_reset" or action == "c4_mode" then
            if action == "c4_mode" then c4.vsBot = not c4.vsBot end
            for r = 1, 6 do c4.board[r] = { 0, 0, 0, 0, 0, 0, 0 } end
            c4.turn = 1; c4.winner = 0; c4.status = "Tap col 1-7 to drop RED disc"
        elseif action == "c4_drop" and c4.winner == 0 then
            local row = dropC4Piece(c4.board, data, c4.turn)
            if not row then c4.status = "Column " .. data .. " full!"; return end
            if checkC4Win(c4.board, c4.turn) then
                c4.winner = c4.turn; c4.status = (c4.turn == 1 and "RED" or "YELLOW") .. " WINS CONNECT 4!"
                return
            end
            local full = true
            for c = 1, 7 do if c4.board[1][c] == 0 then full = false; break end end
            if full then c4.winner = 3; c4.status = "Board Full - DRAW!"; return end
            if c4.vsBot then
                local bc = pickC4Bot(c4.board)
                dropC4Piece(c4.board, bc, 2)
                if checkC4Win(c4.board, 2) then c4.winner = 2; c4.status = "BOT (YELLOW) WINS!"; return end
                c4.turn = 1; c4.status = "Bot dropped #" .. bc .. " -> Your turn"
            else
                c4.turn = (c4.turn == 1) and 2 or 1
                c4.status = (c4.turn == 1 and "RED" or "YELLOW") .. "'s turn"
            end
        end
    elseif pfx == "sb_" then
        local sb = st.shutbox
        if action == "sb_addp" and not sb.started and #sb.seats < 4 then
            sb.seats[#sb.seats + 1] = { name = "P" .. (#sb.seats + 1), total = nil }
        elseif action == "sb_start" then
            sb.started = true; sb.turnIdx = 1; sb.winner = nil
            for _, s in ipairs(sb.seats) do s.total = nil end
            sb.open = { true, true, true, true, true, true, true, true, true }; sb.picked = {}; sb.rolled = false
            sb.status = sb.seats[1].name .. ": Tap ROLL DICE"
        elseif action == "sb_roll" and sb.started and not sb.rolled then
            local hiOpen = sb.open[7] or sb.open[8] or sb.open[9]
            sb.d1 = math.random(1, 6); sb.d2 = hiOpen and math.random(1, 6) or 0
            sb.rolled = true; sb.picked = {}
            local sum = sb.d1 + sb.d2
            if not FamilyTables.hasShutBoxMove(sb.open, sum) then
                sb.status = "Rolled " .. sum .. " - NO MOVES! Tap END TURN"
            else
                sb.status = "Select tiles summing to " .. sum
            end
        elseif action == "sb_tile" and sb.started and sb.rolled and sb.open[data] then
            sb.picked[data] = not sb.picked[data]
        elseif action == "sb_shut" and sb.started and sb.rolled then
            local pSum = 0
            for i = 1, 9 do if sb.picked[i] then pSum = pSum + i end end
            if pSum == (sb.d1 + sb.d2) and pSum > 0 then
                for i = 1, 9 do if sb.picked[i] then sb.open[i] = false; sb.picked[i] = false end end
                sb.rolled = false
                local rem = 0
                for i = 1, 9 do if sb.open[i] then rem = rem + i end end
                if rem == 0 then
                    sb.seats[sb.turnIdx].total = 0; sb.started = false; sb.winner = sb.seats[sb.turnIdx].name
                    sb.status = sb.winner .. " SHUT THE BOX (0)!!"
                else
                    sb.status = "Shut! Roll again (" .. rem .. " left)"
                end
            end
        elseif action == "sb_end" and sb.started and sb.rolled then
            local rem = 0
            for i = 1, 9 do if sb.open[i] then rem = rem + i end end
            sb.seats[sb.turnIdx].total = rem
            if sb.turnIdx >= #sb.seats then
                sb.started = false
                local best, wName = 999, "Tie"
                for _, s in ipairs(sb.seats) do
                    if (s.total or 999) < best then best = s.total; wName = s.name end
                end
                sb.winner = wName; sb.status = wName .. " WINS (" .. best .. " pts left)!"
            else
                sb.turnIdx = sb.turnIdx + 1
                sb.open = { true, true, true, true, true, true, true, true, true }; sb.picked = {}; sb.rolled = false
                sb.status = sb.seats[sb.turnIdx].name .. "'s turn! Tap ROLL"
            end
        end
    elseif pfx == "mm_" then
        local mm = st.memory
        if action == "mm_addp" and not mm.started and #mm.players < 4 then
            mm.players[#mm.players + 1] = "P" .. (#mm.players + 1)
        elseif action == "mm_start" then
            mm.cards = {}
            for p = 1, 8 do mm.cards[#mm.cards + 1] = p; mm.cards[#mm.cards + 1] = p end
            for i = 16, 2, -1 do local j = math.random(1, i); mm.cards[i], mm.cards[j] = mm.cards[j], mm.cards[i] end
            mm.matched = {}; mm.pick1 = nil; mm.pick2 = nil; mm.mismatchLock = false; mm.flips = 0; mm.turn = 1
            mm.scores = {}; for i = 1, #mm.players do mm.scores[i] = 0 end
            mm.started = true; mm.status = mm.players[1] .. ": Flip 2 cards!"
        elseif action == "mm_pick" and mm.started then
            if mm.mismatchLock then
                mm.pick1 = nil; mm.pick2 = nil; mm.mismatchLock = false
                mm.turn = (mm.turn % #mm.players) + 1
                mm.status = mm.players[mm.turn] .. "'s turn!"
                return
            end
            if data < 1 or data > 16 or mm.matched[data] or data == mm.pick1 then return end
            if not mm.pick1 then
                mm.pick1 = data; mm.status = "Pick 2nd card!"
            else
                mm.pick2 = data; mm.flips = mm.flips + 1
                if mm.cards[mm.pick1] == mm.cards[mm.pick2] then
                    mm.matched[mm.pick1] = true; mm.matched[mm.pick2] = true
                    mm.scores[mm.turn] = (mm.scores[mm.turn] or 0) + 1
                    mm.pick1 = nil; mm.pick2 = nil
                    local done = 0
                    for i = 1, 16 do if mm.matched[i] then done = done + 1 end end
                    if done == 16 then
                        mm.started = false
                        local best, wName = -1, mm.players[1]
                        for i, nm in ipairs(mm.players) do if (mm.scores[i] or 0) > best then best = mm.scores[i]; wName = nm end end
                        mm.status = (#mm.players > 1) and (wName .. " WINS (" .. best .. " pairs)!") or ("CLEARED in " .. mm.flips .. " flips!")
                    else
                        mm.status = "MATCH! " .. mm.players[mm.turn] .. " goes again!"
                    end
                else
                    mm.mismatchLock = true; mm.status = "NO MATCH - Memorize & Tap OK"
                end
            end
        end
    elseif pfx == "mc_" then
        local mc = st.mancala
        local function sowPit(pitIdx)
            local p = mc.turn
            if (p == 1 and (pitIdx < 1 or pitIdx > 6)) or (p == 2 and (pitIdx < 8 or pitIdx > 13)) then return end
            local seeds = mc.pits[pitIdx]; if seeds <= 0 then return end
            mc.pits[pitIdx] = 0
            local pos = pitIdx
            while seeds > 0 do
                pos = (pos % 14) + 1
                if not ((p == 1 and pos == 14) or (p == 2 and pos == 7)) then
                    mc.pits[pos] = mc.pits[pos] + 1
                    seeds = seeds - 1
                end
            end
            local extra = (p == 1 and pos == 7) or (p == 2 and pos == 14)
            if not extra and mc.pits[pos] == 1 then
                local ownSide = (p == 1 and pos >= 1 and pos <= 6) or (p == 2 and pos >= 8 and pos <= 13)
                local opp = 14 - pos
                if ownSide and mc.pits[opp] > 0 then
                    local cap = mc.pits[opp] + 1; mc.pits[opp] = 0; mc.pits[pos] = 0
                    local store = (p == 1) and 7 or 14
                    mc.pits[store] = mc.pits[store] + cap
                end
            end
            local s1, s2 = 0, 0
            for i = 1, 6 do s1 = s1 + mc.pits[i] end
            for i = 8, 13 do s2 = s2 + mc.pits[i] end
            if s1 == 0 or s2 == 0 then
                for i = 1, 6 do mc.pits[7] = mc.pits[7] + mc.pits[i]; mc.pits[i] = 0 end
                for i = 8, 13 do mc.pits[14] = mc.pits[14] + mc.pits[i]; mc.pits[i] = 0 end
                mc.over = true
                if mc.pits[7] > mc.pits[14] then mc.status = "P1 WINS " .. mc.pits[7] .. "-" .. mc.pits[14] .. "!"
                elseif mc.pits[14] > mc.pits[7] then mc.status = "P2 WINS " .. mc.pits[14] .. "-" .. mc.pits[7] .. "!"
                else mc.status = "TIE GAME " .. mc.pits[7] .. "-" .. mc.pits[14] end
                return
            end
            if extra then
                mc.status = (p == 1 and "P1" or "P2") .. " LANDED IN STORE! Extra turn!"
            else
                mc.turn = (p == 1) and 2 or 1
                mc.status = (mc.turn == 1 and "P1 (Bottom)" or "P2 (Top)") .. "'s turn"
            end
            if not mc.over and mc.vsBot and mc.turn == 2 then
                local choices = {}
                for i = 8, 13 do if mc.pits[i] > 0 then choices[#choices + 1] = i end end
                if #choices > 0 then sowPit(choices[math.random(1, #choices)]) end
            end
        end
        if action == "mc_reset" or action == "mc_mode" then
            if action == "mc_mode" then mc.vsBot = not mc.vsBot end
            mc.pits = { 4,4,4,4,4,4, 0, 4,4,4,4,4,4, 0 }; mc.turn = 1; mc.over = false
            mc.status = "Tap bottom pit 1-6 to sow"
        elseif action == "mc_sow" and not mc.over then
            sowPit(data)
        end
    elseif pfx == "pg_" then
        local pg = st.pig
        local function advancePig()
            pg.turnPts = 0
            pg.turnIdx = (pg.turnIdx % #pg.seats) + 1
            local cur = pg.seats[pg.turnIdx]
            if cur.isBot then
                local botPts = 0
                while botPts < 18 and (cur.score + botPts) < 100 do
                    local d = math.random(1, 6); pg.lastRoll = d
                    if d == 1 then botPts = 0; pg.status = "Bot rolled 1 (PIG)! Your turn"; pg.turnIdx = (pg.turnIdx % #pg.seats) + 1; return end
                    botPts = botPts + d
                end
                cur.score = cur.score + botPts
                if cur.score >= 100 then pg.started = false; pg.winner = cur.name; pg.status = "BOT WINS (" .. cur.score .. ")!"; return end
                pg.turnIdx = (pg.turnIdx % #pg.seats) + 1
                pg.status = "Bot held +" .. botPts .. " -> " .. pg.seats[pg.turnIdx].name .. "'s turn"
            else
                pg.status = cur.name .. "'s turn!"
            end
        end
        if action == "pg_bot" and not pg.started then
            pg.vsBot = not pg.vsBot
            pg.seats = pg.vsBot and { { name = "P1", score = 0, isBot = false }, { name = "Bot", score = 0, isBot = true } }
                or { { name = "P1", score = 0, isBot = false }, { name = "P2", score = 0, isBot = false } }
        elseif action == "pg_addp" and not pg.started and #pg.seats < 4 then
            pg.vsBot = false
            pg.seats[#pg.seats + 1] = { name = "P" .. (#pg.seats + 1), score = 0, isBot = false }
        elseif action == "pg_start" then
            pg.started = true; pg.winner = nil; pg.turnIdx = 1; pg.turnPts = 0; pg.lastRoll = nil
            for _, s in ipairs(pg.seats) do s.score = 0 end
            pg.status = pg.seats[1].name .. ": Roll or Hold!"
        elseif action == "pg_roll" and pg.started then
            local d = math.random(1, 6); pg.lastRoll = d
            if d == 1 then
                pg.status = pg.seats[pg.turnIdx].name .. " rolled 1 (PIG)!"
                advancePig()
            else
                pg.turnPts = pg.turnPts + d
                pg.status = "Rolled " .. d .. "! Bank +" .. pg.turnPts .. " or roll?"
            end
        elseif action == "pg_hold" and pg.started and pg.turnPts > 0 then
            local cur = pg.seats[pg.turnIdx]
            cur.score = cur.score + pg.turnPts
            if cur.score >= 100 then
                pg.started = false; pg.winner = cur.name; pg.status = cur.name .. " WINS (" .. cur.score .. " pts)!"
            else
                advancePig()
            end
        end
    end
end

return FamilyTables

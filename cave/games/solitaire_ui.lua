-- cave/games/solitaire_ui.lua
-- Classic Draw-1 Klondike Solitaire for 26x20 CaveOS Pocket Computers.
-- Supports touch, keyboard, undo, auto-foundation, auto-complete, and persistent stats.

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")
local Notify = require("cave.os.notify")

local SolitaireUI = {}

local RANKS = { "A", "2", "3", "4", "5", "6", "7", "8", "9", "T", "J", "Q", "K" }
local SUITS = { "S", "H", "C", "D" }
local IS_RED = { H = true, D = true, S = false, C = false }
local COL_XS = { 3, 6, 9, 12, 15, 18, 21 }
local FOUND_XS = { 12, 15, 18, 21 }
local STATS_PATH = ((config.paths and config.paths.dataRoot) or "/cave_data") .. "/solitaire_stats.tbl"

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    if fg then term.setTextColor(fg) end
    if bg then term.setBackgroundColor(bg) end
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function loadStats()
    local s = Storage.loadTable(STATS_PATH, { wins = 0, games = 0, bestMoves = nil })
    if type(s) ~= "table" then return { wins = 0, games = 0, bestMoves = nil } end
    s.wins = math.floor(tonumber(s.wins) or 0)
    s.games = math.floor(tonumber(s.games) or 0)
    return s
end

local function saveStats(s)
    Storage.saveTable(STATS_PATH, s)
end

local function makeDeck()
    local d = {}
    for _, s in ipairs(SUITS) do
        for r = 1, 13 do
            d[#d + 1] = { rank = r, suit = s, code = RANKS[r] .. s, faceUp = false }
        end
    end
    for i = #d, 2, -1 do
        local j = math.random(1, i)
        d[i], d[j] = d[j], d[i]
    end
    return d
end

local function copyGame(g)
    return Storage.deepCopy(g)
end

local function newGame()
    local deck = makeDeck()
    local cols = {}
    for c = 1, 7 do
        cols[c] = {}
        for r = 1, c do
            local card = table.remove(deck)
            card.faceUp = (r == c)
            cols[c][#cols[c] + 1] = card
        end
    end
    return {
        stock = deck,
        waste = {},
        found = { {}, {}, {}, {} },
        cols = cols,
        moves = 0,
        won = false,
    }
end

local function canPlaceOnFound(card, fPile)
    if not card then return false end
    if #fPile == 0 then return card.rank == 1 end
    local top = fPile[#fPile]
    return card.suit == top.suit and card.rank == top.rank + 1
end

local function canPlaceOnCol(card, tPile)
    if not card then return false end
    if #tPile == 0 then return card.rank == 13 end
    local top = tPile[#tPile]
    if not top.faceUp then return false end
    return (IS_RED[card.suit] ~= IS_RED[top.suit]) and (card.rank == top.rank - 1)
end

local function drawCardCell(x, y, card, selected)
    term.setCursorPos(x, y)
    if not card then
        term.setBackgroundColor(colors.green)
        term.setTextColor(colors.lime)
        term.write("__")
    elseif not card.faceUp then
        term.setBackgroundColor(colors.blue)
        term.setTextColor(colors.lightBlue)
        term.write("##")
    else
        local bg = selected and colors.yellow or colors.white
        local fg = IS_RED[card.suit] and colors.red or colors.black
        term.setBackgroundColor(bg)
        term.setTextColor(fg)
        term.write(card.code)
    end
end

local function isWon(g)
    return #g.found[1] == 13 and #g.found[2] == 13 and #g.found[3] == 13 and #g.found[4] == 13
end

local function canAutoComplete(g)
    if #g.stock > 0 or #g.waste > 0 then return false end
    for c = 1, 7 do
        for r = 1, #g.cols[c] do
            if not g.cols[c][r].faceUp then return false end
        end
    end
    return not isWon(g)
end

function SolitaireUI.run(settings, theme)
    math.randomseed((Storage.nowEpoch and Storage.nowEpoch() or os.time()) % 2147483647)
    local stats = loadStats()
    stats.games = stats.games + 1
    saveStats(stats)

    local g = newGame()
    local history = {}
    local sel = nil -- { zone = "waste"|"col"|"found", col = n, idx = n }
    local status = "Tap card/col or [D]Draw"
    local colScroll = 0

    local function pushHistory()
        history[#history + 1] = copyGame(g)
        if #history > 30 then table.remove(history, 1) end
    end

    local function flipTop(colIdx)
        local p = g.cols[colIdx]
        if #p > 0 and not p[#p].faceUp then p[#p].faceUp = true end
    end

    local function tryMoveToFound(card, removeFn)
        for fi = 1, 4 do
            if canPlaceOnFound(card, g.found[fi]) then
                pushHistory()
                removeFn()
                g.found[fi][#g.found[fi] + 1] = card
                g.moves = g.moves + 1
                status = card.code .. " -> Found"
                if isWon(g) and not g.won then
                    g.won = true
                    stats.wins = stats.wins + 1
                    if not stats.bestMoves or g.moves < stats.bestMoves then
                        stats.bestMoves = g.moves
                    end
                    saveStats(stats)
                    status = "YOU WIN in " .. g.moves .. " moves!"
                end
                return true
            end
        end
        return false
    end

    local function autoStepFoundation()
        if #g.waste > 0 then
            local card = g.waste[#g.waste]
            if tryMoveToFound(card, function() table.remove(g.waste) end) then
                sel = nil
                return true
            end
        end
        for c = 1, 7 do
            local col = g.cols[c]
            if #col > 0 then
                local card = col[#col]
                if card.faceUp and tryMoveToFound(card, function() table.remove(col); flipTop(c) end) then
                    sel = nil
                    return true
                end
            end
        end
        status = "No Foundation move"
        return false
    end

    local function runAutoComplete()
        local stepped = false
        while not isWon(g) do
            local moved = false
            for c = 1, 7 do
                local col = g.cols[c]
                if #col > 0 then
                    local card = col[#col]
                    if tryMoveToFound(card, function() table.remove(col) end) then
                        moved = true
                        stepped = true
                        break
                    end
                end
            end
            if not moved then break end
        end
        sel = nil
        if not stepped then status = "Finish uncovering first" end
    end

    local function drawStock()
        pushHistory()
        sel = nil
        if #g.stock > 0 then
            local card = table.remove(g.stock)
            card.faceUp = true
            g.waste[#g.waste + 1] = card
            g.moves = g.moves + 1
            status = "Drew " .. card.code
        elseif #g.waste > 0 then
            while #g.waste > 0 do
                local card = table.remove(g.waste)
                card.faceUp = false
                g.stock[#g.stock + 1] = card
            end
            g.moves = g.moves + 1
            status = "Recycled stock"
        else
            table.remove(history)
            status = "Stock empty"
        end
    end

    local function moveSelectionToCol(destCol)
        if not sel then return false end
        if sel.zone == "waste" then
            local card = g.waste[#g.waste]
            if canPlaceOnCol(card, g.cols[destCol]) then
                pushHistory()
                table.remove(g.waste)
                g.cols[destCol][#g.cols[destCol] + 1] = card
                g.moves = g.moves + 1
                sel = nil
                status = card.code .. " -> Col " .. destCol
                return true
            end
        elseif sel.zone == "found" then
            local fPile = g.found[sel.col]
            local card = fPile[#fPile]
            if canPlaceOnCol(card, g.cols[destCol]) then
                pushHistory()
                table.remove(fPile)
                g.cols[destCol][#g.cols[destCol] + 1] = card
                g.moves = g.moves + 1
                sel = nil
                status = card.code .. " -> Col " .. destCol
                return true
            end
        elseif sel.zone == "col" and sel.col ~= destCol then
            local srcPile = g.cols[sel.col]
            local lead = srcPile[sel.idx]
            if canPlaceOnCol(lead, g.cols[destCol]) then
                pushHistory()
                for i = sel.idx, #srcPile do
                    g.cols[destCol][#g.cols[destCol] + 1] = srcPile[i]
                end
                for i = #srcPile, sel.idx, -1 do
                    table.remove(srcPile, i)
                end
                flipTop(sel.col)
                g.moves = g.moves + 1
                sel = nil
                status = lead.code .. " -> Col " .. destCol
                return true
            end
        end
        return false
    end

    local function drawBoard()
        local w, h = term.getSize()
        term.setBackgroundColor(colors.green)
        term.clear()
        writePad(1, string.format(" Solitaire M:%-3d  W:%d", g.moves, stats.wins), colors.black, colors.yellow)

        -- Row 2 labels
        term.setBackgroundColor(colors.green); term.setTextColor(colors.lime)
        term.setCursorPos(3, 2); term.write("DK WD")
        term.setCursorPos(12, 2); term.write("F1 F2 F3 F4")
        term.setTextColor(colors.yellow)
        term.setCursorPos(1, 2); term.write("+")
        term.setCursorPos(w, 2); term.write("+")

        -- Stock (x=3) & Waste (x=6) on row 3
        term.setCursorPos(3, 3)
        if #g.stock > 0 then
            term.setBackgroundColor(colors.blue); term.setTextColor(colors.yellow); term.write("##")
        else
            term.setBackgroundColor(colors.black); term.setTextColor(colors.lime); term.write("<>")
        end
        drawCardCell(6, 3, g.waste[#g.waste], sel and sel.zone == "waste")

        -- 4 Foundations on row 3
        for fi = 1, 4 do
            local fp = g.found[fi]
            drawCardCell(FOUND_XS[fi], 3, fp[#fp], sel and sel.zone == "found" and sel.col == fi)
        end

        -- Column headers on row 4
        term.setBackgroundColor(colors.green); term.setTextColor(colors.yellow)
        for c = 1, 7 do
            term.setCursorPos(COL_XS[c], 4)
            term.write(" " .. c)
        end

        -- Tableau rows 5..17 (13 rows)
        local maxRows = 13
        local maxLen = 0
        for c = 1, 7 do if #g.cols[c] > maxLen then maxLen = #g.cols[c] end end
        if colScroll > math.max(0, maxLen - maxRows) then
            colScroll = math.max(0, maxLen - maxRows)
        end
        for r = 1, maxRows do
            local cardRow = colScroll + r
            local y = 4 + r
            for c = 1, 7 do
                local card = g.cols[c][cardRow]
                local isSel = (sel and sel.zone == "col" and sel.col == c and cardRow >= sel.idx)
                if card then
                    drawCardCell(COL_XS[c], y, card, isSel)
                elseif cardRow == 1 then
                    drawCardCell(COL_XS[c], y, nil, false)
                end
            end
        end

        if maxLen > maxRows then
            term.setCursorPos(24, 5); term.setBackgroundColor(colors.green); term.setTextColor(colors.yellow)
            term.write(colScroll > 0 and "^" or " ")
            term.setCursorPos(24, 17); term.write((colScroll + maxRows < maxLen) and "v" or " ")
        end

        local selTag = ""
        if sel then
            if sel.zone == "waste" and g.waste[#g.waste] then selTag = "[" .. g.waste[#g.waste].code .. "] "
            elseif sel.zone == "col" and g.cols[sel.col][sel.idx] then selTag = "[" .. g.cols[sel.col][sel.idx].code .. "] "
            elseif sel.zone == "found" and g.found[sel.col][#g.found[sel.col]] then selTag = "[" .. g.found[sel.col][#g.found[sel.col]].code .. "] "
            end
        end
        local autoTag = canAutoComplete(g) and " [A]WIN!" or ""
        writePad(19, " " .. (selTag .. status .. autoTag):sub(1, w - 2), colors.white, colors.black)
        writePad(h, "[D]Drw [F]Up [Z]Un [N]New Q", colors.black, colors.lightGray)
        Notify.drawBanner(term, theme)
    end

    while true do
        drawBoard()
        local ev, a, b, c = os.pullEvent()
        if ev == "char" then
            local ch = tostring(a):lower()
            if ch == "q" then
                return
            elseif ch == "d" then
                drawStock()
            elseif ch == "f" then
                if not autoStepFoundation() then
                    -- try sending currently selected top card
                    if sel and sel.zone == "col" and sel.idx == #g.cols[sel.col] then
                        local card = g.cols[sel.col][sel.idx]
                        tryMoveToFound(card, function() table.remove(g.cols[sel.col]); flipTop(sel.col); sel = nil end)
                    end
                end
            elseif ch == "a" and canAutoComplete(g) then
                runAutoComplete()
            elseif ch == "z" or ch == "u" then
                if #history > 0 then
                    g = table.remove(history)
                    sel = nil
                    status = "Undid move"
                else
                    status = "Nothing to undo"
                end
            elseif ch == "n" then
                g = newGame()
                history = {}
                sel = nil
                colScroll = 0
                stats.games = stats.games + 1
                saveStats(stats)
                status = "New deal"
            elseif ch == "w" then
                if #g.waste > 0 then
                    if sel and sel.zone == "waste" then
                        local card = g.waste[#g.waste]
                        if not tryMoveToFound(card, function() table.remove(g.waste) end) then
                            sel = nil
                        else
                            sel = nil
                        end
                    else
                        sel = { zone = "waste" }
                        status = "Picked Waste " .. g.waste[#g.waste].code
                    end
                end
            elseif ch >= "1" and ch <= "7" then
                local colNum = tonumber(ch)
                if sel then
                    if sel.zone == "col" and sel.col == colNum then
                        local pile = g.cols[colNum]
                        if #pile > 0 and sel.idx == #pile then
                            local card = pile[#pile]
                            tryMoveToFound(card, function() table.remove(pile); flipTop(colNum) end)
                        end
                        sel = nil
                    elseif not moveSelectionToCol(colNum) then
                        status = "Cannot move there"
                        sel = nil
                    end
                else
                    local pile = g.cols[colNum]
                    if #pile > 0 then
                        local topFaceIdx = #pile
                        while topFaceIdx > 1 and pile[topFaceIdx - 1].faceUp do
                            topFaceIdx = topFaceIdx - 1
                        end
                        sel = { zone = "col", col = colNum, idx = topFaceIdx }
                        status = "Selected " .. pile[topFaceIdx].code
                    end
                end
            end
        elseif ev == "key" then
            if a == keys.escape then return
            elseif a == keys.space then drawStock()
            elseif a == keys.up then colScroll = math.max(0, colScroll - 1)
            elseif a == keys.down then colScroll = colScroll + 1 end
        elseif ev == "mouse_scroll" then
            colScroll = math.max(0, colScroll + a)
        elseif ev == "mouse_click" then
            local _, h = term.getSize()
            if c == h then
                if b <= 6 then drawStock()
                elseif b <= 12 then autoStepFoundation()
                elseif b <= 18 then
                    if #history > 0 then g = table.remove(history); sel = nil; status = "Undid move" end
                elseif b <= 24 then
                    g = newGame(); history = {}; sel = nil; colScroll = 0
                    stats.games = stats.games + 1; saveStats(stats); status = "New deal"
                else
                    return
                end
            elseif c == 19 and canAutoComplete(g) then
                runAutoComplete()
            elseif c == 3 then
                if b >= 3 and b <= 4 then
                    drawStock()
                elseif b >= 6 and b <= 7 then
                    if #g.waste > 0 then
                        if sel and sel.zone == "waste" then
                            local card = g.waste[#g.waste]
                            tryMoveToFound(card, function() table.remove(g.waste) end)
                            sel = nil
                        else
                            sel = { zone = "waste" }
                            status = "Picked " .. g.waste[#g.waste].code
                        end
                    end
                else
                    for fi = 1, 4 do
                        local fx = FOUND_XS[fi]
                        if b >= fx and b <= fx + 1 then
                            if sel then
                                if sel.zone == "waste" then
                                    local card = g.waste[#g.waste]
                                    if canPlaceOnFound(card, g.found[fi]) then
                                        pushHistory(); table.remove(g.waste); g.found[fi][#g.found[fi] + 1] = card; g.moves = g.moves + 1; sel = nil
                                        if isWon(g) and not g.won then g.won = true; stats.wins = stats.wins + 1; saveStats(stats); status = "YOU WIN!" end
                                    else sel = nil end
                                elseif sel.zone == "col" and sel.idx == #g.cols[sel.col] then
                                    local card = g.cols[sel.col][sel.idx]
                                    if canPlaceOnFound(card, g.found[fi]) then
                                        pushHistory(); table.remove(g.cols[sel.col]); flipTop(sel.col); g.found[fi][#g.found[fi] + 1] = card; g.moves = g.moves + 1; sel = nil
                                        if isWon(g) and not g.won then g.won = true; stats.wins = stats.wins + 1; saveStats(stats); status = "YOU WIN!" end
                                    else sel = nil end
                                else
                                    sel = nil
                                end
                            elseif #g.found[fi] > 0 then
                                sel = { zone = "found", col = fi }
                                status = "Picked Found " .. g.found[fi][#g.found[fi]].code
                            end
                            break
                        end
                    end
                end
            elseif c >= 4 and c <= 17 then
                if b >= 24 and c == 5 then
                    colScroll = math.max(0, colScroll - 1)
                elseif b >= 24 and c == 17 then
                    colScroll = colScroll + 1
                else
                    local hitCol = nil
                    for col = 1, 7 do
                        if b >= COL_XS[col] and b <= COL_XS[col] + 1 then hitCol = col; break end
                    end
                    if hitCol then
                        local cardRow = (c >= 5) and (colScroll + (c - 4)) or 0
                        local pile = g.cols[hitCol]
                        if sel then
                            if sel.zone == "col" and sel.col == hitCol then
                                if #pile > 0 and sel.idx == #pile then
                                    local card = pile[#pile]
                                    tryMoveToFound(card, function() table.remove(pile); flipTop(hitCol) end)
                                end
                                sel = nil
                            elseif not moveSelectionToCol(hitCol) then
                                if cardRow >= 1 and cardRow <= #pile and pile[cardRow].faceUp then
                                    sel = { zone = "col", col = hitCol, idx = cardRow }
                                    status = "Picked " .. pile[cardRow].code
                                else
                                    status = "Invalid move"
                                    sel = nil
                                end
                            end
                        else
                            if cardRow >= 1 and cardRow <= #pile and pile[cardRow].faceUp then
                                sel = { zone = "col", col = hitCol, idx = cardRow }
                                status = "Picked " .. pile[cardRow].code
                            elseif #pile > 0 and pile[#pile].faceUp then
                                sel = { zone = "col", col = hitCol, idx = #pile }
                                status = "Picked " .. pile[#pile].code
                            end
                        end
                    end
                end
            end
        end
    end
end

return SolitaireUI

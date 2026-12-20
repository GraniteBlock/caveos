-- pebble/chess/board_ui.lua
-- Responsive chessboard renderer & touch coordinate mapper.
-- On 26x20 Advanced Pocket Computers: renders exact 3x2 character tiles (18x18 px = 1:1 square!).
-- On larger Advanced Monitors: scales tiles dynamically with side-by-side move history.
-- Defaults to crisp high-contrast letter pieces (K/Q/R/B/N/P), with live Unicode toggle.

local Board = require("pebble.core.board")
local Notation = require("pebble.core.notation")

local BoardUI = {}

local UNICODE_WHITE = { K = "\226\153\148", Q = "\226\153\149", R = "\226\153\150", B = "\226\153\151", N = "\226\153\152", P = "\226\153\153" }
local UNICODE_BLACK = { K = "\226\153\154", Q = "\226\153\155", R = "\226\153\156", B = "\226\153\157", N = "\226\153\158", P = "\226\153\159" }

function BoardUI.computeLayout(target, orientation, showHistory)
    local w, h = target.getSize()
    local isPocket = (w <= 28 and h <= 22)

    if isPocket then
        -- Exact 3x2 cells per square => 24x16 board + 1 rank col + 1 file row = 25x17
        -- Fits perfectly inside 26x20 with top opponent bar + bottom turn & action bars!
        return {
            screenW = w,
            screenH = h,
            originX = 2,
            originY = 2,
            tileW = 3,
            tileH = 2,
            orientation = orientation or "white",
            sidePanel = false,
            compact = true,
        }
    end

    -- Monitor / wide terminal: reserve room for history panel when wide enough.
    local reserveRight = (showHistory and w >= 48) and 18 or 0
    local availW = w - reserveRight - 3
    local availH = h - 5
    local tileW = math.max(2, math.floor(availW / 8))
    local tileH = math.max(1, math.floor(availH / 8))

    -- Keep visual aspect ratio close to square (CC cells are ~2:3)
    if tileW > tileH * 2 then
        tileW = math.max(2, tileH * 2)
    elseif tileH * 3 > tileW * 2 then
        tileH = math.max(1, math.floor(tileW * 2 / 3))
    end

    return {
        screenW = w,
        screenH = h,
        originX = 3,
        originY = 3,
        tileW = tileW,
        tileH = tileH,
        orientation = orientation or "white",
        sidePanel = reserveRight > 0,
        panelX = 3 + tileW * 8 + 2,
        panelW = reserveRight - 1,
        compact = false,
    }
end

local function pieceGlyph(piece, pieceStyle)
    if not piece then return " " end
    if pieceStyle == "unicode" then
        if piece.color == "white" then
            return UNICODE_WHITE[piece.type] or piece.type
        else
            return UNICODE_BLACK[piece.type] or piece.type:lower()
        end
    end
    return piece.color == "white" and piece.type:upper() or piece.type:lower()
end

function BoardUI.squareFromPoint(layout, x, y)
    local rx = x - layout.originX
    local ry = y - layout.originY
    if rx < 0 or ry < 0 then return nil end
    local col = math.floor(rx / layout.tileW) + 1
    local row = math.floor(ry / layout.tileH) + 1
    if col < 1 or col > 8 or row < 1 or row > 8 then return nil end

    local file, rank
    if layout.orientation == "black" then
        file = 9 - col
        rank = row
    else
        file = col
        rank = 9 - row
    end
    return Board.toSquare(file, rank)
end

function BoardUI.draw(target, matchSnap, theme, opts)
    opts = opts or {}
    local layout = BoardUI.computeLayout(target, opts.orientation, opts.showHistory)
    local board = matchSnap.board
    local selected = opts.selectedSquare
    local legalMap = opts.legalMap or {} -- toSquare -> { capture = bool }
    local cursorSq = opts.cursorSquare
    local lastMove = matchSnap.lastMove
    local sideToMove = matchSnap.sideToMove
    local pieceStyle = opts.pieceStyle or "letters"

    local bTheme = theme.board
    local pTheme = theme.pieces
    local ui = theme.interface

    local checkSq = nil
    if matchSnap.inCheck then
        local kf, kr = Board.findKing(board, sideToMove)
        if kf then checkSq = Board.toSquare(kf, kr) end
    end

    target.setBackgroundColor(ui.background)
    target.clear()

    -- Top bar: opponent / match header
    target.setCursorPos(1, 1)
    target.setBackgroundColor(ui.panel)
    target.setTextColor(ui.text)
    local topName = layout.orientation == "white"
        and ((matchSnap.black and matchSnap.black.username or "Black") .. " [B]")
        or ((matchSnap.white and matchSnap.white.username or "White") .. " [W]")
    local badge = matchSnap.inCheck and " !" or (opts.spectating and " SP" or "")
    local header = " " .. topName .. badge
    if #header > layout.screenW then header = header:sub(1, layout.screenW) end
    target.write(header .. string.rep(" ", math.max(0, layout.screenW - #header)))

    -- Draw 8x8 board
    for row = 1, 8 do
        local rank = layout.orientation == "black" and row or (9 - row)
        local screenY = layout.originY + (row - 1) * layout.tileH

        -- Rank label on left
        if opts.showCoordinates ~= false then
            target.setCursorPos(layout.originX - 1, screenY)
            target.setBackgroundColor(ui.background)
            target.setTextColor(ui.muted)
            target.write(tostring(rank))
        end

        for col = 1, 8 do
            local file = layout.orientation == "black" and (9 - col) or col
            local sq = Board.toSquare(file, rank)
            local screenX = layout.originX + (col - 1) * layout.tileW
            local piece = Board.get(board, file, rank)

            local isLight = ((file + rank) % 2 == 1)
            local bg = isLight and bTheme.light or bTheme.dark
            local marker = nil

            if lastMove and (sq == lastMove.from or sq == lastMove.to) then
                bg = bTheme.lastMove
            end
            if legalMap[sq] then
                if legalMap[sq].capture then
                    bg = bTheme.capture
                    marker = "x"
                else
                    bg = bTheme.legal
                    marker = "."
                end
            end
            if sq == selected then
                bg = bTheme.selected
            end
            if sq == checkSq then
                bg = bTheme.check
            end

            local fg = pTheme.white
            if piece then
                fg = piece.color == "white" and pTheme.white or pTheme.black
            else
                fg = isLight and pTheme.black or pTheme.white
            end

            local glyph = piece and pieceGlyph(piece, pieceStyle) or (marker or " ")

            -- Draw tile rectangle (exact 3x2 on pocket computer = true visual square!)
            for ty = 0, layout.tileH - 1 do
                target.setCursorPos(screenX, screenY + ty)
                target.setBackgroundColor(bg)
                target.setTextColor(fg)
                if ty == 0 then
                    if layout.tileW >= 3 then
                        local left = (sq == cursorSq) and "[" or " "
                        local right = (sq == cursorSq) and "]" or " "
                        target.write(left .. glyph .. right .. string.rep(" ", layout.tileW - 3))
                    elseif layout.tileW == 2 then
                        target.write(glyph .. ((sq == cursorSq) and "<" or " "))
                    else
                        target.write(glyph)
                    end
                else
                    local pad = string.rep(" ", layout.tileW)
                    if sq == cursorSq and layout.tileW >= 3 then
                        pad = "[" .. string.rep(" ", layout.tileW - 2) .. "]"
                    elseif marker and piece and layout.tileW >= 3 then
                        -- Non-hue-only cue for captures on top of existing piece
                        pad = " " .. marker .. string.rep(" ", layout.tileW - 2)
                    end
                    target.write(pad)
                end
            end
        end
    end

    -- File labels under board
    local fileY = layout.originY + 8 * layout.tileH
    if opts.showCoordinates ~= false and fileY <= layout.screenH then
        target.setBackgroundColor(ui.background)
        target.setTextColor(ui.muted)
        for col = 1, 8 do
            local file = layout.orientation == "black" and (9 - col) or col
            local fx = layout.originX + (col - 1) * layout.tileW + math.floor(layout.tileW / 2)
            target.setCursorPos(fx, fileY)
            target.write(Board.FILES[file])
        end
    end

    -- Side move history on wide monitors
    if layout.sidePanel and opts.showHistory ~= false then
        target.setBackgroundColor(ui.background)
        target.setTextColor(ui.muted)
        target.setCursorPos(layout.panelX, 3)
        target.write("MOVES")
        local pairs = Notation.formatPairs(matchSnap.moveHistory or {})
        local maxLines = layout.screenH - 6
        local startIdx = math.max(1, #pairs - maxLines + 1)
        for i = startIdx, #pairs do
            target.setCursorPos(layout.panelX, 4 + (i - startIdx))
            target.setTextColor(ui.text)
            target.write(pairs[i]:sub(1, layout.panelW))
        end
    end

    -- Status line (row 19 on 26x20 pocket)
    local statusY = layout.screenH - 1
    target.setCursorPos(1, statusY)
    target.setBackgroundColor(ui.background)
    local statusStr = opts.statusLine
    if not statusStr or statusStr == "" then
        local turnTag = sideToMove == "white" and "WHITE" or "BLACK"
        if matchSnap.inCheck then
            statusStr = "CHECK! " .. turnTag
        else
            statusStr = "TURN: " .. turnTag
        end
    end
    target.setTextColor(matchSnap.inCheck and ui.error or ui.accent)
    statusStr = " " .. statusStr
    if #statusStr > layout.screenW then statusStr = statusStr:sub(1, layout.screenW) end
    target.write(statusStr .. string.rep(" ", math.max(0, layout.screenW - #statusStr)))

    -- Bottom action bar (row 20 on 26x20 pocket)
    target.setCursorPos(1, layout.screenH)
    target.setBackgroundColor(ui.panel)
    target.setTextColor(ui.text)
    local bar = opts.spectating
        and " [H]Hist [O]Flip [Q]Back"
        or " [H]Hist [R]Res [D]Drw [Q]"
    if #bar > layout.screenW then bar = bar:sub(1, layout.screenW) end
    target.write(bar .. string.rep(" ", math.max(0, layout.screenW - #bar)))

    return layout
end

return BoardUI

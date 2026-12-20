-- pebble/core/notation.lua
-- Formats Standard Algebraic Notation (SAN) and move lists from chess positions.

local Board = require("pebble.core.board")
local Chess = require("pebble.core.chess")

local Notation = {}

function Notation.formatSAN(positionBefore, move, positionAfter)
    if move.castle == "K" then
        local san = "O-O"
        local st = Chess.getGameStatus(positionAfter)
        if st.status == "checkmate" then return san .. "#"
        elseif st.inCheck then return san .. "+" end
        return san
    elseif move.castle == "Q" then
        local san = "O-O-O"
        local st = Chess.getGameStatus(positionAfter)
        if st.status == "checkmate" then return san .. "#"
        elseif st.inCheck then return san .. "+" end
        return san
    end

    local piece = Board.get(positionBefore.board, move.fromFile, move.fromRank)
    if not piece then return move.uci end

    local san = ""
    if piece.type == "P" then
        if move.capture then
            san = Board.FILES[move.fromFile] .. "x" .. move.to
        else
            san = move.to
        end
        if move.promotion then
            san = san .. "=" .. move.promotion
        end
    else
        san = piece.type
        -- Disambiguate if another piece of the same type can reach move.to
        local all = Chess.getAllLegalMoves(positionBefore, piece.color)
        local sameFile = false
        local sameRank = false
        local conflict = false
        for i = 1, #all do
            local other = all[i]
            if other.to == move.to and other.from ~= move.from then
                local op = Board.get(positionBefore.board, other.fromFile, other.fromRank)
                if op and op.type == piece.type and op.color == piece.color then
                    conflict = true
                    if other.fromFile == move.fromFile then sameFile = true end
                    if other.fromRank == move.fromRank then sameRank = true end
                end
            end
        end
        if conflict then
            if not sameFile then
                san = san .. Board.FILES[move.fromFile]
            elseif not sameRank then
                san = san .. tostring(move.fromRank)
            else
                san = san .. move.from
            end
        end
        if move.capture then
            san = san .. "x"
        end
        san = san .. move.to
    end

    local st = Chess.getGameStatus(positionAfter)
    if st.status == "checkmate" then
        san = san .. "#"
    elseif st.inCheck then
        san = san .. "+"
    end
    return san
end

function Notation.formatPairs(moveHistory)
    local lines = {}
    for i = 1, #moveHistory, 2 do
        local num = math.floor((i + 1) / 2)
        local w = moveHistory[i] and (moveHistory[i].san or moveHistory[i].uci) or ""
        local b = moveHistory[i + 1] and (moveHistory[i + 1].san or moveHistory[i + 1].uci) or ""
        if b ~= "" then
            lines[#lines + 1] = string.format("%d. %s %s", num, w, b)
        else
            lines[#lines + 1] = string.format("%d. %s", num, w)
        end
    end
    return lines
end

return Notation

-- pebble/core/board.lua
-- Pure 8x8 board helpers and coordinate conversion (no UI or network dependencies).

local Board = {}

local FILES = { "a", "b", "c", "d", "e", "f", "g", "h" }
local FILE_INDEX = { a = 1, b = 2, c = 3, d = 4, e = 5, f = 6, g = 7, h = 8 }

Board.FILES = FILES

function Board.inBounds(file, rank)
    return type(file) == "number" and type(rank) == "number"
        and file >= 1 and file <= 8 and rank >= 1 and rank <= 8
        and math.floor(file) == file and math.floor(rank) == rank
end

function Board.toSquare(file, rank)
    if not Board.inBounds(file, rank) then return nil end
    return FILES[file] .. tostring(rank)
end

function Board.parseSquare(sq)
    if type(sq) ~= "string" or #sq ~= 2 then return nil, nil end
    local f = FILE_INDEX[sq:sub(1, 1):lower()]
    local r = tonumber(sq:sub(2, 2))
    if not f or not r or r < 1 or r > 8 or math.floor(r) ~= r then
        return nil, nil
    end
    return f, r
end

function Board.empty()
    local b = {}
    for r = 1, 8 do
        b[r] = {}
    end
    return b
end

function Board.clone(board)
    local copy = {}
    for r = 1, 8 do
        local row = {}
        local srcRow = board[r]
        if srcRow then
            for f = 1, 8 do
                local p = srcRow[f]
                if p then
                    row[f] = {
                        type = p.type,
                        color = p.color,
                        moved = p.moved and true or false,
                    }
                end
            end
        end
        copy[r] = row
    end
    return copy
end

function Board.get(board, file, rank)
    if not Board.inBounds(file, rank) then return nil end
    local row = board[rank]
    return row and row[file] or nil
end

function Board.set(board, file, rank, piece)
    if not Board.inBounds(file, rank) then return end
    if not board[rank] then board[rank] = {} end
    board[rank][file] = piece
end

function Board.standard()
    local b = Board.empty()
    local back = { "R", "N", "B", "Q", "K", "B", "N", "R" }
    for f = 1, 8 do
        b[1][f] = { type = back[f], color = "white", moved = false }
        b[2][f] = { type = "P", color = "white", moved = false }
        b[7][f] = { type = "P", color = "black", moved = false }
        b[8][f] = { type = back[f], color = "black", moved = false }
    end
    return b
end

function Board.findKing(board, color)
    for r = 1, 8 do
        local row = board[r]
        if row then
            for f = 1, 8 do
                local p = row[f]
                if p and p.type == "K" and p.color == color then
                    return f, r
                end
            end
        end
    end
    return nil, nil
end

function Board.oppositeColor(color)
    if color == "white" then return "black" end
    return "white"
end

return Board

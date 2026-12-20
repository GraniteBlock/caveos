-- pebble/core/chess.lua
-- Complete, authoritative pure Lua chess engine (CC:Tweaked Lua 5.2 compatible).
-- Zero UI, zero networking, zero AI.
-- Implements all standard rules: castling, en passant, promotion, check, checkmate,
-- stalemate, insufficient material, 50-move rule, threefold repetition, FEN, and perft.

local Board = require("pebble.core.board")

local Chess = {}

local KNIGHT_OFFSETS = {
    { 1, 2 }, { 2, 1 }, { 2, -1 }, { 1, -2 },
    { -1, -2 }, { -2, -1 }, { -2, 1 }, { -1, 2 },
}

local KING_OFFSETS = {
    { 1, 0 }, { 1, 1 }, { 0, 1 }, { -1, 1 },
    { -1, 0 }, { -1, -1 }, { 0, -1 }, { 1, -1 },
}

local ORTHO_DIRS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }
local DIAG_DIRS = { { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }
local PROMO_PIECES = { "Q", "R", "B", "N" }
local VALID_PROMO = { Q = true, R = true, B = true, N = true }

local function copyCastling(c)
    return {
        whiteK = c.whiteK and true or false,
        whiteQ = c.whiteQ and true or false,
        blackK = c.blackK and true or false,
        blackQ = c.blackQ and true or false,
    }
end

local function copyTable(t)
    local out = {}
    if t then
        for k, v in pairs(t) do
            out[k] = v
        end
    end
    return out
end

local function castlingString(c)
    local s = ""
    if c.whiteK then s = s .. "K" end
    if c.whiteQ then s = s .. "Q" end
    if c.blackK then s = s .. "k" end
    if c.blackQ then s = s .. "q" end
    return s == "" and "-" or s
end

local function boardPlacementFEN(board)
    local ranks = {}
    for r = 8, 1, -1 do
        local empty = 0
        local rowStr = ""
        for f = 1, 8 do
            local p = board[r] and board[r][f]
            if not p then
                empty = empty + 1
            else
                if empty > 0 then
                    rowStr = rowStr .. tostring(empty)
                    empty = 0
                end
                local ch = p.color == "white" and p.type:upper() or p.type:lower()
                rowStr = rowStr .. ch
            end
        end
        if empty > 0 then rowStr = rowStr .. tostring(empty) end
        ranks[#ranks + 1] = rowStr
    end
    return table.concat(ranks, "/")
end

local function hasLegalEnPassantPawn(board, sideToMove, epSquare)
    if not epSquare then return false end
    local ef, er = Board.parseSquare(epSquare)
    if not ef then return false end
    local pawnRank = sideToMove == "white" and (er - 1) or (er + 1)
    if pawnRank < 1 or pawnRank > 8 then return false end
    for _, df in ipairs({ -1, 1 }) do
        local pf = ef + df
        if pf >= 1 and pf <= 8 then
            local p = Board.get(board, pf, pawnRank)
            if p and p.type == "P" and p.color == sideToMove then
                return true
            end
        end
    end
    return false
end

function Chess.repetitionKey(position)
    local ep = "-"
    if position.enPassant and hasLegalEnPassantPawn(position.board, position.sideToMove, position.enPassant) then
        ep = position.enPassant
    end
    return boardPlacementFEN(position.board)
        .. " " .. (position.sideToMove == "white" and "w" or "b")
        .. " " .. castlingString(position.castling)
        .. " " .. ep
end

function Chess.getFEN(position)
    local ep = position.enPassant or "-"
    return boardPlacementFEN(position.board)
        .. " " .. (position.sideToMove == "white" and "w" or "b")
        .. " " .. castlingString(position.castling)
        .. " " .. ep
        .. " " .. tostring(position.halfmoveClock or 0)
        .. " " .. tostring(position.fullmoveNumber or 1)
end

function Chess.newGame()
    local pos = {
        board = Board.standard(),
        sideToMove = "white",
        castling = { whiteK = true, whiteQ = true, blackK = true, blackQ = true },
        enPassant = nil,
        halfmoveClock = 0,
        fullmoveNumber = 1,
        repetitionHistory = {},
        lastMove = nil,
    }
    pos.repetitionHistory[Chess.repetitionKey(pos)] = 1
    return pos
end

function Chess.clonePosition(position)
    return {
        board = Board.clone(position.board),
        sideToMove = position.sideToMove,
        castling = copyCastling(position.castling),
        enPassant = position.enPassant,
        halfmoveClock = position.halfmoveClock or 0,
        fullmoveNumber = position.fullmoveNumber or 1,
        repetitionHistory = copyTable(position.repetitionHistory),
        lastMove = position.lastMove and copyTable(position.lastMove) or nil,
    }
end

function Chess.loadFEN(fen)
    if type(fen) ~= "string" then return nil, "FEN must be string" end
    local parts = {}
    for token in fen:gmatch("%S+") do
        parts[#parts + 1] = token
    end
    if #parts < 4 then return nil, "FEN missing required fields" end

    local b = Board.empty()
    local rank = 8
    local file = 1
    for i = 1, #parts[1] do
        local ch = parts[1]:sub(i, i)
        if ch == "/" then
            if file ~= 9 then return nil, "Invalid FEN rank width" end
            rank = rank - 1
            file = 1
        elseif ch:match("[1-8]") then
            file = file + tonumber(ch)
        elseif ch:match("[PNBRQKpnbrqk]") then
            if rank < 1 or file > 8 then return nil, "FEN out of bounds" end
            local isWhite = ch == ch:upper()
            b[rank][file] = {
                type = ch:upper(),
                color = isWhite and "white" or "black",
                moved = true,
            }
            file = file + 1
        else
            return nil, "Invalid FEN character: " .. ch
        end
    end
    if rank ~= 1 or file ~= 9 then return nil, "Incomplete FEN board" end

    local side
    if parts[2] == "w" then side = "white"
    elseif parts[2] == "b" then side = "black"
    else return nil, "Invalid FEN side to move" end

    local cStr = parts[3]
    local castling = {
        whiteK = cStr:find("K", 1, true) ~= nil,
        whiteQ = cStr:find("Q", 1, true) ~= nil,
        blackK = cStr:find("k", 1, true) ~= nil,
        blackQ = cStr:find("q", 1, true) ~= nil,
    }

    -- Mark unmoved king/rooks matching castling flags for consistency
    if (castling.whiteK or castling.whiteQ) and b[1][5] and b[1][5].type == "K" and b[1][5].color == "white" then
        b[1][5].moved = false
    end
    if castling.whiteK and b[1][8] and b[1][8].type == "R" and b[1][8].color == "white" then
        b[1][8].moved = false
    end
    if castling.whiteQ and b[1][1] and b[1][1].type == "R" and b[1][1].color == "white" then
        b[1][1].moved = false
    end
    if (castling.blackK or castling.blackQ) and b[8][5] and b[8][5].type == "K" and b[8][5].color == "black" then
        b[8][5].moved = false
    end
    if castling.blackK and b[8][8] and b[8][8].type == "R" and b[8][8].color == "black" then
        b[8][8].moved = false
    end
    if castling.blackQ and b[8][1] and b[8][1].type == "R" and b[8][1].color == "black" then
        b[8][1].moved = false
    end

    local ep = nil
    if parts[4] ~= "-" then
        local ef, er = Board.parseSquare(parts[4])
        if not ef then return nil, "Invalid FEN en passant square" end
        ep = Board.toSquare(ef, er)
    end

    local pos = {
        board = b,
        sideToMove = side,
        castling = castling,
        enPassant = ep,
        halfmoveClock = tonumber(parts[5]) or 0,
        fullmoveNumber = tonumber(parts[6]) or 1,
        repetitionHistory = {},
        lastMove = nil,
    }
    pos.repetitionHistory[Chess.repetitionKey(pos)] = 1
    return pos
end

function Chess.getPiece(board, square)
    local f, r = Board.parseSquare(square)
    if not f then return nil end
    return Board.get(board, f, r)
end

-- Accepts either (board, squareStr, byColor) or (board, file, rank, byColor).
function Chess.isSquareAttacked(board, a, b, c)
    local tf, tr, byColor
    if type(a) == "string" then
        tf, tr = Board.parseSquare(a)
        byColor = b
    else
        tf, tr, byColor = a, b, c
    end
    if not tf or not Board.inBounds(tf, tr) then return false end

    -- Pawn attacks from byColor
    local pawnRank = byColor == "white" and (tr - 1) or (tr + 1)
    if pawnRank >= 1 and pawnRank <= 8 then
        for _, df in ipairs({ -1, 1 }) do
            local p = Board.get(board, tf + df, pawnRank)
            if p and p.type == "P" and p.color == byColor then
                return true
            end
        end
    end

    -- Knight attacks
    for i = 1, #KNIGHT_OFFSETS do
        local off = KNIGHT_OFFSETS[i]
        local p = Board.get(board, tf + off[1], tr + off[2])
        if p and p.type == "N" and p.color == byColor then
            return true
        end
    end

    -- King attacks
    for i = 1, #KING_OFFSETS do
        local off = KING_OFFSETS[i]
        local p = Board.get(board, tf + off[1], tr + off[2])
        if p and p.type == "K" and p.color == byColor then
            return true
        end
    end

    -- Orthogonal sliders (Rook / Queen)
    for i = 1, #ORTHO_DIRS do
        local d = ORTHO_DIRS[i]
        local f, r = tf + d[1], tr + d[2]
        while f >= 1 and f <= 8 and r >= 1 and r <= 8 do
            local p = board[r] and board[r][f]
            if p then
                if p.color == byColor and (p.type == "R" or p.type == "Q") then
                    return true
                end
                break
            end
            f = f + d[1]
            r = r + d[2]
        end
    end

    -- Diagonal sliders (Bishop / Queen)
    for i = 1, #DIAG_DIRS do
        local d = DIAG_DIRS[i]
        local f, r = tf + d[1], tr + d[2]
        while f >= 1 and f <= 8 and r >= 1 and r <= 8 do
            local p = board[r] and board[r][f]
            if p then
                if p.color == byColor and (p.type == "B" or p.type == "Q") then
                    return true
                end
                break
            end
            f = f + d[1]
            r = r + d[2]
        end
    end

    return false
end

function Chess.isInCheck(board, color)
    local kf, kr = Board.findKing(board, color)
    if not kf then return false end
    return Chess.isSquareAttacked(board, kf, kr, Board.oppositeColor(color))
end

local function makeMoveObj(ff, fr, tf, tr, extra)
    local fromSq = Board.toSquare(ff, fr)
    local toSq = Board.toSquare(tf, tr)
    local promo = extra and extra.promotion or nil
    return {
        from = fromSq,
        to = toSq,
        fromFile = ff,
        fromRank = fr,
        toFile = tf,
        toRank = tr,
        capture = extra and extra.capture or false,
        enPassant = extra and extra.enPassant or false,
        castle = extra and extra.castle or nil,
        promotion = promo,
        uci = fromSq .. toSq .. (promo and promo:lower() or ""),
    }
end

local function generatePseudoMovesForSquare(position, ff, fr)
    local board = position.board
    local piece = Board.get(board, ff, fr)
    if not piece then return {} end

    local color = piece.color
    local opp = Board.oppositeColor(color)
    local moves = {}

    local function pushPawnMove(tf, tr, isCapture, isEP)
        local promoRank = color == "white" and 8 or 1
        if tr == promoRank then
            for i = 1, #PROMO_PIECES do
                moves[#moves + 1] = makeMoveObj(ff, fr, tf, tr, {
                    capture = isCapture,
                    promotion = PROMO_PIECES[i],
                })
            end
        else
            moves[#moves + 1] = makeMoveObj(ff, fr, tf, tr, {
                capture = isCapture,
                enPassant = isEP,
            })
        end
    end

    if piece.type == "P" then
        local dir = color == "white" and 1 or -1
        local startRank = color == "white" and 2 or 7
        local r1 = fr + dir

        if Board.inBounds(ff, r1) and not Board.get(board, ff, r1) then
            pushPawnMove(ff, r1, false, false)
            local r2 = fr + 2 * dir
            if fr == startRank and Board.inBounds(ff, r2) and not Board.get(board, ff, r2) then
                moves[#moves + 1] = makeMoveObj(ff, fr, ff, r2, { capture = false })
            end
        end

        local epF, epR
        if position.enPassant then
            epF, epR = Board.parseSquare(position.enPassant)
        end

        for _, df in ipairs({ -1, 1 }) do
            local tf = ff + df
            if Board.inBounds(tf, r1) then
                local target = Board.get(board, tf, r1)
                if target and target.color == opp then
                    pushPawnMove(tf, r1, true, false)
                elseif epF == tf and epR == r1 then
                    local victim = Board.get(board, tf, fr)
                    if victim and victim.type == "P" and victim.color == opp then
                        pushPawnMove(tf, r1, true, true)
                    end
                end
            end
        end

    elseif piece.type == "N" then
        for i = 1, #KNIGHT_OFFSETS do
            local off = KNIGHT_OFFSETS[i]
            local tf, tr = ff + off[1], fr + off[2]
            if Board.inBounds(tf, tr) then
                local target = Board.get(board, tf, tr)
                if not target or target.color == opp then
                    moves[#moves + 1] = makeMoveObj(ff, fr, tf, tr, { capture = target ~= nil })
                end
            end
        end

    elseif piece.type == "B" or piece.type == "R" or piece.type == "Q" then
        local dirs = {}
        if piece.type == "B" or piece.type == "Q" then
            for i = 1, #DIAG_DIRS do dirs[#dirs + 1] = DIAG_DIRS[i] end
        end
        if piece.type == "R" or piece.type == "Q" then
            for i = 1, #ORTHO_DIRS do dirs[#dirs + 1] = ORTHO_DIRS[i] end
        end
        for i = 1, #dirs do
            local d = dirs[i]
            local tf, tr = ff + d[1], fr + d[2]
            while tf >= 1 and tf <= 8 and tr >= 1 and tr <= 8 do
                local target = board[tr] and board[tr][tf]
                if not target then
                    moves[#moves + 1] = makeMoveObj(ff, fr, tf, tr, { capture = false })
                else
                    if target.color == opp then
                        moves[#moves + 1] = makeMoveObj(ff, fr, tf, tr, { capture = true })
                    end
                    break
                end
                tf = tf + d[1]
                tr = tr + d[2]
            end
        end

    elseif piece.type == "K" then
        for i = 1, #KING_OFFSETS do
            local off = KING_OFFSETS[i]
            local tf, tr = ff + off[1], fr + off[2]
            if Board.inBounds(tf, tr) then
                local target = Board.get(board, tf, tr)
                if not target or target.color == opp then
                    moves[#moves + 1] = makeMoveObj(ff, fr, tf, tr, { capture = target ~= nil })
                end
            end
        end

        -- Castling checks: king unmoved, rook unmoved, empty path, not in/through/into check
        local homeRank = color == "white" and 1 or 8
        if ff == 5 and fr == homeRank and not piece.moved and not Chess.isSquareAttacked(board, 5, homeRank, opp) then
            local canK = color == "white" and position.castling.whiteK or position.castling.blackK
            local canQ = color == "white" and position.castling.whiteQ or position.castling.blackQ

            if canK then
                local rook = Board.get(board, 8, homeRank)
                if rook and rook.type == "R" and rook.color == color and not rook.moved
                    and not Board.get(board, 6, homeRank) and not Board.get(board, 7, homeRank)
                    and not Chess.isSquareAttacked(board, 6, homeRank, opp)
                    and not Chess.isSquareAttacked(board, 7, homeRank, opp) then
                    moves[#moves + 1] = makeMoveObj(5, homeRank, 7, homeRank, { castle = "K" })
                end
            end

            if canQ then
                local rook = Board.get(board, 1, homeRank)
                if rook and rook.type == "R" and rook.color == color and not rook.moved
                    and not Board.get(board, 2, homeRank)
                    and not Board.get(board, 3, homeRank)
                    and not Board.get(board, 4, homeRank)
                    and not Chess.isSquareAttacked(board, 4, homeRank, opp)
                    and not Chess.isSquareAttacked(board, 3, homeRank, opp) then
                    moves[#moves + 1] = makeMoveObj(5, homeRank, 3, homeRank, { castle = "Q" })
                end
            end
        end
    end

    return moves
end

-- Applies a pseudo-legal move onto a cloned board (simulation core).
local function applyToBoard(board, move)
    local piece = Board.get(board, move.fromFile, move.fromRank)
    if not piece then return nil end

    local movedPiece = {
        type = move.promotion or piece.type,
        color = piece.color,
        moved = true,
    }
    local capturedPiece = Board.get(board, move.toFile, move.toRank)

    Board.set(board, move.fromFile, move.fromRank, nil)

    if move.enPassant then
        capturedPiece = Board.get(board, move.toFile, move.fromRank)
        Board.set(board, move.toFile, move.fromRank, nil)
    end

    Board.set(board, move.toFile, move.toRank, movedPiece)

    if move.castle == "K" then
        local rook = Board.get(board, 8, move.fromRank)
        Board.set(board, 8, move.fromRank, nil)
        if rook then
            Board.set(board, 6, move.fromRank, { type = "R", color = rook.color, moved = true })
        end
    elseif move.castle == "Q" then
        local rook = Board.get(board, 1, move.fromRank)
        Board.set(board, 1, move.fromRank, nil)
        if rook then
            Board.set(board, 4, move.fromRank, { type = "R", color = rook.color, moved = true })
        end
    end

    return piece, capturedPiece
end

local function updateCastlingRights(castling, movedPiece, move)
    local c = copyCastling(castling)
    if movedPiece.type == "K" then
        if movedPiece.color == "white" then
            c.whiteK = false
            c.whiteQ = false
        else
            c.blackK = false
            c.blackQ = false
        end
    end
    -- Rook moved from home square
    if move.fromRank == 1 and move.fromFile == 1 then c.whiteQ = false end
    if move.fromRank == 1 and move.fromFile == 8 then c.whiteK = false end
    if move.fromRank == 8 and move.fromFile == 1 then c.blackQ = false end
    if move.fromRank == 8 and move.fromFile == 8 then c.blackK = false end
    -- Rook captured on home square
    if move.toRank == 1 and move.toFile == 1 then c.whiteQ = false end
    if move.toRank == 1 and move.toFile == 8 then c.whiteK = false end
    if move.toRank == 8 and move.toFile == 1 then c.blackQ = false end
    if move.toRank == 8 and move.toFile == 8 then c.blackK = false end
    return c
end

function Chess.getLegalMoves(position, square)
    local ff, fr = Board.parseSquare(square)
    if not ff then return {} end
    local piece = Board.get(position.board, ff, fr)
    if not piece or piece.color ~= position.sideToMove then
        return {}
    end

    local pseudo = generatePseudoMovesForSquare(position, ff, fr)
    local legal = {}
    for i = 1, #pseudo do
        local mv = pseudo[i]
        local simBoard = Board.clone(position.board)
        applyToBoard(simBoard, mv)
        if not Chess.isInCheck(simBoard, piece.color) then
            legal[#legal + 1] = mv
        end
    end
    return legal
end

function Chess.getAllLegalMoves(position, color)
    local side = color or position.sideToMove
    local pos = position
    if side ~= position.sideToMove then
        pos = Chess.clonePosition(position)
        pos.sideToMove = side
    end

    local all = {}
    for r = 1, 8 do
        local row = pos.board[r]
        if row then
            for f = 1, 8 do
                local p = row[f]
                if p and p.color == side then
                    local sqMoves = Chess.getLegalMoves(pos, Board.toSquare(f, r))
                    for i = 1, #sqMoves do
                        all[#all + 1] = sqMoves[i]
                    end
                end
            end
        end
    end
    return all
end

-- Validates and applies a move, returning (newPosition, canonicalMove) or (nil, errorMessage).
-- Accepts move as table { from="e2", to="e4", promotion="Q" } or UCI string "e2e4" / "e7e8q".
function Chess.makeMove(position, moveInput, opts)
    opts = opts or {}
    local fromSq, toSq, promo
    if type(moveInput) == "string" then
        local clean = moveInput:gsub("%s+", "")
        if #clean ~= 4 and #clean ~= 5 then
            return nil, "Invalid move format"
        end
        fromSq = clean:sub(1, 2):lower()
        toSq = clean:sub(3, 4):lower()
        if #clean == 5 then
            promo = clean:sub(5, 5):upper()
        end
    elseif type(moveInput) == "table" then
        fromSq = type(moveInput.from) == "string" and moveInput.from:lower() or nil
        toSq = type(moveInput.to) == "string" and moveInput.to:lower() or nil
        if moveInput.promotion then
            promo = tostring(moveInput.promotion):upper()
        end
    else
        return nil, "Invalid move payload"
    end

    local ff, fr = Board.parseSquare(fromSq)
    local tf, tr = Board.parseSquare(toSq)
    if not ff or not tf then
        return nil, "Invalid board coordinates"
    end

    local moving = Board.get(position.board, ff, fr)
    if not moving then
        return nil, "No piece on " .. fromSq
    end
    if moving.color ~= position.sideToMove then
        return nil, "Not your piece to move"
    end

    if promo and not VALID_PROMO[promo] then
        return nil, "Invalid promotion piece"
    end

    local legal = Chess.getLegalMoves(position, fromSq)
    local matched = nil
    local defaultPromo = promo or "Q"
    for i = 1, #legal do
        local m = legal[i]
        if m.from == fromSq and m.to == toSq then
            if m.promotion then
                if m.promotion == defaultPromo then
                    matched = m
                    break
                end
            else
                matched = m
                break
            end
        end
    end

    if not matched then
        return nil, "Illegal move: " .. fromSq .. " to " .. toSq
    end

    local newBoard = Board.clone(position.board)
    local movedPiece, capturedPiece = applyToBoard(newBoard, matched)
    if not movedPiece then
        return nil, "Move application failed"
    end

    local newEP = nil
    if movedPiece.type == "P" and math.abs(matched.toRank - matched.fromRank) == 2 then
        newEP = Board.toSquare(matched.fromFile, math.floor((matched.fromRank + matched.toRank) / 2))
    end

    local nextSide = Board.oppositeColor(position.sideToMove)
    local newHalfmove = (movedPiece.type == "P" or capturedPiece ~= nil) and 0 or ((position.halfmoveClock or 0) + 1)
    local newFullmove = position.sideToMove == "black" and ((position.fullmoveNumber or 1) + 1) or (position.fullmoveNumber or 1)

    local nextPos = {
        board = newBoard,
        sideToMove = nextSide,
        castling = updateCastlingRights(position.castling, movedPiece, matched),
        enPassant = newEP,
        halfmoveClock = newHalfmove,
        fullmoveNumber = newFullmove,
        repetitionHistory = opts.fast and {} or copyTable(position.repetitionHistory),
        lastMove = {
            from = matched.from,
            to = matched.to,
            uci = matched.uci,
            promotion = matched.promotion,
            capture = matched.capture,
            castle = matched.castle,
            enPassant = matched.enPassant,
        },
    }

    if not opts.fast then
        local repKey = Chess.repetitionKey(nextPos)
        nextPos.repetitionHistory[repKey] = (nextPos.repetitionHistory[repKey] or 0) + 1
    end

    return nextPos, matched
end

function Chess.isInsufficientMaterial(board)
    local bishops = {}
    local knights = 0
    for r = 1, 8 do
        local row = board[r]
        if row then
            for f = 1, 8 do
                local p = row[f]
                if p then
                    if p.type == "P" or p.type == "R" or p.type == "Q" then
                        return false
                    elseif p.type == "N" then
                        knights = knights + 1
                    elseif p.type == "B" then
                        bishops[#bishops + 1] = { color = p.color, sqColor = (f + r) % 2 }
                    end
                end
            end
        end
    end

    -- K vs K
    if knights == 0 and #bishops == 0 then return true end
    -- K+N vs K or K+B vs K
    if knights == 1 and #bishops == 0 then return true end
    if knights == 0 and #bishops == 1 then return true end
    -- K+B vs K+B with bishops on same square color
    if knights == 0 and #bishops == 2 then
        if bishops[1].color ~= bishops[2].color and bishops[1].sqColor == bishops[2].sqColor then
            return true
        end
    end
    return false
end

-- Returns { status, result, winner, reason, inCheck }
-- status: "active" | "check" | "checkmate" | "stalemate" | "draw"
function Chess.getGameStatus(position)
    local side = position.sideToMove
    local inCheck = Chess.isInCheck(position.board, side)
    local legal = Chess.getAllLegalMoves(position, side)

    if #legal == 0 then
        if inCheck then
            local winner = Board.oppositeColor(side)
            return {
                status = "checkmate",
                winner = winner,
                reason = "checkmate",
                result = winner .. "_wins_by_checkmate",
                inCheck = true,
            }
        else
            return {
                status = "stalemate",
                winner = nil,
                reason = "stalemate",
                result = "draw_by_stalemate",
                inCheck = false,
            }
        end
    end

    if Chess.isInsufficientMaterial(position.board) then
        return {
            status = "draw",
            winner = nil,
            reason = "insufficient_material",
            result = "draw_by_insufficient_material",
            inCheck = inCheck,
        }
    end

    if (position.halfmoveClock or 0) >= 100 then
        return {
            status = "draw",
            winner = nil,
            reason = "fifty_move_rule",
            result = "draw_by_fifty_move_rule",
            inCheck = inCheck,
        }
    end

    local repKey = Chess.repetitionKey(position)
    if (position.repetitionHistory and position.repetitionHistory[repKey] or 0) >= 3 then
        return {
            status = "draw",
            winner = nil,
            reason = "threefold_repetition",
            result = "draw_by_repetition",
            inCheck = inCheck,
        }
    end

    if inCheck then
        return {
            status = "check",
            winner = nil,
            reason = nil,
            result = nil,
            inCheck = true,
        }
    end

    return {
        status = "active",
        winner = nil,
        reason = nil,
        result = nil,
        inCheck = false,
    }
end

-- Fast recursive legal move node counter for engine verification.
function Chess.perft(position, depth)
    if depth <= 0 then return 1 end
    local moves = Chess.getAllLegalMoves(position, position.sideToMove)
    if depth == 1 then return #moves end
    local nodes = 0
    for i = 1, #moves do
        local nextPos = Chess.makeMove(position, moves[i], { fast = true })
        if nextPos then
            nodes = nodes + Chess.perft(nextPos, depth - 1)
        end
    end
    return nodes
end

function Chess.perftDivide(position, depth)
    local out = {}
    local total = 0
    local moves = Chess.getAllLegalMoves(position, position.sideToMove)
    for i = 1, #moves do
        local mv = moves[i]
        local nextPos = Chess.makeMove(position, mv, { fast = true })
        local count = nextPos and Chess.perft(nextPos, depth - 1) or 0
        out[#out + 1] = { move = mv.uci, nodes = count }
        total = total + count
    end
    return out, total
end

return Chess

-- pebble/tests/test_chess.lua
-- Unit tests covering all standard chess rules, special moves, draws, SAN, and match lifecycle.

local Chess = require("pebble.core.chess")
local Board = require("pebble.core.board")
local Notation = require("pebble.core.notation")
local Match = require("pebble.core.match")

local ChessTests = {}

local function playSeq(pos, ucis)
    local cur = pos
    for i = 1, #ucis do
        local nxt, err = Chess.makeMove(cur, ucis[i])
        if not nxt then return nil, "Move " .. ucis[i] .. " failed: " .. tostring(err) end
        cur = nxt
    end
    return cur
end

function ChessTests.run(assertFn)
    -- Initial pawn moves & rejections
    local start = Chess.newGame()
    assertFn(Chess.makeMove(start, "e2e3") ~= nil, "Pawn one step accepted")
    assertFn(Chess.makeMove(start, "e2e4") ~= nil, "Pawn two steps accepted")
    assertFn(Chess.makeMove(start, "e2e5") == nil, "Pawn three steps rejected")
    assertFn(Chess.makeMove(start, "e2d3") == nil, "Pawn diagonal empty capture rejected")
    assertFn(Chess.makeMove(start, "e7e5") == nil, "Out of turn rejected")

    -- Fool's mate checkmate
    local fools = playSeq(start, { "f2f3", "e7e5", "g2g4", "d8h4" })
    assertFn(fools ~= nil, "Fool's mate sequence legal")
    local fs = Chess.getGameStatus(fools)
    assertFn(fs.status == "checkmate" and fs.winner == "black", "Fool's mate detected as Black win")

    -- Stalemate
    local stale = Chess.loadFEN("7k/5Q2/6K1/8/8/8/8/8 b - - 0 1")
    local ss = Chess.getGameStatus(stale)
    assertFn(ss.status == "stalemate", "Stalemate detected")

    -- Castling K & Q + through-check rejection
    local castlePos = Chess.loadFEN("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1")
    local afterK = Chess.makeMove(castlePos, "e1g1")
    assertFn(afterK ~= nil and Board.get(afterK.board, 6, 1).type == "R", "Kingside castling moves rook")
    local afterQ = Chess.makeMove(castlePos, "e1c1")
    assertFn(afterQ ~= nil and Board.get(afterQ.board, 4, 1).type == "R", "Queenside castling moves rook")
    local throughCheck = Chess.loadFEN("4k3/8/8/8/8/8/5r2/R3K2R w KQ - 0 1")
    assertFn(Chess.makeMove(throughCheck, "e1g1") == nil, "Castling through check rejected")

    -- Capturing unmoved rook clears opponent castling right
    local capRook = Chess.loadFEN("r3k2r/8/8/8/8/8/7R/4K3 w kq - 0 1")
    local afterCap = Chess.makeMove(capRook, "h2h8")
    assertFn(afterCap ~= nil and not afterCap.castling.blackK, "Capturing h8 rook clears black kingside castling")

    -- En passant + horizontal discovered-check pin
    local ep = Chess.loadFEN("4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 1")
    local afterEP = Chess.makeMove(ep, "e5d6")
    assertFn(afterEP ~= nil and Board.get(afterEP.board, 4, 5) == nil, "En passant removes captured pawn")
    local epPin = Chess.loadFEN("4k3/8/8/K2pP2r/8/8/8/8 w - d6 0 1")
    assertFn(Chess.makeMove(epPin, "e5d6") == nil, "En passant exposing horizontal rook pin rejected")

    -- Promotion
    local promo = Chess.loadFEN("4k3/P7/8/8/8/8/8/4K3 w - - 0 1")
    local afterPromo = Chess.makeMove(promo, "a7a8n")
    assertFn(afterPromo ~= nil and Board.get(afterPromo.board, 1, 8).type == "N", "Underpromotion to knight works")

    -- Insufficient material
    assertFn(Chess.isInsufficientMaterial(Chess.loadFEN("4k3/8/8/8/8/8/8/4K3 w - - 0 1").board), "K vs K insufficient")
    assertFn(Chess.isInsufficientMaterial(Chess.loadFEN("4k3/8/8/8/8/8/2B5/4K3 w - - 0 1").board), "K+B vs K insufficient")
    assertFn(Chess.isInsufficientMaterial(Chess.loadFEN("4k3/3b4/8/8/8/8/2B5/4K3 w - - 0 1").board) == true, "Same-color B vs B insufficient")
    assertFn(Chess.isInsufficientMaterial(Chess.loadFEN("4k3/2b5/8/8/8/8/2B5/4K3 w - - 0 1").board) == false, "Opposite-color B vs B playable")

    -- Fifty-move rule
    local fifty = Chess.loadFEN("4k3/8/8/8/8/8/R7/4K3 w - - 100 60")
    assertFn(Chess.getGameStatus(fifty).reason == "fifty_move_rule", "Fifty-move draw detected")

    -- Threefold repetition
    local rep = playSeq(start, { "g1f3", "g8f6", "f3g1", "f6g8", "g1f3", "g8f6", "f3g1", "f6g8" })
    assertFn(rep ~= nil and Chess.getGameStatus(rep).reason == "threefold_repetition", "Threefold repetition detected")

    -- SAN formatting
    local p1, m1 = Chess.makeMove(start, "e2e4")
    assertFn(Notation.formatSAN(start, m1, p1) == "e4", "SAN e2e4 == e4")
    local p2, m2 = Chess.makeMove(castlePos, "e1g1")
    assertFn(Notation.formatSAN(castlePos, m2, p2) == "O-O", "SAN castling == O-O")

    -- Match draw agreement & resignation
    local m = Match.create("t1", "lobby_1", { username = "Alice", sessionID = "s1", computerID = 1 }, { username = "Bob", sessionID = "s2", computerID = 2 })
    assertFn(Match.submitMove(m, "s2", "e7e5") == false, "Match rejects out-of-turn move")
    assertFn(Match.submitMove(m, "spectator", "e2e4") == false, "Match rejects spectator move")
    assertFn(Match.offerDraw(m, "s1") == true, "Draw offer accepted")
    local okResp, outcome = Match.respondToDraw(m, "s2", true)
    assertFn(okResp and outcome == "accepted" and m.status == "draw", "Mutual draw ends match")
    local m2 = Match.create("t2", "lobby_1", { username = "Alice", sessionID = "s1", computerID = 1 }, { username = "Bob", sessionID = "s2", computerID = 2 })
    assertFn(Match.resign(m2, "s1") and m2.winner == "black", "Resignation awards win to opponent")
end

return ChessTests

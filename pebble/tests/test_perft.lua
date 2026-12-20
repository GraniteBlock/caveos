-- pebble/tests/test_perft.lua
-- Standard perft move-generation verification suite against known chess node counts.

local Chess = require("pebble.core.chess")

local PerftSuite = {}

local POSITIONS = {
    {
        name = "Starting position",
        fen = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
        checks = {
            { depth = 1, expected = 20 },
            { depth = 2, expected = 400 },
            { depth = 3, expected = 8902 },
        },
    },
    {
        name = "Kiwipete (castling/pins/en passant)",
        fen = "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
        checks = {
            { depth = 1, expected = 48 },
            { depth = 2, expected = 2039 },
        },
    },
    {
        name = "Position 3 (en passant pins)",
        fen = "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1",
        checks = {
            { depth = 1, expected = 14 },
            { depth = 2, expected = 191 },
        },
    },
    {
        name = "Position 4 (promotions/checks)",
        fen = "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1",
        checks = {
            { depth = 1, expected = 6 },
            { depth = 2, expected = 264 },
        },
    },
}

function PerftSuite.run(assertFn, opts)
    opts = opts or {}
    local maxDepth = opts.maxDepth or 3
    for _, case in ipairs(POSITIONS) do
        local pos, err = Chess.loadFEN(case.fen)
        assertFn(pos ~= nil, "Load FEN: " .. case.name .. " (" .. tostring(err) .. ")")
        if pos then
            for _, ch in ipairs(case.checks) do
                if ch.depth <= maxDepth then
                    local nodes = Chess.perft(pos, ch.depth)
                    assertFn(
                        nodes == ch.expected,
                        string.format("perft(%s, d=%d) == %d (got %d)", case.name, ch.depth, ch.expected, nodes)
                    )
                end
            end
        end
    end
end

return PerftSuite

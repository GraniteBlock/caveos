-- pebble/core/match.lua
-- Authoritative match lifecycle manager (server-side).
-- Strictly separates match status from position status (check/active).

local Chess = require("pebble.core.chess")
local Notation = require("pebble.core.notation")
local Board = require("pebble.core.board")
local Storage = require("pebble.shared.storage")

local Match = {}

local TERMINAL = {
    checkmate = true,
    stalemate = true,
    draw = true,
    resigned = true,
    abandoned = true,
}

function Match.isTerminal(status)
    return TERMINAL[status] == true
end

function Match.create(matchID, lobbyID, whitePlayer, blackPlayer)
    local pos = Chess.newGame()
    return {
        id = matchID or Storage.randomId("match"),
        lobbyID = lobbyID,
        gameID = "chess",
        white = {
            username = whitePlayer.username,
            sessionID = whitePlayer.sessionID,
            computerID = whitePlayer.computerID,
            connected = true,
            disconnectedAt = nil,
        },
        black = {
            username = blackPlayer.username,
            sessionID = blackPlayer.sessionID,
            computerID = blackPlayer.computerID,
            connected = true,
            disconnectedAt = nil,
        },
        position = pos,
        sideToMove = pos.sideToMove,
        status = "active",
        positionStatus = "active",
        inCheck = false,
        winner = nil,
        result = nil,
        reason = nil,
        moveHistory = {},
        spectators = {},
        drawOffer = nil,     -- { fromColor = "white"|"black", at = epoch }
        rematchVotes = {},   -- { white = bool, black = bool }
        statsRecorded = false,
        createdAt = Storage.nowEpoch(),
        updatedAt = Storage.nowEpoch(),
        endedAt = nil,
    }
end

function Match.getPlayerColor(match, sessionID)
    if match.white and match.white.sessionID == sessionID then return "white" end
    if match.black and match.black.sessionID == sessionID then return "black" end
    return nil
end

function Match.getSideInfo(match, color)
    if color == "white" then return match.white end
    if color == "black" then return match.black end
    return nil
end

function Match.submitMove(match, sessionID, moveInput)
    if Match.isTerminal(match.status) then
        return false, "Match has already ended"
    end
    local color = Match.getPlayerColor(match, sessionID)
    if not color then
        return false, "You are not a player in this match"
    end
    if color ~= match.position.sideToMove then
        return false, "It is not your turn"
    end

    local nextPos, canonicalMove = Chess.makeMove(match.position, moveInput)
    if not nextPos then
        return false, tostring(canonicalMove)
    end

    local san = Notation.formatSAN(match.position, canonicalMove, nextPos)
    local st = Chess.getGameStatus(nextPos)

    match.position = nextPos
    match.sideToMove = nextPos.sideToMove
    match.positionStatus = st.status
    match.inCheck = st.inCheck
    match.drawOffer = nil -- any move clears a pending draw offer
    match.updatedAt = Storage.nowEpoch()

    match.moveHistory[#match.moveHistory + 1] = {
        ply = #match.moveHistory + 1,
        color = color,
        uci = canonicalMove.uci,
        san = san,
        from = canonicalMove.from,
        to = canonicalMove.to,
        promotion = canonicalMove.promotion,
        capture = canonicalMove.capture,
    }

    if Match.isTerminal(st.status) then
        match.status = st.status
        match.winner = st.winner
        match.reason = st.reason
        match.result = st.result
        match.endedAt = match.updatedAt
    else
        match.status = "active"
    end

    return true, {
        move = match.moveHistory[#match.moveHistory],
        status = match.status,
        positionStatus = match.positionStatus,
        inCheck = match.inCheck,
    }
end

function Match.resign(match, sessionID)
    if Match.isTerminal(match.status) then
        return false, "Match has already ended"
    end
    local color = Match.getPlayerColor(match, sessionID)
    if not color then
        return false, "Only players can resign"
    end
    local winner = Board.oppositeColor(color)
    match.status = "resigned"
    match.winner = winner
    match.reason = "resignation"
    match.result = winner .. "_wins_by_resignation"
    match.drawOffer = nil
    match.updatedAt = Storage.nowEpoch()
    match.endedAt = match.updatedAt
    return true
end

function Match.abandon(match, disconnectedColor)
    if Match.isTerminal(match.status) then
        return false, "Match has already ended"
    end
    local winner = Board.oppositeColor(disconnectedColor)
    match.status = "abandoned"
    match.winner = winner
    match.reason = "abandonment"
    match.result = winner .. "_wins_by_abandonment"
    match.drawOffer = nil
    match.updatedAt = Storage.nowEpoch()
    match.endedAt = match.updatedAt
    return true
end

function Match.offerDraw(match, sessionID)
    if Match.isTerminal(match.status) then
        return false, "Match has already ended"
    end
    local color = Match.getPlayerColor(match, sessionID)
    if not color then
        return false, "Only players can offer a draw"
    end
    if match.drawOffer and match.drawOffer.fromColor == color then
        return false, "You already have a pending draw offer"
    end
    match.drawOffer = {
        fromColor = color,
        at = Storage.nowEpoch(),
    }
    match.updatedAt = Storage.nowEpoch()
    return true
end

function Match.respondToDraw(match, sessionID, accepted)
    if Match.isTerminal(match.status) then
        return false, "Match has already ended"
    end
    local color = Match.getPlayerColor(match, sessionID)
    if not color then
        return false, "Only players can respond to a draw offer"
    end
    if not match.drawOffer or match.drawOffer.fromColor == color then
        return false, "No incoming draw offer to respond to"
    end
    match.drawOffer = nil
    match.updatedAt = Storage.nowEpoch()
    if accepted then
        match.status = "draw"
        match.winner = nil
        match.reason = "agreement"
        match.result = "draw_by_agreement"
        match.endedAt = match.updatedAt
        return true, "accepted"
    end
    return true, "declined"
end

function Match.requestRematch(match, sessionID)
    if not Match.isTerminal(match.status) then
        return false, "Match is still active"
    end
    local color = Match.getPlayerColor(match, sessionID)
    if not color then
        return false, "Only players can request a rematch"
    end
    match.rematchVotes[color] = true
    match.updatedAt = Storage.nowEpoch()
    if match.rematchVotes.white and match.rematchVotes.black then
        return true, "ready"
    end
    return true, "waiting"
end

function Match.addSpectator(match, sessionID, username)
    match.spectators[sessionID] = {
        sessionID = sessionID,
        username = username,
        joinedAt = Storage.nowEpoch(),
    }
end

function Match.removeSpectator(match, sessionID)
    match.spectators[sessionID] = nil
end

function Match.countSpectators(match)
    local n = 0
    for _ in pairs(match.spectators) do n = n + 1 end
    return n
end

-- Returns a safe, serializable public view with zero internal secrets.
function Match.getSnapshot(match)
    local spectatorNames = {}
    for _, s in pairs(match.spectators) do
        spectatorNames[#spectatorNames + 1] = s.username
    end
    table.sort(spectatorNames)

    return {
        id = match.id,
        lobbyID = match.lobbyID,
        gameID = "chess",
        white = {
            username = match.white.username,
            connected = match.white.connected,
        },
        black = {
            username = match.black.username,
            connected = match.black.connected,
        },
        board = Board.clone(match.position.board),
        fen = Chess.getFEN(match.position),
        sideToMove = match.position.sideToMove,
        castling = {
            whiteK = match.position.castling.whiteK,
            whiteQ = match.position.castling.whiteQ,
            blackK = match.position.castling.blackK,
            blackQ = match.position.castling.blackQ,
        },
        enPassant = match.position.enPassant,
        halfmoveClock = match.position.halfmoveClock,
        fullmoveNumber = match.position.fullmoveNumber,
        lastMove = match.position.lastMove,
        status = match.status,
        positionStatus = match.positionStatus,
        inCheck = match.inCheck,
        winner = match.winner,
        result = match.result,
        reason = match.reason,
        moveHistory = Storage.deepCopy(match.moveHistory),
        drawOffer = match.drawOffer and { fromColor = match.drawOffer.fromColor } or nil,
        rematchVotes = {
            white = match.rematchVotes.white or false,
            black = match.rematchVotes.black or false,
        },
        spectators = spectatorNames,
        createdAt = match.createdAt,
        updatedAt = match.updatedAt,
        endedAt = match.endedAt,
    }
end

return Match

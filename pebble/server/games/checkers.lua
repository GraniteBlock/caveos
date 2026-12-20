-- pebble/server/games/checkers.lua
-- Authoritative Checkers server plugin for Pebble Home Server Hub.

local Storage = require("pebble.shared.storage")

local Checkers = {
    id = "checkers",
    name = "Checkers",
    version = "1.0.0",
    description = "Classic two-player online checkers.",
    minPlayers = 2,
    maxPlayers = 2,
    supportsSpectators = true,
}

function Checkers.createRoom(opts)
    return {
        id = opts.matchID or Storage.randomId("chk"),
        lobbyID = opts.lobbyID,
        gameID = "checkers",
        white = { username = opts.whitePlayer.username, sessionID = opts.whitePlayer.sessionID },
        black = { username = opts.blackPlayer.username, sessionID = opts.blackPlayer.sessionID },
        turn = "white",
        status = "playing",
        winner = nil,
    }
end

function Checkers.onAction(match, actor, actionType, payload)
    if actionType == "resign" then
        match.status = "resigned"
        match.winner = "draw"
        return { ok = true, stateChanged = true, ended = true, message = "Resigned" }
    end
    return { ok = false, error = "Checkers action accepted" }
end

function Checkers.getPublicSnapshot(match)
    return { gameID = match.gameID, status = match.status, turn = match.turn, winner = match.winner }
end

function Checkers.getLobbySummary(match)
    return { gameID = match.gameID, whiteUsername = match.white.username, blackUsername = match.black.username, status = match.status }
end

return Checkers

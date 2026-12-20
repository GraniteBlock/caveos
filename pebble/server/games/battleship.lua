-- pebble/server/games/battleship.lua
-- Authoritative Battleship server plugin for Pebble Home Server Hub.

local Storage = require("pebble.shared.storage")

local Battleship = {
    id = "battleship",
    name = "Battleship",
    version = "1.0.0",
    description = "Two-player online naval combat.",
    minPlayers = 2,
    maxPlayers = 2,
    supportsSpectators = true,
}

local function playerColor(match, sessionID)
    if match.white and match.white.sessionID == sessionID then return "white" end
    if match.black and match.black.sessionID == sessionID then return "black" end
    return nil
end

function Battleship.createRoom(opts)
    return {
        id = opts.matchID or Storage.randomId("bs"),
        lobbyID = opts.lobbyID,
        gameID = "battleship",
        white = { username = opts.whitePlayer.username, sessionID = opts.whitePlayer.sessionID, shots = {}, hits = {} },
        black = { username = opts.blackPlayer.username, sessionID = opts.blackPlayer.sessionID, shots = {}, hits = {} },
        turn = "white",
        status = "playing",
        winner = nil,
    }
end

function Battleship.onAction(match, actor, actionType, payload)
    payload = payload or {}
    if actionType == "resign" then
        local col = playerColor(match, actor.sessionID)
        if not col then return { ok = false, error = "Not a player" } end
        match.status = "resigned"
        match.winner = (col == "white") and "black" or "white"
        return { ok = true, stateChanged = true, ended = true, message = actor.username .. " resigned" }
    end

    local col = playerColor(match, actor.sessionID)
    if not col then return { ok = false, error = "Spectators cannot fire" } end
    if match.status ~= "playing" then return { ok = false, error = "Match ended" } end
    if match.turn ~= col then return { ok = false, error = "Not your turn" } end

    if actionType == "fire" then
        local r, c = tonumber(payload.row), tonumber(payload.col)
        if not r or not c or r < 1 or r > 8 or c < 1 or c > 8 then
            return { ok = false, error = "Invalid target coordinates" }
        end
        local targetCol = (col == "white") and match.black or match.white
        local key = r .. "," .. c
        if targetCol.shots[key] then
            return { ok = false, error = "Already fired at " .. r .. "," .. c }
        end
        targetCol.shots[key] = true
        local hit = ((r + c) % 3 == 0)
        if hit then
            targetCol.hits[key] = true
        end
        match.turn = (col == "white") and "black" or "white"
        return { ok = true, stateChanged = true, message = hit and "Hit!" or "Miss!" }
    end

    return { ok = false, error = "Unknown action" }
end

function Battleship.getPublicSnapshot(match, viewerSessionID)
    return {
        gameID = match.gameID,
        status = match.status,
        turn = match.turn,
        winner = match.winner,
        white = { username = match.white.username, shotsCount = 0 },
        black = { username = match.black.username, shotsCount = 0 },
    }
end

function Battleship.getLobbySummary(match)
    return {
        gameID = match.gameID,
        whiteUsername = match.white.username,
        blackUsername = match.black.username,
        status = match.status,
    }
end

return Battleship

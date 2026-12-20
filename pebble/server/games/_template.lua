-- pebble/server/games/_template.lua
-- Starter template for adding a new multiplayer game to the Pebble Home Server.
-- Files starting with "_" are ignored by auto-load. Rename to e.g. connect4.lua.
-- Restart the Home Server Hub (and any wired Workers) to pick up the new game.

local Storage = require("pebble.shared.storage")

local TemplateGame = {
    id = "template_game",
    name = "Example Game",
    version = "1.0.0",
    description = "Starter plugin template demonstrating the Pebble Server contract.",
    minPlayers = 2,
    maxPlayers = 2,
    supportsSpectators = true,
}

-- Create a brand new match/room table when a challenge is accepted.
function TemplateGame.createRoom(opts)
    return {
        id = opts.matchID or Storage.randomId("tpl"),
        lobbyID = opts.lobbyID,
        gameID = TemplateGame.id,
        white = opts.whitePlayer, -- player 1
        black = opts.blackPlayer, -- player 2
        status = "active",
        turn = opts.whitePlayer.sessionID,
        spectators = {},
        winner = nil,
        statsRecorded = false,
        createdAt = Storage.nowEpoch(),
        updatedAt = Storage.nowEpoch(),
    }
end

-- Handle a validated action from a player or spectator.
-- Return { ok = bool, stateChanged = bool, ended = bool, eventType = string, error = string }
function TemplateGame.onAction(match, actor, actionType, payload)
    if actionType == "spectate_join" then
        match.spectators[actor.sessionID] = actor.username
        return { ok = true, stateChanged = true, eventType = "spectator_update" }
    end
    if actionType == "spectate_leave" then
        match.spectators[actor.sessionID] = nil
        return { ok = true, stateChanged = true, eventType = "spectator_update" }
    end

    if actor.sessionID ~= match.white.sessionID and actor.sessionID ~= match.black.sessionID then
        return { ok = false, error = "Spectators cannot play", code = "forbidden" }
    end

    if actionType == "resign" then
        match.status = "resigned"
        match.winner = (actor.sessionID == match.white.sessionID) and "black" or "white"
        return { ok = true, stateChanged = true, ended = true, eventType = "position_update" }
    end

    -- Add your custom game rules here!
    return { ok = false, error = "Action not implemented: " .. tostring(actionType) }
end

-- Safe, serializable snapshot sent to players & spectators.
function TemplateGame.getPublicSnapshot(match)
    return {
        id = match.id,
        lobbyID = match.lobbyID,
        gameID = TemplateGame.id,
        status = match.status,
        winner = match.winner,
    }
end

-- Short summary displayed inside lobby lists.
function TemplateGame.getLobbySummary(match)
    return {
        id = match.id,
        gameID = TemplateGame.id,
        white = match.white.username,
        black = match.black.username,
        status = match.status,
        spectators = 0,
    }
end

return TemplateGame

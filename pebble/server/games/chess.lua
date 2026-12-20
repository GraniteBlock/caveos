-- pebble/server/games/chess.lua
-- Built-in Pebble Chess game plugin for the Home Server Hub and Wired Workers.
-- Strictly authoritative, no AI, no avatars.

local Match = require("pebble.core.match")
local Storage = require("pebble.shared.storage")

local ChessPlugin = {
    id = "chess",
    name = "Pebble Chess",
    version = "1.0.0",
    description = "Standard two-player online chess with spectators and draw rules.",
    minPlayers = 2,
    maxPlayers = 2,
    supportsSpectators = true,
}

function ChessPlugin.createRoom(opts)
    local whitePlayer = opts.whitePlayer
    local blackPlayer = opts.blackPlayer
    local matchID = opts.matchID or Storage.randomId("chess")
    return Match.create(matchID, opts.lobbyID, whitePlayer, blackPlayer)
end

-- actionType: "move" | "resign" | "draw_offer" | "draw_response" | "rematch" | "spectate_join" | "spectate_leave"
function ChessPlugin.onAction(match, actor, actionType, payload)
    payload = payload or {}

    if actionType == "spectate_join" then
        Match.addSpectator(match, actor.sessionID, actor.username)
        return {
            ok = true,
            stateChanged = true,
            eventType = "spectator_update",
            message = actor.username .. " is now spectating",
        }
    end

    if actionType == "spectate_leave" then
        Match.removeSpectator(match, actor.sessionID)
        return {
            ok = true,
            stateChanged = true,
            eventType = "spectator_update",
            message = actor.username .. " stopped spectating",
        }
    end

    -- Spectators are strictly forbidden from modifying match state.
    local playerColor = Match.getPlayerColor(match, actor.sessionID)
    if not playerColor then
        return {
            ok = false,
            error = "Spectators cannot perform match actions",
            code = "forbidden",
        }
    end

    if actionType == "move" then
        local ok, result = Match.submitMove(match, actor.sessionID, payload)
        if not ok then
            return { ok = false, error = result, code = "illegal_move" }
        end
        return {
            ok = true,
            stateChanged = true,
            ended = Match.isTerminal(match.status),
            eventType = "position_update",
            message = "Move accepted",
            result = result,
        }
    end

    if actionType == "resign" then
        local ok, err = Match.resign(match, actor.sessionID)
        if not ok then return { ok = false, error = err, code = "invalid_action" } end
        return {
            ok = true,
            stateChanged = true,
            ended = true,
            eventType = "position_update",
            message = actor.username .. " resigned",
        }
    end

    if actionType == "draw_offer" then
        local ok, err = Match.offerDraw(match, actor.sessionID)
        if not ok then return { ok = false, error = err, code = "invalid_action" } end
        return {
            ok = true,
            stateChanged = true,
            eventType = "position_update",
            message = actor.username .. " offered a draw",
        }
    end

    if actionType == "draw_response" then
        local ok, outcome = Match.respondToDraw(match, actor.sessionID, payload.accepted == true)
        if not ok then return { ok = false, error = outcome, code = "invalid_action" } end
        return {
            ok = true,
            stateChanged = true,
            ended = Match.isTerminal(match.status),
            eventType = "position_update",
            message = outcome == "accepted" and "Draw accepted" or "Draw declined",
        }
    end

    if actionType == "rematch" then
        local ok, outcome = Match.requestRematch(match, actor.sessionID)
        if not ok then return { ok = false, error = outcome, code = "invalid_action" } end
        if outcome == "ready" then
            -- Swap White and Black for the rematch, preserving the finished match record.
            local newMatch = Match.create(Storage.randomId("chess"), match.lobbyID, match.black, match.white)
            return {
                ok = true,
                stateChanged = true,
                rematch = newMatch,
                eventType = "match_start",
                message = "Rematch started (colors swapped)",
            }
        end
        return {
            ok = true,
            stateChanged = true,
            eventType = "rematch_update",
            message = "Waiting for opponent rematch confirmation",
        }
    end

    return { ok = false, error = "Unknown chess action: " .. tostring(actionType), code = "unknown_action" }
end

function ChessPlugin.onDisconnect(match, sessionID, nowMs)
    local color = Match.getPlayerColor(match, sessionID)
    if not color then
        Match.removeSpectator(match, sessionID)
        return false
    end
    local side = Match.getSideInfo(match, color)
    if side then
        side.connected = false
        side.disconnectedAt = nowMs
        match.updatedAt = nowMs
        return true
    end
    return false
end

function ChessPlugin.onReconnect(match, sessionID, newComputerID, nowMs)
    local color = Match.getPlayerColor(match, sessionID)
    if not color then return false end
    local side = Match.getSideInfo(match, color)
    if side then
        side.connected = true
        side.disconnectedAt = nil
        side.computerID = newComputerID
        match.updatedAt = nowMs
        return true
    end
    return false
end

function ChessPlugin.onTick(match, nowMs, reconnectTimeoutMs)
    if Match.isTerminal(match.status) then return nil end
    for _, color in ipairs({ "white", "black" }) do
        local side = Match.getSideInfo(match, color)
        if side and not side.connected and side.disconnectedAt then
            if (nowMs - side.disconnectedAt) >= reconnectTimeoutMs then
                Match.abandon(match, color)
                return { changed = true, ended = true, message = side.username .. " timed out" }
            end
        end
    end
    return nil
end

function ChessPlugin.getPublicSnapshot(match)
    return Match.getSnapshot(match)
end

function ChessPlugin.getLobbySummary(match)
    return {
        id = match.id,
        gameID = "chess",
        white = match.white.username,
        black = match.black.username,
        status = match.status,
        sideToMove = match.position.sideToMove,
        moves = #match.moveHistory,
        spectators = Match.countSpectators(match),
        winner = match.winner,
        reason = match.reason,
        updatedAt = match.updatedAt,
    }
end

return ChessPlugin

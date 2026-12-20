-- pebble/server/challenges.lua
-- Challenge lifecycle manager: pending -> accepted | declined | expired | cancelled.

local config = require("pebble.shared.config")
local Storage = require("pebble.shared.storage")

local Challenges = {}

function Challenges.new()
    return {
        byId = {},
    }
end

function Challenges.hasActiveFor(store, sessionID)
    for _, ch in pairs(store.byId) do
        if ch.status == "pending" and (ch.challengerSessionID == sessionID or ch.targetSessionID == sessionID) then
            return ch
        end
    end
    return nil
end

function Challenges.create(store, lobbyID, gameID, challenger, target)
    if challenger.sessionID == target.sessionID then
        return nil, "You cannot challenge yourself"
    end
    if challenger.status ~= "AVAILABLE" then
        return nil, "You must be available to send a challenge"
    end
    if target.status ~= "AVAILABLE" then
        return nil, target.username .. " is not available"
    end
    if not target.connected then
        return nil, target.username .. " is offline"
    end
    if Challenges.hasActiveFor(store, challenger.sessionID) then
        return nil, "You already have a pending challenge"
    end
    if Challenges.hasActiveFor(store, target.sessionID) then
        return nil, target.username .. " already has a pending challenge"
    end

    local now = Storage.nowEpoch()
    local ch = {
        id = Storage.randomId("chl"),
        lobbyID = lobbyID,
        gameID = gameID,
        challengerSessionID = challenger.sessionID,
        challengerUsername = challenger.username,
        targetSessionID = target.sessionID,
        targetUsername = target.username,
        status = "pending",
        createdAt = now,
        expiresAt = now + (config.network.challengeTimeout * 1000),
    }
    store.byId[ch.id] = ch
    challenger.status = "CHALLENGED"
    target.status = "CHALLENGED"
    return ch
end

function Challenges.get(store, id)
    return id and store.byId[id] or nil
end

function Challenges.respond(store, challengeID, actorSessionID, accepted, sessionsStore, Sessions)
    local ch = store.byId[challengeID]
    if not ch then return nil, "Challenge not found" end
    if ch.status ~= "pending" then return nil, "Challenge is no longer pending" end
    if ch.targetSessionID ~= actorSessionID then
        return nil, "Only the challenged player can respond"
    end

    local challenger = Sessions.get(sessionsStore, ch.challengerSessionID)
    local target = Sessions.get(sessionsStore, ch.targetSessionID)

    if accepted then
        if not challenger or not challenger.connected or not target or not target.connected then
            ch.status = "cancelled"
            if challenger and challenger.status == "CHALLENGED" then challenger.status = "AVAILABLE" end
            if target and target.status == "CHALLENGED" then target.status = "AVAILABLE" end
            return ch, "Opponent is no longer connected"
        end
        ch.status = "accepted"
        return ch, nil
    else
        ch.status = "declined"
        if challenger and challenger.status == "CHALLENGED" then challenger.status = "AVAILABLE" end
        if target and target.status == "CHALLENGED" then target.status = "AVAILABLE" end
        return ch, nil
    end
end

function Challenges.cancelFor(store, sessionID, sessionsStore, Sessions)
    local cancelled = {}
    for _, ch in pairs(store.byId) do
        if ch.status == "pending" and (ch.challengerSessionID == sessionID or ch.targetSessionID == sessionID) then
            ch.status = "cancelled"
            local a = Sessions.get(sessionsStore, ch.challengerSessionID)
            local b = Sessions.get(sessionsStore, ch.targetSessionID)
            if a and a.status == "CHALLENGED" then a.status = "AVAILABLE" end
            if b and b.status == "CHALLENGED" then b.status = "AVAILABLE" end
            cancelled[#cancelled + 1] = ch
        end
    end
    return cancelled
end

function Challenges.sweepExpired(store, nowMs, sessionsStore, Sessions)
    local expired = {}
    for id, ch in pairs(store.byId) do
        if ch.status == "pending" and nowMs >= ch.expiresAt then
            ch.status = "expired"
            local a = Sessions.get(sessionsStore, ch.challengerSessionID)
            local b = Sessions.get(sessionsStore, ch.targetSessionID)
            if a and a.status == "CHALLENGED" then a.status = "AVAILABLE" end
            if b and b.status == "CHALLENGED" then b.status = "AVAILABLE" end
            expired[#expired + 1] = ch
        elseif ch.status ~= "pending" and (nowMs - ch.createdAt) > 120000 then
            store.byId[id] = nil
        end
    end
    return expired
end

function Challenges.listForLobby(store, lobbyID)
    local out = {}
    for _, ch in pairs(store.byId) do
        if ch.lobbyID == lobbyID and ch.status == "pending" then
            out[#out + 1] = {
                id = ch.id,
                gameID = ch.gameID,
                challenger = ch.challengerUsername,
                target = ch.targetUsername,
                status = ch.status,
                expiresAt = ch.expiresAt,
            }
        end
    end
    return out
end

return Challenges

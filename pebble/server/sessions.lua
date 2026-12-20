-- pebble/server/sessions.lua
-- Tracks connected player sessions, Rednet ownership, heartbeats, reconnects,
-- and bounded per-session requestID deduplication so retries never double-execute.

local config = require("pebble.shared.config")
local Storage = require("pebble.shared.storage")

local Sessions = {}

function Sessions.new()
    return {
        byId = {},         -- sessionID -> session
        byComputer = {},   -- computerID -> sessionID
        byUsername = {},   -- lower(username) -> sessionID
    }
end

function Sessions.register(store, computerID, username, requestedSessionID)
    local valid, err = Storage.isValidUsername(username)
    if not valid then
        return nil, err
    end

    local now = Storage.nowEpoch()
    local lower = username:lower()

    -- Reconnect existing session if both username and sessionID match.
    if requestedSessionID and store.byId[requestedSessionID] then
        local existing = store.byId[requestedSessionID]
        if existing.username:lower() == lower then
            if store.byComputer[existing.computerID] == existing.sessionID then
                store.byComputer[existing.computerID] = nil
            end
            existing.computerID = computerID
            existing.connected = true
            existing.lastSeen = now
            existing.disconnectedAt = nil
            store.byComputer[computerID] = existing.sessionID
            return existing, nil, true
        end
    end

    -- Reconnect if the same computerID restarts and rejoins with the same username.
    -- Still blocks a different computerID from impersonating an online username.
    local ownerID = store.byUsername[lower]
    if ownerID then
        local owner = store.byId[ownerID]
        if owner and owner.computerID == computerID then
            owner.username = username
            owner.connected = true
            owner.lastSeen = now
            owner.disconnectedAt = nil
            store.byComputer[computerID] = owner.sessionID
            return owner, nil, true
        elseif owner and owner.connected then
            return nil, "Username is already online"
        elseif owner then
            -- Reclaim stale offline slot
            store.byId[ownerID] = nil
            if store.byComputer[owner.computerID] == ownerID then
                store.byComputer[owner.computerID] = nil
            end
        end
    end

    -- Clean up any previous session from the same computer ID.
    local prevID = store.byComputer[computerID]
    if prevID and store.byId[prevID] then
        local prev = store.byId[prevID]
        store.byUsername[prev.username:lower()] = nil
        store.byId[prevID] = nil
    end

    local session = {
        sessionID = Storage.randomId("sess"),
        computerID = computerID,
        username = username,
        status = "AVAILABLE", -- AVAILABLE | CHALLENGED | IN GAME | SPECTATING | OFFLINE
        connected = true,
        lastSeen = now,
        disconnectedAt = nil,
        lobbyID = nil,
        activeMatchID = nil,
        spectatingMatchID = nil,
        recentReqOrder = {},
        recentReqMap = {},
    }

    store.byId[session.sessionID] = session
    store.byComputer[computerID] = session.sessionID
    store.byUsername[lower] = session.sessionID
    return session, nil, false
end

-- Authenticates sender strictly using Rednet senderID + server-side sessionID.
function Sessions.authenticate(store, senderID, sessionID)
    if not sessionID then return nil end
    local s = store.byId[sessionID]
    if not s then return nil end
    if s.computerID ~= senderID then return nil end
    return s
end

function Sessions.get(store, sessionID)
    return sessionID and store.byId[sessionID] or nil
end

function Sessions.findByUsername(store, username)
    if type(username) ~= "string" then return nil end
    local id = store.byUsername[username:lower()]
    return id and store.byId[id] or nil
end

function Sessions.touch(session, nowMs)
    session.lastSeen = nowMs or Storage.nowEpoch()
    session.connected = true
    session.disconnectedAt = nil
end

-- Bounded ring-buffer deduplication cache per session.
function Sessions.checkDuplicate(session, requestID)
    if not requestID then return false, nil end
    local cached = session.recentReqMap[requestID]
    if cached ~= nil then
        return true, cached
    end
    return false, nil
end

function Sessions.recordResponse(session, requestID, response)
    if not requestID then return end
    if session.recentReqMap[requestID] == nil then
        session.recentReqOrder[#session.recentReqOrder + 1] = requestID
        if #session.recentReqOrder > config.network.requestCacheSize then
            local oldest = table.remove(session.recentReqOrder, 1)
            session.recentReqMap[oldest] = nil
        end
    end
    session.recentReqMap[requestID] = response
end

function Sessions.markDisconnected(session, nowMs)
    session.connected = false
    session.status = "OFFLINE"
    session.disconnectedAt = nowMs or Storage.nowEpoch()
end

function Sessions.remove(store, sessionID)
    local s = store.byId[sessionID]
    if not s then return end
    if store.byComputer[s.computerID] == sessionID then
        store.byComputer[s.computerID] = nil
    end
    if store.byUsername[s.username:lower()] == sessionID then
        store.byUsername[s.username:lower()] = nil
    end
    store.byId[sessionID] = nil
end

function Sessions.countOnline(store)
    local n = 0
    for _, s in pairs(store.byId) do
        if s.connected then n = n + 1 end
    end
    return n
end

function Sessions.sweep(store, nowMs, connectionTimeoutMs, reconnectTimeoutMs)
    local newlyDisconnected = {}
    local purged = {}
    for sid, s in pairs(store.byId) do
        if s.connected and (nowMs - s.lastSeen) >= connectionTimeoutMs then
            Sessions.markDisconnected(s, nowMs)
            newlyDisconnected[#newlyDisconnected + 1] = s
        elseif not s.connected and s.disconnectedAt and (nowMs - s.disconnectedAt) >= reconnectTimeoutMs then
            -- Only purge fully after reconnect window expires
            if not s.activeMatchID then
                purged[#purged + 1] = sid
            end
        end
    end
    for i = 1, #purged do
        Sessions.remove(store, purged[i])
    end
    return newlyDisconnected
end

return Sessions

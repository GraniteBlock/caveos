-- pebble/server/lobby.lua
-- Multi-lobby manager supporting at least 3 concurrent game lobbies simultaneously.
-- Each lobby hosts a specific game plugin ID and can run on the Hub or a wired Worker.

local config = require("pebble.shared.config")
local Storage = require("pebble.shared.storage")

local Lobby = {}

function Lobby.newManager()
    return {
        byId = {},
        order = {},
        nextNumber = 1,
    }
end

function Lobby.create(manager, opts)
    opts = opts or {}
    if #manager.order >= config.server.maxLobbies then
        return nil, "Maximum lobby limit reached (" .. config.server.maxLobbies .. ")"
    end
    local num = manager.nextNumber
    manager.nextNumber = manager.nextNumber + 1
    local id = opts.id or ("lobby_" .. tostring(num))
    local lobby = {
        id = id,
        name = opts.name or ("Lobby " .. tostring(num)),
        gameID = opts.gameID or config.server.defaultGameId,
        members = {},     -- sessionID -> true
        matches = {},     -- matchID -> match object (or proxy when on worker)
        workerID = nil,   -- nil = Hub local execution, number = wired worker computer ID
        createdAt = Storage.nowEpoch(),
    }
    manager.byId[id] = lobby
    manager.order[#manager.order + 1] = id
    return lobby
end

function Lobby.ensureDefaultLobbies(manager, registry)
    local target = math.max(config.server.minLobbies, config.server.defaultLobbies)
    local defaults = {
        { gameID = "chess", name = "Chess 1" },
        { gameID = "connect4", name = "Connect 4" },
        { gameID = "tictactoe", name = "TicTacToe" },
    }
    local idx = 1
    while #manager.order < target do
        local spec = defaults[idx]
        idx = idx + 1
        local gameID = (spec and spec.gameID) or config.server.defaultGameId
        local name = spec and spec.name or nil
        if not registry.get(gameID) then
            local ids = registry.getIds()
            gameID = ids[1] or "chess"
            name = nil
        end
        Lobby.create(manager, { gameID = gameID, name = name })
    end
end

function Lobby.get(manager, lobbyID)
    return lobbyID and manager.byId[lobbyID] or nil
end

function Lobby.countPlayers(lobby)
    local n = 0
    for _ in pairs(lobby.members) do n = n + 1 end
    return n
end

function Lobby.countMatches(lobby)
    local n = 0
    for _ in pairs(lobby.matches) do n = n + 1 end
    return n
end

function Lobby.join(manager, lobbyID, session)
    local lobby = manager.byId[lobbyID]
    if not lobby then return false, "Lobby not found" end
    if session.lobbyID and session.lobbyID ~= lobbyID then
        Lobby.leave(manager, session.lobbyID, session)
    end
    if not lobby.members[session.sessionID] and Lobby.countPlayers(lobby) >= config.server.maxPlayersPerLobby then
        return false, "Lobby is full"
    end
    lobby.members[session.sessionID] = true
    session.lobbyID = lobbyID
    return true, lobby
end

function Lobby.leave(manager, lobbyID, session)
    local lobby = manager.byId[lobbyID]
    if not lobby then return end
    lobby.members[session.sessionID] = nil
    if session.lobbyID == lobbyID then
        session.lobbyID = nil
    end
end

function Lobby.listSummaries(manager, registry, sessionsStore, Sessions)
    local out = {}
    for i = 1, #manager.order do
        local lobby = manager.byId[manager.order[i]]
        if lobby then
            local plugin = registry.get(lobby.gameID)
            local activeMatches = 0
            local spectators = 0
            for _, m in pairs(lobby.matches) do
                if m.status == "active" or m.status == "check" then
                    activeMatches = activeMatches + 1
                end
                if m.spectators then
                    for _ in pairs(m.spectators) do spectators = spectators + 1 end
                end
            end
            local onlineCount = 0
            for sid in pairs(lobby.members) do
                local s = Sessions.get(sessionsStore, sid)
                if s and s.connected then onlineCount = onlineCount + 1 end
            end
            out[#out + 1] = {
                id = lobby.id,
                name = lobby.name,
                gameID = lobby.gameID,
                gameName = plugin and plugin.name or lobby.gameID,
                players = onlineCount,
                activeMatches = activeMatches,
                spectators = spectators,
                worker = lobby.workerID and ("worker#" .. tostring(lobby.workerID)) or "hub",
            }
        end
    end
    return out
end

function Lobby.buildSnapshot(lobby, registry, sessionsStore, Sessions, challengesStore, Challenges)
    local plugin = registry.get(lobby.gameID)
    local players = {}
    for sid in pairs(lobby.members) do
        local s = Sessions.get(sessionsStore, sid)
        if s and s.connected then
            players[#players + 1] = {
                username = s.username,
                status = s.status,
                activeMatchID = s.activeMatchID,
            }
        end
    end
    table.sort(players, function(a, b) return a.username:lower() < b.username:lower() end)

    local matches = {}
    if plugin then
        for _, m in pairs(lobby.matches) do
            matches[#matches + 1] = plugin.getLobbySummary(m)
        end
    end

    return {
        lobbyID = lobby.id,
        name = lobby.name,
        gameID = lobby.gameID,
        gameName = plugin and plugin.name or lobby.gameID,
        worker = lobby.workerID and ("worker#" .. tostring(lobby.workerID)) or "hub",
        players = players,
        matches = matches,
        challenges = Challenges.listForLobby(challengesStore, lobby.id),
    }
end

return Lobby

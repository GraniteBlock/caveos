-- pebble/server/persistence.lua
-- Server-authoritative player statistics and completed match archive (atomic .bak writes).
-- Guards against double-counting any match across restarts.

local config = require("pebble.shared.config")
local Storage = require("pebble.shared.storage")

local ServerPersistence = {}

function ServerPersistence.loadPlayers()
    return Storage.loadTable(config.paths.serverPlayers, {})
end

function ServerPersistence.savePlayers(players)
    return Storage.saveTable(config.paths.serverPlayers, players)
end

local function ensurePlayerRecord(players, username)
    local key = username:lower()
    if not players[key] then
        players[key] = {
            username = username,
            wins = 0,
            losses = 0,
            draws = 0,
            gamesPlayed = 0,
            lastMatchAt = 0,
        }
    end
    players[key].username = username
    return players[key]
end

function ServerPersistence.getProfile(players, username)
    local key = username:lower()
    local r = players[key]
    if not r then
        return {
            username = username,
            wins = 0,
            losses = 0,
            draws = 0,
            gamesPlayed = 0,
            lastMatchAt = 0,
        }
    end
    return Storage.deepCopy(r)
end

function ServerPersistence.recordCompletedMatch(players, match, snapshot)
    if not match or match.statsRecorded then return false end
    if not match.white or not match.black then return false end

    local w = ensurePlayerRecord(players, match.white.username)
    local b = ensurePlayerRecord(players, match.black.username)
    w.gamesPlayed = w.gamesPlayed + 1
    b.gamesPlayed = b.gamesPlayed + 1
    local ts = Storage.nowEpoch()
    w.lastMatchAt = ts
    b.lastMatchAt = ts

    if match.winner == "white" then
        w.wins = w.wins + 1
        b.losses = b.losses + 1
    elseif match.winner == "black" then
        b.wins = b.wins + 1
        w.losses = w.losses + 1
    else
        w.draws = w.draws + 1
        b.draws = b.draws + 1
    end

    match.statsRecorded = true
    ServerPersistence.savePlayers(players)

    if snapshot then
        local matchPath = config.paths.serverMatchesDir .. "/" .. tostring(match.id) .. ".tbl"
        Storage.saveTable(matchPath, snapshot)
    end
    return true
end

function ServerPersistence.saveHubState(lobbyManager)
    local state = {
        savedAt = Storage.nowEpoch(),
        lobbies = {},
    }
    for i = 1, #lobbyManager.order do
        local l = lobbyManager.byId[lobbyManager.order[i]]
        if l then
            state.lobbies[#state.lobbies + 1] = {
                id = l.id,
                name = l.name,
                gameID = l.gameID,
            }
        end
    end
    return Storage.saveTable(config.paths.serverState, state)
end

function ServerPersistence.loadHubState()
    return Storage.loadTable(config.paths.serverState, nil)
end

return ServerPersistence

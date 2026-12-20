-- pebble/server/cluster.lua
-- Optional wired multi-computer worker coordinator for the Home Server Hub.
-- Communicates exclusively over a wired modem channel (never wireless/Ender).
-- Automatically balances lobbies across healthy wired workers and fails over to
-- local Hub execution if a worker stops responding.

local config = require("pebble.shared.config")
local Storage = require("pebble.shared.storage")
local Transport = require("pebble.shared.transport")
local Protocol = require("pebble.shared.protocol")

local Cluster = {}

function Cluster.new()
    return {
        workers = {},   -- workerID (computerID) -> { id, games, lastSeen, lobbies = {}, healthy = true }
    }
end

function Cluster.send(msg)
    msg.clusterVersion = 1
    return Transport.sendCluster(msg)
end

function Cluster.registerWorker(cluster, workerID, gamesList)
    local now = Storage.nowEpoch()
    local existing = cluster.workers[workerID]
    cluster.workers[workerID] = {
        id = workerID,
        games = gamesList or {},
        lastSeen = now,
        lobbies = existing and existing.lobbies or {},
        healthy = true,
    }
    Cluster.send({
        type = "worker_welcome",
        targetID = workerID,
        hubID = os.getComputerID and os.getComputerID() or 0,
    })
    Storage.log("INFO", "Wired worker connected: #" .. tostring(workerID))
end

function Cluster.touchWorker(cluster, workerID, gamesList)
    local w = cluster.workers[workerID]
    if not w then
        Cluster.registerWorker(cluster, workerID, gamesList)
        return
    end
    w.lastSeen = Storage.nowEpoch()
    w.healthy = true
    if gamesList then w.games = gamesList end
end

local function supportsGame(worker, gameID)
    if not worker.games or #worker.games == 0 then return false end
    for i = 1, #worker.games do
        if worker.games[i] == gameID then return true end
    end
    return false
end

local function countLobbies(worker)
    local n = 0
    for _ in pairs(worker.lobbies) do n = n + 1 end
    return n
end

-- Picks the least-loaded healthy wired worker that has the requested game plugin.
function Cluster.pickWorker(cluster, gameID)
    local best = nil
    local bestLoad = 999999
    for _, w in pairs(cluster.workers) do
        if w.healthy and supportsGame(w, gameID) then
            local load = countLobbies(w)
            if load < bestLoad then
                bestLoad = load
                best = w
            end
        end
    end
    return best
end

function Cluster.assignLobby(cluster, lobby)
    if not config.server.clusterEnabled or not Transport.hasWired() then
        lobby.workerID = nil
        return nil
    end
    local worker = Cluster.pickWorker(cluster, lobby.gameID)
    if not worker then
        lobby.workerID = nil
        return nil
    end
    lobby.workerID = worker.id
    worker.lobbies[lobby.id] = true
    Cluster.send({
        type = "assign_lobby",
        targetID = worker.id,
        lobbyID = lobby.id,
        gameID = lobby.gameID,
    })
    return worker.id
end

-- Sweeps dead wired workers and returns list of lobbyIDs that failed over to the Hub.
function Cluster.sweep(cluster, lobbyManager, nowMs)
    local timeoutMs = config.network.clusterWorkerTimeout * 1000
    local failedOver = {}
    for wid, w in pairs(cluster.workers) do
        if (nowMs - w.lastSeen) >= timeoutMs then
            Storage.log("WARN", "Wired worker timed out: #" .. tostring(wid) .. " — failing over lobbies to Hub")
            for lobbyID in pairs(w.lobbies) do
                local lobby = lobbyManager.byId[lobbyID]
                if lobby and lobby.workerID == wid then
                    lobby.workerID = nil
                    failedOver[#failedOver + 1] = lobbyID
                end
            end
            cluster.workers[wid] = nil
        end
    end
    return failedOver
end

function Cluster.listWorkers(cluster)
    local out = {}
    for _, w in pairs(cluster.workers) do
        out[#out + 1] = {
            id = w.id,
            healthy = w.healthy,
            load = countLobbies(w),
            games = w.games,
        }
    end
    table.sort(out, function(a, b) return a.id < b.id end)
    return out
end

function Cluster.countWorkers(cluster)
    local n = 0
    for _ in pairs(cluster.workers) do n = n + 1 end
    return n
end

function Cluster.handleMessage(cluster, msg, onWorkerResult)
    local ok = Protocol.validateCluster(msg)
    if not ok then return end
    local myID = os.getComputerID and os.getComputerID() or 0
    if msg.targetID and msg.targetID ~= myID then return end

    if msg.type == "worker_hello" then
        Cluster.registerWorker(cluster, msg.workerID, msg.games)
    elseif msg.type == "worker_heartbeat" then
        Cluster.touchWorker(cluster, msg.workerID, msg.games)
    elseif msg.type == "lobby_result" or msg.type == "lobby_broadcast" then
        if onWorkerResult then onWorkerResult(msg) end
    end
end

return Cluster

-- cave/server/storage_sync.lua
-- Mirrors all /cave_data/server/ persistence writes in real time to any wired Role 8 Storage Vault
-- over the isolated wired cluster channel, and automatically restores corrupted/missing Hub files on boot.

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")
local Transport = require("cave.shared.transport")
local Protocol = require("cave.shared.protocol")

local StorageSync = {}

local SERVER_PREFIX = "/cave_data/server/"

function StorageSync.hashStr(str)
    local norm = tostring(str or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
    local h = 5381
    for i = 1, #norm do
        h = (h * 33 + string.byte(norm, i)) % 2147483647
    end
    return string.format("%08x", math.floor(h))
end

function StorageSync.newState()
    return {
        nodes = {},      -- nodeID -> { id, lastSeen, fileCount, totalBytes, acks }
        restoring = false,
        lastSync = "",
        mirroredCount = 0,
    }
end

local function sendCluster(msg)
    if not Transport.hasWired() then return false end
    msg.clusterVersion = 1
    return Transport.sendCluster(msg)
end

local function isValidTbl(raw)
    if type(raw) ~= "string" or raw == "" then return false end
    local ok, data = pcall(textutils.unserialize, raw)
    return ok and type(data) == "table"
end

function StorageSync.scanServerFiles()
    local files = {}
    if not fs or not fs.exists("/cave_data/server") then return files end
    local function walk(absDir, relPrefix)
        local ok, list = pcall(fs.list, absDir)
        if not ok or type(list) ~= "table" then return end
        table.sort(list)
        for i = 1, #list do
            local name = list[i]
            if not name:match("%.tmp$") and not name:match("%.bak$") then
                local absPath = absDir .. "/" .. name
                local relPath = (relPrefix ~= "" and (relPrefix .. "/" .. name) or name)
                if fs.isDir(absPath) then
                    walk(absPath, relPath)
                else
                    files[#files + 1] = { absPath = absPath, relPath = relPath }
                end
            end
        end
    end
    walk("/cave_data/server", "")
    return files
end

-- Detects missing accounts.tbl or corrupted primary+.bak .tbl files inside /cave_data/server/.
function StorageSync.needsBootRestore()
    if not fs then return false, "no_fs" end
    if not fs.exists(config.paths.serverAccounts) then
        return true, "missing accounts.tbl"
    end
    local files = StorageSync.scanServerFiles()
    for i = 1, #files do
        local f = files[i]
        if f.absPath:match("%.tbl$") then
            local raw = Storage.readAll(f.absPath)
            if not isValidTbl(raw) then
                local bakRaw = Storage.readAll(f.absPath .. ".bak")
                if not isValidTbl(bakRaw) then
                    return true, "corrupted " .. f.relPath
                end
            end
        end
    end
    return false, "ok"
end

-- Blocks briefly on boot (or on manual operator restore) to stream a full snapshot from a wired Storage Vault.
function StorageSync.pullSnapshot(state, timeoutSec)
    if not Transport.hasWired() then
        return false, "No wired modem attached"
    end
    local myID = os.getComputerID and os.getComputerID() or 0
    local prevHook = Storage.onAfterWrite
    Storage.onAfterWrite = nil

    sendCluster({
        type = "storage_snapshot_req",
        hubID = myID,
    })

    local deadline = os.startTimer(timeoutSec or 2.0)
    local restored = 0
    local expected = nil
    local gotDone = false
    local vaultID = nil
    local wiredSide = Transport.getWiredSide()
    local ch = config.network.clusterChannel

    while true do
        local ev, a, b, c, d = os.pullEvent()
        if ev == "modem_message" and a == wiredSide and b == ch then
            local ok = Protocol.validateCluster(d)
            if ok and (not d.targetID or d.targetID == myID) then
                if d.type == "storage_snapshot_file" and type(d.relPath) == "string" and type(d.raw) == "string" then
                    if Storage.isSafeRelativePath(d.relPath) and #d.raw <= 262144 then
                        local tblOk = (not d.relPath:match("%.tbl$")) or isValidTbl(d.raw)
                        local okHash = (not d.hash) or (StorageSync.hashStr(d.raw) == d.hash)
                        if tblOk and okHash then
                            local targetPath = SERVER_PREFIX .. d.relPath
                            local wOk = Storage.writeAtomic(targetPath, d.raw)
                            if wOk then
                                restored = restored + 1
                            end
                        end
                    end
                    if d.total then expected = Storage.safeInt(d.total, 0, 5000) end
                    vaultID = d.storageID or vaultID
                elseif d.type == "storage_snapshot_done" then
                    gotDone = true
                    vaultID = d.storageID or vaultID
                    if d.count then expected = Storage.safeInt(d.count, 0, 5000) end
                    if (not expected) or restored >= expected then
                        break
                    end
                elseif d.type == "storage_hello" or d.type == "storage_heartbeat" then
                    if state and d.storageID then
                        state.nodes[d.storageID] = {
                            id = d.storageID,
                            lastSeen = Storage.nowEpoch(),
                            fileCount = Storage.safeInt(d.fileCount, 0, 100000) or 0,
                            totalBytes = Storage.safeInt(d.totalBytes, 0, 100000000) or 0,
                        }
                    end
                end
            end
        elseif ev == "timer" and a == deadline then
            break
        end
    end

    Storage.onAfterWrite = prevHook
    if restored > 0 then
        Storage.log("INFO", "Restored " .. tostring(restored) .. " file(s) from Storage Vault #" .. tostring(vaultID or "?"))
        return true, restored, vaultID
    elseif gotDone then
        return false, "Storage Vault is empty"
    end
    return false, "No wired Storage Vault responded"
end

function StorageSync.mirrorFile(state, absPath, rawContent)
    if not state or state.restoring then return 0 end
    if not Transport.hasWired() then return 0 end
    if type(absPath) ~= "string" or absPath:sub(1, #SERVER_PREFIX) ~= SERVER_PREFIX then return 0 end
    local relPath = absPath:sub(#SERVER_PREFIX + 1)
    if relPath == "" or relPath:match("%.tmp$") or relPath:match("%.bak$") then return 0 end
    if not Storage.isSafeRelativePath(relPath) then return 0 end
    if type(rawContent) ~= "string" then return 0 end

    local sent = 0
    local h = StorageSync.hashStr(rawContent)
    for nodeID in pairs(state.nodes) do
        sendCluster({
            type = "storage_put",
            targetID = nodeID,
            relPath = relPath,
            raw = rawContent,
            hash = h,
        })
        sent = sent + 1
    end
    if sent > 0 then
        state.mirroredCount = (state.mirroredCount or 0) + 1
        state.lastSync = relPath
    end
    return sent
end

function StorageSync.pushAll(state, targetNodeID)
    if not Transport.hasWired() then return 0 end
    local files = StorageSync.scanServerFiles()
    local pushed = 0
    for i = 1, #files do
        local f = files[i]
        local raw = Storage.readAll(f.absPath)
        if type(raw) == "string" then
            local h = StorageSync.hashStr(raw)
            if targetNodeID then
                sendCluster({
                    type = "storage_put",
                    targetID = targetNodeID,
                    relPath = f.relPath,
                    raw = raw,
                    hash = h,
                })
                pushed = pushed + 1
            else
                for nodeID in pairs(state.nodes) do
                    sendCluster({
                        type = "storage_put",
                        targetID = nodeID,
                        relPath = f.relPath,
                        raw = raw,
                        hash = h,
                    })
                    pushed = pushed + 1
                end
            end
        end
    end
    if pushed > 0 then
        state.lastSync = "Full sync (" .. tostring(#files) .. " files)"
    end
    return pushed, #files
end

function StorageSync.sweep(state, nowMs)
    local timeoutMs = (config.network.clusterWorkerTimeout or 14) * 1000
    for nid, n in pairs(state.nodes) do
        if (nowMs - (n.lastSeen or 0)) >= timeoutMs then
            state.nodes[nid] = nil
            Storage.log("WARN", "Wired Storage Vault timed out: #" .. tostring(nid))
        end
    end
end

function StorageSync.countNodes(state)
    local n = 0
    for _ in pairs(state.nodes or {}) do n = n + 1 end
    return n
end

function StorageSync.handleMessage(state, msg, onStatus)
    local ok = Protocol.validateCluster(msg)
    if not ok then return false end
    local myID = os.getComputerID and os.getComputerID() or 0
    if msg.targetID and msg.targetID ~= myID then return false end

    if msg.type == "storage_hello" and msg.storageID then
        local isNew = (state.nodes[msg.storageID] == nil)
        state.nodes[msg.storageID] = {
            id = msg.storageID,
            lastSeen = Storage.nowEpoch(),
            fileCount = Storage.safeInt(msg.fileCount, 0, 100000) or 0,
            totalBytes = Storage.safeInt(msg.totalBytes, 0, 100000000) or 0,
        }
        sendCluster({
            type = "storage_welcome",
            targetID = msg.storageID,
            hubID = myID,
        })
        if isNew then
            Storage.log("INFO", "Wired Storage Vault connected: #" .. tostring(msg.storageID))
            if onStatus then onStatus("Vault #" .. tostring(msg.storageID) .. " connected") end
            StorageSync.pushAll(state, msg.storageID)
        end
        return true
    elseif msg.type == "storage_heartbeat" and msg.storageID then
        if not state.nodes[msg.storageID] then
            return StorageSync.handleMessage(state, {
                clusterVersion = 1,
                type = "storage_hello",
                storageID = msg.storageID,
                fileCount = msg.fileCount,
                totalBytes = msg.totalBytes,
            }, onStatus)
        end
        local node = state.nodes[msg.storageID]
        node.lastSeen = Storage.nowEpoch()
        node.fileCount = Storage.safeInt(msg.fileCount, 0, 100000) or node.fileCount
        node.totalBytes = Storage.safeInt(msg.totalBytes, 0, 100000000) or node.totalBytes
        return true
    elseif msg.type == "storage_ack" and msg.storageID then
        local node = state.nodes[msg.storageID]
        if node then
            node.lastSeen = Storage.nowEpoch()
            local fc = Storage.safeInt(msg.fileCount, 0, 100000)
            local tb = Storage.safeInt(msg.totalBytes, 0, 100000000)
            if fc then node.fileCount = fc end
            if tb then node.totalBytes = tb end
        end
        return true
    end
    return false
end

return StorageSync

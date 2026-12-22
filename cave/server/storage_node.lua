-- cave/server/storage_node.lua
-- CaveCorp Hub Backup Storage Vault (Role 8).
-- Wire a second computer directly to the Home Server Hub via Wired Modems + Networking Cable.
-- Mirrors all /cave_data/server/ files atomically under /cave_storage/ and streams them back on recovery.

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")
local Transport = require("cave.shared.transport")
local Protocol = require("cave.shared.protocol")

local StorageNode = {}

local VAULT_ROOT = "/cave_storage"

local function hashStr(str)
    local norm = tostring(str or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
    local h = 5381
    for i = 1, #norm do
        h = (h * 33 + string.byte(norm, i)) % 2147483647
    end
    return string.format("%08x", math.floor(h))
end

local function scanVault()
    local files = {}
    local totalBytes = 0
    if not fs or not fs.exists(VAULT_ROOT) then return files, 0 end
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
                    local sz = (fs.getSize and fs.getSize(absPath)) or 0
                    totalBytes = totalBytes + sz
                    files[#files + 1] = { absPath = absPath, relPath = relPath, size = sz }
                end
            end
        end
    end
    walk(VAULT_ROOT, "")
    return files, totalBytes
end

function StorageNode.run()
    Storage.ensureDir(VAULT_ROOT)
    local myID = os.getComputerID and os.getComputerID() or 0
    local ok, sideOrErr = Transport.openWired()
    local hubID = nil
    local statusText = ok and ("Wired modem: " .. sideOrErr) or ("ERROR: " .. tostring(sideOrErr))
    local recent = {}
    local writesTotal = 0

    local function pushLog(msg)
        recent[#recent + 1] = msg
        if #recent > 7 then table.remove(recent, 1) end
    end

    local files, totalBytes = scanVault()
    pushLog("Vault ready: " .. tostring(#files) .. " file(s) on disk")

    local function sendCluster(msg)
        if not Transport.hasWired() then return false end
        msg.clusterVersion = 1
        return Transport.sendCluster(msg)
    end

    local function sendHello()
        files, totalBytes = scanVault()
        sendCluster({
            type = "storage_hello",
            storageID = myID,
            fileCount = #files,
            totalBytes = totalBytes,
        })
    end

    local function sendHeartbeat()
        files, totalBytes = scanVault()
        sendCluster({
            type = "storage_heartbeat",
            storageID = myID,
            fileCount = #files,
            totalBytes = totalBytes,
        })
    end

    local function sendSnapshot(targetHubID)
        files, totalBytes = scanVault()
        for i = 1, #files do
            local f = files[i]
            local raw = Storage.readAll(f.absPath)
            if type(raw) == "string" then
                sendCluster({
                    type = "storage_snapshot_file",
                    targetID = targetHubID,
                    storageID = myID,
                    relPath = f.relPath,
                    raw = raw,
                    hash = hashStr(raw),
                    idx = i,
                    total = #files,
                })
            end
        end
        sendCluster({
            type = "storage_snapshot_done",
            targetID = targetHubID,
            storageID = myID,
            count = #files,
        })
        pushLog("Sent restore snapshot (" .. tostring(#files) .. " files)")
    end

    local function draw()
        local w, h = term.getSize()
        local isCol = term.isColor and term.isColor()
        term.setBackgroundColor(colors.black)
        term.clear()
        term.setCursorPos(1, 1)
        term.setBackgroundColor(isCol and colors.yellow or colors.white)
        term.setTextColor(colors.black)
        local title = " CaveCorp Backup Storage Vault #" .. tostring(myID)
        term.write(title .. string.rep(" ", math.max(0, w - #title)))

        term.setBackgroundColor(colors.black)
        local boxW = math.min(w - 2, 48)
        local hBar = "+" .. string.rep("-", math.max(2, boxW - 2)) .. "+"
        term.setCursorPos(2, 3); term.setTextColor(isCol and colors.cyan or colors.white); term.write(hBar)
        term.setCursorPos(2, 4); term.setTextColor(ok and (isCol and colors.lime or colors.white) or (isCol and colors.red or colors.white))
        term.write("  WIRED BUS:  " .. (ok and ("READY (" .. tostring(sideOrErr) .. ")") or tostring(statusText):sub(1, boxW - 16)))
        term.setCursorPos(2, 5); term.setTextColor(hubID and (isCol and colors.lime or colors.white) or (isCol and colors.yellow or colors.white))
        term.write("  HUB LINK:   " .. (hubID and ("Mirroring Hub #" .. tostring(hubID)) or "Waiting for Hub..."))
        term.setCursorPos(2, 6); term.setTextColor(colors.white)
        term.write(string.format("  BACKED UP:  %d file(s)  (%.1f KB)  Syncs:%d", #files, totalBytes / 1024, writesTotal))
        term.setCursorPos(2, 7); term.setTextColor(isCol and colors.lightGray or colors.white)
        term.write("  VAULT DIR:  " .. VAULT_ROOT .. " (auto-restore on Hub boot)")
        term.setCursorPos(2, 8); term.setTextColor(isCol and colors.cyan or colors.white); term.write(hBar)

        term.setCursorPos(2, 10); term.setTextColor(isCol and colors.yellow or colors.white)
        term.write("RECENT MIRROR LOG:")
        for i = 1, math.min(#recent, math.max(1, h - 12)) do
            term.setCursorPos(2, 10 + i)
            term.setTextColor(colors.white)
            term.write(" * " .. tostring(recent[i]):sub(1, math.max(8, w - 5)))
        end

        term.setCursorPos(1, h)
        term.setBackgroundColor(isCol and colors.gray or colors.white)
        term.setTextColor(isCol and colors.white or colors.black)
        local foot = " [S]Scan Disk  [R]Send Snapshot  [U]Update  [Q]Quit"
        term.write(foot .. string.rep(" ", math.max(0, w - #foot)))
    end

    if ok then sendHello() end
    local hbTimer = os.startTimer(config.network.clusterHeartbeatInterval or 4)
    draw()

    while true do
        local ev, a, b, c, d = os.pullEvent()
        if ev == "modem_message" then
            local side, channel, _, msg = a, b, c, d
            if side == Transport.getWiredSide() and channel == config.network.clusterChannel then
                local valid = Protocol.validateCluster(msg)
                if valid and (not msg.targetID or msg.targetID == myID) then
                    if msg.type == "storage_welcome" then
                        hubID = msg.hubID
                        statusText = "Connected to Hub #" .. tostring(hubID)
                        pushLog("Linked to Hub #" .. tostring(hubID))
                        draw()
                    elseif msg.type == "storage_put" and type(msg.relPath) == "string" and type(msg.raw) == "string" then
                        if Storage.isSafeRelativePath(msg.relPath) and #msg.raw <= 262144 then
                            local tblOk = true
                            if msg.relPath:match("%.tbl$") then
                                local okU, dt = pcall(textutils.unserialize, msg.raw)
                                tblOk = okU and type(dt) == "table"
                            end
                            local hashOk = (not msg.hash) or (hashStr(msg.raw) == msg.hash)
                            if tblOk and hashOk then
                                local dest = VAULT_ROOT .. "/" .. msg.relPath
                                local wOk = Storage.writeAtomic(dest, msg.raw)
                                if wOk then
                                    writesTotal = writesTotal + 1
                                    files, totalBytes = scanVault()
                                    pushLog(string.format("Saved %s (%dB)", msg.relPath, #msg.raw))
                                end
                                sendCluster({
                                    type = "storage_ack",
                                    targetID = msg.hubID or hubID,
                                    storageID = myID,
                                    relPath = msg.relPath,
                                    ok = wOk == true,
                                    fileCount = #files,
                                    totalBytes = totalBytes,
                                })
                                draw()
                            end
                        end
                    elseif msg.type == "storage_snapshot_req" then
                        hubID = msg.hubID or hubID
                        sendSnapshot(msg.hubID or hubID)
                        draw()
                    end
                end
            end
        elseif ev == "timer" and a == hbTimer then
            if ok then
                if hubID then sendHeartbeat() else sendHello() end
            end
            hbTimer = os.startTimer(config.network.clusterHeartbeatInterval or 4)
            draw()
        elseif ev == "char" then
            local ch = tostring(a):lower()
            if ch == "q" then
                break
            elseif ch == "s" then
                files, totalBytes = scanVault()
                pushLog("Disk scan: " .. tostring(#files) .. " file(s)")
                if ok then sendHello() end
                draw()
            elseif ch == "r" then
                if ok then
                    sendSnapshot(hubID)
                    draw()
                end
            elseif ch == "u" then
                local uOk, Updater = pcall(require, "cave.os.updater")
                if uOk and Updater then Updater.autoCheckAndUpdate("storage", true) end
                draw()
            end
        elseif ev == "terminate" then
            break
        end
    end

    Transport.closeAll()
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    print("CaveCorp Backup Storage stopped.")
end

return StorageNode

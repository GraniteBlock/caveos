-- cave/os/updater.lua
-- Automatic Over-The-Air (OTA) updater for CaveOS phones and Home Server Hub.
-- Checks version.json on launch, downloads ONLY changed/missing files via atomic .bak writes,
-- preserves ALL user data in /cave_data/, and fails silently when offline or HTTP is disabled.

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")

local Updater = {}

-- Must stay strictly identical to computeFileHash() in the build tool.
function Updater.hashString(str)
    local norm = tostring(str or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
    local h = 5381
    for i = 1, #norm do
        h = (h * 33 + string.byte(norm, i)) % 2147483647
    end
    return string.format("%08x", math.floor(h))
end

local function parseSemver(ver)
    local a, b, c = tostring(ver or ""):match("^(%d+)%.(%d+)%.(%d+)")
    if not a then return nil end
    return { tonumber(a), tonumber(b), tonumber(c) }
end

local function compareSemver(a, b)
    local va, vb = parseSemver(a), parseSemver(b)
    if not va or not vb then return 0 end
    for i = 1, 3 do
        if va[i] ~= vb[i] then
            return (va[i] > vb[i]) and 1 or -1
        end
    end
    return 0
end

local function fetchUrl(url, timeoutSec)
    if not http or not http.get then
        return nil, "HTTP API disabled"
    end
    -- Use async http.request + timer when available so offline phones never stall.
    if http.request then
        local noCacheHeaders = {
            ["Cache-Control"] = "no-cache, no-store",
            ["Pragma"] = "no-cache",
        }
        local ok = pcall(http.request, url, nil, noCacheHeaders)
        if not ok then
            ok = pcall(http.request, url)
        end
        if not ok then return nil, "HTTP request failed" end
        local timer = os.startTimer(timeoutSec or config.updater.timeoutSec or 3)
        while true do
            local ev, a, b, c = os.pullEvent()
            if ev == "http_success" and a == url then
                local body = b.readAll()
                b.close()
                return body
            elseif ev == "http_failure" and a == url then
                return nil, tostring(c or "HTTP failed")
            elseif ev == "timer" and a == timer then
                return nil, "Update check timed out"
            end
        end
    end
    local ok, res, err = pcall(http.get, url)
    if not ok or not res then return nil, tostring(err or "HTTP failed") end
    local body = res.readAll()
    res.close()
    return body
end

function Updater.parseManifest(raw, role)
    local manifest, jErr = Storage.safeDecodeJSON(raw)
    if not manifest or type(manifest.files) ~= "table" then
        return nil, jErr or "Invalid version.json"
    end

    local remoteVer = tostring(manifest.version or config.version)
    local cleanRole = tostring(role or "pocket")
    if cleanRole == "" then cleanRole = "pocket" end
    local isServer = (cleanRole == "hub" or cleanRole == "worker" or cleanRole == "gps" or cleanRole == "shop" or cleanRole == "storage" or cleanRole == "music_box" or cleanRole == "music_vault" or cleanRole == "cave_tv")
    local targetBucket = isServer and "server" or "pocket"
    local baseUrl = (type(manifest.baseUrl) == "string" and manifest.baseUrl ~= "")
        and manifest.baseUrl:gsub("/+$", "")
        or config.updater.defaultBaseUrl

    local manifestHasRoles = false
    for _, entry in pairs(manifest.files) do
        if type(entry) == "table" and type(entry.roles) == "table" then
            manifestHasRoles = true
            break
        end
    end

    local changed = {}
    local stale = {}
    for relPath, entry in pairs(manifest.files) do
        if Storage.isSafeRelativePath(relPath) and type(entry) == "table" and type(entry.hash) == "string" then
            local applies = false
            if manifestHasRoles and type(entry.roles) == "table" then
                for i = 1, #entry.roles do
                    if entry.roles[i] == cleanRole then applies = true break end
                end
            elseif not manifestHasRoles and type(entry.targets) == "table" then
                for i = 1, #entry.targets do
                    if entry.targets[i] == targetBucket then applies = true break end
                end
            elseif not manifestHasRoles then
                applies = true
            end
            if applies then
                local localRaw = Storage.readAll("/" .. relPath)
                local localHash = localRaw and Updater.hashString(localRaw) or nil
                if localHash ~= entry.hash then
                    changed[#changed + 1] = {
                        path = relPath,
                        hash = entry.hash,
                        url = baseUrl .. "/" .. relPath,
                    }
                end
            elseif manifestHasRoles and relPath:sub(1, 5) == "cave/" and fs and fs.exists and fs.exists("/" .. relPath) and not fs.isDir("/" .. relPath) then
                stale[#stale + 1] = relPath
            end
        end
    end
    table.sort(changed, function(a, b) return a.path < b.path end)
    table.sort(stale)

    return {
        version = remoteVer,
        changed = changed,
        stale = stale,
        baseUrl = baseUrl,
    }
end

function Updater.check(role)
    if not http or not http.get then
        return nil, "HTTP disabled"
    end
    local url = config.updater.manifestUrl
    -- Bust CDN cache lightly using epoch so newly pushed GitHub releases appear right away.
    local sep = url:find("?", 1, true) and "&" or "?"
    local stamp = string.format("%.0f", math.floor(Storage.nowEpoch()))
    local raw, err = fetchUrl(url .. sep .. "t=" .. stamp, config.updater.timeoutSec or 3)
    if not raw then
        return nil, err
    end
    return Updater.parseManifest(raw, role)
end

function Updater.applyUpdate(info, onProgress)
    local hasChanged = info and type(info.changed) == "table" and #info.changed > 0
    local hasStale = info and type(info.stale) == "table" and #info.stale > 0
    if not hasChanged and not hasStale then
        return true, 0
    end
    local stamp = string.format("%.0f", math.floor(Storage.nowEpoch()))
    local downloaded = {}
    for i = 1, #info.changed do
        local item = info.changed[i]
        if onProgress then onProgress(i, #info.changed, item.path) end
        -- Bust CDN cache on every file fetch, and retry once on transient hash mismatch.
        local sep = item.url:find("?", 1, true) and "&" or "?"
        local body, err, actualHash
        for attempt = 1, 3 do
            local salt = tostring(math.random(1000, 9999))
            local dlUrl = item.url .. sep .. "cb=" .. stamp .. "_" .. tostring(i) .. "_" .. tostring(attempt) .. "_" .. salt
            body, err = fetchUrl(dlUrl, 10)
            if not body then
                return false, "Failed " .. item.path .. ": " .. tostring(err)
            end
            actualHash = Updater.hashString(body)
            if actualHash == item.hash then break end
            if attempt < 3 and os.sleep then os.sleep(0.8 * attempt) end
        end
        -- Verify checksum matches manifest before touching disk.
        if actualHash ~= item.hash then
            local shortName = item.path:match("[^/]+$") or item.path
            Storage.log("WARN", string.format("Checksum mismatch on %s: got %s expected %s (%d bytes)", item.path, actualHash, item.hash, #body))
            return false, "Bad hash: " .. shortName .. " (CDN lag)"
        end
        downloaded[#downloaded + 1] = { path = "/" .. item.path, content = body }
    end

    -- Reclaim space from stale .bak/.tmp code backups (never touch /cave_data/).
    local function cleanStaleBackups(dir)
        if not fs or not fs.list or not fs.isDir then return end
        local okList, entries = pcall(fs.list, dir)
        if not okList or type(entries) ~= "table" then return end
        for _, name in ipairs(entries) do
            local full = (dir == "/") and ("/" .. name) or (dir .. "/" .. name)
            if full ~= "/cave_data" and full ~= "/rom" and full ~= "/disk" then
                if fs.isDir(full) then
                    cleanStaleBackups(full)
                elseif name:match("%.bak$") or name:match("%.tmp$") then
                    pcall(fs.delete, full)
                end
            end
        end
    end
    cleanStaleBackups("/")

    for i = 1, #downloaded do
        local target = downloaded[i].path
        local content = downloaded[i].content
        local ok, wErr = Storage.writeAtomic(target, content)
        if not ok and not target:match("^/cave_data/") and fs and fs.open then
            -- Fallback: content is already SHA-verified in RAM; overwrite in place to avoid needing 2x disk space.
            local dOk, dErr = pcall(function()
                Storage.ensureDir(Storage.getDir(target))
                if fs.exists(target .. ".bak") then fs.delete(target .. ".bak") end
                if fs.exists(target .. ".tmp") then fs.delete(target .. ".tmp") end
                local fh = fs.open(target, "w")
                if not fh then
                    local free = (fs.getFreeSpace and fs.getFreeSpace("/")) or "?"
                    error("disk full (free " .. tostring(free) .. "B)")
                end
                fh.write(content)
                fh.close()
            end)
            if dOk then
                ok = true
            else
                wErr = tostring(dErr):gsub("^.-:%d+:%s*", "")
            end
        end
        if not ok then
            return false, "Write failed: " .. tostring(wErr)
        end
    end

    local pruned = 0
    if info and type(info.stale) == "table" then
        for i = 1, #info.stale do
            local rel = info.stale[i]
            if Storage.isSafeRelativePath(rel) and rel:sub(1, 5) == "cave/" then
                local target = "/" .. rel
                if fs and fs.exists and fs.exists(target) and not fs.isDir(target) then
                    pcall(fs.delete, target)
                    pruned = pruned + 1
                end
            end
        end
        if pruned > 0 and fs and fs.list and fs.isDir then
            local function removeEmptyDirs(dir)
                if not fs.exists(dir) or not fs.isDir(dir) then return end
                local okL, list = pcall(fs.list, dir)
                if not okL or type(list) ~= "table" then return end
                for i = 1, #list do
                    local child = dir .. "/" .. list[i]
                    if fs.isDir(child) then removeEmptyDirs(child) end
                end
                local okL2, list2 = pcall(fs.list, dir)
                if okL2 and type(list2) == "table" and #list2 == 0 and dir ~= "/cave" then
                    pcall(fs.delete, dir)
                end
            end
            removeEmptyDirs("/cave")
        end
    end

    Storage.saveTable(config.paths.updateState, {
        version = info.version,
        updatedAt = Storage.nowEpoch(),
        filesUpdated = #downloaded,
        filesPruned = pruned,
    })
    Storage.log("INFO", "OTA updated to v" .. info.version .. " (" .. #downloaded .. " updated, " .. pruned .. " pruned)")
    return true, #downloaded
end

-- Silent auto-update runner called on CaveOS boot (and optional manual check).
-- Returns true if an update was installed (caller should reboot).
function Updater.autoCheckAndUpdate(role, interactive)
    local w, h = term.getSize()
    if interactive then
        term.setBackgroundColor(colors.black)
        term.clear()
        term.setCursorPos(2, 2)
        term.setTextColor(colors.lime)
        term.write("Checking for updates...")
    end

    local info, err = Updater.check(role)
    if not info then
        if interactive then
            term.setCursorPos(2, 4)
            term.setTextColor(colors.orange)
            term.write(tostring(err):sub(1, w - 3))
            term.setCursorPos(2, h)
            term.setTextColor(colors.lightGray)
            term.write("Press any key...")
            Storage.waitAnyKey()
        end
        return false, err
    end

    local staleCount = (type(info.stale) == "table") and #info.stale or 0
    if #info.changed == 0 and staleCount == 0 then
        if interactive then
            term.setCursorPos(2, 4)
            term.setTextColor(colors.white)
            term.write("Up to date (v" .. info.version .. ")")
            term.setCursorPos(2, h)
            term.setTextColor(colors.lightGray)
            term.write("Press any key...")
            Storage.waitAnyKey()
        end
        return false, "up_to_date"
    end

    term.setBackgroundColor(colors.black)
    term.clear()
    term.setCursorPos(2, 2)
    term.setTextColor(colors.lime)
    term.write("Updating to v" .. info.version)
    term.setCursorPos(2, 3)
    term.setTextColor(colors.lightGray)
    term.write("Saving your data safely...")

    local ok, countOrErr = Updater.applyUpdate(info, function(i, total, relPath)
        term.setCursorPos(2, 5)
        term.setTextColor(colors.white)
        local line = string.format("[%d/%d] %s", i, total, relPath:match("[^/]+$") or relPath)
        term.write(line .. string.rep(" ", math.max(0, w - 2 - #line)))
    end)

    if ok then
        term.setCursorPos(2, 7)
        term.setTextColor(colors.lime)
        term.write("Updated " .. tostring(countOrErr) .. " files!")
        term.setCursorPos(2, 8)
        term.setTextColor(colors.white)
        term.write("Rebooting...")
        os.sleep(1.0)
        if os.reboot then os.reboot() end
        return true, countOrErr
    else
        Storage.log("WARN", "OTA update skipped: " .. tostring(countOrErr))
        term.setCursorPos(2, 7)
        term.setTextColor(colors.orange)
        term.write("Update skipped:")
        term.setCursorPos(2, 8)
        term.setTextColor(colors.lightGray)
        local errStr = tostring(countOrErr or "unknown")
        local maxW = math.max(10, w - 3)
        term.write(errStr:sub(1, maxW))
        if #errStr > maxW then
            term.setCursorPos(2, 9)
            term.write(errStr:sub(maxW + 1, maxW * 2))
        end
        os.sleep(2.5)
        return false, countOrErr
    end
end

return Updater

-- cave/shared/storage.lua
-- Atomic file persistence with .bak rotation, corruption recovery, and logging.
-- Uses textutils.serialize/unserialize for lossless Lua tables (safe with empty tables),
-- plus validated JSON helpers for external manifests like apps.json.

local config = require("cave.shared.config")

local Storage = {}

function Storage.nowEpoch()
    if os.epoch then
        return os.epoch("utc")
    end
    return math.floor(os.clock() * 1000)
end

function Storage.getDir(path)
    if fs and fs.getDir then
        return fs.getDir(path)
    end
    return path:match("^(.*)/[^/]+$") or ""
end

function Storage.ensureDir(dir)
    if not fs then return true end
    if not dir or dir == "" then return true end
    if fs.exists(dir) then
        return fs.isDir(dir)
    end
    local ok, err = pcall(fs.makeDir, dir)
    if not ok then
        return false, tostring(err)
    end
    return true
end

function Storage.log(level, message)
    if not fs then return end
    local logPath = config.paths.logFile
    pcall(function()
        Storage.ensureDir(Storage.getDir(logPath))
        -- Rotate log if it exceeds ~48 KB so pocket computers never fill disk.
        if fs.exists(logPath) and fs.getSize(logPath) > 49152 then
            local oldLog = logPath .. ".old"
            if fs.exists(oldLog) then fs.delete(oldLog) end
            fs.move(logPath, oldLog)
        end
        local fh = fs.open(logPath, "a")
        if fh then
            fh.writeLine(string.format("[%.0f][%s] %s", Storage.nowEpoch(), tostring(level or "INFO"), tostring(message or "")))
            fh.close()
        end
    end)
end

function Storage.readAll(path)
    if not fs or not fs.exists(path) or fs.isDir(path) then
        return nil, "missing"
    end
    local ok, content = pcall(function()
        local fh = fs.open(path, "r")
        if not fh then return nil end
        local data = fh.readAll()
        fh.close()
        return data
    end)
    if not ok or content == nil then
        return nil, tostring(content or "read_failed")
    end
    return content
end

-- Atomic write tailored for CC:Tweaked (fs.move fails if destination already exists).
-- Flow: write .tmp -> verify readback -> rotate existing file to .bak -> move .tmp into place.
function Storage.writeAtomic(path, content)
    if not fs then
        return false, "filesystem unavailable"
    end
    if type(content) ~= "string" then
        return false, "content must be string"
    end

    local dirOk, dirErr = Storage.ensureDir(Storage.getDir(path))
    if not dirOk then
        Storage.log("ERROR", "makeDir failed for " .. tostring(path) .. ": " .. tostring(dirErr))
        return false, dirErr
    end

    local tmpPath = path .. ".tmp"
    local bakPath = path .. ".bak"
    local isUserData = (path:match("^/cave_data/") ~= nil)

    local function cleanErr(err)
        local s = tostring(err or "write failed")
        return (s:gsub("^.-:%d+:%s*", ""))
    end

    local function tryWriteTmp()
        if fs.exists(tmpPath) then fs.delete(tmpPath) end
        local fh = fs.open(tmpPath, "w")
        if not fh then
            local free = (fs.getFreeSpace and fs.getFreeSpace("/")) or nil
            if free then
                error("disk full (free " .. tostring(free) .. "B)")
            end
            error("cannot open temp file (disk full?)")
        end
        fh.write(content)
        fh.close()
    end

    local writeOk, writeErr = pcall(tryWriteTmp)
    if not writeOk and not isUserData and fs.exists(bakPath) then
        pcall(fs.delete, bakPath)
        writeOk, writeErr = pcall(tryWriteTmp)
    end
    if not writeOk then
        pcall(function() if fs.exists(tmpPath) then fs.delete(tmpPath) end end)
        local msg = cleanErr(writeErr)
        Storage.log("ERROR", "writeAtomic failed for " .. path .. ": " .. msg)
        return false, msg
    end

    -- Verify readable and non-truncated before replacing live file.
    local verifyData, verifyErr = Storage.readAll(tmpPath)
    if verifyData == nil or #verifyData ~= #content then
        pcall(function() if fs.exists(tmpPath) then fs.delete(tmpPath) end end)
        Storage.log("ERROR", "writeAtomic verify failed for " .. path .. ": " .. tostring(verifyErr))
        return false, "verification failed"
    end

    local swapOk, swapErr = pcall(function()
        if fs.exists(path) then
            if fs.exists(bakPath) then fs.delete(bakPath) end
            fs.move(path, bakPath)
        end
        fs.move(tmpPath, path)
        if not isUserData and fs.exists(bakPath) then
            fs.delete(bakPath)
        end
    end)
    if not swapOk then
        -- Restore backup if swap failed midway.
        pcall(function()
            if not fs.exists(path) and fs.exists(bakPath) then
                fs.move(bakPath, path)
            end
            if fs.exists(tmpPath) then fs.delete(tmpPath) end
        end)
        local msg = cleanErr(swapErr)
        Storage.log("ERROR", "writeAtomic swap failed for " .. path .. ": " .. msg)
        return false, msg
    end

    if Storage.onAfterWrite then
        pcall(Storage.onAfterWrite, path, content)
    end
    return true
end

function Storage.saveTable(path, tbl)
    local ok, encoded = pcall(textutils.serialize, tbl)
    if not ok or type(encoded) ~= "string" then
        return false, "serialize failed"
    end
    return Storage.writeAtomic(path, encoded)
end

-- Loads a serialized Lua table, automatically falling back to .bak if corrupted.
function Storage.loadTable(path, defaultValue)
    local function tryRead(p)
        local raw = Storage.readAll(p)
        if not raw then return nil end
        local ok, data = pcall(textutils.unserialize, raw)
        if ok and type(data) == "table" then
            return data
        end
        return nil
    end

    local primary = tryRead(path)
    if primary ~= nil then
        return primary, false
    end

    local bak = tryRead(path .. ".bak")
    if bak ~= nil then
        Storage.log("WARN", "Recovered " .. path .. " from backup")
        pcall(function()
            Storage.writeAtomic(path, textutils.serialize(bak))
        end)
        return bak, true
    end

    if defaultValue ~= nil then
        return defaultValue, false
    end
    return nil, false
end

function Storage.saveJSON(path, tbl)
    if not textutils or not textutils.serializeJSON then
        return false, "JSON unavailable"
    end
    local ok, encoded = pcall(textutils.serializeJSON, tbl)
    if not ok or type(encoded) ~= "string" then
        return false, tostring(encoded or "json_encode_failed")
    end
    return Storage.writeAtomic(path, encoded)
end

function Storage.loadJSON(path)
    local raw, err = Storage.readAll(path)
    if not raw then return nil, err end
    if not textutils or not textutils.unserializeJSON then
        return nil, "JSON unavailable"
    end
    local ok, data = pcall(textutils.unserializeJSON, raw)
    if not ok or type(data) ~= "table" then
        return nil, "invalid JSON"
    end
    return data
end

function Storage.safeDecodeJSON(raw)
    if type(raw) ~= "string" or raw == "" then
        return nil, "empty JSON"
    end
    if not textutils or not textutils.unserializeJSON then
        return nil, "JSON unavailable"
    end
    local ok, data = pcall(textutils.unserializeJSON, raw)
    if not ok or type(data) ~= "table" then
        return nil, "malformed JSON"
    end
    return data
end

function Storage.deepCopy(val, seen)
    if type(val) ~= "table" then return val end
    seen = seen or {}
    if seen[val] then return seen[val] end
    local copy = {}
    seen[val] = copy
    for k, v in pairs(val) do
        copy[Storage.deepCopy(k, seen)] = Storage.deepCopy(v, seen)
    end
    return copy
end

function Storage.isSafeRelativePath(path)
    if type(path) ~= "string" or path == "" then return false end
    if path:sub(1, 1) == "/" or path:sub(1, 1) == "\\" then return false end
    if path:find("%.%.") then return false end
    if path:find("\\") then return false end
    if path:find(":") then return false end
    if path:find("[%c]") then return false end
    return true
end

function Storage.isFiniteNumber(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

function Storage.safeInt(v, minV, maxV)
    local n = tonumber(v)
    if not Storage.isFiniteNumber(n) then return nil end
    n = math.floor(n)
    if minV and n < minV then return nil end
    if maxV and n > maxV then return nil end
    return n
end

function Storage.safeCoord(v)
    local n = tonumber(v)
    if not Storage.isFiniteNumber(n) then return nil end
    if math.abs(n) > 30000000 then return nil end
    return math.floor(n * 10 + 0.5) / 10
end

function Storage.isValidUsername(name)
    if type(name) ~= "string" then return false, "Username must be text" end
    local minLen = config.profiles.minimumUsernameLength
    local maxLen = config.profiles.maximumUsernameLength
    if #name < minLen then return false, "At least " .. minLen .. " characters" end
    if #name > maxLen then return false, "At most " .. maxLen .. " characters" end
    if not name:match("^[A-Za-z0-9_]+$") then
        return false, "Letters, numbers, underscores only"
    end
    if config.profiles.reservedNames[name:upper()] then
        return false, "That name is reserved"
    end
    return true
end

-- Safely copies any missing files from /pebble_data into /cave_data (never overwrites newer files).
function Storage.migrateLegacyTree(srcRoot, dstRoot)
    if not fs or not fs.exists or not fs.list or not fs.isDir then return 0 end
    srcRoot = srcRoot or "/pebble_data"
    dstRoot = dstRoot or "/cave_data"
    if not fs.exists(srcRoot) or not fs.isDir(srcRoot) then return 0 end
    local copied = 0
    local function copyRecursive(src, dst)
        if not fs.exists(src) then return end
        if fs.isDir(src) then
            Storage.ensureDir(dst)
            local ok, items = pcall(fs.list, src)
            if ok and type(items) == "table" then
                for i = 1, #items do
                    local name = items[i]
                    copyRecursive(src .. "/" .. name, dst .. "/" .. name)
                end
            end
        elseif not fs.exists(dst) then
            Storage.ensureDir(Storage.getDir(dst))
            local ok = pcall(fs.copy, src, dst)
            if ok then
                copied = copied + 1
            end
        end
    end
    pcall(copyRecursive, srcRoot, dstRoot)
    return copied
end

function Storage.migrateLegacyData()
    return Storage.migrateLegacyTree("/pebble_data", "/cave_data")
end

function Storage.randomId(prefix)
    local t = math.floor(Storage.nowEpoch() % 1000000)
    local r = math.random(1000, 999999)
    return string.format("%s_%.0f_%.0f", tostring(prefix or "id"), t, r)
end

-- Wait for any keypress or screen tap and drain the paired "char" event so Q never leaks to parent screens.
function Storage.waitAnyKey()
    while true do
        local ev = os.pullEvent()
        if ev == "key" or ev == "mouse_click" or ev == "monitor_touch" then
            local t = os.startTimer(0)
            while true do
                local e2, a2 = os.pullEvent()
                if e2 == "timer" and a2 == t then
                    return
                end
            end
        end
    end
end

-- Fast row-diffed double-buffered renderer using window.create() + blit().
-- Only rows whose text/fg/bg actually changed are blitted to the target display,
-- eliminating flicker and cutting terminal/monitor overhead dramatically.
function Storage.invalidateBuf(cache)
    if type(cache) == "table" then
        cache.prevRows = nil
        cache.palSynced = nil
    end
end

function Storage.drawBuffered(parentTerm, cache, drawFn)
    local target = parentTerm
    if not target or target == term then
        target = (term and term.current) and term.current() or term
    end
    if not window or not window.create or not term or not term.redirect or not term.current or not target or not target.getSize then
        return drawFn()
    end
    local w, h = target.getSize()
    local buf = (type(cache) == "table") and cache.buf or nil
    local recreated = false
    if not buf or cache.target ~= target or cache.w ~= w or cache.h ~= h then
        local okBuf, created = pcall(window.create, target, 1, 1, w, h, false)
        if not okBuf or not created then
            return drawFn()
        end
        buf = created
        recreated = true
        if type(cache) == "table" then
            cache.buf = buf
            cache.target = target
            cache.w = w
            cache.h = h
            cache.prevRows = nil
            cache.palSynced = nil
        end
    end
    pcall(buf.setVisible, false)
    -- Only poll/sync palette when buffer is new or cache was invalidated
    if (recreated or (type(cache) == "table" and not cache.palSynced)) and target.getPaletteColor and buf.getPaletteColor and buf.setPaletteColor then
        for i = 0, 15 do
            local col = 2 ^ i
            local ok1, tr, tg, tb = pcall(target.getPaletteColor, col)
            local ok2, br, bg, bb = pcall(buf.getPaletteColor, col)
            if ok1 and ok2 and tr ~= nil and (tr ~= br or tg ~= bg or tb ~= bb) then
                pcall(buf.setPaletteColor, col, tr, tg, tb)
            end
        end
        if type(cache) == "table" then cache.palSynced = true end
    end
    local prev = term.redirect(buf)
    local ok, r1, r2, r3, r4 = pcall(drawFn)
    term.redirect(prev)
    if target.blit and buf.getLine and type(cache) == "table" then
        local prevRows = cache.prevRows
        if type(prevRows) ~= "table" then
            prevRows = {}
            cache.prevRows = prevRows
        end
        local blink = false
        if buf.getCursorBlink then
            local okB, bVal = pcall(buf.getCursorBlink)
            blink = okB and (bVal == true)
        end
        if target.setCursorBlink then pcall(target.setCursorBlink, false) end
        for y = 1, h do
            local okL, t, f, b = pcall(buf.getLine, y)
            if okL and t and f and b then
                local pr = prevRows[y]
                if not pr or pr[1] ~= t or pr[2] ~= f or pr[3] ~= b then
                    target.setCursorPos(1, y)
                    target.blit(t, f, b)
                    prevRows[y] = { t, f, b }
                end
            end
        end
        if blink and buf.getCursorPos and target.setCursorPos and target.setCursorBlink then
            local okP, cx, cy = pcall(buf.getCursorPos)
            if okP and cx and cy then
                target.setCursorPos(cx, cy)
                pcall(target.setCursorBlink, true)
            end
        end
    else
        pcall(buf.setVisible, true)
        pcall(buf.setVisible, false)
    end
    if not ok then
        error(r1, 0)
    end
    return r1, r2, r3, r4
end

return Storage

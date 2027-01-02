-- cave/tv/os.lua
-- CaveTV Smart TV Operating System (Role: cave_tv).
-- Designed for large Advanced Monitors (7x4 or 8x5 16:9 @ 0.5 scale) + multi-speaker audio.
-- Hosts the exclusive CaveTV YouTube App, Media Vault integration, Demo Broadcast, and OTA updates.

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")
local Transport = require("cave.shared.transport")
local Updater = require("cave.os.updater")
local YouTubeApp = require("cave.tv.youtube")

local CaveTV = {}

local TV_CFG_PATH = (config.paths and config.paths.tvConfig) or "/cave_data/cave_tv.tbl"
local VAULT_PROTO = "cave_music_vault"

local function trim(s)
    if type(s) ~= "string" then return "" end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function trunc(s, n)
    s = tostring(s or "")
    if n <= 0 then return "" end
    if #s <= n then return s end
    if n <= 2 then return s:sub(1, n) end
    return s:sub(1, n - 2) .. ".."
end

local function padRight(s, n)
    s = trunc(s, n)
    if #s < n then return s .. string.rep(" ", n - #s) end
    return s
end

local function centerText(d, x, y, bw, text, fg, bg)
    local w, h = d.getSize()
    if y < 1 or y > h or bw < 1 then return end
    local s = trunc(text, bw)
    local padL = math.floor((bw - #s) / 2)
    local line = string.rep(" ", padL) .. s .. string.rep(" ", bw - #s - padL)
    d.setCursorPos(x, y)
    if fg then d.setTextColor(fg) end
    if bg then d.setBackgroundColor(bg) end
    d.write(line:sub(1, math.max(0, w - x + 1)))
end

local function fillRect(d, x, y, bw, bh, bg)
    local w, h = d.getSize()
    if bw < 1 or bh < 1 then return end
    local x1 = math.max(1, x)
    local x2 = math.min(w, x + bw - 1)
    if x2 < x1 then return end
    local blank = string.rep(" ", x2 - x1 + 1)
    d.setBackgroundColor(bg)
    for row = math.max(1, y), math.min(h, y + bh - 1) do
        d.setCursorPos(x1, row)
        d.write(blank)
    end
end

local function writeAt(d, x, y, txt, fg, bg)
    local w, h = d.getSize()
    if y < 1 or y > h or x > w then return end
    local s = trunc(tostring(txt or ""), w - x + 1)
    d.setCursorPos(x, y)
    if fg then d.setTextColor(fg) end
    if bg then d.setBackgroundColor(bg) end
    d.write(s)
end

local function loadTvCfg()
    local def = {
        name = "CaveTV-" .. tostring(os.getComputerID()),
        scale = 0.5,
        volume = 1.0,
        fitMode = "fit",
        fps = 10,
        searchApi = "",
        videoApi = "",
        streamApi = "",
    }
    local saved = Storage.loadTable(TV_CFG_PATH, nil)
    if type(saved) == "table" then
        for k, v in pairs(def) do
            if saved[k] == nil then saved[k] = v end
        end
        return saved
    end
    Storage.saveTable(TV_CFG_PATH, def)
    return def
end

local function saveTvCfg(cfg)
    Storage.saveTable(TV_CFG_PATH, cfg)
end

local function findLargestMonitor(scale)
    if not peripheral or not peripheral.getNames then return nil, nil end
    local bestSide, bestMon, bestArea = nil, nil, 0
    for _, side in ipairs(peripheral.getNames()) do
        local isMon = false
        if peripheral.hasType then
            local ok, res = pcall(peripheral.hasType, side, "monitor")
            if ok and res then isMon = true end
        elseif peripheral.getType then
            local ok, ty = pcall(peripheral.getType, side)
            if ok and ty == "monitor" then isMon = true end
        end
        if isMon then
            local okW, m = pcall(peripheral.wrap, side)
            if okW and m and m.isColor and m.isColor() and m.getSize then
                pcall(m.setTextScale, scale or 0.5)
                local w, h = m.getSize()
                local area = (w or 0) * (h or 0)
                if area > bestArea then
                    bestSide, bestMon, bestArea = side, m, area
                end
            end
        end
    end
    return bestSide, bestMon
end

local function findSpeakers()
    local out = {}
    if not peripheral or not peripheral.find then return out end
    local list = { peripheral.find("speaker") }
    for i = 1, #list do
        if type(list[i]) == "table" and type(list[i].playAudio) == "function" then
            out[#out + 1] = list[i]
        end
    end
    return out
end

local function openAllModems()
    pcall(Transport.openWired)
    pcall(Transport.openWireless)
    if not peripheral or not peripheral.getNames or not rednet then return 0 end
    local n = 0
    for _, side in ipairs(peripheral.getNames()) do
        if peripheral.getType(side) == "modem" then
            if not (rednet.isOpen and rednet.isOpen(side)) then pcall(rednet.open, side) end
            n = n + 1
        end
    end
    return n
end

local function promptInput(title, promptTxt, curVal)
    local w, h = term.getSize()
    term.setBackgroundColor(colors.black)
    term.clear()
    fillRect(term, 1, 1, w, 1, colors.red)
    writeAt(term, 2, 1, title, colors.white, colors.red)
    writeAt(term, 2, 3, promptTxt, colors.yellow, colors.black)
    if curVal and curVal ~= "" then
        writeAt(term, 2, 4, "Current: " .. trunc(curVal, w - 12), colors.lightGray, colors.black)
    end
    term.setCursorPos(2, 6)
    term.setTextColor(colors.white)
    term.setCursorBlink(true)
    local ok, val = pcall(read)
    term.setCursorBlink(false)
    if not ok then return nil end
    return trim(val or "")
end

function CaveTV.run()
    local role = "cave_tv"
    local rData = Storage.loadTable(config.paths.roleFile, nil)
    if type(rData) == "table" and rData.role then role = rData.role end

    pcall(Updater.autoCheckAndUpdate, role, false)

    local cfg = loadTvCfg()
    openAllModems()
    local monSide, monObj = findLargestMonitor(cfg.scale or 0.5)
    local speakers = findSpeakers()
    local nativeTerm = term.current()

    local vaultCount = 0
    local vaultIdList = {}
    local vaultHostList = {}
    local vaultScanSeq = 0
    local mediaCount = 0
    local vaultFreeKB = 0
    local vaultReplies = {}
    local selectedIdx = 1
    local statusMsg = "Select a tile with mouse/touch or Enter"
    local running = true

    local function mergeOsVaultReply(senderID, msg)
        local vid = tonumber(msg.vaultID) or senderID
        vaultReplies[vid] = {
            songs = msg.songs,
            vaultCount = tonumber(msg.vaultCount) or 1,
            vaultIDs = (type(msg.vaultIDs) == "table") and msg.vaultIDs or nil,
            hostIDs = (type(msg.hostIDs) == "table") and msg.hostIDs or nil,
            isHost = (msg.isHost == true),
            totalFree = tonumber(msg.totalFree) or 0,
            seen = os.clock(),
        }
        local seenSong, seenVault, idList, seenHost, hList = {}, {}, {}, {}, {}
        local count = 0
        local maxVC = 0
        local maxFree = 0
        local now = os.clock()
        local function addVid(v)
            local n = tonumber(v)
            if n and not seenVault[n] then
                seenVault[n] = true
                idList[#idList + 1] = n
            end
        end
        local function addHost(v)
            local n = tonumber(v)
            if n and not seenHost[n] then
                seenHost[n] = true
                hList[#hList + 1] = n
            end
        end
        for id, rep in pairs(vaultReplies) do
            if (now - rep.seen) < 180 then
                addVid(id)
                if rep.isHost then addHost(id) end
                if rep.vaultCount > maxVC then maxVC = rep.vaultCount end
                if rep.totalFree > maxFree then maxFree = rep.totalFree end
                if type(rep.vaultIDs) == "table" then
                    for _, rv in ipairs(rep.vaultIDs) do addVid(rv) end
                end
                if type(rep.hostIDs) == "table" then
                    for _, rh in ipairs(rep.hostIDs) do addHost(rh) end
                end
                for _, s in ipairs(rep.songs) do
                    if type(s) == "table" and s.id then
                        if s.vaultID then addVid(s.vaultID) end
                        local k = tostring(s.vaultID or id) .. ":" .. tostring(s.id)
                        if not seenSong[k] then seenSong[k] = true; count = count + 1 end
                    end
                end
            end
        end
        table.sort(idList)
        table.sort(hList)
        vaultIdList = idList
        vaultHostList = hList
        vaultCount = math.max(#idList, maxVC)
        mediaCount = count
        vaultFreeKB = math.floor(maxFree / 1024)
    end

    local function scanVaults()
        openAllModems()
        if rednet and rednet.isOpen and rednet.isOpen() then
            vaultScanSeq = vaultScanSeq + 1
            local myId = os.getComputerID()
            local mid = tostring(myId) .. "_os_" .. tostring(vaultScanSeq) .. "_" .. tostring(math.floor(os.clock() * 1000))
            pcall(rednet.broadcast, { cmd = "db_list", srcID = myId, originID = myId, msgId = mid, hops = 0, maxHops = 32 }, VAULT_PROTO)
        end
    end
    scanVaults()

    local TILES = {
        { id = "youtube", title = "YouTube", sub = "Watch & Search", bg = colors.red, fg = colors.white },
        { id = "vault", title = "Media Vaults", sub = "Row Videos/Music", bg = colors.purple, fg = colors.white },
        { id = "demo", title = "Demo TV Reel", sub = "Test 2x3 + Audio", bg = colors.cyan, fg = colors.black },
        { id = "settings", title = "TV Settings", sub = "Monitor & APIs", bg = colors.gray, fg = colors.white },
        { id = "update", title = "Check Update", sub = "v" .. tostring(config.version), bg = colors.green, fg = colors.black },
        { id = "shell", title = "CraftOS", sub = "Exit to shell", bg = colors.blue, fg = colors.white },
    }

    local monHits = {}
    local termHits = {}

    local function drawSurface(d, hitsOut, isMon)
        local w, h = d.getSize()
        for k in pairs(hitsOut) do hitsOut[k] = nil end
        fillRect(d, 1, 1, w, h, colors.black)

        fillRect(d, 1, 1, w, 1, colors.gray)
        writeAt(d, 2, 1, "CaveTV OS v" .. tostring(config.version) .. " | " .. trunc(cfg.name, 16), colors.yellow, colors.gray)
        local hwTag = monObj and ("MON " .. select(1, monObj.getSize()) .. "x" .. select(2, monObj.getSize())) or "NO MON"
        if w >= 40 then
            writeAt(d, w - #hwTag - 1, 1, hwTag, monObj and colors.lime or colors.orange, colors.gray)
        end

        local spkTag = (#speakers > 0) and (#speakers .. " Spk") or "0 Spk"
        local hInfo = (#vaultHostList > 0) and (#vaultHostList .. "H, ") or ""
        local vTag = (vaultCount > 0) and (vaultCount .. " Vaults (" .. hInfo .. mediaCount .. " media, " .. vaultFreeKB .. "KB free)") or "No Media Vault detected"
        writeAt(d, 2, 2, trunc(spkTag .. " | " .. vTag, w - 2), colors.lightBlue, colors.black)

        if not monObj and not isMon then
            writeAt(d, 2, 3, "Tip: Attach 7x4 (or 8x5) Adv Monitor + Speaker + Modem", colors.orange, colors.black)
        elseif #vaultIdList > 0 and statusMsg == "Select a tile with mouse/touch or Enter" then
            local ids = {}
            for i = 1, #vaultIdList do ids[i] = "#" .. tostring(vaultIdList[i]) end
            writeAt(d, 2, 3, trunc("Vault IDs: " .. table.concat(ids, ","), w - 2), colors.lightGray, colors.black)
        else
            writeAt(d, 2, 3, trunc(statusMsg, w - 2), colors.lightGray, colors.black)
        end

        local topY = 5
        local cols = (w >= 60) and 3 or 2
        local rows = math.ceil(#TILES / cols)
        local gapX = 2
        local gapY = 1
        local tileW = math.max(14, math.floor((w - 4 - (cols - 1) * gapX) / cols))
        local availH = math.max(6, h - topY - 2)
        local tileH = math.max(3, math.min(7, math.floor((availH - (rows - 1) * gapY) / rows)))

        for i = 1, #TILES do
            local t = TILES[i]
            local col = (i - 1) % cols
            local row = math.floor((i - 1) / cols)
            local tx = 2 + col * (tileW + gapX)
            local ty = topY + row * (tileH + gapY)
            local isSel = (i == selectedIdx)
            local bg = isSel and colors.yellow or t.bg
            local fg = isSel and colors.black or t.fg
            fillRect(d, tx, ty, tileW, tileH, bg)
            local midY = ty + math.floor((tileH - 1) / 2)
            centerText(d, tx, midY, tileW, "[" .. i .. "] " .. t.title, fg, bg)
            if tileH >= 4 then
                centerText(d, tx, midY + 1, tileW, t.sub, fg, bg)
            end
            hitsOut[#hitsOut + 1] = { x1 = tx, y1 = ty, x2 = tx + tileW - 1, y2 = ty + tileH - 1, id = t.id, idx = i }
        end

        fillRect(d, 1, h, w, 1, colors.gray)
        local fTxt = isMon
            and " Tap a tile to open | Scale: " .. tostring(cfg.scale) .. " | Vol: " .. math.floor((cfg.volume or 1) * 100) .. "%"
            or " [1-6] Launch  [Arrows+Enter]  [R] Rescan  [Q] Shell"
        writeAt(d, 1, h, padRight(fTxt, w), colors.white, colors.gray)
    end

    local function redrawAll()
        drawSurface(nativeTerm, termHits, false)
        if monObj then
            local ok = pcall(drawSurface, monObj, monHits, true)
            if not ok then
                monSide, monObj = findLargestMonitor(cfg.scale or 0.5)
            end
        end
    end

    local function openSettings()
        while true do
            local mw, mh = monObj and monObj.getSize() or 0, 0
            if monObj then mw, mh = monObj.getSize() end
            term.setBackgroundColor(colors.black)
            term.clear()
            fillRect(term, 1, 1, select(1, term.getSize()), 1, colors.gray)
            writeAt(term, 2, 1, "CaveTV Settings", colors.yellow, colors.gray)
            writeAt(term, 2, 3, "[1] TV Name: " .. cfg.name, colors.white, colors.black)
            writeAt(term, 2, 4, "[2] Monitor Scale: " .. tostring(cfg.scale) .. " (Mon: " .. (monObj and (mw .. "x" .. mh) or "none") .. ")", colors.cyan, colors.black)
            writeAt(term, 2, 5, "[3] Fit Mode: " .. tostring(cfg.fitMode) .. " (fit / pixel)", colors.white, colors.black)
            writeAt(term, 2, 6, "[4] Search API override: " .. (cfg.searchApi ~= "" and trunc(cfg.searchApi, 28) or "(default)"), colors.lightGray, colors.black)
            writeAt(term, 2, 7, "[5] Video API override: " .. (cfg.videoApi ~= "" and trunc(cfg.videoApi, 28) or "(default)"), colors.lightGray, colors.black)
            writeAt(term, 2, 8, "[6] Stream API override: " .. (cfg.streamApi ~= "" and trunc(cfg.streamApi, 28) or "(default)"), colors.lightGray, colors.black)
            writeAt(term, 2, 10, "[B] Back", colors.lime, colors.black)

            local ev, k = os.pullEvent()
            if ev == "char" then
                local c = tostring(k):lower()
                if c == "b" or c == "q" then break
                elseif c == "1" then
                    local v = promptInput("TV Name", "Enter TV display name:", cfg.name)
                    if v and v ~= "" then cfg.name = trunc(v, 22); saveTvCfg(cfg) end
                elseif c == "2" then
                    local scales = { 0.5, 1.0, 1.5, 2.0 }
                    local cur = 1
                    for i = 1, #scales do if scales[i] == cfg.scale then cur = i end end
                    cfg.scale = scales[(cur % #scales) + 1]
                    saveTvCfg(cfg)
                    monSide, monObj = findLargestMonitor(cfg.scale)
                elseif c == "3" then
                    cfg.fitMode = (cfg.fitMode == "fit") and "pixel" or "fit"
                    saveTvCfg(cfg)
                elseif c == "4" then
                    local v = promptInput("Search API", "Template with {q} (blank = default):", cfg.searchApi)
                    if v ~= nil then cfg.searchApi = v; saveTvCfg(cfg) end
                elseif c == "5" then
                    local v = promptInput("Video API", "Template with {id},{w},{h},{fps} (blank=default):", cfg.videoApi)
                    if v ~= nil then cfg.videoApi = v; saveTvCfg(cfg) end
                elseif c == "6" then
                    local v = promptInput("Audio Stream API", "Template with {id} (blank = default):", cfg.streamApi)
                    if v ~= nil then cfg.streamApi = v; saveTvCfg(cfg) end
                end
            elseif ev == "key" and (k == keys.escape or k == keys.backspace) then
                break
            end
        end
    end

    local function runTile(id)
        if id == "youtube" or id == "vault" or id == "demo" then
            local opts = {
                mon = monObj,
                monSide = monSide,
                cfg = cfg,
                saveCfg = function() saveTvCfg(cfg) end,
                startTab = (id == "vault" and "vault") or (id == "demo" and "watch") or "search",
                autoDemo = (id == "demo"),
            }
            YouTubeApp.run(opts)
            cfg = loadTvCfg()
            monSide, monObj = findLargestMonitor(cfg.scale or 0.5)
            speakers = findSpeakers()
            scanVaults()
        elseif id == "settings" then
            openSettings()
        elseif id == "update" then
            statusMsg = "Checking OTA updates for CaveTV..."
            redrawAll()
            local ok, changed = pcall(Updater.autoCheckAndUpdate, "cave_tv", false)
            if ok and changed then
                os.reboot()
            end
            statusMsg = "CaveTV is up to date (v" .. tostring(config.version) .. ")"
        elseif id == "shell" then
            running = false
        end
    end

    local refreshTimer, dirty = os.startTimer(20), true
    while running do
        if dirty then
            dirty = false
            redrawAll()
        end
        local ev, p1, p2, p3 = os.pullEvent()
        if ev == "timer" and p1 == refreshTimer then
            scanVaults()
            refreshTimer = os.startTimer(20)
        elseif ev == "peripheral" or ev == "peripheral_detach" then
            monSide, monObj = findLargestMonitor(cfg.scale or 0.5)
            speakers = findSpeakers()
            openAllModems()
            scanVaults()
            dirty = true
        elseif ev == "rednet_message" and p3 == VAULT_PROTO and type(p2) == "table" then
            if p2.cmd == "db_list_reply" and type(p2.songs) == "table" then
                mergeOsVaultReply(p1, p2)
                dirty = true
            end
        elseif ev == "monitor_touch" then
            for i = 1, #monHits do
                local b = monHits[i]
                if p2 >= b.x1 and p2 <= b.x2 and p3 >= b.y1 and p3 <= b.y2 then
                    selectedIdx = b.idx
                    runTile(b.id)
                    dirty = true
                    break
                end
            end
        elseif ev == "mouse_click" then
            for i = 1, #termHits do
                local b = termHits[i]
                if p2 >= b.x1 and p2 <= b.x2 and p3 >= b.y1 and p3 <= b.y2 then
                    selectedIdx = b.idx
                    runTile(b.id)
                    dirty = true
                    break
                end
            end
        elseif ev == "key" then
            if p1 == keys.left or p1 == keys.up then
                selectedIdx = selectedIdx - 1
                if selectedIdx < 1 then selectedIdx = #TILES end
                dirty = true
            elseif p1 == keys.right or p1 == keys.down then
                selectedIdx = (selectedIdx % #TILES) + 1
                dirty = true
            elseif p1 == keys.enter or p1 == keys.space then
                local t = TILES[selectedIdx]
                if t then runTile(t.id); dirty = true end
            elseif p1 == keys.q then
                running = false
            end
        elseif ev == "char" then
            local c = tostring(p1):lower()
            local num = tonumber(c)
            if num and TILES[num] then
                selectedIdx = num
                runTile(TILES[num].id)
                dirty = true
            elseif c == "r" then
                monSide, monObj = findLargestMonitor(cfg.scale or 0.5)
                speakers = findSpeakers()
                openAllModems()
                scanVaults()
                statusMsg = "Rescanned monitor, speakers & Media Vaults"
                dirty = true
            elseif c == "q" then
                running = false
            end
        end
    end

    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    print("Exited CaveTV OS. Type 'startup' to relaunch.")
end

return CaveTV

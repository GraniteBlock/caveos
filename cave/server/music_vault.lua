-- cave/server/music_vault.lua
-- CaveVault: ultra-lean standalone Media Vault (Audio .cdf + Video .cvf + YT Search).
-- Zero CaveOS dependencies (~60 KB footprint -> ~916 KB free / 1 MB PC, ~1.89 MB free / 2 MB PC).

local VAULT_PROTO = "cave_music_vault"
local VAULT_VERSION = "2.1.55"
local UPDATE_URL = "https://raw.githubusercontent.com/GraniteBlock/caveos/main/cave/server/music_vault.lua"
local SONGS_DIR = "/songs"
local INDEX_PATH = "/songs/index.tbl"
local CFG_PATH = "/songs/vault.tbl"
local DEFAULT_SEARCH_API = "https://cavemusic.onrender.com/search?q={q}"
local DEFAULT_STREAM_API = "https://cavemusic.onrender.com/stream?id={id}"
local DEFAULT_VIDEO_API = "https://cavemusic.onrender.com/video?id={id}&w={w}&h={h}&fps={fps}"
local VID_PRESETS = {
    { id = "compact", label = "Compact", vw = 72,  vh = 26, fps = 5 },
    { id = "balanced", label = "Balanced", vw = 100, vh = 36, fps = 10 },
    { id = "hd", label = "HD 7x4", vw = 143, vh = 52, fps = 10 },
}
local RATES = { 12000, 16000, 24000, 48000 }
local RATE_LABELS = { [12000] = "12k", [16000] = "16k", [24000] = "24k", [48000] = "48k" }
local RATE_DESCS = { [12000] = "12k crunchy", [16000] = "16k lo-fi", [24000] = "24k FM", [48000] = "48k full" }
local MY_ID = os.getComputerID()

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

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function urlEncode(s)
    s = tostring(s or "")
    s = s:gsub("([^%w %-%_%.%~])", function(c) return string.format("%%%02X", string.byte(c)) end)
    return (s:gsub(" ", "+"))
end

local function extractYouTubeId(url)
    local u = trim(url or "")
    local id = u:match("youtu%.be/([%w_%-]+)")
        or u:match("[?&]v=([%w_%-]+)")
        or u:match("youtube%.com/shorts/([%w_%-]+)")
        or u:match("youtube%.com/embed/([%w_%-]+)")
        or u:match("youtube%.com/live/([%w_%-]+)")
    if id and #id >= 6 and #id <= 20 then return id end
    return nil
end

local function applyTemplate(tpl, vars)
    local out = trim(tpl or "")
    for k, v in pairs(vars) do
        out = out:gsub("{" .. k .. "}", urlEncode(tostring(v)))
    end
    return out
end

local function resolveAudioUrl(rawUrl, streamApi)
    local u = trim(rawUrl or "")
    local ytId = extractYouTubeId(u)
    if not ytId then return u end
    local tpl = trim(streamApi or "")
    if tpl == "" then tpl = DEFAULT_STREAM_API end
    if tpl:find("{id}", 1, true) then return (tpl:gsub("{id}", urlEncode(ytId))) end
    return tpl .. (tpl:find("?", 1, true) and "&id=" or "") .. urlEncode(ytId)
end

local function resolveVideoUrl(rawUrl, videoApi, vw, vh, fps, ar)
    local u = trim(rawUrl or "")
    local ytId = extractYouTubeId(u)
    if not ytId then return u end
    local tpl = trim(videoApi or "")
    if tpl == "" then tpl = DEFAULT_VIDEO_API end
    local rw, rh, rf = tostring(tonumber(vw) or 72), tostring(tonumber(vh) or 26), tostring(tonumber(fps) or 5)
    local out = tpl:find("{id}", 1, true)
        and applyTemplate(tpl, { id = ytId, w = rw, h = rh, fps = rf })
        or (tpl .. (tpl:find("?", 1, true) and "&id=" or "") .. urlEncode(ytId) .. "&w=" .. rw .. "&h=" .. rh .. "&fps=" .. rf)
    if ar and not out:find("[?&]ar=", 1) then
        out = out .. (out:find("?", 1, true) and "&ar=" or "?ar=") .. tostring(tonumber(ar) or 12000)
    end
    return out
end

local function guessTitle(url, kind)
    local ytId = extractYouTubeId(url)
    if ytId then return (kind == "video" and "YT Vid " or "YT ") .. ytId end
    local u = trim(url or ""):gsub("[?#].*$", "")
    local tail = trim((u:match("([^/]+)$") or u):gsub("%.dfpwm$", ""):gsub("%.cvf$", ""):gsub("%%20", " "):gsub("[_%-]+", " "))
    return tail ~= "" and trunc(tail, 28) or (kind == "video" and "Video" or "Song")
end

local function safeId(seed)
    local s = tostring(seed or (os.epoch and os.epoch("utc")) or math.floor(os.clock() * 1000)):gsub("[^%w_%-]", "")
    if #s > 16 then s = s:sub(1, 16) end
    return s ~= "" and s or ("s" .. tostring(math.random(1000, 9999)))
end

local function ensureDir(d)
    if d ~= "" and d ~= "/" and fs and not fs.exists(d) then fs.makeDir(d) end
end

local function loadTbl(path, def)
    if not fs or not fs.exists(path) then return def end
    local fh = fs.open(path, "r")
    if not fh then return def end
    local raw = fh.readAll(); fh.close()
    local ok, t = pcall(textutils.unserialize, raw)
    return (ok and type(t) == "table") and t or def
end

local function saveTbl(path, tbl)
    ensureDir(fs.getDir(path))
    local okS, txt = pcall(textutils.serialize, tbl, { compact = true })
    if not okS or type(txt) ~= "string" then txt = textutils.serialize(tbl) end
    local fh = fs.open(path, "w")
    if not fh then return false end
    fh.write(txt); fh.close()
    return true
end

local function rateFactor(rate)
    rate = tonumber(rate) or 12000
    -- Map CVF1 header bytes/sec (1500/2000/3000/6000) to sample rate Hz
    if rate <= 1500 then return 4, 12000 end
    if rate <= 2000 then return 3, 16000 end
    if rate <= 3000 then return 2, 24000 end
    if rate <= 6000 then return 1, 48000 end
    if rate <= 12000 then return 4, 12000 end
    if rate <= 16000 then return 3, 16000 end
    if rate <= 24000 then return 2, 24000 end
    return 1, 48000
end

local function bytesPerSec(rate)
    return math.floor(6000 / rateFactor(rate))
end

local localFreeCache = 0
local function refreshFreeBytes()
    if fs and fs.getFreeSpace then
        local ok, n = pcall(fs.getFreeSpace, "/")
        if ok and tonumber(n) then localFreeCache = math.max(0, math.floor(n)) end
    end
    return localFreeCache
end
local function freeBytes() return localFreeCache end
refreshFreeBytes()

local function u16be(s, p)
    local a, b = string.byte(s, p, p + 1)
    return b and (a * 256 + b) or nil
end

local function u32be(s, p)
    local a, b, c, d = string.byte(s, p, p + 3)
    return d and (((a * 256 + b) * 256 + c) * 256 + d) or nil
end

local function parseCvfHeader(data)
    if type(data) ~= "string" or #data < 16 or data:sub(1, 4) ~= "CVF1" then return nil end
    local vw, vh = u16be(data, 5), u16be(data, 7)
    local fps, flags = string.byte(data, 9) or 10, string.byte(data, 10) or 0
    local frames, audioBps = u32be(data, 11) or 0, u16be(data, 15) or 3000
    if not vw or not vh or vw < 8 or vh < 4 or fps < 1 then return nil end
    return {
        vw = vw, vh = vh, fps = fps, flags = flags, frames = frames, audioBps = audioBps,
        hasAudio = (math.floor(flags) % 2) == 1,
        hasPalette = (math.floor(flags / 2) % 2) == 1,
        isRle = (math.floor(flags / 4) % 2) == 1,
    }
end

local function readCvfFrame(fh, hdr)
    if hdr.hasPalette then
        local pal = fh.read(48); if not pal or #pal < 48 then return nil end
    end
    local audio = ""
    if hdr.hasAudio then
        local ab = fh.read(2); if not ab or #ab < 2 then return nil end
        local alen = u16be(ab, 1) or 0
        if alen > 0 then
            audio = fh.read(alen) or ""; if #audio < alen then return nil end
        end
    end
    if hdr.isRle then
        for _ = 1, 3 do
            local lb = fh.read(2); if not lb or #lb < 2 then return nil end
            local slen = u16be(lb, 1) or 0
            if slen > 0 then
                local sk = fh.read(slen); if not sk or #sk < slen then return nil end
            end
        end
    else
        local cells = hdr.vw * hdr.vh
        local need = cells + math.ceil(cells / 2) * 2
        local body = fh.read(need); if not body or #body < need then return nil end
    end
    return audio
end

local function findSpeakers()
    local list = {}
    if not peripheral or not peripheral.find then return list end
    for _, sp in ipairs({ peripheral.find("speaker") }) do
        if type(sp) == "table" and type(sp.playAudio) == "function" then list[#list + 1] = sp end
    end
    return list
end

local function stopSpeakers(speakers)
    for i = 1, #speakers do if type(speakers[i].stop) == "function" then pcall(speakers[i].stop) end end
end

local isHost, wiredModemCount, wirelessModemCount = false, 0, 0

local function openModems()
    local n, wired, wireless = 0, 0, 0
    if not peripheral or not peripheral.getNames or not rednet then
        isHost, wiredModemCount, wirelessModemCount = false, 0, 0
        return 0, 0, 0
    end
    for _, name in ipairs(peripheral.getNames()) do
        if peripheral.getType(name) == "modem" then
            if not (rednet.isOpen and rednet.isOpen(name)) then pcall(rednet.open, name) end
            n = n + 1
            local okW, m = pcall(peripheral.wrap, name)
            local wl = false
            if okW and m and type(m.isWireless) == "function" then
                local okI, r = pcall(m.isWireless)
                if okI and r then wl = true end
            end
            if wl then wireless = wireless + 1 else wired = wired + 1 end
        end
    end
    isHost = (wireless > 0)
    wiredModemCount, wirelessModemCount = wired, wireless
    return n, wired, wireless
end

local function yieldOnce()
    os.queueEvent("vault_y"); os.pullEvent("vault_y")
end

local function fetchUrlOnce(url, binary, waitSec)
    if not http or not http.request then return nil, "HTTP disabled" end
    local okReq, retReq, errReq = pcall(http.request, { url = url, binary = (binary == true) })
    if not (okReq and retReq ~= false) then
        local ok2, ret2, err2 = pcall(http.request, url, nil, nil, (binary == true))
        if not (ok2 and ret2 ~= false) then
            return nil, trunc(tostring((ok2 and err2) or ret2 or errReq or retReq or "HTTP blocked"), 26)
        end
    end
    local t = os.startTimer(waitSec or 45)
    while true do
        local ev, a, b = os.pullEvent()
        if ev == "http_success" and a == url then return b, nil
        elseif ev == "http_failure" and a == url then return nil, tostring(b or "HTTP failed")
        elseif ev == "timer" and a == t then return nil, "Server timeout" end
    end
end

local function getSelfPath()
    if shell and shell.getRunningProgram then
        local p = shell.getRunningProgram()
        if p and p ~= "" then return "/" .. p:gsub("^/+", "") end
    end
    return "/startup.lua"
end

local function readSelfSource()
    local sp = getSelfPath()
    for _, p in ipairs({ sp, "/cave/server/music_vault.lua", "/startup.lua" }) do
        if fs.exists(p) then
            local fh = fs.open(p, "r")
            if fh then
                local raw = fh.readAll(); fh.close()
                if raw and #raw > 200 and raw:find("VAULT_PROTO", 1, true) then return raw end
            end
        end
    end
    return nil
end

local function writeSelfSource(code)
    local sp = getSelfPath()
    local tmp = sp .. ".tmp"
    if fs.exists(tmp) then fs.delete(tmp) end
    local fh = fs.open(tmp, "w"); if not fh then return false end
    fh.write(code); fh.close()
    if fs.exists(sp) then fs.delete(sp) end
    fs.move(tmp, sp)
    return true
end

local wiredPCs, stagedDisk = {}, false

local function wakeAndStageConnected()
    wiredPCs, stagedDisk = {}, false
    if not peripheral or not peripheral.getNames then return end
    local src = nil
    for _, nm in ipairs(peripheral.getNames()) do
        local t = peripheral.getType(nm)
        if t == "computer" then
            local p = peripheral.wrap(nm)
            if p then
                local okId, cid = false, nil
                if p.getID then okId, cid = pcall(p.getID) end
                if p.isOn and p.turnOn then
                    local okOn, isOn = pcall(p.isOn)
                    if okOn and not isOn then pcall(p.turnOn) end
                end
                if okId and cid and cid ~= MY_ID then wiredPCs[#wiredPCs + 1] = cid end
            end
        elseif t == "drive" then
            local d = peripheral.wrap(nm)
            if d and d.isDiskPresent and d.getMountPath then
                local okP, has = pcall(d.isDiskPresent)
                local okM, mnt = false, nil
                if okP and has then okM, mnt = pcall(d.getMountPath) end
                if okM and mnt and mnt ~= "" then
                    local mvPath, stPath = "/" .. mnt .. "/music_vault.lua", "/" .. mnt .. "/startup.lua"
                    if not src then src = readSelfSource() end
                    if src then
                        if not fs.exists(mvPath) or fs.getSize(mvPath) ~= #src then
                            local f1 = fs.open(mvPath, "w")
                            if f1 then f1.write(src); f1.close() end
                        end
                        if not fs.exists(stPath) then
                            local f2 = fs.open(stPath, "w")
                            if f2 then
                                f2.write("-- Auto-install Cave Media Vault from floppy\nlocal src = fs.exists('/disk/music_vault.lua') and '/disk/music_vault.lua' or '/" .. mnt .. "/music_vault.lua'\nif fs.exists(src) then\n    if fs.exists('/startup.lua') then fs.delete('/startup.lua') end\n    fs.copy(src, '/startup.lua')\n    print('Installed Media Vault! Rebooting...')\n    os.sleep(0.5)\n    os.reboot()\nend\n")
                                f2.close()
                            end
                        end
                        stagedDisk = true
                    end
                end
            end
        end
    end
end

local function pushUpdateToRow(code)
    if not code or #code < 200 then return false end
    openModems()
    if not rednet or not rednet.isOpen or not rednet.isOpen() then return false end
    pcall(rednet.broadcast, { cmd = "vault_update", ver = VAULT_VERSION, code = code }, VAULT_PROTO)
    return true
end

local function nowTs()
    return (os.epoch and os.epoch("utc")) or math.floor(os.clock() * 1000)
end

local function isValidVidQuality(q)
    for i = 1, #VID_PRESETS do if VID_PRESETS[i].id == q then return true end end
    return false
end

ensureDir(SONGS_DIR)
local cfg = loadTbl(CFG_PATH, {})
if type(cfg.name) ~= "string" or trim(cfg.name) == "" then cfg.name = "Vault-" .. tostring(MY_ID) end
cfg.rate = select(2, rateFactor(cfg.rate or 12000))
cfg.volume = clamp(tonumber(cfg.volume) or 1.0, 0.0, 3.0)
cfg.vidQuality = isValidVidQuality(cfg.vidQuality) and cfg.vidQuality or "compact"
cfg.cfgTs = tonumber(cfg.cfgTs) or 0
cfg.streamApi = type(cfg.streamApi) == "string" and cfg.streamApi or DEFAULT_STREAM_API
cfg.searchApi = type(cfg.searchApi) == "string" and cfg.searchApi or DEFAULT_SEARCH_API
cfg.videoApi = type(cfg.videoApi) == "string" and cfg.videoApi or DEFAULT_VIDEO_API
saveTbl(CFG_PATH, cfg)

local index = loadTbl(INDEX_PATH, {})

local function getVidPreset()
    for i = 1, #VID_PRESETS do if VID_PRESETS[i].id == cfg.vidQuality then return VID_PRESETS[i] end end
    return VID_PRESETS[1]
end

local function fitVideoDims(reqW, reqH, reqFps)
    local p = getVidPreset()
    local rw, rh, rf = tonumber(reqW), tonumber(reqH), tonumber(reqFps)
    local vw = (rw and rw >= 16) and math.min(math.floor(rw), p.vw) or p.vw
    local vh = (rh and rh >= 10) and math.min(math.floor(rh), p.vh) or p.vh
    local fps = (rf and rf >= 1) and math.min(math.floor(rf), p.fps) or p.fps
    return clamp(vw, 16, 164), clamp(vh, 10, 81), clamp(fps, 1, 20)
end

local function sweepOrphans()
    if not fs or not fs.list then return 0 end
    local keep = { ["index.tbl"] = true, ["vault.tbl"] = true }
    for _, s in pairs(index) do
        if type(s) == "table" and type(s.file) == "string" then
            keep[s.file:match("([^/]+)$") or ""] = true
        end
    end
    local swept = 0
    for _, name in ipairs(fs.list(SONGS_DIR)) do
        if not keep[name] and (name:match("%.tmp$") or name:match("%.cdf$") or name:match("%.cvf$")) then
            local okD = pcall(fs.delete, SONGS_DIR .. "/" .. name)
            if okD then swept = swept + 1 end
        end
    end
    return swept
end
sweepOrphans()

local peers, nextHop, seenMsgs, seenOrder, msgSeq = {}, {}, {}, {}, 0

local function nextMsgId()
    msgSeq = msgSeq + 1
    return tostring(MY_ID) .. "_" .. tostring(msgSeq) .. "_" .. tostring(math.floor(os.clock() * 1000))
end

local function markSeen(id)
    if not id then return false end
    if seenMsgs[id] then return true end
    seenMsgs[id] = true; seenOrder[#seenOrder + 1] = id
    if #seenOrder > 250 then
        local old = table.remove(seenOrder, 1); if old then seenMsgs[old] = nil end
    end
    return false
end

local function sendToVault(destID, payload)
    if not rednet or not rednet.isOpen or not rednet.isOpen() then return end
    payload.destID = destID
    payload.srcID = payload.srcID or MY_ID
    payload.msgId = payload.msgId or nextMsgId()
    payload.hops = payload.hops or 0
    payload.maxHops = payload.maxHops or 32
    markSeen(payload.msgId)
    pcall(rednet.send, nextHop[destID] or destID, payload, VAULT_PROTO)
end

local function relayBroadcast(payload)
    if not rednet or not rednet.isOpen or not rednet.isOpen() then return end
    local hops, maxHops = tonumber(payload.hops) or 0, tonumber(payload.maxHops) or 32
    if hops >= maxHops then return end
    payload.hops = hops + 1
    pcall(rednet.broadcast, payload, VAULT_PROTO)
end

local localSongsCache, localSongsDirty = {}, true

local function listLocalSongs()
    if not localSongsDirty then return localSongsCache end
    local out = {}
    for id, s in pairs(index) do
        if type(s) == "table" and s.file and fs.exists(s.file) then
            if s.kind ~= "video" then s.kind = "audio" end
            out[#out + 1] = s
        else
            index[id] = nil
        end
    end
    table.sort(out, function(a, b) return tostring(a.title or "") < tostring(b.title or "") end)
    localSongsCache, localSongsDirty = out, false
    return out
end

local function saveSongList()
    localSongsDirty = true
    saveTbl(INDEX_PATH, index)
    refreshFreeBytes()
end

local function buildListPayload()
    local songs, summary = listLocalSongs(), {}
    for i = 1, #songs do
        local s = songs[i]
        summary[i] = { id = s.id, kind = s.kind or "audio", title = s.title, rate = s.rate, factor = s.factor, size = s.size, duration = s.duration, vw = s.vw, vh = s.vh, fps = s.fps, sourceUrl = s.sourceUrl, ytId = s.ytId }
    end
    return { cmd = "vault_list", vaultID = MY_ID, srcID = MY_ID, msgId = nextMsgId(), hops = 0, maxHops = 32, name = cfg.name, ver = VAULT_VERSION, isHost = isHost, rate = cfg.rate, vidQuality = cfg.vidQuality, cfgTs = cfg.cfgTs or 0, free = freeBytes(), songs = summary }
end

local function broadcastList()
    if rednet and rednet.isOpen and rednet.isOpen() then
        local p = buildListPayload(); markSeen(p.msgId); pcall(rednet.broadcast, p, VAULT_PROTO)
    end
end

local function broadcastCfgSync()
    openModems()
    if rednet and rednet.isOpen and rednet.isOpen() then
        local p = { cmd = "vault_cfg", srcID = MY_ID, msgId = nextMsgId(), hops = 0, maxHops = 32, rate = cfg.rate, vidQuality = cfg.vidQuality, cfgTs = cfg.cfgTs or 0 }
        markSeen(p.msgId); pcall(rednet.broadcast, p, VAULT_PROTO)
    end
end

local function scanCluster()
    openModems()
    if rednet and rednet.isOpen and rednet.isOpen() then
        local p = { cmd = "list", from = MY_ID, srcID = MY_ID, msgId = nextMsgId(), hops = 0, maxHops = 32 }
        markSeen(p.msgId); pcall(rednet.broadcast, p, VAULT_PROTO)
    end
end

local function getClusterSongs()
    local all, totalFree, vaultCount = {}, freeBytes(), 1
    local peerIDs = { MY_ID }
    local hostIDs = isHost and { MY_ID } or {}
    for _, s in ipairs(listLocalSongs()) do
        all[#all + 1] = { id = s.id, kind = s.kind or "audio", title = s.title, rate = s.rate, factor = s.factor, size = s.size, duration = s.duration, vw = s.vw, vh = s.vh, fps = s.fps, sourceUrl = s.sourceUrl, ytId = s.ytId, file = s.file, vaultID = MY_ID, vaultName = cfg.name, isLocal = true }
    end
    local now = os.clock()
    for pid, info in pairs(peers) do
        if pid ~= MY_ID and type(info) == "table" and (now - (info.seen or 0)) < 300 then
            vaultCount = vaultCount + 1
            peerIDs[#peerIDs + 1] = pid
            if info.isHost then hostIDs[#hostIDs + 1] = pid end
            totalFree = totalFree + (tonumber(info.free) or 0)
            for _, s in ipairs(info.songs or {}) do
                if type(s) == "table" and s.id then
                    all[#all + 1] = { id = s.id, kind = (s.kind == "video") and "video" or "audio", title = s.title or s.id, rate = s.rate or 12000, factor = s.factor or 4, size = s.size or 0, duration = s.duration or 0, vw = s.vw, vh = s.vh, fps = s.fps, sourceUrl = s.sourceUrl, ytId = s.ytId, vaultID = pid, vaultName = info.name or ("Vault-" .. pid), isLocal = false }
                end
            end
        end
    end
    table.sort(peerIDs)
    table.sort(hostIDs)
    table.sort(all, function(a, b)
        local ta, tb = tostring(a.title or ""):lower(), tostring(b.title or ""):lower()
        if ta ~= tb then return ta < tb end
        return (a.vaultID or 0) < (b.vaultID or 0)
    end)
    return all, vaultCount, totalFree, peerIDs, hostIDs
end

local function pickPrimaryHostID()
    local best = isHost and MY_ID or nil
    local now = os.clock()
    for pid, info in pairs(peers) do
        if pid ~= MY_ID and type(info) == "table" and info.isHost and (now - (info.seen or 0)) < 300 then
            if not best or pid < best then best = pid end
        end
    end
    return best
end

local function pickBestVaultForSave()
    local bestID, bestFree, now = MY_ID, freeBytes(), os.clock()
    for pid, info in pairs(peers) do
        if pid ~= MY_ID and type(info) == "table" and (now - (info.seen or 0)) < 300 then
            local pf = tonumber(info.free) or 0
            if pf > bestFree or (pf == bestFree and pid < bestID) then bestFree, bestID = pf, pid end
        end
    end
    return bestID, bestFree
end

local function searchYouTube(query)
    local q = trim(query or "")
    if q == "" then return nil, "Empty query" end
    if not textutils or not textutils.unserializeJSON then return nil, "No JSON" end
    local tpl = trim(cfg.searchApi or "")
    if tpl == "" then tpl = DEFAULT_SEARCH_API end
    local url = tpl:find("{q}", 1, true) and tpl:gsub("{q}", urlEncode(q)) or (tpl .. (tpl:find("?", 1, true) and "&q=" or "?q=") .. urlEncode(q))
    local h, err = fetchUrlOnce(url, false, 20)
    if not h then return nil, trunc(tostring(err or "Search failed"), 26) end
    local okR, raw = pcall(h.readAll); pcall(h.close)
    local okJ, data = false, nil
    if okR and type(raw) == "string" then okJ, data = pcall(textutils.unserializeJSON, raw) end
    if not okJ or type(data) ~= "table" then return nil, "Bad JSON" end
    local items = (#data > 0) and data or (data.results or data.videos or data.songs or data.items or data.tracks or {})
    local out = {}
    for _, it in ipairs(items) do
        if type(it) == "table" then
            local vidId = trim(it.id or it.videoId or "")
            local ytUrl = trim(it.youtubeUrl or "")
            if ytUrl == "" and vidId ~= "" then ytUrl = "https://youtu.be/" .. vidId end
            if ytUrl == "" then ytUrl = trim(it.url or it.streamUrl or "") end
            local title = trim(it.title or it.name or "")
            if title ~= "" and ytUrl ~= "" then
                out[#out + 1] = { id = vidId, title = trunc(title, 34), author = trunc(trim(it.artist or it.channel or it.author or ""), 20), url = ytUrl, duration = tonumber(it.duration or it.lengthSeconds) }
            end
        end
    end
    return out, nil
end

local incomingStores, pendingStoreAcks = {}, {}

-- Shared /prepare + /chunk or direct stream downloader
local function downloadHttpMedia(prepBaseUrl, chunkQueryFn, directUrl, ytId, onStatus, onChunk)
    local chunkMode, handle = nil, nil
    if ytId and prepBaseUrl then
        local t0, retries = os.clock(), 0
        while true do
            if onStatus and retries == 0 and t0 == os.clock() then onStatus("Preparing on cloud...", 2) end
            local hPrep, pErr = fetchUrlOnce(prepBaseUrl, false, 40)
            if not hPrep then
                local low = tostring(pErr or ""):lower()
                if low:find("not found", 1, true) or low:find("404", 1, true) then break
                elseif retries < 2 then retries = retries + 1; sleep(2.0)
                else return false, trunc(tostring(pErr or "HTTP fail"), 26) end
            else
                local okR, rawPrep = pcall(hPrep.readAll); pcall(hPrep.close)
                local okJ, parsed = false, nil
                if okR and type(rawPrep) == "string" and textutils and textutils.unserializeJSON then
                    okJ, parsed = pcall(textutils.unserializeJSON, rawPrep)
                end
                if not okJ or type(parsed) ~= "table" then break end
                if parsed.status == "ready" then
                    chunkMode = {
                        size = tonumber(parsed.size) or 0,
                        chunkSize = math.max(16384, math.min(262144, tonumber(parsed.chunkSize) or 65536)),
                        sampleRate = tonumber(parsed.sampleRate) or tonumber(parsed.ar),
                    }
                    if onStatus then onStatus("Cloud ready! Downloading...", 50) end
                    break
                elseif parsed.status == "error" then
                    return false, trunc(tostring(parsed.error or "Server error"), 26)
                else
                    local el = math.floor(os.clock() - t0)
                    local sPct = tonumber(parsed.pct) or 0
                    local sDet = tostring(parsed.detail or parsed.stage or "Preparing")
                    if onStatus then onStatus(string.format("%s (%ds)", trunc(sDet, 24), el), math.floor(sPct * 0.5)) end
                    if el > 180 then return false, "Convert timeout" end
                    retries = 0; sleep(2.0)
                end
            end
        end
    end

    if chunkMode then
        local cSize, totalSize = chunkMode.chunkSize, chunkMode.size
        local MAX_INFLIGHT = (totalSize > 0) and 4 or 1
        local nextReqOff, nextFlushOff, bytesDone = 0, 0, 0
        local inFlight, inFlightN, readyBuf, retryQ = {}, 0, {}, {}
        local hitEof, lastEnd = false, 0

        local function startAsyncChunk(off, sz, tries)
            local url = chunkQueryFn(off, sz)
            local okReq, retReq = pcall(http.request, { url = url, binary = true })
            if not (okReq and retReq ~= false) then
                local ok2, ret2 = pcall(http.request, url, nil, nil, true)
                if not (ok2 and ret2 ~= false) then return false end
            end
            inFlight[url] = { offset = off, size = sz, retries = tries or 0, startedAt = os.clock() }
            inFlightN = inFlightN + 1
            return true
        end

        local function pumpRequests()
            while inFlightN < MAX_INFLIGHT do
                if #retryQ > 0 then
                    local r = table.remove(retryQ, 1)
                    if not startAsyncChunk(r.offset, r.size, r.retries) then
                        return false, "HTTP blocked"
                    end
                elseif not hitEof and (totalSize <= 0 or nextReqOff < totalSize) then
                    local sz = (totalSize > 0) and math.min(cSize, totalSize - nextReqOff) or cSize
                    if not startAsyncChunk(nextReqOff, sz, 0) then
                        return false, "HTTP blocked"
                    end
                    nextReqOff = nextReqOff + sz
                else
                    break
                end
            end
            return true, nil
        end

        local okP, errP = pumpRequests()
        if not okP then return false, errP end
        local watchTimer = os.startTimer(2.0)

        while true do
            if totalSize > 0 and nextFlushOff >= totalSize then return true, nil end
            if hitEof and inFlightN == 0 and #retryQ == 0 and readyBuf[nextFlushOff] == nil then
                return (nextFlushOff >= lastEnd), (nextFlushOff >= lastEnd) and nil or "Incomplete download"
            end
            if onStatus then
                local dlPct = (totalSize > 0) and math.min(100, math.floor(bytesDone * 100 / totalSize)) or 0
                local lbl = totalSize > 0
                    and string.format("DL %d%% (%d/%dKB) x%d", dlPct, math.floor(bytesDone / 1024), math.floor(totalSize / 1024), math.max(1, inFlightN))
                    or string.format("DL %dKB", math.floor(bytesDone / 1024))
                onStatus(lbl, 50 + math.floor(dlPct * 0.5))
            end

            local ev, a, b, c = os.pullEvent()
            if ev == "http_success" and inFlight[a] then
                local meta = inFlight[a]; inFlight[a] = nil; inFlightN = inFlightN - 1
                local xDone, xTotal = nil, nil
                if type(b.getResponseHeaders) == "function" then
                    local okH, hdrs = pcall(b.getResponseHeaders)
                    if okH and type(hdrs) == "table" then
                        for k, v in pairs(hdrs) do
                            local lk = tostring(k):lower()
                            if lk == "x-done" then xDone = tostring(v)
                            elseif lk == "x-total-size" then xTotal = tonumber(v) end
                        end
                    end
                end
                if xTotal and xTotal > 0 then totalSize = xTotal end
                local isDone = (xDone == nil) or (xDone == "1") or (xDone:lower() == "true")
                local okR, data = pcall(b.readAll); pcall(b.close)
                if not okR or not data or #data == 0 then
                    if isDone then
                        hitEof = true
                        if meta.offset > lastEnd then lastEnd = meta.offset end
                    elseif meta.retries < 3 then
                        retryQ[#retryQ + 1] = { offset = meta.offset, size = meta.size, retries = meta.retries + 1 }
                    else
                        return false, "Empty chunk"
                    end
                else
                    readyBuf[meta.offset] = data
                    bytesDone = bytesDone + #data
                    if meta.offset + #data > lastEnd then lastEnd = meta.offset + #data end
                    if isDone and #data < meta.size then hitEof = true end
                    while readyBuf[nextFlushOff] ~= nil do
                        local piece = readyBuf[nextFlushOff]
                        readyBuf[nextFlushOff] = nil
                        nextFlushOff = nextFlushOff + #piece
                        local okW, errW = onChunk(piece, chunkMode.sampleRate)
                        if not okW then return false, errW or "Write error" end
                    end
                end
                local okNext, errNext = pumpRequests()
                if not okNext then return false, errNext end
            elseif ev == "http_failure" and inFlight[a] then
                if type(c) == "table" and c.close then pcall(c.close) end
                local meta = inFlight[a]; inFlight[a] = nil; inFlightN = inFlightN - 1
                if meta.retries < 3 then
                    retryQ[#retryQ + 1] = { offset = meta.offset, size = meta.size, retries = meta.retries + 1 }
                    local okNext, errNext = pumpRequests()
                    if not okNext then return false, errNext end
                else
                    return false, trunc(tostring(b or "Chunk fail"), 24)
                end
            elseif ev == "rednet_message" and c == VAULT_PROTO and type(b) == "table" and b.cmd == "vault_store_ack" and b.txId then
                pendingStoreAcks[b.txId] = b
            elseif ev == "timer" and a == watchTimer then
                local nowC = os.clock()
                for u, meta in pairs(inFlight) do
                    if (nowC - meta.startedAt) > 40 then
                        inFlight[u] = nil; inFlightN = inFlightN - 1
                        if meta.retries < 3 then
                            retryQ[#retryQ + 1] = { offset = meta.offset, size = meta.size, retries = meta.retries + 1 }
                        else
                            return false, "Chunk timeout"
                        end
                    end
                end
                local okNext, errNext = pumpRequests()
                if not okNext then return false, errNext end
                watchTimer = os.startTimer(2.0)
            end
        end
    end

    if onStatus then onStatus("Downloading stream...") end
    local hStream, sErr = fetchUrlOnce(directUrl, true, 125)
    if not hStream then return false, trunc(tostring(sErr or "HTTP failed"), 26) end
    handle = hStream
    local lastYield = os.clock()
    while true do
        local okR, chunk = pcall(handle.read, 16384)
        if not okR or not chunk or #chunk == 0 then break end
        local okW, errW = onChunk(chunk)
        if not okW then pcall(handle.close); return false, errW or "Write error" end
        if os.clock() - lastYield > 1.2 then yieldOnce(); lastYield = os.clock() end
    end
    pcall(handle.close)
    return true, nil
end

local function waitStoreAck(txId, timeoutSec)
    if pendingStoreAcks[txId] then
        local r = pendingStoreAcks[txId]; pendingStoreAcks[txId] = nil; return r
    end
    local tm = os.startTimer(timeoutSec or 8.0)
    while true do
        local ev, p1, p2, p3 = os.pullEvent()
        if ev == "rednet_message" and p3 == VAULT_PROTO and type(p2) == "table" then
            if p2.cmd == "vault_store_ack" and p2.txId == txId then
                pendingStoreAcks[txId] = nil; return p2
            elseif p2.cmd == "vault_store_ack" and p2.txId then
                pendingStoreAcks[p2.txId] = p2
            elseif p2.cmd == "vault_list" and p2.vaultID and p2.vaultID ~= MY_ID then
                p2.seen = os.clock(); peers[p2.vaultID] = p2; if p2.msgId then relayBroadcast(p2) end
            end
        elseif ev == "timer" and p1 == tm then
            return { ok = false, error = "Node write timeout" }
        end
    end
end

local function openMediaWriter(destID, id, kind, ext)
    local outPath, tmpPath = SONGS_DIR .. "/" .. id .. "." .. ext, SONGS_DIR .. "/" .. id .. "." .. ext .. ".tmp"
    if not destID or destID == MY_ID then
        if fs.exists(tmpPath) then fs.delete(tmpPath) end
        local fh = fs.open(tmpPath, "wb")
        if not fh then return nil, "Disk full (" .. refreshFreeBytes() .. "B)" end
        return {
            isRemote = false,
            write = function(bytes)
                if refreshFreeBytes() < #bytes + 2048 then return false, "Disk full" end
                if not pcall(fh.write, bytes) then return false, "Disk full" end
                return true
            end,
            abort = function()
                pcall(fh.close)
                if fs.exists(tmpPath) then fs.delete(tmpPath) end
                refreshFreeBytes()
            end,
            commit = function(entry)
                pcall(fh.close)
                if fs.exists(outPath) then fs.delete(outPath) end
                fs.move(tmpPath, outPath)
                entry.file = outPath
                entry.vaultID = MY_ID
                index[id] = entry; saveSongList(); broadcastList()
                return true, entry, freeBytes()
            end,
        }
    end
    local txId = MY_ID .. "_" .. math.random(100000, 999999) .. "_" .. math.floor(os.clock() * 1000)
    pendingStoreAcks[txId] = nil
    sendToVault(destID, { cmd = "vault_store_begin", txId = txId, id = id, kind = kind, ext = ext, originHostID = MY_ID })
    local ack = waitStoreAck(txId, 5.0)
    if not ack or not ack.ok then
        return nil, (ack and ack.error) or ("Node #" .. tostring(destID) .. " busy")
    end
    local buf, seq, sentCount, STORE_CHUNK = "", 0, 0, 32768
    local function sendBuf(force)
        while #buf >= STORE_CHUNK or (force and #buf > 0) do
            if pendingStoreAcks[txId] and pendingStoreAcks[txId].ok == false then
                local e = pendingStoreAcks[txId].error or "Node disk full"
                pendingStoreAcks[txId] = nil
                return false, e
            end
            local take = math.min(#buf, STORE_CHUNK)
            local piece = buf:sub(1, take)
            buf = buf:sub(take + 1)
            seq = seq + 1; sentCount = sentCount + 1
            sendToVault(destID, { cmd = "vault_store_chunk", txId = txId, seq = seq, data = piece })
            if sentCount % 4 == 0 then yieldOnce() end
        end
        return true
    end
    return {
        isRemote = true,
        write = function(bytes)
            buf = buf .. bytes
            return sendBuf(false)
        end,
        abort = function()
            pendingStoreAcks[txId] = nil
            sendToVault(destID, { cmd = "vault_store_abort", txId = txId })
        end,
        commit = function(entry)
            local okF, errF = sendBuf(true)
            if not okF then
                sendToVault(destID, { cmd = "vault_store_abort", txId = txId })
                return false, errF
            end
            entry.file = outPath
            entry.vaultID = destID
            sendToVault(destID, { cmd = "vault_store_end", txId = txId, id = id, entry = entry })
            local endAck = waitStoreAck(txId, 12.0)
            if not endAck or not endAck.ok then
                return false, (endAck and endAck.error) or "Node commit failed"
            end
            if peers[destID] and endAck.free then peers[destID].free = endAck.free end
            return true, entry, endAck.free
        end,
    }
end

local function convertAndSaveAudio(rawUrl, title, targetRate, onStatus, destID)
    local okMod, dfpwm = pcall(require, "cc.audio.dfpwm")
    if not okMod or not dfpwm.make_decoder or not dfpwm.make_encoder then return false, "Missing cc.audio.dfpwm" end
    local playUrl = resolveAudioUrl(rawUrl, cfg.streamApi)
    if not playUrl or not playUrl:match("^https?://.+") then return false, "Bad URL" end

    local factor, normRate = rateFactor(targetRate or cfg.rate)
    local ytId = extractYouTubeId(rawUrl)
    local id = safeId(ytId or math.random(10000, 99999))
    if index[id] then id = safeId(id .. math.random(10, 99)) end
    local writer, wErr = openMediaWriter(destID, id, "audio", "cdf")
    if not writer then return false, wErr or "Disk full" end

    local decoder, encoder = dfpwm.make_decoder(), dfpwm.make_encoder()
    local carry, carryN, downBuf, downN, totalOut = {}, 0, {}, 0, 0
    local apiBase = trim(cfg.streamApi or ""):match("^(https?://[^/]+)")
    local prepUrl = (ytId and apiBase) and (apiBase .. "/prepare?id=" .. urlEncode(ytId) .. "&ar=" .. normRate) or nil

    local okDl, dlErr = downloadHttpMedia(prepUrl,
        function(off, cSz) return apiBase .. "/chunk?id=" .. urlEncode(ytId) .. "&ar=" .. normRate .. "&offset=" .. off .. "&size=" .. cSz end,
        playUrl, ytId, onStatus,
        function(chunk, serverRate)
            if factor == 1 or (serverRate and tonumber(serverRate) == normRate) then
                local okW, errW = writer.write(chunk)
                if not okW then return false, errW or "Write failed" end
                totalOut = totalOut + #chunk; return true
            end
            local okD, pcm = pcall(decoder, chunk)
            if not okD or type(pcm) ~= "table" then return false, "Bad DFPWM" end
            for i = 1, #pcm do
                carryN = carryN + 1; carry[carryN] = pcm[i]
                if carryN == factor then
                    local sum = 0; for k = 1, factor do sum = sum + carry[k] end
                    local avg = clamp(math.floor(sum / factor + 0.5), -128, 127)
                    downN = downN + 1; downBuf[downN] = avg; carryN = 0
                end
            end
            local flushN = math.floor(downN / 8) * 8
            if flushN > 0 then
                local rem, nextBuf = downN - flushN, {}
                for i = 1, rem do nextBuf[i] = downBuf[flushN + i] end
                for i = flushN + 1, downN do downBuf[i] = nil end
                local encoded = encoder(downBuf)
                if encoded and #encoded > 0 then
                    local okW, errW = writer.write(encoded)
                    if not okW then return false, errW or "Write failed" end
                    totalOut = totalOut + #encoded
                end
                downBuf, downN = nextBuf, rem
            end
            return true
        end)

    if not okDl or totalOut == 0 then
        writer.abort()
        return false, dlErr or "Empty stream"
    end

    local entry = {
        id = id, kind = "audio",
        title = trunc(trim(title) ~= "" and trim(title) or guessTitle(rawUrl, "audio"), 28),
        rate = normRate, factor = factor, size = totalOut,
        duration = math.floor(totalOut / bytesPerSec(normRate)),
        sourceUrl = trim(rawUrl or ""), ytId = ytId,
    }
    local okC, resC, destFree = writer.commit(entry)
    if not okC then return false, tostring(resC or "Commit failed") end
    return true, resC, destFree
end

local function convertAndSaveVideo(rawUrl, title, vw, vh, fps, onStatus, destID)
    vw, vh, fps = fitVideoDims(vw, vh, fps)
    local _, ar = rateFactor(cfg.rate)
    local vidUrl = resolveVideoUrl(rawUrl, cfg.videoApi, vw, vh, fps, ar)
    if not vidUrl or not vidUrl:match("^https?://.+") then return false, "Bad video URL" end

    local ytId = extractYouTubeId(rawUrl)
    local id = safeId("v_" .. (ytId or math.random(10000, 99999)))
    if index[id] then id = safeId(id .. math.random(10, 99)) end
    local writer, wErr = openMediaWriter(destID, id, "video", "cvf")
    if not writer then return false, wErr or "Disk full" end

    local totalOut, headerCheck = 0, ""
    local apiBase = trim(cfg.videoApi or ""):match("^(https?://[^/]+)")
    local prepUrl = (ytId and apiBase) and (apiBase .. "/video/prepare?id=" .. urlEncode(ytId) .. "&w=" .. vw .. "&h=" .. vh .. "&fps=" .. fps .. "&ar=" .. ar) or nil

    local okDl, dlErr = downloadHttpMedia(prepUrl,
        function(off, cSz) return apiBase .. "/video/chunk?id=" .. urlEncode(ytId) .. "&offset=" .. off .. "&size=" .. cSz .. "&w=" .. vw .. "&h=" .. vh .. "&fps=" .. fps .. "&ar=" .. ar end,
        vidUrl, ytId, onStatus,
        function(piece)
            if #headerCheck < 16 then
                headerCheck = headerCheck .. piece:sub(1, 16 - #headerCheck)
                if #headerCheck >= 4 and headerCheck:sub(1, 4) ~= "CVF1" then return false, "Not CVF1 video" end
            end
            local okW, errW = writer.write(piece)
            if not okW then return false, errW or "Write failed" end
            totalOut = totalOut + #piece; return true
        end)

    local hdr = parseCvfHeader(headerCheck)
    if not okDl or not hdr or totalOut < 32 then
        writer.abort()
        return false, dlErr or "Bad/empty CVF1 video"
    end

    local audFac, audHz = rateFactor(hdr.audioBps)
    local entry = {
        id = id, kind = "video",
        title = trunc(trim(title) ~= "" and trim(title) or guessTitle(rawUrl, "video"), 28),
        rate = audHz, factor = audFac, size = totalOut,
        duration = (hdr.frames > 0 and hdr.fps > 0) and math.floor(hdr.frames / hdr.fps) or 0,
        vw = hdr.vw, vh = hdr.vh, fps = hdr.fps,
        sourceUrl = trim(rawUrl or ""), ytId = ytId,
    }
    local okC, resC, destFree = writer.commit(entry)
    if not okC then return false, tostring(resC or "Commit failed") end
    return true, resC, destFree
end

-- ============================================================
-- Playback Engine (Local Audio or .cvf Audio Track / Row Stream)
-- ============================================================

local speakers = findSpeakers()
openModems()
local playState = { song = nil, fh = nil, memData = nil, memPos = 1, decoder = nil, factor = 4, cvfHdr = nil, pending = nil, waiting = false, playing = false }

local function stopLocal()
    if playState.fh then pcall(playState.fh.close); playState.fh = nil end
    stopSpeakers(speakers)
    playState.song, playState.memData, playState.memPos, playState.decoder, playState.cvfHdr, playState.pending, playState.waiting, playState.playing = nil, nil, 1, nil, nil, nil, false, false
end

local function readNextBytes(n)
    if playState.cvfHdr and playState.fh then
        while true do
            local aud = readCvfFrame(playState.fh, playState.cvfHdr)
            if aud == nil then return nil end
            if #aud > 0 then return aud end
        end
    elseif playState.fh then return playState.fh.read(n)
    elseif playState.memData then
        if playState.memPos > #playState.memData then return nil end
        local chunk = playState.memData:sub(playState.memPos, playState.memPos + n - 1)
        playState.memPos = playState.memPos + #chunk; return chunk
    end
end

local function pumpLocalOne()
    if not playState.playing then return end
    if #speakers == 0 then speakers = findSpeakers(); if #speakers == 0 then stopLocal(); return "No speaker" end end
    if playState.pending then
        local ok, acc = pcall(speakers[1].playAudio, playState.pending, cfg.volume)
        if not ok then speakers = findSpeakers(); if #speakers == 0 then stopLocal(); return "Speaker err" end; return end
        if not acc then playState.waiting = true; return end
        for i = 2, #speakers do pcall(speakers[i].playAudio, playState.pending, cfg.volume) end
        playState.pending, playState.waiting = nil, false
    end
    local factor = playState.factor
    local chunk = readNextBytes(math.max(512, math.floor(2048 / factor)))
    if not chunk or #chunk == 0 then stopLocal(); return "Finished" end
    local pcm = playState.decoder(chunk)
    if not pcm or #pcm == 0 then stopLocal(); return "Bad audio" end
    local outBuf = pcm
    if factor > 1 then
        outBuf = {}; local j = 0
        for i = 1, #pcm do local s = pcm[i]; for _ = 1, factor do j = j + 1; outBuf[j] = s end end
    end
    playState.pending = outBuf
    local ok, acc = pcall(speakers[1].playAudio, outBuf, cfg.volume)
    if ok and acc then
        for i = 2, #speakers do pcall(speakers[i].playAudio, outBuf, cfg.volume) end
        playState.pending, playState.waiting = nil, false
    else
        playState.waiting = true
    end
end

local function pumpLocal()
    for _ = 1, 10 do
        if not playState.playing or playState.waiting then break end
        local msg = pumpLocalOne(); if msg then return msg end
    end
end

local function startLocalSong(song)
    stopLocal()
    if not song or not song.file or not fs.exists(song.file) then return "File missing" end
    speakers = findSpeakers(); if #speakers == 0 then return "Attach a speaker!" end
    local okMod, dfpwm = pcall(require, "cc.audio.dfpwm")
    if not okMod or not dfpwm.make_decoder then return "Missing dfpwm" end
    local fh = fs.open(song.file, "rb"); if not fh then return "Read error" end
    if song.kind == "video" then
        local hdr = parseCvfHeader(fh.read(16))
        if not hdr or not hdr.hasAudio then pcall(fh.close); return "No audio (watch on CaveTV)" end
        playState.cvfHdr = hdr; playState.factor = select(1, rateFactor(hdr.audioBps or 48000))
    else
        playState.factor = select(1, rateFactor(song.rate or 12000))
    end
    playState.song, playState.fh, playState.decoder, playState.playing = song, fh, dfpwm.make_decoder(), true
    pumpLocal()
    return (song.kind == "video" and "Audio: " or "Playing: ") .. trunc(song.title, 18)
end

local function startMemorySong(songMeta, rawData)
    stopLocal()
    if not rawData or #rawData == 0 then return "Empty item" end
    if songMeta.kind == "video" then return "Watch video on CaveTV!" end
    speakers = findSpeakers(); if #speakers == 0 then return "Attach a speaker!" end
    local okMod, dfpwm = pcall(require, "cc.audio.dfpwm")
    if not okMod or not dfpwm.make_decoder then return "Missing dfpwm" end
    playState.song, playState.memData, playState.memPos, playState.decoder, playState.factor, playState.playing = songMeta, rawData, 1, dfpwm.make_decoder(), select(1, rateFactor(songMeta.rate or 12000)), true
    pumpLocal()
    return "Playing (row): " .. trunc(songMeta.title, 14)
end

local function findDuplicateInRow(rawUrl, kind)
    local u, ytId, k = trim(rawUrl or ""), extractYouTubeId(rawUrl), (kind == "video") and "video" or "audio"
    for _, s in ipairs(getClusterSongs()) do
        if ((s.kind == "video") and "video" or "audio") == k and ((ytId and s.ytId == ytId) or (u ~= "" and s.sourceUrl == u)) then return s end
    end
end

local function findPeerOwningSong(id)
    local now = os.clock()
    for pid, info in pairs(peers) do
        if pid ~= MY_ID and type(info) == "table" and (now - (info.seen or 0)) < 300 then
            for _, s in ipairs(info.songs or {}) do if tostring(s.id) == tostring(id) then return pid end end
        end
    end
end

local function sendSongChunks(targetID, id, finalTarget)
    local s = index[id]
    if not s or not s.file or not fs.exists(s.file) then
        sendToVault(targetID, { cmd = "vault_error", id = id, error = "Media not found", finalTarget = finalTarget }); return
    end
    local fh = fs.open(s.file, "rb")
    if not fh then sendToVault(targetID, { cmd = "vault_error", id = id, error = "Read failed", finalTarget = finalTarget }); return end
    local data = fh.readAll() or ""; fh.close()
    local CHUNK = 32768
    local total = math.max(1, math.ceil(#data / CHUNK))
    for seq = 1, total do
        local p0 = (seq - 1) * CHUNK + 1
        sendToVault(targetID, { cmd = "vault_chunk", vaultID = MY_ID, id = s.id, kind = s.kind or "audio", title = s.title, rate = s.rate, factor = s.factor, vw = s.vw, vh = s.vh, fps = s.fps, seq = seq, total = total, data = data:sub(p0, p0 + CHUNK - 1), finalTarget = finalTarget })
        if seq % 6 == 0 then yieldOnce() end
    end
end

local function fetchAndPlayRemote(song, onStatus)
    if song.kind == "video" then return "Watch videos from CaveTV!" end
    openModems(); if not rednet or not rednet.isOpen or not rednet.isOpen() then return "No modem" end
    if onStatus then onStatus("Loading from #" .. song.vaultID .. "...") end
    sendToVault(song.vaultID, { cmd = "get", id = song.id, originID = MY_ID })
    local pieces, expected, got, timer = {}, nil, 0, os.startTimer(15)
    local meta = { id = song.id, kind = song.kind, title = song.title, rate = song.rate, vaultID = song.vaultID }
    while true do
        local ev, p1, p2, p3 = os.pullEvent()
        if ev == "rednet_message" and p3 == VAULT_PROTO and type(p2) == "table" then
            if p2.cmd == "vault_chunk" and p2.id == song.id and p2.vaultID == song.vaultID then
                expected = p2.total or 1
                if p2.seq and not pieces[p2.seq] then pieces[p2.seq] = p2.data or ""; got = got + 1 end
                timer = os.startTimer(15)
                if got >= expected then return startMemorySong(meta, table.concat(pieces)) end
            elseif p2.cmd == "vault_error" and p2.id == song.id then return p2.error or "Remote fail"
            elseif p2.cmd == "vault_list" and p2.vaultID and p2.vaultID ~= MY_ID then p2.seen = os.clock(); peers[p2.vaultID] = p2; if p2.msgId then relayBroadcast(p2) end end
        elseif ev == "timer" and p1 == timer then return "Vault #" .. song.vaultID .. " timeout" end
    end
end

-- ============================================================
-- Compact UI
-- ============================================================

local selected, scroll, running = 1, 0, true
local status = "Media Vault ready (" .. (RATE_DESCS[cfg.rate] or "12k crunchy") .. ")"

local function draw()
    local w, h = term.getSize()
    local songs, vaultCount, totalFree, _, hostIDs = getClusterSongs()
    local vp = getVidPreset()
    local audCount, vidCount = 0, 0
    for i = 1, #songs do if songs[i].kind == "video" then vidCount = vidCount + 1 else audCount = audCount + 1 end end

    term.setBackgroundColor(colors.black)
    term.setCursorPos(1, 1); term.setBackgroundColor(colors.gray); term.setTextColor(isHost and colors.yellow or colors.lime)
    local roleTag = isHost and "HOST" or "NODE"
    local hdr = string.format(" %s [%s%s] [%s|%s]", trunc(cfg.name, 14), roleTag, vaultCount > 1 and ("|" .. vaultCount) or "", RATE_LABELS[cfg.rate] or "12k", vp.label)
    term.write(padRight(hdr, w))

    term.setCursorPos(1, 2); term.setBackgroundColor(colors.black); term.setTextColor(colors.cyan)
    local hTag = (#hostIDs > 0) and (" | " .. #hostIDs .. "H") or " | No Ender"
    term.write(padRight(string.format(" %dKB free | %d Aud, %d Vid%s", math.floor(totalFree / 1024), audCount, vidCount, hTag), w))

    local missingPCs, now, blank = {}, os.clock(), string.rep(" ", w)
    for _, cid in ipairs(wiredPCs) do
        local p = peers[cid]; if not p or (now - (p.seen or 0)) >= 300 then missingPCs[#missingPCs + 1] = "#" .. cid end
    end
    term.setCursorPos(1, 3)
    if #missingPCs > 0 then
        term.setTextColor(colors.orange)
        term.write(padRight(" New PCs: " .. table.concat(missingPCs, ",") .. (stagedDisk and " (disk ready)" or " (1x wget)"), w))
    elseif stagedDisk then
        term.setTextColor(colors.lime); term.write(padRight(" Floppy auto-installer ready!", w))
    else
        term.write(blank)
    end

    local listTop, listBot = 4, h - 3
    local vis = math.max(1, listBot - listTop + 1)
    if #songs == 0 then
        term.setCursorPos(1, listTop); term.setTextColor(colors.lightGray); term.write(padRight(" Empty! [Y] YouTube Search  [S] Save URL", w))
        for i = 2, vis do term.setCursorPos(1, listTop + i - 1); term.write(blank) end
    else
        selected = clamp(selected, 1, #songs)
        if selected <= scroll then scroll = selected - 1 end
        if selected > scroll + vis then scroll = selected - vis end
        for i = 1, vis do
            local idx = scroll + i
            local rowY = listTop + i - 1
            term.setCursorPos(1, rowY)
            if idx <= #songs then
                local s = songs[idx]
                local isSel, isVid = (idx == selected), (s.kind == "video")
                local isPlay = (playState.playing and playState.song and playState.song.id == s.id and playState.song.vaultID == s.vaultID)
                local loc = (vaultCount > 1) and ("#" .. tostring(s.vaultID) .. " ") or ""
                local prefix = (isPlay and "> " or "  ") .. (isVid and "[VID] " or "[AUD] ")
                local szTag = string.format(" %s%dK", loc, math.floor((s.size or 0) / 1024))
                local line = prefix .. padRight(s.title, math.max(4, w - #szTag - #prefix - 2)) .. szTag
                term.setBackgroundColor(colors.black); term.write(" ")
                term.setBackgroundColor(isSel and colors.lime or colors.black)
                term.setTextColor(isSel and colors.black or (isPlay and colors.cyan or (isVid and colors.magenta or (s.isLocal and colors.white or colors.lightGray))))
                term.write(padRight(line, w - 2))
                term.setBackgroundColor(colors.black); term.write(" ")
            else
                term.setBackgroundColor(colors.black); term.write(blank)
            end
        end
    end

    term.setBackgroundColor(colors.black)
    term.setCursorPos(1, h - 2); term.write(blank)
    term.setCursorPos(1, h - 1); term.setTextColor(colors.yellow); term.write(padRight(" " .. status, w))
    term.setCursorPos(1, h); term.setBackgroundColor(colors.gray); term.setTextColor(colors.white)
    term.write(padRight((w >= 50) and " [Y]YT [S]Save [P]Play [D]Del [V]VidQ [R]Rt [U]Up [F]Row" or " [Y]YT [S]Sv [P]Pl [D]Dl [V]Q [R]Rt", w))
end

local function prompt(label)
    local w = term.getSize()
    term.setBackgroundColor(colors.black); term.clear()
    term.setCursorPos(2, 2); term.setTextColor(colors.lime); term.write(trunc(label, w - 2))
    term.setCursorPos(2, 4); term.setTextColor(colors.white); term.setCursorBlink(true)
    local ok, val = pcall(read); term.setCursorBlink(false)
    return ok and trim(val or "") or nil
end

local function showProgress(msg)
    local w, h = term.getSize()
    term.setCursorPos(2, h - 1); term.setBackgroundColor(colors.black); term.setTextColor(colors.cyan); term.write(padRight(msg, w - 2))
end

local function saveSingleKindToCluster(rawUrl, title, kind, vw, vh, fps)
    vw, vh, fps = fitVideoDims(vw, vh, fps)
    local dup = findDuplicateInRow(rawUrl, kind)
    if dup then
        status = "Already in #" .. tostring(dup.vaultID or MY_ID) .. " (" .. kind .. ")"
        return true, dup
    end
    local primaryHost = pickPrimaryHostID()
    if not isHost and primaryHost and primaryHost ~= MY_ID then
        showProgress("Delegating " .. kind .. " download -> Host #" .. primaryHost .. "...")
        sendToVault(primaryHost, { cmd = "save", kind = kind, url = rawUrl, title = title, rate = cfg.rate, vw = vw, vh = vh, fps = fps, originID = MY_ID, targetHostID = primaryHost })
        status = "Sent " .. kind .. " -> Host #" .. primaryHost
        return true, nil
    end
    local bestID, bestFree = pickBestVaultForSave()
    local label = (bestID == MY_ID) and "local" or ("Node #" .. bestID .. " " .. math.floor(bestFree / 1024) .. "KB")
    local function onLocalProg(msg, _) showProgress("[" .. label .. "] " .. tostring(msg)) end
    local ok, res = (kind == "video") and convertAndSaveVideo(rawUrl, title, vw, vh, fps, onLocalProg, bestID) or convertAndSaveAudio(rawUrl, title, cfg.rate, onLocalProg, bestID)
    status = ok and string.format("Saved %s -> #%d (%dKB)", trunc(res.title, 10), bestID, math.floor(res.size / 1024)) or ("Err: " .. trunc(tostring(res), 24))
    return ok, res
end

local function saveToCluster(rawUrl, title, kind, vw, vh, fps)
    vw, vh, fps = fitVideoDims(vw, vh, fps)
    if kind == "both" then
        local primaryHost = pickPrimaryHostID()
        if not isHost and primaryHost and primaryHost ~= MY_ID then
            showProgress("Delegating Vid+Aud -> Host #" .. primaryHost .. "...")
            sendToVault(primaryHost, { cmd = "save", kind = "both", url = rawUrl, title = title, rate = cfg.rate, vw = vw, vh = vh, fps = fps, originID = MY_ID, targetHostID = primaryHost })
            status = "Sent Vid+Aud -> Host #" .. primaryHost
        else
            local okV = saveSingleKindToCluster(rawUrl, title, "video", vw, vh, fps)
            local okA = saveSingleKindToCluster(rawUrl, title, "audio", vw, vh, fps)
            if okV and okA then status = "Saved Video + Audio!" end
        end
    else
        saveSingleKindToCluster(rawUrl, title, kind, vw, vh, fps)
    end
end

local function openYouTubeSearchUi()
    local q = prompt("YouTube Search (blank = cancel):")
    if not q or q == "" then return end
    showProgress("Searching YouTube...")
    local results, sErr = searchYouTube(q)
    if not results then status = "YT err: " .. trunc(tostring(sErr or "fail"), 24); return end
    if #results == 0 then status = "No YT results for: " .. trunc(q, 14); return end
    local rSel, rScroll, rDirty = 1, 0, true
    while true do
        if rDirty then
            rDirty = false
            local w, h = term.getSize()
            term.setBackgroundColor(colors.black)
            term.setCursorPos(1, 1); term.setBackgroundColor(colors.red); term.setTextColor(colors.white); term.write(padRight(" YouTube Search: " .. q, w))
            term.setBackgroundColor(colors.black); term.setCursorPos(1, 2); term.write(string.rep(" ", w))
            local top, bot = 3, h - 2
            local vis = math.max(1, bot - top + 1)
            rSel = clamp(rSel, 1, #results)
            if rSel <= rScroll then rScroll = rSel - 1 end
            if rSel > rScroll + vis then rScroll = rSel - vis end
            for i = 1, vis do
                local idx = rScroll + i
                term.setCursorPos(1, top + i - 1); term.setBackgroundColor(colors.black)
                if idx <= #results then
                    local it, isSel = results[idx], (idx == rSel)
                    local dur = it.duration and string.format(" %d:%02d", math.floor(it.duration / 60), it.duration % 60) or ""
                    local auth = (it.author ~= "") and (" - " .. it.author) or ""
                    local line = padRight(it.title .. auth, math.max(6, w - #dur - 3)) .. dur
                    term.write(" ")
                    term.setBackgroundColor(isSel and colors.lime or colors.black)
                    term.setTextColor(isSel and colors.black or colors.white)
                    term.write(padRight(line, w - 2))
                    term.setBackgroundColor(colors.black); term.write(" ")
                else
                    term.write(string.rep(" ", w))
                end
            end
            term.setBackgroundColor(colors.black); term.setCursorPos(1, h - 1); term.write(string.rep(" ", w))
            term.setCursorPos(1, h); term.setBackgroundColor(colors.gray); term.setTextColor(colors.white)
            term.write(padRight(" [S]Both(Vid+Aud) [V]Vid(" .. getVidPreset().label .. ") [A]Aud [B]Back", w))
        end
        local ev, p1, p2, p3 = os.pullEvent()
        if ev == "key" then
            if p1 == keys.up then rSel = math.max(1, rSel - 1); rDirty = true
            elseif p1 == keys.down then rSel = math.min(#results, rSel + 1); rDirty = true
            elseif p1 == keys.escape or p1 == keys.backspace then return end
        elseif ev == "mouse_scroll" then rSel = clamp(rSel + p1, 1, #results); rDirty = true
        elseif ev == "mouse_click" and p3 >= 3 and p3 <= (select(2, term.getSize()) - 2) then
            local hitIdx = rScroll + (p3 - 2); if hitIdx >= 1 and hitIdx <= #results then rSel = hitIdx; rDirty = true end
        elseif ev == "char" then
            local ch = tostring(p1):lower()
            if ch == "b" or ch == "q" then return
            elseif (ch == "s" or ch == "a" or ch == "v") and results[rSel] then
                local k = (ch == "s" and "both") or (ch == "v" and "video") or "audio"
                saveToCluster(results[rSel].url, results[rSel].title, k); return
            end
        end
    end
end

wakeAndStageConnected(); broadcastList(); scanCluster()
local playTimer, syncTimer, dirty = nil, os.startTimer(30), true

while running do
    if playState.playing and not playTimer then playTimer = os.startTimer(0.25) end
    if dirty then
        dirty = false
        draw()
    end
    local ev, p1, p2, p3 = os.pullEvent()
    if ev == "speaker_audio_empty" then
        if playState.playing then
            playState.waiting = false
            local msg = pumpLocal(); if msg then status = msg; dirty = true end
        end
    elseif ev == "timer" then
        if p1 == playTimer then
            playTimer = nil
            if playState.playing then
                playState.waiting = false
                local msg = pumpLocal(); if msg then status = msg; dirty = true end
                if playState.playing then playTimer = os.startTimer(0.25) end
            end
        elseif p1 == syncTimer then
            refreshFreeBytes(); broadcastList(); syncTimer = os.startTimer(30); dirty = true
        end
    elseif ev == "rednet_message" and p3 == VAULT_PROTO and type(p2) == "table" then
        local senderID, msg = p1, p2
        if senderID ~= MY_ID and not (msg.msgId and markSeen(msg.msgId)) then
            local originVault, inHops = tonumber(msg.srcID or msg.vaultID), tonumber(msg.hops) or 0
            if originVault and originVault ~= MY_ID then
                local existing = peers[originVault]
                if not nextHop[originVault] or not existing or inHops <= (existing.hops or 99) then nextHop[originVault] = senderID end
            end
            local dest = tonumber(msg.destID)
            if dest and dest ~= MY_ID then
                local hops = tonumber(msg.hops) or 0
                if hops < (tonumber(msg.maxHops) or 32) then
                    msg.hops = hops + 1; local hop = nextHop[dest] or dest
                    if hop ~= senderID then pcall(rednet.send, hop, msg, VAULT_PROTO) end
                end
            elseif msg.cmd == "list" then
                local reply = buildListPayload(); markSeen(reply.msgId)
                if inHops == 0 then pcall(rednet.send, senderID, reply, VAULT_PROTO)
                else pcall(rednet.broadcast, reply, VAULT_PROTO) end
                relayBroadcast(msg)
            elseif msg.cmd == "db_ping" then
                local _, vc, tf, peerIDs, hostIDs = getClusterSongs()
                local targetID = tonumber(msg.originID) or senderID
                local rep = { cmd = "db_pong", vaultID = MY_ID, name = cfg.name, isHost = isHost, vaultCount = vc, totalFree = tf, vaultIDs = peerIDs, hostIDs = hostIDs, rate = cfg.rate }
                if inHops > 0 then sendToVault(targetID, rep)
                else pcall(rednet.send, senderID, rep, VAULT_PROTO) end
                if msg.msgId then relayBroadcast(msg) end
            elseif msg.cmd == "db_list" then
                local allSongs, vc, tf, peerIDs, hostIDs = getClusterSongs()
                local targetID = tonumber(msg.originID) or senderID
                local rep = { cmd = "db_list_reply", vaultID = MY_ID, isHost = isHost, vaultCount = vc, totalFree = tf, vaultIDs = peerIDs, hostIDs = hostIDs, songs = allSongs }
                if inHops > 0 then sendToVault(targetID, rep)
                else pcall(rednet.send, senderID, rep, VAULT_PROTO) end
                if msg.msgId then relayBroadcast(msg) end
            elseif msg.cmd == "vault_list" and msg.vaultID and msg.vaultID ~= MY_ID then
                msg.seen = os.clock(); peers[msg.vaultID] = msg; relayBroadcast(msg); dirty = true
                local rTs = tonumber(msg.cfgTs) or 0
                if rTs > (tonumber(cfg.cfgTs) or 0) then
                    local changed = false
                    if tonumber(msg.rate) then local nr = select(2, rateFactor(msg.rate)); if nr ~= cfg.rate then cfg.rate = nr; changed = true end end
                    if isValidVidQuality(msg.vidQuality) and msg.vidQuality ~= cfg.vidQuality then cfg.vidQuality = msg.vidQuality; changed = true end
                    cfg.cfgTs = rTs; saveTbl(CFG_PATH, cfg)
                    if changed then status = string.format("Synced Q: %s|%s (#%s)", RATE_LABELS[cfg.rate] or "12k", getVidPreset().label, tostring(msg.vaultID)) end
                end
            elseif msg.cmd == "vault_cfg" then
                relayBroadcast(msg)
                local rTs = tonumber(msg.cfgTs) or 0
                if rTs > (tonumber(cfg.cfgTs) or 0) then
                    local changed = false
                    if tonumber(msg.rate) then local nr = select(2, rateFactor(msg.rate)); if nr ~= cfg.rate then cfg.rate = nr; changed = true end end
                    if isValidVidQuality(msg.vidQuality) and msg.vidQuality ~= cfg.vidQuality then cfg.vidQuality = msg.vidQuality; changed = true end
                    cfg.cfgTs = rTs; saveTbl(CFG_PATH, cfg)
                    if changed then status = string.format("Row Q: %s|%s (from #%s)", RATE_LABELS[cfg.rate] or "12k", getVidPreset().label, tostring(msg.srcID or senderID)) end
                    dirty = true
                end
            elseif msg.cmd == "vault_update" and type(msg.code) == "string" and #msg.code > 500 then
                relayBroadcast(msg)
                local iv = tostring(msg.ver or "")
                if iv ~= "" and iv ~= VAULT_VERSION then
                    status = "Updating to v" .. iv .. "..."; draw()
                    if writeSelfSource(msg.code) then os.sleep(0.2); os.reboot() end
                end
            elseif (msg.cmd == "vault_chunk" or msg.cmd == "vault_error" or msg.cmd == "vault_progress") and msg.finalTarget and msg.finalTarget ~= MY_ID then
                local ft = tonumber(msg.finalTarget); if ft then msg.finalTarget = nil; rednet.send(ft, msg, VAULT_PROTO) end
            elseif msg.cmd == "get" and msg.id then
                local reqId, targetID, relayBack = tostring(msg.id), tonumber(msg.originID) or senderID, tonumber(msg.replyVia)
                if index[reqId] then
                    status = "Serving -> #" .. targetID; draw()
                    sendSongChunks((relayBack and relayBack ~= MY_ID) and relayBack or targetID, reqId, (relayBack and relayBack ~= MY_ID) and targetID or nil)
                    status = "Sent -> #" .. targetID; dirty = true
                else
                    local owner = findPeerOwningSong(reqId)
                    if owner then sendToVault(owner, { cmd = "get", id = reqId, originID = targetID, replyVia = msg.replyVia or MY_ID })
                    else sendToVault(targetID, { cmd = "vault_error", id = reqId, error = "Media not in row" }) end
                end
            elseif msg.cmd == "play" and msg.id then
                local s = index[tostring(msg.id)]; if s then status = startLocalSong(s); dirty = true end
                rednet.send(senderID, { cmd = "vault_status", status = status }, VAULT_PROTO)
            elseif msg.cmd == "stop" then
                stopLocal(); status = "Stopped by #" .. senderID; rednet.send(senderID, { cmd = "vault_status", status = status }, VAULT_PROTO); dirty = true
            elseif msg.cmd == "delete" and msg.id then
                local id, s = tostring(msg.id), index[tostring(msg.id)]
                if s then
                    if playState.song and playState.song.id == id and playState.song.vaultID == MY_ID then stopLocal() end
                    if s.file and fs.exists(s.file) then fs.delete(s.file) end
                    index[id] = nil; saveSongList(); status = "Deleted " .. trunc(s.title, 14); broadcastList(); rednet.send(senderID, buildListPayload(), VAULT_PROTO); dirty = true
                else
                    local owner = findPeerOwningSong(id); if owner then sendToVault(owner, { cmd = "delete", id = id }) end
                end
            elseif msg.cmd == "vault_store_ack" and msg.txId then
                pendingStoreAcks[msg.txId] = msg
            elseif msg.cmd == "vault_store_begin" and msg.txId and msg.id then
                local txId, id = tostring(msg.txId), safeId(msg.id)
                local ext = (msg.ext == "cvf") and "cvf" or "cdf"
                local outPath, tmpPath = SONGS_DIR .. "/" .. id .. "." .. ext, SONGS_DIR .. "/" .. id .. "." .. ext .. ".tmp"
                if fs.exists(tmpPath) then fs.delete(tmpPath) end
                local fh = fs.open(tmpPath, "wb")
                local replyHost = tonumber(msg.originHostID) or senderID
                if not fh then
                    sendToVault(replyHost, { cmd = "vault_store_ack", txId = txId, ok = false, error = "Disk full (" .. refreshFreeBytes() .. "B)" })
                else
                    incomingStores[txId] = { fh = fh, id = id, tmpPath = tmpPath, outPath = outPath, fromID = replyHost, failed = false }
                    status = "Receiving #" .. id .. " from H#" .. replyHost; dirty = true
                    sendToVault(replyHost, { cmd = "vault_store_ack", txId = txId, ok = true })
                end
            elseif msg.cmd == "vault_store_chunk" and msg.txId then
                local st = incomingStores[tostring(msg.txId)]
                if st and not st.failed then
                    local d = msg.data or ""
                    if refreshFreeBytes() < #d + 2048 or not pcall(st.fh.write, d) then
                        st.failed = true
                        pcall(st.fh.close)
                        if fs.exists(st.tmpPath) then fs.delete(st.tmpPath) end
                        incomingStores[tostring(msg.txId)] = nil
                        refreshFreeBytes()
                        sendToVault(st.fromID, { cmd = "vault_store_ack", txId = tostring(msg.txId), ok = false, error = "Node disk full" })
                    end
                end
            elseif msg.cmd == "vault_store_abort" and msg.txId then
                local st = incomingStores[tostring(msg.txId)]
                if st then
                    pcall(st.fh.close)
                    if fs.exists(st.tmpPath) then fs.delete(st.tmpPath) end
                    incomingStores[tostring(msg.txId)] = nil
                    refreshFreeBytes()
                    status = "Store aborted"; dirty = true
                end
            elseif msg.cmd == "vault_store_end" and msg.txId then
                local txId = tostring(msg.txId)
                local st = incomingStores[txId]
                incomingStores[txId] = nil
                if st and not st.failed and type(msg.entry) == "table" then
                    pcall(st.fh.close)
                    if fs.exists(st.outPath) then fs.delete(st.outPath) end
                    fs.move(st.tmpPath, st.outPath)
                    local entry = msg.entry
                    entry.id = st.id
                    entry.file = st.outPath
                    entry.vaultID = MY_ID
                    index[st.id] = entry; saveSongList(); broadcastList()
                    local nf = refreshFreeBytes()
                    status = "Stored " .. trunc(entry.title or st.id, 14) .. " (via H#" .. st.fromID .. ")"; dirty = true
                    sendToVault(st.fromID, { cmd = "vault_store_ack", txId = txId, ok = true, free = nf })
                else
                    if st then pcall(st.fh.close); if fs.exists(st.tmpPath) then fs.delete(st.tmpPath) end end
                    refreshFreeBytes()
                    sendToVault(senderID, { cmd = "vault_store_ack", txId = txId, ok = false, error = "Store failed" })
                end
            elseif msg.cmd == "save" and msg.url then
                local originID = tonumber(msg.originID) or senderID
                local targetHost = tonumber(msg.targetHostID)
                local rawKind = (msg.kind == "both" or msg.kind == "video") and msg.kind or "audio"
                local primary = pickPrimaryHostID()
                local handleHere = false
                if targetHost then
                    handleHere = (targetHost == MY_ID)
                elseif isHost then
                    handleHere = (primary == nil or primary == MY_ID)
                elseif not primary then
                    handleHere = true
                end
                if handleHere then
                    local kinds = (rawKind == "both") and { "video", "audio" } or { rawKind }
                    for _, kind in ipairs(kinds) do
                        local dup = findDuplicateInRow(msg.url, kind)
                        if dup then
                            local rep = { cmd = "vault_saved", ok = true, already = true, kind = kind, vaultID = dup.vaultID or MY_ID, song = dup, sourceUrl = trim(msg.url), free = freeBytes() }
                            if originID ~= MY_ID then sendToVault(originID, rep) end
                        else
                            local destID = pickBestVaultForSave()
                            local lastProg = 0
                            local function onRemoteProg(label, pct)
                                local tag = (destID == MY_ID) and label or ("->N#" .. destID .. " " .. tostring(label))
                                showProgress(tag)
                                local nowC = os.clock()
                                if originID ~= MY_ID and (nowC - lastProg) >= 1.8 then
                                    lastProg = nowC
                                    pcall(rednet.send, originID, { cmd = "vault_progress", vaultID = MY_ID, destVaultID = destID, kind = kind, label = kind .. ": " .. tag, pct = tonumber(pct) or 0 }, VAULT_PROTO)
                                end
                            end
                            local ok, res, destFree = (kind == "video")
                                and convertAndSaveVideo(msg.url, msg.title, msg.vw, msg.vh, msg.fps, onRemoteProg, destID)
                                or convertAndSaveAudio(msg.url, msg.title, msg.rate or cfg.rate, onRemoteProg, destID)
                            local rep = { cmd = "vault_saved", ok = ok, kind = kind, vaultID = destID, hostID = MY_ID, song = ok and res or nil, error = not ok and tostring(res) or nil, sourceUrl = trim(msg.url), free = destFree or freeBytes() }
                            if originID ~= MY_ID then sendToVault(originID, rep) end
                            status = ok and ("Saved #" .. destID .. ": " .. trunc(res.title, 12)) or ("Save err: " .. trunc(tostring(res or "fail"), 14))
                            dirty = true
                        end
                    end
                elseif not isHost and primary and not targetHost then
                    sendToVault(primary, { cmd = "save", kind = rawKind, url = msg.url, title = msg.title, rate = msg.rate or cfg.rate, vw = msg.vw, vh = msg.vh, fps = msg.fps, originID = originID, targetHostID = primary })
                end
            elseif msg.cmd == "vault_saved" then
                if msg.finalTarget and msg.finalTarget ~= MY_ID then
                    local dest = tonumber(msg.finalTarget); if dest then msg.finalTarget = nil; rednet.send(dest, msg, VAULT_PROTO) end
                end
                if msg.ok and msg.song then
                    status = "Saved #" .. tostring(msg.vaultID or senderID) .. ": " .. trunc(msg.song.title, 12)
                    if peers[msg.vaultID or senderID] and msg.free then peers[msg.vaultID or senderID].free = msg.free end
                    scanCluster()
                else
                    status = "Save err #" .. tostring(msg.vaultID or senderID) .. ": " .. trunc(tostring(msg.error or "fail"), 14)
                end
                dirty = true
            end
        end
    elseif ev == "peripheral" or ev == "peripheral_detach" then
        local wasHost = isHost
        speakers = findSpeakers(); openModems(); wakeAndStageConnected(); broadcastList(); scanCluster()
        if isHost ~= wasHost then
            status = isHost and "Ender Modem attached: HOST Vault!" or "Ender removed: NODE Vault"
        end
        dirty = true
    elseif ev == "mouse_scroll" then
        selected = selected + p1; dirty = true
    elseif ev == "mouse_click" then
        local _, h = term.getSize()
        if p3 >= 4 and p3 <= h - 3 then
            local idx, songs = scroll + (p3 - 3), getClusterSongs()
            if idx >= 1 and idx <= #songs then
                if idx == selected then status = songs[selected].isLocal and startLocalSong(songs[selected]) or fetchAndPlayRemote(songs[selected], showProgress)
                else selected = idx end
                dirty = true
            end
        end
    elseif ev == "key" then
        if p1 == keys.up then selected = math.max(1, selected - 1); dirty = true
        elseif p1 == keys.down then selected = selected + 1; dirty = true
        elseif p1 == keys.space or p1 == keys.enter then
            local songs = getClusterSongs()
            if playState.playing then stopLocal(); status = "Stopped"
            elseif songs[selected] then status = songs[selected].isLocal and startLocalSong(songs[selected]) or fetchAndPlayRemote(songs[selected], showProgress) end
            dirty = true
        end
    elseif ev == "char" then
        local ch = tostring(p1):lower()
        if ch == "q" then running = false
        elseif ch == "y" then openYouTubeSearchUi(); dirty = true
        elseif ch == "f" then
            local sw = sweepOrphans(); if sw > 0 then localSongsDirty = true end; refreshFreeBytes()
            wakeAndStageConnected(); scanCluster(); broadcastList()
            status = sw > 0 and ("Scanned row + freed " .. sw .. " orphan(s)") or "Scanning row & waking PCs..."
            dirty = true
        elseif ch == "v" then
            local cur = 1
            for i = 1, #VID_PRESETS do if VID_PRESETS[i].id == cfg.vidQuality then cur = i end end
            local nxt = VID_PRESETS[(cur % #VID_PRESETS) + 1]
            cfg.vidQuality = nxt.id; cfg.cfgTs = nowTs(); saveTbl(CFG_PATH, cfg); broadcastCfgSync()
            status = string.format("Row Video Q: %s (%dx%d @ %dfps)", nxt.label, nxt.vw, nxt.vh, nxt.fps); dirty = true
        elseif ch == "u" then
            showProgress("Updating Media Vault & pushing to row...")
            local newCode = nil
            if http and http.get then
                local sep = UPDATE_URL:find("?", 1, true) and "&" or "?"
                local res = http.get(UPDATE_URL .. sep .. "t=" .. tostring(os.epoch and os.epoch("utc") or math.floor(os.clock() * 1000)))
                if res then local body = res.readAll(); res.close(); if body and #body > 500 and body:find("VAULT_PROTO", 1, true) then newCode = body end end
            end
            if newCode then
                local newVer = newCode:match('VAULT_VERSION%s*=%s*"([^"]+)"') or "latest"
                openModems()
                local up = { cmd = "vault_update", ver = newVer, code = newCode, srcID = MY_ID, msgId = nextMsgId(), hops = 0, maxHops = 32 }
                markSeen(up.msgId); pcall(rednet.broadcast, up, VAULT_PROTO); os.sleep(0.3)
                if newVer ~= VAULT_VERSION then writeSelfSource(newCode); os.reboot()
                else status = "Row synced (v" .. VAULT_VERSION .. ")" end
            else
                local selfCode = readSelfSource()
                status = (selfCode and pushUpdateToRow(selfCode)) and ("Pushed local v" .. VAULT_VERSION) or "Update failed"
            end
            dirty = true
        elseif ch == "s" then
            local url = prompt("Paste YouTube, .dfpwm, or .cvf URL:")
            if url and url ~= "" then
                local kind = url:lower():match("%.cvf") and "video" or "both"
                if kind ~= "video" then
                    term.setBackgroundColor(colors.black); term.clear(); term.setCursorPos(2, 2); term.setTextColor(colors.lime)
                    term.write("Save format for URL:"); term.setCursorPos(2, 4); term.setTextColor(colors.white)
                    term.write("[B] Both (Vid+Aud)  [V] Video (" .. getVidPreset().label .. ")  [A] Audio")
                    while true do
                        local kev, kc = os.pullEvent()
                        if kev == "char" then
                            local lk = tostring(kc):lower()
                            if lk == "b" then kind = "both"; break
                            elseif lk == "v" then kind = "video"; break
                            elseif lk == "a" then kind = "audio"; break end
                        elseif kev == "key" and (kc == keys.enter or kc == keys.escape) then break end
                    end
                end
                local tLbl = (kind == "both" and "Title") or (kind == "video" and "Video title") or "Song title"
                saveToCluster(url, prompt(tLbl .. " (blank = auto):"), kind)
            end
            dirty = true
        elseif ch == "p" then
            local songs = getClusterSongs()
            if playState.playing then stopLocal(); status = "Stopped"
            elseif songs[selected] then status = songs[selected].isLocal and startLocalSong(songs[selected]) or fetchAndPlayRemote(songs[selected], showProgress)
            else status = "No media selected" end
            dirty = true
        elseif ch == "d" then
            local songs = getClusterSongs(); local s = songs[selected]
            if s then
                if playState.song and playState.song.id == s.id and playState.song.vaultID == s.vaultID then stopLocal() end
                if s.isLocal then
                    if s.file and fs.exists(s.file) then fs.delete(s.file) end
                    index[s.id] = nil; saveSongList(); broadcastList(); status = "Deleted " .. trunc(s.title, 14)
                else
                    sendToVault(s.vaultID, { cmd = "delete", id = s.id }); status = "Deleted on #" .. s.vaultID
                end
                selected = math.max(1, selected - 1)
                dirty = true
            end
        elseif ch == "r" then
            local cur = 1; for i = 1, #RATES do if RATES[i] == cfg.rate then cur = i end end
            cfg.rate = RATES[(cur % #RATES) + 1]; cfg.cfgTs = nowTs(); saveTbl(CFG_PATH, cfg); broadcastCfgSync()
            status = "Row Audio: " .. (RATE_DESCS[cfg.rate] or "12k") .. " (" .. bytesPerSec(cfg.rate) .. " B/s)"; dirty = true
        elseif ch == "n" then
            local nm = prompt("Media Vault name:")
            if nm and nm ~= "" then cfg.name = trunc(nm, 18); saveTbl(CFG_PATH, cfg); broadcastList(); status = "Renamed: " .. cfg.name end
            dirty = true
        elseif ch == "+" or ch == "=" then
            cfg.volume = clamp(math.floor((cfg.volume + 0.2) * 10 + 0.5) / 10, 0.0, 3.0); saveTbl(CFG_PATH, cfg); status = "Vol: " .. math.floor(cfg.volume * 100) .. "%"; dirty = true
        elseif ch == "-" or ch == "_" then
            cfg.volume = clamp(math.floor((cfg.volume - 0.2) * 10 + 0.5) / 10, 0.0, 3.0); saveTbl(CFG_PATH, cfg); status = "Vol: " .. math.floor(cfg.volume * 100) .. "%"; dirty = true
        end
    end
end

stopLocal()

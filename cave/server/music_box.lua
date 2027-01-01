-- cave/server/music_box.lua
-- CaveMusic Standalone Jukebox & Bluetooth Speaker Box (Role 5).
-- Plays music directly on its own UI (Search, Direct URL, Queue, CaveVault DB,
-- and Hub-synced All-Songs catalog) AND acts as a Bluetooth Speaker Box
-- for paired CaveMusic devices. Supports wired multi-speaker "mall mode".

local Storage = require("cave.shared.storage")
local Transport = require("cave.shared.transport")
local Protocol = require("cave.shared.protocol")
local config = require("cave.shared.config")

local MusicBox = {}

MusicBox.PROTOCOL = "cave_music_box"
local BOX_PROTOCOL = MusicBox.PROTOCOL
local VAULT_PROTOCOL = "cave_music_vault"
local CONFIG_PATH = (config.paths and config.paths.musicBox) or "/cave_data/music_box.tbl"
local LIB_PATH = (config.paths and config.paths.musicBoxLibrary) or "/cave_data/music_box_library.tbl"
local LAST_HUB_PATH = (config.paths and config.paths.lastHub) or "/cave_data/last_hub.tbl"

local DFPWM_BYTES_PER_SEC = 6000
local PCM_RATE = 48000
local CHUNK_SIZE = 4 * 1024
local SPEAKER_BUF_SAMPLES = 131072
local MAX_PUMP_BURST = 10
local FIRST_DL_CHUNK_SIZE = 32 * 1024
local DL_CHUNK_SIZE = 64 * 1024
local MIN_BUFFER_BYTES = 128 * 1024
local MAX_BUFFER_BYTES = 560 * 1024
local MAX_QUEUE = 200
local MAX_SONGS = 500
local LOOP_MODES = { "off", "queue", "song" }

local function safeTheme()
    return {
        bg = colors.black,
        panel = colors.gray,
        text = colors.white,
        muted = colors.lightGray,
        accent = colors.cyan,
        ok = colors.lime,
        warn = colors.yellow,
        err = colors.red,
    }
end

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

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

local function fmtTime(sec)
    sec = math.max(0, math.floor(tonumber(sec) or 0))
    local m = math.floor(sec / 60)
    local s = sec % 60
    if m >= 60 then
        local h = math.floor(m / 60)
        m = m % 60
        return string.format("%d:%02d:%02d", h, m, s)
    end
    return string.format("%d:%02d", m, s)
end

local function isValidPlayUrl(url)
    if type(url) ~= "string" then return false end
    local u = trim(url)
    return u:match("^https?://.+") ~= nil or u:match("^vault://.+") ~= nil
end

local function isValidHttpUrl(url)
    if type(url) ~= "string" then return false end
    return trim(url):match("^https?://.+") ~= nil
end

local function extractYouTubeId(url)
    if type(url) ~= "string" then return nil end
    local u = trim(url)
    local id = u:match("youtu%.be/([%w_%-]+)")
        or u:match("[?&]v=([%w_%-]+)")
        or u:match("youtube%.com/shorts/([%w_%-]+)")
        or u:match("youtube%.com/embed/([%w_%-]+)")
        or u:match("youtube%.com/live/([%w_%-]+)")
        or u:match("[?&]id=([%w_%-]+)")
    if id and #id >= 6 and #id <= 20 then return id end
    return nil
end

local function urlEncode(s)
    s = tostring(s or "")
    s = s:gsub("\n", "\r\n")
    s = s:gsub("([^%w %-%_%.%~])", function(c)
        return string.format("%%%02X", string.byte(c))
    end)
    return (s:gsub(" ", "+"))
end

local function getEffectiveSearchApi(cfg)
    local custom = trim(cfg and cfg.searchApi or "")
    if custom ~= "" then return custom end
    return (config.music and trim(config.music.defaultSearchApi or "")) or ""
end

local function getEffectiveStreamApi(cfg)
    local custom = trim(cfg and cfg.streamApi or "")
    if custom ~= "" then return custom end
    return (config.music and trim(config.music.defaultStreamApi or "")) or ""
end

local function resolvePlayUrl(rawUrl, cfg)
    local u = trim(rawUrl or "")
    local ytId = extractYouTubeId(u)
    if not ytId then return u, nil end
    local tpl = getEffectiveStreamApi(cfg)
    if tpl == "" then return nil, "No Stream API in config" end
    if tpl:find("{id}", 1, true) then
        return (tpl:gsub("{id}", urlEncode(ytId))), nil
    elseif tpl:find("?", 1, true) then
        return tpl .. "&id=" .. urlEncode(ytId), nil
    else
        return tpl .. urlEncode(ytId), nil
    end
end

local function extractApiBase(tpl)
    local t = trim(tpl or "")
    return t:match("^(https?://[^/]+)")
end

local function guessTitleFromUrl(url)
    local ytId = extractYouTubeId(url)
    if ytId then return "YouTube " .. ytId end
    local u = trim(url):gsub("[?#].*$", "")
    local tail = u:match("([^/]+)$") or u
    tail = tail:gsub("%.dfpwm$", ""):gsub("%.DFPWM$", "")
    tail = tail:gsub("%%20", " "):gsub("[_%-]+", " ")
    tail = trim(tail)
    if tail == "" then return "Untitled Track" end
    return trunc(tail, 36)
end

local function isGenericTitle(title)
    local t = trim(title or "")
    if t == "" or t == "Track" or t == "Untitled Track" then return true end
    if t:match("^YouTube [%w_%-]+$") then return true end
    return false
end

local function songKey(url, ytId, vaultSongId)
    local y = ytId or extractYouTubeId(url)
    if y then return "yt:" .. y end
    local u = trim(url or "")
    if u ~= "" then return "url:" .. u end
    if vaultSongId then return "vs:" .. tostring(vaultSongId) end
    return nil
end

local function makePin()
    local seed = (os.getComputerID() * 131 + math.floor(os.clock() * 1000)) % 9000
    return string.format("%04d", 1000 + seed)
end

local function loadConfig()
    local d = Storage.loadTable(CONFIG_PATH, nil)
    if type(d) ~= "table" then d = {} end
    if type(d.name) ~= "string" or trim(d.name) == "" then
        d.name = "CaveBox-" .. tostring(os.getComputerID())
    end
    d.name = trunc(trim(d.name), 22)
    d.range = clamp(tonumber(d.range) or 10, 2, 64)
    d.volume = clamp(tonumber(d.volume) or 1.0, 0.0, 3.0)
    if d.loop ~= "off" and d.loop ~= "queue" and d.loop ~= "song" then
        d.loop = "off"
    end
    d.shuffle = (d.shuffle == true)
    if type(d.pin) ~= "string" or #d.pin ~= 4 then
        d.pin = makePin()
    end
    d.searchApi = type(d.searchApi) == "string" and trim(d.searchApi) or ""
    d.streamApi = type(d.streamApi) == "string" and trim(d.streamApi) or ""
    if tonumber(d.x) and tonumber(d.y) and tonumber(d.z) then
        d.x = tonumber(d.x)
        d.y = tonumber(d.y)
        d.z = tonumber(d.z)
    else
        d.x, d.y, d.z = nil, nil, nil
    end
    return d
end

local function saveConfig(cfg)
    return Storage.saveTable(CONFIG_PATH, cfg)
end

local function loadBoxLibrary()
    local d = Storage.loadTable(LIB_PATH, nil)
    if type(d) ~= "table" then d = {} end
    if type(d.songs) ~= "table" then d.songs = {} end
    if type(d.hidden) ~= "table" then d.hidden = {} end
    return d
end

local function saveBoxLibrary(boxLib)
    return Storage.saveTable(LIB_PATH, boxLib)
end

local function cleanTrack(t)
    if type(t) ~= "table" then return nil end
    local url = trim(t.url or t.sourceUrl or "")
    if url == "" and type(t.ytId) == "string" and t.ytId ~= "" then
        url = "https://youtu.be/" .. trim(t.ytId)
    end
    if url == "" and t.vaultSongId then
        url = "vault://" .. tostring(t.vaultID or 0) .. "/" .. tostring(t.vaultSongId)
    end
    if not isValidPlayUrl(url) then return nil end
    local title = trim(t.title or "")
    if title == "" then title = guessTitleFromUrl(url) end
    return {
        id = tostring(t.id or Storage.randomId("trk")),
        title = trunc(title, 40),
        artist = trunc(trim(t.artist or ""), 28),
        url = url,
        ytId = t.ytId or extractYouTubeId(url),
        duration = tonumber(t.duration),
        vaultID = tonumber(t.vaultID),
        vaultSongId = t.vaultSongId and tostring(t.vaultSongId) or nil,
        vaultRate = tonumber(t.vaultRate),
        vaultFactor = tonumber(t.vaultFactor),
        addedBy = trim(t.addedBy or ""),
        updatedAt = tonumber(t.updatedAt),
    }
end

local function findSpeakers()
    local list = {}
    if not peripheral or not peripheral.find then return list end
    local found = { peripheral.find("speaker") }
    for i = 1, #found do
        local s = found[i]
        if type(s) == "table" and type(s.playAudio) == "function" then
            list[#list + 1] = s
        end
    end
    return list
end

local function nowMs()
    if os.epoch then
        local ok, v = pcall(os.epoch, "utc")
        if ok and type(v) == "number" then return v end
    end
    return math.floor(os.clock() * 1000)
end

local function primarySpeakerName(speakers)
    if speakers[1] and peripheral and peripheral.getName then
        local ok, nm = pcall(peripheral.getName, speakers[1])
        if ok then return nm end
    end
    return nil
end

local function stopAllSpeakers(speakers)
    local seen = {}
    for i = 1, #speakers do
        local sp = speakers[i]
        if sp and type(sp.stop) == "function" and not seen[sp] then
            seen[sp] = true
            pcall(sp.stop)
        end
    end
    local fresh = findSpeakers()
    for i = 1, #fresh do
        local sp = fresh[i]
        if sp and type(sp.stop) == "function" and not seen[sp] then
            seen[sp] = true
            pcall(sp.stop)
        end
    end
end

local function makeDecoder()
    local ok, dfpwm = pcall(require, "cc.audio.dfpwm")
    if ok and type(dfpwm) == "table" and type(dfpwm.make_decoder) == "function" then
        return dfpwm.make_decoder()
    end
    return nil
end

local function extractContentLength(resp)
    if not resp or type(resp.getResponseHeaders) ~= "function" then return nil end
    local ok, hdrs = pcall(resp.getResponseHeaders)
    if not ok or type(hdrs) ~= "table" then return nil end
    for k, v in pairs(hdrs) do
        if tostring(k):lower() == "content-length" then
            local n = tonumber(v)
            if n and n > 0 then return n end
        end
    end
    return nil
end

local function calcDist(ax, ay, az, bx, by, bz)
    if not (tonumber(ax) and tonumber(ay) and tonumber(az) and tonumber(bx) and tonumber(by) and tonumber(bz)) then
        return nil
    end
    local dx = ax - bx
    local dy = ay - by
    local dz = az - bz
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function tryAutoGps(cfg)
    if not gps or not gps.locate then return false end
    local ok, x, y, z = pcall(gps.locate, 1.5)
    if ok and tonumber(x) and tonumber(y) and tonumber(z) then
        cfg.x = math.floor(x * 10 + 0.5) / 10
        cfg.y = math.floor(y * 10 + 0.5) / 10
        cfg.z = math.floor(z * 10 + 0.5) / 10
        saveConfig(cfg)
        return true
    end
    return false
end

local function openModems()
    local opened = {}
    if not peripheral or not peripheral.getNames or not rednet then return opened end
    for _, name in ipairs(peripheral.getNames()) do
        if peripheral.getType(name) == "modem" then
            local ok = pcall(rednet.open, name)
            if ok then opened[#opened + 1] = name end
        end
    end
    return opened
end

local function parseSearchResults(raw, cfg)
    local data = Storage.safeDecodeJSON(raw)
    if type(data) ~= "table" then
        return nil, "Invalid JSON from API"
    end
    local items = data
    if #data == 0 then
        if type(data.results) == "table" then items = data.results
        elseif type(data.songs) == "table" then items = data.songs
        elseif type(data.items) == "table" then items = data.items
        elseif type(data.tracks) == "table" then items = data.tracks
        end
    end
    local out = {}
    for i = 1, #items do
        local it = items[i]
        if type(it) == "table" then
            local url = trim(it.url or it.streamUrl or it.dfpwm or "")
            local id = trim(it.id or it.videoId or "")
            local effStream = getEffectiveStreamApi(cfg)
            if url == "" and id ~= "" then
                if effStream ~= "" then
                    if effStream:find("{id}", 1, true) then
                        url = effStream:gsub("{id}", urlEncode(id))
                    elseif effStream:find("?", 1, true) then
                        url = effStream .. "&id=" .. urlEncode(id)
                    else
                        url = effStream .. urlEncode(id)
                    end
                else
                    url = "https://youtu.be/" .. id
                end
            end
            local title = trim(it.title or it.name or "")
            local artist = trim(it.artist or it.channel or it.author or "")
            if title ~= "" and isValidHttpUrl(url) then
                out[#out + 1] = {
                    id = Storage.randomId("sr"),
                    title = trunc(title, 40),
                    artist = trunc(artist, 28),
                    url = url,
                    ytId = (id ~= "") and id or extractYouTubeId(url),
                    duration = tonumber(it.duration or it.lengthSeconds),
                }
            end
        end
    end
    return out, nil
end

function MusicBox.run()
    local uOk, Updater = pcall(require, "cave.os.updater")
    if uOk and Updater then
        pcall(Updater.autoCheckAndUpdate, "music_box", false)
    end

    local th = safeTheme()
    local cfg = loadConfig()
    local boxLib = loadBoxLibrary()
    local speakers = findSpeakers()
    local decoder = makeDecoder()
    local modems = openModems()
    if #modems == 0 then
        Transport.ensureModem()
        modems = openModems()
    end

    if not cfg.x then
        tryAutoGps(cfg)
    end
    saveConfig(cfg)

    local cachedHub = Storage.loadTable(LAST_HUB_PATH, nil)
    local initialHubId = (type(cachedHub) == "table" and tonumber(cachedHub.serverID)) or nil

    local state = {
        tab = "player",        -- "player" | "songs" | "queue" | "search" | "cfg"
        queue = {},
        qIndex = 0,
        status = "stopped",    -- "stopped" | "loading" | "playing" | "paused" | "error"
        statusMsg = "",
        toast = "",
        toastUntil = 0,
        resp = nil,
        activeUrl = nil,
        chunk = nil,
        pendingBuf = nil,
        resumeQueue = {},
        inFlight = {},
        inFlightStartMs = nil,
        samplesPlayed = 0,
        lastPushMs = 0,
        lastAudioAtMs = 0,
        lastHbAtMs = 0,
        lastSyncAtMs = 0,
        waitingSpeaker = false,
        eof = false,
        bytesRead = 0,
        totalBytes = nil,
        loadTimer = nil,
        eqTick = 0,
        eqBars = { 1, 2, 1, 3, 2, 1 },
        scroll = 0,
        selected = 1,
        filterText = "",
        searchQuery = "",
        searchResults = {},
        searchPendingUrl = nil,
        searchTimer = nil,
        lastTapKey = nil,
        lastTapTime = 0,
        -- Bluetooth remote state
        controllerID = nil,
        controllerName = nil,
        controllerSeen = 0,
        notice = (#speakers == 0 and "Attach a Speaker!") or (#modems == 0 and "Attach Ender Modem!") or "Ready (Standalone + BT)",
        -- Vault DB + Hub Catalog Sync state
        vaultGatewayID = nil,
        vaultCount = 0,
        vaultSongs = {},
        pendingVaultSaves = {},
        vaultMemData = nil,
        vaultMemPos = 1,
        vaultFactor = 1,
        vaultFetch = nil,
        hubID = initialHubId,
        hubConnected = false,
        hubCount = 0,
        hubPages = {},
        dirty = true,
    }

    local hits = {}
    local uiBuf = {}
    local running = true
    local audioTimer = nil
    local hbTimer = nil
    local syncTimer = nil
    local handleBgEvent

    local function setToast(msg, secs)
        state.toast = tostring(msg or "")
        state.toastUntil = os.clock() + (secs or 2.2)
        state.dirty = true
    end

    local function ensureTimers()
        local now = nowMs()
        if not audioTimer or (now - (state.lastAudioAtMs or 0)) >= 450 then
            state.lastAudioAtMs = now
            audioTimer = os.startTimer(0.20)
        end
        if not hbTimer or (now - (state.lastHbAtMs or 0)) >= 1200 then
            state.lastHbAtMs = now
            hbTimer = os.startTimer(0.5)
        end
        if not syncTimer or (now - (state.lastSyncAtMs or 0)) >= 30000 then
            state.lastSyncAtMs = now
            syncTimer = os.startTimer(25)
        end
    end

    local function currentTrack()
        if state.qIndex >= 1 and state.qIndex <= #state.queue then
            return state.queue[state.qIndex]
        end
        return nil
    end

    local function buildStatusPayload()
        local trk = currentTrack()
        local qPreview = {}
        local limit = math.min(#state.queue, 40)
        for i = 1, limit do
            local q = state.queue[i]
            qPreview[#qPreview + 1] = { id = q.id, title = q.title, artist = q.artist, url = q.url, duration = q.duration }
        end
        local bps = state.vaultMemData and math.max(1, DFPWM_BYTES_PER_SEC / math.max(1, state.vaultFactor or 1)) or DFPWM_BYTES_PER_SEC
        return {
            cmd = "status",
            boxID = os.getComputerID(),
            name = cfg.name,
            range = cfg.range,
            x = cfg.x, y = cfg.y, z = cfg.z,
            hasGps = (cfg.x ~= nil),
            speakers = #speakers,
            status = state.status,
            statusMsg = state.statusMsg,
            title = trk and trk.title or "",
            artist = trk and trk.artist or "",
            url = trk and trk.url or "",
            elapsed = (function()
                local samples = state.samplesPlayed or 0
                if state.status == "playing" and state.inFlightStartMs and #state.inFlight > 0 then
                    local totalIn = 0
                    for i = 1, #state.inFlight do totalIn = totalIn + #state.inFlight[i] end
                    local dtMs = math.max(0, nowMs() - state.inFlightStartMs)
                    samples = samples + math.min(totalIn, math.floor(dtMs * (PCM_RATE / 1000)))
                end
                return samples / PCM_RATE
            end)(),
            total = state.totalBytes and (state.totalBytes / bps) or nil,
            volume = cfg.volume,
            loop = cfg.loop,
            shuffle = cfg.shuffle,
            qIndex = state.qIndex,
            qLen = #state.queue,
            queue = qPreview,
            controller = state.controllerName or "",
        }
    end

    local function sendStatus(targetID)
        if not rednet or not rednet.isOpen or not rednet.isOpen() then return end
        local id = targetID or state.controllerID
        if id then
            pcall(rednet.send, id, buildStatusPayload(), BOX_PROTOCOL)
        end
    end

    -- ============================================================
    -- Persistent All-Songs Library + Vault & Hub Sync
    -- ============================================================

    local function findBoxSongByKey(k)
        if not k then return nil, nil end
        for i = 1, #boxLib.songs do
            local s = boxLib.songs[i]
            local sk = songKey(s.url, s.ytId, s.vaultSongId)
            if sk == k then return i, s end
        end
        return nil, nil
    end

    local function findVaultMatch(trk)
        if not trk then return nil, nil end
        if trk.vaultSongId then
            local target = state.vaultGatewayID or trk.vaultID
            if target then return trk.vaultSongId, target end
        end
        local tk = songKey(trk.url, trk.ytId, trk.vaultSongId)
        for i = 1, #state.vaultSongs do
            local v = state.vaultSongs[i]
            if v and v.id and v.kind ~= "video" then
                local vk = songKey(v.sourceUrl, v.ytId, v.id)
                if (tk and vk and tk == vk) or (trk.vaultSongId and tostring(v.id) == tostring(trk.vaultSongId)) then
                    return tostring(v.id), state.vaultGatewayID or v.vaultID
                end
            end
        end
        if tk then
            local _, saved = findBoxSongByKey(tk)
            if saved and saved.vaultSongId then
                return saved.vaultSongId, state.vaultGatewayID or saved.vaultID
            end
        end
        return nil, nil
    end

    local function mergeTracksIntoBox(tracks, respectHidden)
        if type(tracks) ~= "table" or #tracks == 0 then return 0, false end
        local byKey = {}
        for i = 1, #boxLib.songs do
            local s = boxLib.songs[i]
            local sk = songKey(s.url, s.ytId, s.vaultSongId)
            if sk then byKey[sk] = s end
        end
        local added = 0
        local changed = false
        for i = 1, #tracks do
            local c = cleanTrack(tracks[i])
            if c then
                local k = songKey(c.url, c.ytId, c.vaultSongId)
                if k and not (respectHidden and boxLib.hidden[k]) then
                    local cur = byKey[k]
                    if cur then
                        if not isGenericTitle(c.title) and isGenericTitle(cur.title) then
                            cur.title = c.title
                            changed = true
                        end
                        if c.artist ~= "" and trim(cur.artist or "") == "" then
                            cur.artist = c.artist
                            changed = true
                        end
                        if c.duration and c.duration > 0 and not cur.duration then
                            cur.duration = c.duration
                            changed = true
                        end
                        if c.vaultSongId and not cur.vaultSongId then
                            cur.vaultSongId = c.vaultSongId
                            cur.vaultID = c.vaultID
                            cur.vaultRate = c.vaultRate
                            cur.vaultFactor = c.vaultFactor
                            changed = true
                        end
                        if isValidHttpUrl(c.url) and not isValidHttpUrl(cur.url) then
                            cur.url = c.url
                            changed = true
                        elseif c.ytId and c.url:find("youtu", 1, true) and not tostring(cur.url):find("youtu", 1, true) then
                            cur.url = c.url
                            changed = true
                        end
                        if c.ytId and not cur.ytId then
                            cur.ytId = c.ytId
                            changed = true
                        end
                    else
                        boxLib.hidden[k] = nil
                        c.updatedAt = c.updatedAt or Storage.nowEpoch()
                        boxLib.songs[#boxLib.songs + 1] = c
                        byKey[k] = c
                        added = added + 1
                        changed = true
                    end
                end
            end
        end
        while #boxLib.songs > MAX_SONGS do
            table.remove(boxLib.songs, 1)
            changed = true
        end
        if changed then
            table.sort(boxLib.songs, function(a, b)
                local av = a.vaultSongId and 1 or 0
                local bv = b.vaultSongId and 1 or 0
                if av ~= bv then return av > bv end
                return tostring(a.title or ""):lower() < tostring(b.title or ""):lower()
            end)
            saveBoxLibrary(boxLib)
            state.dirty = true
        end
        return added, changed
    end

    local function pushTracksToHub(trackList, wantCatalog)
        if not rednet or not rednet.isOpen or not rednet.isOpen() then return end
        local hubId = state.hubID
        if not hubId and rednet.lookup then
            hubId = rednet.lookup(config.network.hubProtocol, config.network.serverHostname)
            if hubId then state.hubID = hubId end
        end
        if not hubId then return end
        local sendable = {}
        if type(trackList) == "table" then
            for i = 1, #trackList do
                local t = trackList[i]
                if type(t) == "table" and isValidHttpUrl(t.url) then
                    sendable[#sendable + 1] = {
                        id = t.id,
                        title = t.title,
                        artist = t.artist,
                        url = t.url,
                        ytId = t.ytId,
                        duration = t.duration,
                        vaultID = t.vaultID,
                        vaultSongId = t.vaultSongId,
                        vaultRate = t.vaultRate,
                        vaultFactor = t.vaultFactor,
                    }
                end
            end
        end
        if #sendable == 0 then
            if wantCatalog then
                local env = Protocol.makeEnvelope("music_catalog_request", { boxName = cfg.name })
                pcall(rednet.send, hubId, env, config.network.hubProtocol)
            end
            return
        end
        local pageSize = 40
        local totalPages = math.max(1, math.ceil(#sendable / pageSize))
        for p = 1, totalPages do
            local slice = {}
            local sIdx = (p - 1) * pageSize + 1
            local eIdx = math.min(#sendable, p * pageSize)
            for i = sIdx, eIdx do slice[#slice + 1] = sendable[i] end
            local env = Protocol.makeEnvelope("music_catalog_sync", {
                source = "music_box",
                boxName = cfg.name,
                songs = slice,
                wantCatalog = (wantCatalog == true and p == totalPages),
            })
            pcall(rednet.send, hubId, env, config.network.hubProtocol)
        end
    end

    local function syncAllSources(pushLocal)
        modems = openModems()
        if not rednet or not rednet.isOpen or not rednet.isOpen() then return false end
        pcall(rednet.broadcast, { cmd = "db_ping" }, VAULT_PROTOCOL)
        pcall(rednet.broadcast, { cmd = "db_list" }, VAULT_PROTOCOL)
        if not state.hubID and rednet.lookup then
            local found = rednet.lookup(config.network.hubProtocol, config.network.serverHostname)
            if found then state.hubID = found end
        end
        if not state.hubID then
            pcall(rednet.broadcast, Protocol.makeEnvelope("discover_request", { version = config.version }), config.network.hubProtocol)
        else
            if pushLocal then
                pushTracksToHub(boxLib.songs, true)
            else
                pcall(rednet.send, state.hubID, Protocol.makeEnvelope("music_catalog_request", { boxName = cfg.name }), config.network.hubProtocol)
            end
        end
        return true
    end

    local function saveBoxSong(trk, saveVault)
        local c = cleanTrack(trk)
        if not c then return false, "Invalid song URL" end
        local k = songKey(c.url, c.ytId, c.vaultSongId)
        if k then boxLib.hidden[k] = nil end
        local _, isChg = mergeTracksIntoBox({ c }, false)
        pushTracksToHub({ c }, false)
        if saveVault and isValidHttpUrl(c.url) then
            modems = openModems()
            if rednet and rednet.isOpen and rednet.isOpen() then
                if state.vaultGatewayID then
                    pcall(rednet.send, state.vaultGatewayID, {
                        cmd = "save",
                        url = trim(c.url),
                        title = c.title,
                    }, VAULT_PROTOCOL)
                else
                    state.pendingVaultSaves[#state.pendingVaultSaves + 1] = { url = trim(c.url), title = c.title }
                    pcall(rednet.broadcast, { cmd = "db_ping" }, VAULT_PROTOCOL)
                end
            end
        end
        return true, isChg and "Saved to Box Library" or "Updated Song"
    end

    local function sendSaveToVault(trk)
        if not trk or not isValidHttpUrl(trk.url) then
            setToast("Need http(s) URL for Vault", 2.0)
            return
        end
        modems = openModems()
        if not rednet or not rednet.isOpen or not rednet.isOpen() then
            setToast("No modem for Vault!", 2.0)
            return
        end
        if state.vaultGatewayID then
            pcall(rednet.send, state.vaultGatewayID, {
                cmd = "save",
                url = trim(trk.url),
                title = trk.title,
            }, VAULT_PROTOCOL)
            setToast("Saving to Vault #" .. state.vaultGatewayID, 2.0)
        else
            state.pendingVaultSaves[#state.pendingVaultSaves + 1] = {
                url = trim(trk.url),
                title = trk.title,
            }
            pcall(rednet.broadcast, { cmd = "db_ping" }, VAULT_PROTOCOL)
            setToast("Pinging CaveVault...", 1.8)
        end
    end

    local function filteredSongs()
        local q = trim(state.filterText or ""):lower()
        if q == "" then return boxLib.songs end
        local out = {}
        for i = 1, #boxLib.songs do
            local s = boxLib.songs[i]
            local hay = (tostring(s.title or "") .. " " .. tostring(s.artist or "") .. " " .. tostring(s.url or "")):lower()
            if hay:find(q, 1, true) then
                out[#out + 1] = s
            end
        end
        return out
    end

    -- ============================================================
    -- Audio Engine (Vault DB + HTTP Chunked + Multi-Speaker)
    -- ============================================================

    local function closeStream()
        if state.resp then
            pcall(state.resp.close)
            state.resp = nil
        end
        state.activeUrl = nil
        state.chunk = nil
        state.pendingBuf = nil
        state.resumeQueue = {}
        state.inFlight = {}
        state.inFlightStartMs = nil
        state.samplesPlayed = 0
        state.waitingSpeaker = false
        state.eof = false
        state.loadTimer = nil
        state.vaultMemData = nil
        state.vaultMemPos = 1
        state.vaultFactor = 1
        state.vaultFetch = nil
    end

    local function stopPlayback()
        closeStream()
        stopAllSpeakers(speakers)
        state.status = "stopped"
        state.bytesRead = 0
        state.totalBytes = nil
        state.dirty = true
        sendStatus()
    end

    local function inFlightSampleCount()
        local total = 0
        for i = 1, #state.inFlight do
            total = total + #state.inFlight[i]
        end
        return total
    end

    local function flushInFlightAsPlayed()
        state.samplesPlayed = (state.samplesPlayed or 0) + inFlightSampleCount()
        state.inFlight = {}
        state.inFlightStartMs = nil
    end

    local function getElapsedSec()
        local samples = state.samplesPlayed or 0
        if state.status == "playing" and state.inFlightStartMs and #state.inFlight > 0 then
            local totalIn = inFlightSampleCount()
            local dtMs = math.max(0, nowMs() - state.inFlightStartMs)
            samples = samples + math.min(totalIn, math.floor(dtMs * (PCM_RATE / 1000)))
        end
        return samples / PCM_RATE
    end

    local function snapshotPauseBuffers()
        local played = 0
        if state.inFlightStartMs and #state.inFlight > 0 then
            local totalIn = inFlightSampleCount()
            local dtMs = math.max(0, nowMs() - state.inFlightStartMs)
            played = math.min(totalIn, math.floor(dtMs * (PCM_RATE / 1000)))
        end
        local saved = {}
        local remToSkip = played
        for i = 1, #state.inFlight do
            local b = state.inFlight[i]
            local blen = #b
            if remToSkip >= blen then
                state.samplesPlayed = (state.samplesPlayed or 0) + blen
                remToSkip = remToSkip - blen
            else
                saved[#saved + 1] = b
                remToSkip = 0
            end
        end
        if state.pendingBuf then
            saved[#saved + 1] = state.pendingBuf
            state.pendingBuf = nil
        end
        for i = 1, #state.resumeQueue do
            saved[#saved + 1] = state.resumeQueue[i]
        end
        state.resumeQueue = saved
        state.inFlight = {}
        state.inFlightStartMs = nil
    end

    local function pushPending()
        if not state.pendingBuf then return true end
        if #speakers == 0 then return true end
        local ok, accepted = pcall(speakers[1].playAudio, state.pendingBuf, cfg.volume)
        if not ok then
            speakers = findSpeakers()
            if #speakers == 0 then
                state.status = "error"
                state.statusMsg = "Speaker lost"
                closeStream()
                state.dirty = true
                sendStatus()
                return false
            end
            return false
        end
        if not accepted then
            state.waitingSpeaker = true
            return false
        end
        for i = 2, #speakers do
            pcall(speakers[i].playAudio, state.pendingBuf, cfg.volume)
        end
        if #state.inFlight == 0 then
            state.inFlightStartMs = nowMs()
        end
        state.inFlight[#state.inFlight + 1] = state.pendingBuf
        local inSamples = inFlightSampleCount()
        while inSamples > SPEAKER_BUF_SAMPLES and #state.inFlight > 1 do
            local old = table.remove(state.inFlight, 1)
            inSamples = inSamples - #old
            state.samplesPlayed = (state.samplesPlayed or 0) + #old
            if state.inFlightStartMs then
                state.inFlightStartMs = math.min(nowMs(), state.inFlightStartMs + math.floor((#old / PCM_RATE) * 1000))
            end
        end
        state.pendingBuf = nil
        state.waitingSpeaker = false
        state.lastPushMs = nowMs()
        return true
    end

    local function safeHttpRequest(url, binary)
        if not http or not http.request then return false, "HTTP API disabled" end
        local ok, ret, err = pcall(http.request, { url = url, binary = (binary == true) })
        if ok and ret ~= false then return true end
        local firstErr = ok and err or ret
        local ok2, ret2, err2 = pcall(http.request, url, nil, nil, (binary == true))
        if ok2 and ret2 ~= false then return true end
        return false, tostring((ok2 and err2) or ret2 or firstErr or "HTTP blocked")
    end

    local function chunkBufferedBytes(ch)
        local n = 0
        if ch.data then n = n + math.max(0, #ch.data - ch.dataPos + 1) end
        for i = 1, #ch.dataQueue do
            n = n + #ch.dataQueue[i]
        end
        return n
    end

    local function getRespHeader(resp, targetName)
        if not resp or type(resp.getResponseHeaders) ~= "function" then return nil end
        local ok, hdrs = pcall(resp.getResponseHeaders)
        if not ok or type(hdrs) ~= "table" then return nil end
        local low = targetName:lower()
        for k, v in pairs(hdrs) do
            if tostring(k):lower() == low then return tostring(v) end
        end
        return nil
    end

    local function requestNextChunk()
        local ch = state.chunk
        if not ch or ch.phase ~= "chunk" or ch.eof or ch.pendingUrl then return end
        local reqSize = (ch.nextOffset == 0 and not ch.started) and FIRST_DL_CHUNK_SIZE or (ch.chunkSize or DL_CHUNK_SIZE)
        local url = ch.base .. "/chunk?id=" .. urlEncode(ch.id) .. "&offset=" .. tostring(ch.nextOffset) .. "&size=" .. tostring(reqSize)
        local okReq, reqErr = safeHttpRequest(url, true)
        if not okReq then
            if ch.retries < 3 then
                ch.retries = ch.retries + 1
                ch.pollTimer = os.startTimer(1.0)
            else
                closeStream()
                state.status = "error"
                state.statusMsg = trunc(reqErr or "Chunk err", 24)
                state.dirty = true
                sendStatus()
            end
            return
        end
        ch.lastReqSize = reqSize
        ch.pendingUrl = url
        ch.pendingAtMs = nowMs()
        state.activeUrl = url
        if not ch.started then
            local idx = math.floor(ch.nextOffset / math.max(1, ch.chunkSize or DL_CHUNK_SIZE)) + 1
            state.statusMsg = (ch.nextOffset == 0) and "Starting stream..." or ("Downloading chunk " .. idx .. "...")
            state.loadTimer = os.startTimer(45)
            state.dirty = true
            sendStatus()
        end
    end

    local function getBufferWindow(ch)
        if ch and ch.serverDone and ch.totalSize and ch.totalSize > 0 then
            local half = clamp(math.floor(ch.totalSize / 2), MIN_BUFFER_BYTES, MAX_BUFFER_BYTES)
            local quarter = math.max(64 * 1024, math.floor(half / 2))
            return half, quarter
        end
        return 384 * 1024, 192 * 1024
    end

    local function maybePrefetchChunk()
        local ch = state.chunk
        if not ch or ch.phase ~= "chunk" or ch.eof or ch.pendingUrl or ch.pollTimer then return end
        local buffered = chunkBufferedBytes(ch)
        local targetBytes, refillBytes = getBufferWindow(ch)
        if buffered >= targetBytes then
            ch.filling = false
            return
        end
        if buffered <= refillBytes then
            ch.filling = true
        end
        if ch.filling then
            requestNextChunk()
        end
    end

    local function pumpOneChunk()
        if state.status ~= "playing" or (not state.resp and not state.vaultMemData and not state.chunk) then return end
        if #speakers == 0 then
            speakers = findSpeakers()
            if #speakers == 0 then
                state.status = "error"
                state.statusMsg = "No speaker attached"
                closeStream()
                state.dirty = true
                sendStatus()
                return
            end
        end
        if not decoder then
            decoder = makeDecoder()
            if not decoder then
                state.status = "error"
                state.statusMsg = "No DFPWM decoder"
                closeStream()
                state.dirty = true
                sendStatus()
                return
            end
        end
        if state.pendingBuf then
            if not pushPending() then return end
        end
        if #state.resumeQueue > 0 then
            state.pendingBuf = table.remove(state.resumeQueue, 1)
            pushPending()
            return
        end
        if state.eof then
            if #state.inFlight == 0 then return "eof" end
            return
        end
        local chunk = nil
        if state.vaultMemData then
            local memLen = #state.vaultMemData
            if state.vaultMemPos > memLen then
                state.eof = true
                if #state.inFlight == 0 then return "eof" end
                return
            end
            local step = math.max(512, math.floor(CHUNK_SIZE / math.max(1, state.vaultFactor or 1)))
            chunk = state.vaultMemData:sub(state.vaultMemPos, state.vaultMemPos + step - 1)
            state.vaultMemPos = state.vaultMemPos + #chunk
        elseif state.chunk then
            local ch = state.chunk
            if not ch.data or ch.dataPos > #ch.data then
                if #ch.dataQueue > 0 then
                    ch.data = table.remove(ch.dataQueue, 1)
                    ch.dataPos = 1
                else
                    ch.data = nil
                    if ch.eof then
                        state.eof = true
                        if #state.inFlight == 0 then return "eof" end
                        return
                    end
                    maybePrefetchChunk()
                    return
                end
            end
            chunk = ch.data:sub(ch.dataPos, ch.dataPos + CHUNK_SIZE - 1)
            ch.dataPos = ch.dataPos + #chunk
            maybePrefetchChunk()
        else
            local okR, raw = pcall(state.resp.read, CHUNK_SIZE)
            if not okR then
                state.status = "error"
                state.statusMsg = "Stream read error"
                closeStream()
                state.dirty = true
                sendStatus()
                return
            end
            chunk = raw
        end
        if not chunk or #chunk == 0 then
            state.eof = true
            if state.bytesRead == 0 then
                state.status = "error"
                state.statusMsg = "Empty stream (YT err)"
                closeStream()
                state.dirty = true
                sendStatus()
                return "error"
            end
            return "eof"
        end
        state.bytesRead = state.bytesRead + #chunk
        local okD, buf = pcall(decoder, chunk)
        if not okD or not buf then
            state.status = "error"
            state.statusMsg = "Bad DFPWM data"
            closeStream()
            state.dirty = true
            sendStatus()
            return
        end
        local fac = state.vaultMemData and (state.vaultFactor or 1) or 1
        if fac > 1 then
            local up = {}
            local j = 0
            for i = 1, #buf do
                local s = buf[i]
                for _ = 1, fac do
                    j = j + 1
                    up[j] = s
                end
            end
            buf = up
        end
        state.pendingBuf = buf
        pushPending()
    end

    local function pumpAudio()
        for _ = 1, MAX_PUMP_BURST do
            if state.status ~= "playing" or state.waitingSpeaker then break end
            local r = pumpOneChunk()
            if r == "eof" then return "eof" end
            if r == "error" then return "error" end
            if state.waitingSpeaker then break end
            if state.chunk and not state.chunk.data and #state.chunk.dataQueue == 0 and not state.chunk.eof and #state.resumeQueue == 0 then
                break
            end
            if state.eof and #state.inFlight == 0 and not state.pendingBuf and #state.resumeQueue == 0 then
                return "eof"
            end
        end
        return nil
    end

    local function startHttpStream(trk)
        if not trk or not isValidHttpUrl(trk.url) then
            state.status = "error"
            state.statusMsg = "Song not in Vault"
            state.dirty = true
            sendStatus()
            return
        end
        if not http or not http.request then
            state.status = "error"
            state.statusMsg = "HTTP API disabled"
            state.dirty = true
            sendStatus()
            return
        end
        local playUrl, ytErr = resolvePlayUrl(trk.url, cfg)
        if not playUrl then
            state.status = "error"
            state.statusMsg = ytErr or "No Stream API"
            state.dirty = true
            sendStatus()
            return
        end

        local function startLegacyBoxStream()
            local okReq, reqErr = safeHttpRequest(playUrl, true)
            if not okReq then
                state.status = "error"
                state.statusMsg = trunc(reqErr or "HTTP blocked", 24)
                state.dirty = true
                sendStatus()
                return
            end
            state.chunk = nil
            state.activeUrl = playUrl
            state.status = "loading"
            state.statusMsg = "Converting (~35-60s)..."
            state.loadTimer = os.startTimer(125)
            state.dirty = true
            sendStatus()
        end

        decoder = makeDecoder()
        local ytId = extractYouTubeId(trk.url)
        local base = ytId and extractApiBase(getEffectiveStreamApi(cfg)) or nil
        if ytId and base then
            local prepUrl = base .. "/prepare?id=" .. urlEncode(ytId)
            local okReq = safeHttpRequest(prepUrl, false)
            if okReq then
                state.chunk = {
                    base = base,
                    id = ytId,
                    fallbackUrl = playUrl,
                    phase = "prepare",
                    prepStartMs = nowMs(),
                    pendingUrl = prepUrl,
                    pollTimer = nil,
                    chunkSize = DL_CHUNK_SIZE,
                    totalSize = nil,
                    nextOffset = 0,
                    data = nil,
                    dataPos = 1,
                    dataQueue = {},
                    eof = false,
                    serverDone = false,
                    filling = true,
                    retries = 0,
                    started = false,
                }
                state.activeUrl = prepUrl
                state.status = "loading"
                state.statusMsg = "Preparing stream..."
                state.loadTimer = os.startTimer(45)
                state.dirty = true
                sendStatus()
                return
            end
        end
        startLegacyBoxStream()
    end

    local function startTrackAt(idx)
        if idx < 1 or idx > #state.queue then
            stopPlayback()
            return
        end
        local trk = state.queue[idx]
        state.qIndex = idx
        closeStream()
        stopAllSpeakers(speakers)
        state.bytesRead = 0
        state.totalBytes = trk.duration and (trk.duration * DFPWM_BYTES_PER_SEC) or nil
        state.statusMsg = ""

        speakers = findSpeakers()
        if #speakers == 0 then
            state.status = "error"
            state.statusMsg = "No speaker attached"
            state.dirty = true
            sendStatus()
            return
        end

        if isValidHttpUrl(trk.url) then
            local _, changed = mergeTracksIntoBox({ trk }, false)
            if changed then pushTracksToHub({ trk }, false) end
        end

        local vSongId, vTarget = findVaultMatch(trk)
        if vSongId and vTarget then
            modems = openModems()
            if rednet and rednet.isOpen and rednet.isOpen() then
                state.vaultFetch = {
                    id = tostring(vSongId),
                    trk = trk,
                    target = vTarget,
                    pieces = {},
                    expected = nil,
                    got = 0,
                    timer = os.startTimer(8.0),
                }
                state.status = "loading"
                state.statusMsg = "Loading from Vault DB..."
                state.dirty = true
                sendStatus()
                pcall(rednet.send, vTarget, { cmd = "get", id = tostring(vSongId) }, VAULT_PROTOCOL)
                return
            end
        end

        startHttpStream(trk)
    end

    local function playNext(auto)
        if #state.queue == 0 then
            stopPlayback()
            return
        end
        if auto and cfg.loop == "song" and state.qIndex >= 1 then
            startTrackAt(state.qIndex)
            return
        end
        if cfg.shuffle and #state.queue > 1 then
            local nxt = state.qIndex
            local tries = 0
            while nxt == state.qIndex and tries < 10 do
                nxt = math.random(1, #state.queue)
                tries = tries + 1
            end
            startTrackAt(nxt)
            return
        end
        if state.qIndex < #state.queue then
            startTrackAt(state.qIndex + 1)
        elseif cfg.loop == "queue" or not auto then
            startTrackAt(1)
        else
            stopPlayback()
            state.statusMsg = "End of queue"
            sendStatus()
        end
    end

    local function playPrev()
        if #state.queue == 0 then return end
        if getElapsedSec() > 3 then
            startTrackAt(state.qIndex)
        elseif state.qIndex > 1 then
            startTrackAt(state.qIndex - 1)
        else
            startTrackAt(#state.queue)
        end
    end

    local function enqueue(track, playNow)
        local item = cleanTrack(track)
        if not item then
            setToast("Invalid song URL", 2.0)
            return false
        end
        if #state.queue >= MAX_QUEUE then
            setToast("Queue full!", 2.0)
            return false
        end
        state.queue[#state.queue + 1] = item
        if isValidHttpUrl(item.url) then
            local _, changed = mergeTracksIntoBox({ item }, false)
            if changed then pushTracksToHub({ item }, false) end
        end
        if playNow or state.qIndex == 0 then
            startTrackAt(#state.queue)
        else
            setToast("Queued: " .. trunc(item.title, 18), 1.8)
            sendStatus()
        end
        state.dirty = true
        return true
    end

    local function togglePlayPause()
        if state.status == "playing" then
            snapshotPauseBuffers()
            state.status = "paused"
            state.waitingSpeaker = false
            stopAllSpeakers(speakers)
            state.dirty = true
            sendStatus()
        elseif state.status == "paused" then
            state.status = "playing"
            state.waitingSpeaker = false
            state.dirty = true
            sendStatus()
            local r = pumpAudio()
            if r == "eof" then playNext(true) end
        elseif state.status == "loading" then
            stopPlayback()
        elseif #state.queue > 0 then
            startTrackAt(state.qIndex >= 1 and state.qIndex or 1)
        elseif #boxLib.songs > 0 then
            enqueue(boxLib.songs[1], true)
        else
            setToast("No songs yet! Use [+URL] or [Find]", 2.2)
        end
    end

    local function cycleLoop()
        local cur = 1
        for i = 1, #LOOP_MODES do if LOOP_MODES[i] == cfg.loop then cur = i end end
        cfg.loop = LOOP_MODES[(cur % #LOOP_MODES) + 1]
        saveConfig(cfg)
        setToast("Loop: " .. cfg.loop:upper(), 1.4)
        sendStatus()
    end

    local function toggleShuffle()
        cfg.shuffle = not cfg.shuffle
        saveConfig(cfg)
        setToast("Shuffle: " .. (cfg.shuffle and "ON" or "OFF"), 1.4)
        sendStatus()
    end

    local function adjustVolume(delta)
        cfg.volume = clamp(math.floor((cfg.volume + delta) * 100 + 0.5) / 100, 0.0, 3.0)
        saveConfig(cfg)
        setToast("Vol: " .. math.floor(cfg.volume * 100 + 0.5) .. "%", 1.0)
        sendStatus()
    end

    -- ============================================================
    -- Keep-Alive Modals (Never Pause or Stutter Audio!)
    -- ============================================================

    local function writeAt(x, y, text, fg, bg)
        term.setCursorPos(x, y)
        if fg then term.setTextColor(fg) end
        if bg then term.setBackgroundColor(bg) end
        term.write(text)
    end

    local function fillLine(y, bg, fg, text)
        local w = term.getSize()
        term.setCursorPos(1, y)
        term.setBackgroundColor(bg or th.bg)
        term.setTextColor(fg or th.text)
        term.write(padRight(text or "", w))
    end

    local function addHit(x, y, w, h, action, data)
        hits[#hits + 1] = { x = x, y = y, w = w, h = h, action = action, data = data }
    end

    local function promptInput(title, label, defaultVal, hint)
        local w, h = term.getSize()
        local val = tostring(defaultVal or "")
        local cursor = #val
        local needsRedraw = true
        local function renderModal()
            w, h = term.getSize()
            local boxW = math.max(4, w - 4)
            local scrollX = math.max(0, cursor - boxW + 1)
            Storage.drawBuffered(term, uiBuf, function()
                term.setBackgroundColor(th.bg)
                term.clear()
                fillLine(1, th.panel, th.accent, " " .. trunc(title, w - 2))
                writeAt(2, 3, trunc(label, w - 2), th.text, th.bg)
                if hint and hint ~= "" then
                    writeAt(2, 4, trunc(hint, w - 2), th.muted, th.bg)
                end
                local vis = val:sub(scrollX + 1, scrollX + boxW)
                writeAt(2, 6, ">", th.accent, th.panel)
                writeAt(3, 6, padRight(vis, boxW), th.text, th.panel)
                fillLine(h, th.panel, th.muted, " Enter=OK  Esc/TapFooter=Cancel")
            end)
            term.setCursorPos(3 + math.min(boxW - 1, cursor - scrollX), 6)
            term.setTextColor(th.text)
            term.setBackgroundColor(th.panel)
            term.setCursorBlink(true)
        end
        local res = nil
        while true do
            ensureTimers()
            if needsRedraw then
                renderModal()
                needsRedraw = false
            end
            local ev, p1, p2, p3 = os.pullEvent()
            if ev == "char" then
                val = val:sub(1, cursor) .. tostring(p1) .. val:sub(cursor + 1)
                cursor = cursor + #tostring(p1)
                needsRedraw = true
            elseif ev == "paste" then
                local pasted = tostring(p1 or ""):gsub("[\r\n]+", " ")
                val = val:sub(1, cursor) .. pasted .. val:sub(cursor + 1)
                cursor = cursor + #pasted
                needsRedraw = true
            elseif ev == "key" then
                if p1 == keys.enter then
                    res = trim(val)
                    break
                elseif p1 == keys.escape then
                    res = nil
                    break
                elseif p1 == keys.backspace then
                    if cursor > 0 then
                        val = val:sub(1, cursor - 1) .. val:sub(cursor + 1)
                        cursor = cursor - 1
                        needsRedraw = true
                    end
                elseif p1 == keys.delete then
                    if cursor < #val then
                        val = val:sub(1, cursor) .. val:sub(cursor + 2)
                        needsRedraw = true
                    end
                elseif p1 == keys.left then
                    if cursor > 0 then cursor = cursor - 1; needsRedraw = true end
                elseif p1 == keys.right then
                    if cursor < #val then cursor = cursor + 1; needsRedraw = true end
                elseif p1 == keys.home then
                    if cursor ~= 0 then cursor = 0; needsRedraw = true end
                elseif p1 == keys["end"] then
                    if cursor ~= #val then cursor = #val; needsRedraw = true end
                end
            elseif ev == "mouse_click" then
                if p3 == h then
                    res = nil
                    break
                end
            elseif handleBgEvent then
                handleBgEvent(ev, p1, p2, p3)
            end
        end
        term.setCursorBlink(false)
        ensureTimers()
        state.dirty = true
        return res
    end

    local function chooseAction(title, subtitle, options)
        local w, h = term.getSize()
        local needsRedraw = true
        local rowHits = {}
        local function renderMenu()
            w, h = term.getSize()
            rowHits = {}
            Storage.drawBuffered(term, uiBuf, function()
                term.setBackgroundColor(th.bg)
                term.clear()
                fillLine(1, th.panel, th.accent, " " .. trunc(title, w - 2))
                if subtitle and subtitle ~= "" then
                    writeAt(2, 3, trunc(subtitle, w - 2), th.muted, th.bg)
                end
                local startY = (subtitle and subtitle ~= "") and 5 or 3
                for i = 1, #options do
                    local y = startY + (i - 1) * 2
                    if y >= h - 1 then break end
                    local opt = options[i]
                    local bg = opt.bg or th.panel
                    local fg = opt.fg or th.text
                    writeAt(2, y, padRight(" [" .. tostring(i) .. "] " .. opt.label, w - 2), fg, bg)
                    rowHits[#rowHits + 1] = { y = y, val = opt.value }
                end
                fillLine(h, th.panel, th.muted, " [1-9] Pick   [C/X/Esc] Cancel")
            end)
        end
        while true do
            ensureTimers()
            if needsRedraw then
                renderMenu()
                needsRedraw = false
            end
            local ev, p1, p2, p3 = os.pullEvent()
            if ev == "mouse_click" then
                if p3 == h then ensureTimers(); state.dirty = true; return nil end
                for i = 1, #rowHits do
                    if p3 == rowHits[i].y and p2 >= 2 and p2 <= w - 1 then
                        ensureTimers()
                        state.dirty = true
                        return rowHits[i].val
                    end
                end
            elseif ev == "char" then
                local ch = tostring(p1):lower()
                if ch == "c" or ch == "x" or ch == "q" then ensureTimers(); state.dirty = true; return nil end
                local num = tonumber(ch)
                if num and options[num] then ensureTimers(); state.dirty = true; return options[num].value end
            elseif ev == "key" then
                if p1 == keys.backspace or p1 == keys.escape then ensureTimers(); state.dirty = true; return nil end
            elseif handleBgEvent then
                handleBgEvent(ev, p1, p2, p3)
            end
        end
    end

    local function modalAddUrl()
        local url = promptInput("Add Song URL", "Paste YouTube or .dfpwm link:", "", "youtu.be / youtube.com / .dfpwm")
        if not url or url == "" then return end
        if not isValidHttpUrl(url) then
            setToast("URL must start http(s)://", 2.4)
            return
        end
        local guessed = guessTitleFromUrl(url)
        local title = promptInput("Track Title", "Song title:", guessed, "Leave blank for default")
        if title == nil then return end
        if title == "" then title = guessed end
        local artist = promptInput("Artist (Optional)", "Artist name:", "", "Leave blank to skip")
        if artist == nil then return end
        local trk = cleanTrack({ title = title, artist = artist, url = url })
        if not trk then return end

        local act = chooseAction("Add Track", trunc(trk.title, 28), {
            { label = "Play & Save to All Songs", value = "playsave", bg = th.accent, fg = colors.black },
            { label = "Play, Save & Store in Vault DB", value = "vaultplay", bg = colors.lime, fg = colors.black },
            { label = "Add to Queue Only", value = "queue" },
            { label = "Save to Songs Only", value = "save", bg = colors.cyan, fg = colors.black },
        })
        if act == "playsave" then
            saveBoxSong(trk, false)
            enqueue(trk, true)
            state.tab = "player"
        elseif act == "vaultplay" then
            saveBoxSong(trk, true)
            enqueue(trk, true)
            state.tab = "player"
        elseif act == "queue" then
            enqueue(trk, false)
        elseif act == "save" then
            local _, msg = saveBoxSong(trk, true)
            setToast(msg, 2.0)
        end
    end

    local function startSearch()
        local api = getEffectiveSearchApi(cfg)
        if api == "" then
            modalAddUrl()
            return
        end
        local q = promptInput("Search Music", "Song or artist:", state.searchQuery, "Uses Search API")
        if not q or q == "" then return end
        state.searchQuery = q
        local url
        if api:find("{q}", 1, true) then
            url = api:gsub("{q}", urlEncode(q))
        elseif api:find("?", 1, true) then
            url = api .. "&q=" .. urlEncode(q)
        else
            url = api .. "?q=" .. urlEncode(q)
        end
        if not http or not http.request then
            setToast("HTTP API disabled", 2.0)
            return
        end
        local ok, reqErr = safeHttpRequest(url, false)
        if not ok then
            setToast("Search err: " .. trunc(reqErr or "blocked", 16), 2.4)
            return
        end
        state.searchPendingUrl = url
        state.searchTimer = os.startTimer(48)
        state.searchResults = {}
        state.tab = "search"
        state.scroll = 0
        state.selected = 1
        setToast("Searching...", 2.0)
    end

    local function modalFilterSongs()
        local q = promptInput("Filter All Songs", "Search title, artist, or URL:", state.filterText, "Blank shows all songs")
        if q == nil then return end
        state.filterText = q
        state.selected = 1
        state.scroll = 0
        state.dirty = true
    end

    -- ============================================================
    -- Bluetooth Remote Protocol (100% compatible with CaveMusic)
    -- ============================================================

    local function checkAccess(msg, allowDirectRange)
        local dist = nil
        if cfg.x ~= nil and tonumber(msg.x) and tonumber(msg.y) and tonumber(msg.z) then
            dist = calcDist(cfg.x, cfg.y, cfg.z, tonumber(msg.x), tonumber(msg.y), tonumber(msg.z))
            if dist <= cfg.range then
                return true, dist, "gps"
            end
            return false, dist, "out_of_range"
        end
        if allowDirectRange and tonumber(msg.directDist) and tonumber(msg.directDist) <= cfg.range then
            return true, tonumber(msg.directDist), "modem"
        end
        if type(msg.pin) == "string" and msg.pin == cfg.pin then
            return true, dist, "pin"
        end
        return false, dist, (cfg.x == nil) and "need_pin" or "need_gps"
    end

    local function handleBoxMessage(senderID, msg)
        if type(msg) ~= "table" then return end
        local cmd = msg.cmd

        if cmd == "discover" then
            local dist = calcDist(cfg.x, cfg.y, cfg.z, tonumber(msg.x), tonumber(msg.y), tonumber(msg.z))
            local inRange = (dist ~= nil and dist <= cfg.range)
            local trk = currentTrack()
            pcall(rednet.send, senderID, {
                cmd = "discover_reply",
                boxID = os.getComputerID(),
                name = cfg.name,
                range = cfg.range,
                x = cfg.x, y = cfg.y, z = cfg.z,
                hasGps = (cfg.x ~= nil),
                dist = dist,
                inRange = inRange,
                needsPin = (cfg.x == nil) or (not inRange and dist == nil),
                speakers = #speakers,
                status = state.status,
                title = trk and trk.title or "",
                volume = cfg.volume,
                controller = state.controllerName or "",
            }, BOX_PROTOCOL)
            return
        end

        if cmd == "pair" then
            local ok, dist, reason = checkAccess(msg, true)
            if not ok then
                local errText = "Out of range"
                if reason == "out_of_range" and dist then
                    errText = string.format("Too far (%.1fm > %dm)", dist, cfg.range)
                elseif reason == "need_pin" then
                    errText = "Enter 4-digit Box PIN"
                elseif reason == "need_gps" then
                    errText = "No GPS fix (use PIN)"
                end
                pcall(rednet.send, senderID, { cmd = "pair_result", ok = false, reason = reason, error = errText, dist = dist }, BOX_PROTOCOL)
                return
            end
            state.controllerID = senderID
            state.controllerName = trunc(trim(msg.from or ("PC #" .. senderID)), 16)
            state.controllerSeen = os.clock()
            state.notice = "Paired: " .. state.controllerName
            state.dirty = true
            pcall(rednet.send, senderID, {
                cmd = "pair_result",
                ok = true,
                boxID = os.getComputerID(),
                name = cfg.name,
                range = cfg.range,
                dist = dist,
                via = reason,
                state = buildStatusPayload(),
            }, BOX_PROTOCOL)
            return
        end

        if cmd == "unpair" then
            if state.controllerID == senderID then
                state.controllerID = nil
                state.controllerName = nil
                state.notice = "BT device disconnected"
                state.dirty = true
            end
            return
        end

        if state.controllerID ~= senderID then
            local ok = checkAccess(msg, false)
            if not ok then return end
            state.controllerID = senderID
            state.controllerName = trunc(trim(msg.from or ("PC #" .. senderID)), 16)
        end
        state.controllerSeen = os.clock()

        if cmd == "status_request" then
            sendStatus(senderID)
        elseif cmd == "load_queue" then
            local newQ = {}
            if type(msg.queue) == "table" then
                for i = 1, math.min(#msg.queue, MAX_QUEUE) do
                    local c = cleanTrack(msg.queue[i])
                    if c then newQ[#newQ + 1] = c end
                end
            end
            if #newQ > 0 then
                state.queue = newQ
                local _, chg = mergeTracksIntoBox(newQ, false)
                if chg then pushTracksToHub(newQ, false) end
                local idx = clamp(math.floor(tonumber(msg.index) or 1), 1, #state.queue)
                if msg.volume ~= nil then cfg.volume = clamp(tonumber(msg.volume) or cfg.volume, 0.0, 3.0) end
                if msg.loop == "off" or msg.loop == "queue" or msg.loop == "song" then cfg.loop = msg.loop end
                if msg.shuffle ~= nil then cfg.shuffle = (msg.shuffle == true) end
                saveConfig(cfg)
                startTrackAt(idx)
                state.notice = "Streaming from " .. (state.controllerName or "phone")
                state.dirty = true
            end
        elseif cmd == "add_track" then
            local c = cleanTrack(msg.track)
            if c and #state.queue < MAX_QUEUE then
                state.queue[#state.queue + 1] = c
                local _, chg = mergeTracksIntoBox({ c }, false)
                if chg then pushTracksToHub({ c }, false) end
                if msg.playNow or state.qIndex == 0 then
                    startTrackAt(#state.queue)
                else
                    sendStatus(senderID)
                end
                state.dirty = true
            end
        elseif cmd == "play" then
            if state.status == "paused" then togglePlayPause()
            elseif msg.index then startTrackAt(clamp(math.floor(tonumber(msg.index) or 1), 1, #state.queue))
            elseif #state.queue > 0 then startTrackAt(state.qIndex >= 1 and state.qIndex or 1)
            end
        elseif cmd == "pause" then
            if state.status == "playing" then togglePlayPause() end
        elseif cmd == "toggle" then
            togglePlayPause()
        elseif cmd == "stop" then
            stopPlayback()
        elseif cmd == "next" then
            playNext(false)
        elseif cmd == "prev" then
            playPrev()
        elseif cmd == "volume" then
            cfg.volume = clamp(math.floor((tonumber(msg.volume) or cfg.volume) * 100 + 0.5) / 100, 0.0, 3.0)
            saveConfig(cfg)
            state.dirty = true
            sendStatus(senderID)
        elseif cmd == "loop" then
            if msg.loop == "off" or msg.loop == "queue" or msg.loop == "song" then
                cfg.loop = msg.loop
                saveConfig(cfg)
                state.dirty = true
                sendStatus(senderID)
            end
        elseif cmd == "shuffle" then
            cfg.shuffle = (msg.shuffle == true)
            saveConfig(cfg)
            state.dirty = true
            sendStatus(senderID)
        elseif cmd == "jump" then
            local i = math.floor(tonumber(msg.index) or 0)
            if state.queue[i] then startTrackAt(i) end
        elseif cmd == "remove" then
            local i = math.floor(tonumber(msg.index) or 0)
            if state.queue[i] then
                table.remove(state.queue, i)
                if #state.queue == 0 then
                    state.qIndex = 0
                    stopPlayback()
                elseif i == state.qIndex then
                    state.qIndex = math.min(i, #state.queue)
                    if state.status == "playing" or state.status == "loading" then
                        startTrackAt(state.qIndex)
                    end
                elseif i < state.qIndex then
                    state.qIndex = state.qIndex - 1
                end
                state.dirty = true
                sendStatus(senderID)
            end
        elseif cmd == "clear" then
            state.queue = {}
            state.qIndex = 0
            stopPlayback()
        end
    end

    -- ============================================================
    -- Rendering (Responsive 26x20 .. 51x19 .. Monitor Screens)
    -- ============================================================

    local function drawHeader(w)
        fillLine(1, th.panel, th.accent, "")
        writeAt(2, 1, trunc(cfg.name, math.max(8, w - 18)), th.accent, th.panel)
        local spkTxt = (#speakers > 0) and (#speakers .. "S") or "0S!"
        local spkCol = (#speakers > 0) and th.ok or th.err
        local vTxt = (#state.vaultSongs > 0 or state.vaultGatewayID) and ("V" .. #state.vaultSongs) or "V-"
        local vCol = (#state.vaultSongs > 0 or state.vaultGatewayID) and th.ok or th.muted
        local statusBadge = spkTxt .. " " .. vTxt
        local xQuit = w - 2
        local xBadge = xQuit - #statusBadge - 1
        if xBadge > 12 then
            writeAt(xBadge, 1, spkTxt, spkCol, th.panel)
            writeAt(xBadge + #spkTxt + 1, 1, vTxt, vCol, th.panel)
            addHit(xBadge, 1, #statusBadge, 1, "sync")
        end
        writeAt(xQuit, 1, "[X]", th.err, th.panel)
        addHit(xQuit, 1, 3, 1, "quit")
    end

    local function drawTabs(w)
        fillLine(2, th.bg, th.muted, "")
        local tabs = {
            { id = "player", lbl = "Play" },
            { id = "songs", lbl = "Songs:" .. #boxLib.songs },
            { id = "queue", lbl = "Q:" .. #state.queue },
            { id = "search", lbl = "Find" },
            { id = "cfg", lbl = "Cfg" },
        }
        local avail = math.max(15, w - 2)
        local x = 2
        for i = 1, #tabs do
            local t = tabs[i]
            local active = (state.tab == t.id)
            local bg = active and th.accent or th.panel
            local fg = active and colors.black or th.text
            local nextX = 2 + math.floor((avail * i) / #tabs)
            local cellW = math.max(4, nextX - x - (i < #tabs and 1 or 0))
            local txt = padRight(" " .. t.lbl, cellW)
            writeAt(x, 2, txt, fg, bg)
            addHit(x, 2, #txt, 1, "tab", t.id)
            x = x + cellW + 1
        end
    end

    local function drawPlayer(w, h)
        local trk = currentTrack()
        local innerW = math.max(10, w - 2)

        for y = 4, 7 do
            writeAt(2, y, string.rep(" ", innerW), th.text, th.panel)
        end
        local stLabel = state.status:upper()
        local stCol = th.muted
        if state.status == "playing" then stLabel = "PLAYING"; stCol = th.ok
        elseif state.status == "paused" then stLabel = "PAUSED"; stCol = th.warn
        elseif state.status == "loading" then stLabel = "BUFFERING"; stCol = colors.cyan
        elseif state.status == "error" then stLabel = "ERROR"; stCol = th.err
        end
        local btTag = state.controllerName and (" [BT:" .. trunc(state.controllerName, 10) .. "]") or (" [PIN:" .. cfg.pin .. " #" .. os.getComputerID() .. "]")
        writeAt(3, 4, trunc(stLabel .. btTag, innerW - 7), stCol, th.panel)
        if #state.queue > 0 then
            local qPos = state.qIndex .. "/" .. #state.queue
            writeAt(w - #qPos - 1, 4, qPos, th.muted, th.panel)
        end

        if trk then
            writeAt(3, 5, trunc(trk.title, innerW - 2), th.text, th.panel)
            local sub = (trk.artist and trk.artist ~= "") and trk.artist or trk.url
            writeAt(3, 6, trunc(sub, innerW - 2), th.muted, th.panel)
            local vId = findVaultMatch(trk)
            local infoLine = (state.status == "error" and state.statusMsg ~= "") and state.statusMsg
                or (state.status == "loading" and state.statusMsg ~= "") and state.statusMsg
                or (vId and "* Source: CaveVault DB (Instant)" or (isValidHttpUrl(trk.url) and "+ Source: Stream URL ([V] to Vault)" or "Ready"))
            local infoCol = (state.status == "error") and th.err or (vId and th.ok or colors.cyan)
            writeAt(3, 7, trunc(infoLine, innerW - 2), infoCol, th.panel)
        else
            writeAt(3, 5, trunc("Nothing playing - " .. #boxLib.songs .. " songs ready!", innerW - 2), th.text, th.panel)
            local spkDesc = (#speakers == 0) and "NO SPEAKER ATTACHED!" or (#speakers == 1 and "1 speaker ready" or (#speakers .. " wired speakers (mall mode)"))
            writeAt(3, 6, trunc(spkDesc, innerW - 2), #speakers > 0 and colors.cyan or th.err, th.panel)
            writeAt(3, 7, trunc(state.notice, innerW - 2), th.muted, th.panel)
        end

        -- Equalizer (rows 9..10)
        if h >= 18 then
            local barCount = math.min(12, math.max(6, math.floor((innerW - 2) / 3)))
            local eqStart = math.floor((w - barCount * 3) / 2) + 1
            for i = 1, barCount do
                local level = 0
                if state.status == "playing" then
                    level = ((state.eqBars[((i - 1) % #state.eqBars) + 1] + (i % 2)) % 3) + 1
                elseif state.status == "loading" then
                    level = ((state.eqTick + i) % 2) + 1
                end
                local bx = eqStart + (i - 1) * 3
                local colTop = (level >= 3) and th.warn or colors.cyan
                local colBot = (level >= 1) and th.ok or th.panel
                writeAt(bx, 9, (level >= 3) and "##" or (level == 2 and "__" or "  "), colTop, th.bg)
                writeAt(bx, 10, (level >= 1) and "##" or "..", colBot, th.bg)
            end
        end

        -- Progress bar (rows 12..13)
        local bps = state.vaultMemData and math.max(1, DFPWM_BYTES_PER_SEC / math.max(1, state.vaultFactor or 1)) or DFPWM_BYTES_PER_SEC
        local elapsed = getElapsedSec()
        local totalSec = state.totalBytes and (state.totalBytes / bps) or nil
        local barW = math.max(6, innerW - 2)
        local ratio = 0
        local timeRight = "STREAM"
        if totalSec and totalSec > 0 then
            ratio = clamp(elapsed / totalSec, 0, 1)
            timeRight = fmtTime(totalSec)
        elseif state.status == "playing" or state.status == "paused" then
            ratio = (elapsed % 30) / 30
        end
        local filled = math.floor(barW * ratio + 0.5)
        if filled > 0 then
            local barDone = (state.status == "playing" or state.status == "paused")
                and (string.rep("=", math.max(0, filled - 1)) .. ">")
                or string.rep("=", filled)
            writeAt(3, 12, barDone, th.ok, th.bg)
        end
        writeAt(3 + filled, 12, string.rep("-", math.max(0, barW - filled)), th.panel, th.bg)
        writeAt(3, 13, fmtTime(elapsed), th.muted, th.bg)
        writeAt(w - #timeRight - 1, 13, timeRight, th.muted, th.bg)

        -- Transport + Mode Controls (row 15)
        local ppLbl = (state.status == "playing" or state.status == "loading") and "PAUS" or "PLAY"
        local controls = {
            { lbl = "|<", act = "prev", bg = th.panel, fg = th.text },
            { lbl = ppLbl, act = "toggle", bg = th.ok, fg = colors.black },
            { lbl = "[]", act = "stop", bg = th.panel, fg = th.err },
            { lbl = ">|", act = "next", bg = th.panel, fg = th.text },
        }
        if w >= 42 then
            local lpShort = (cfg.loop == "queue") and "QUE" or ((cfg.loop == "song") and "SNG" or "OFF")
            controls[#controls + 1] = { lbl = "Lp:" .. lpShort, act = "loop", bg = (cfg.loop ~= "off") and colors.cyan or th.panel, fg = (cfg.loop ~= "off") and colors.black or th.muted }
            controls[#controls + 1] = { lbl = "Shf:" .. (cfg.shuffle and "ON" or "OF"), act = "shuffle", bg = cfg.shuffle and colors.lime or th.panel, fg = cfg.shuffle and colors.black or th.muted }
        end
        local totalCW = 0
        for i = 1, #controls do totalCW = totalCW + #controls[i].lbl + 2 + 1 end
        local cx = math.max(2, math.floor((w - totalCW + 1) / 2) + 1)
        for i = 1, #controls do
            local c = controls[i]
            local txt = " " .. c.lbl .. " "
            if cx + #txt - 1 <= w - 1 then
                writeAt(cx, 15, txt, c.fg, c.bg)
                addHit(cx, 15, #txt, 1, c.act)
                cx = cx + #txt + 1
            end
        end

        -- Volume Bar (row 17)
        if h >= 19 then
            local volPct = math.floor(cfg.volume * 100 + 0.5)
            writeAt(2, 17, "[-]", th.text, th.panel)
            addHit(2, 17, 3, 1, "vol_down")
            writeAt(w - 3, 17, "[+]", th.text, th.panel)
            addHit(w - 3, 17, 3, 1, "vol_up")
            local vbW = math.max(4, w - 15)
            local vf = math.floor(vbW * clamp(cfg.volume / 3.0, 0, 1) + 0.5)
            writeAt(6, 17, string.rep("#", vf), (volPct > 150) and th.warn or colors.cyan, th.bg)
            writeAt(6 + vf, 17, string.rep("-", math.max(0, vbW - vf)), th.panel, th.bg)
            writeAt(w - 8, 17, string.format("%3d%%", volPct), th.text, th.bg)
        end

        -- Quick Actions Row (row h - 1)
        local qBtns = {
            { lbl = "+URL", act = "add_url", fg = th.accent },
            { lbl = "Find", act = "search", fg = colors.yellow },
            { lbl = "Songs(" .. #boxLib.songs .. ")", act = "go_songs", fg = th.ok },
            { lbl = "Sync", act = "sync", fg = colors.cyan },
        }
        if trk and isValidHttpUrl(trk.url) and not findVaultMatch(trk) then
            qBtns[#qBtns + 1] = { lbl = "ToVault", act = "vault_cur", fg = colors.lime }
        end
        local qx = 2
        for i = 1, #qBtns do
            local b = qBtns[i]
            local txt = "[" .. b.lbl .. "]"
            if qx + #txt - 1 <= w - 1 then
                writeAt(qx, h - 1, txt, b.fg, th.panel)
                addHit(qx, h - 1, #txt, 1, b.act)
                qx = qx + #txt + 1
            end
        end
    end

    local function drawListView(w, h, title, items, emptyHint, buttons, renderRow, rowAction, extraTopBtn)
        fillLine(3, th.bg, th.accent, " " .. trunc(title, w - 12))
        if extraTopBtn then
            local bx = w - #extraTopBtn.lbl - 1
            writeAt(bx, 3, extraTopBtn.lbl, extraTopBtn.fg or colors.black, extraTopBtn.bg or th.panel)
            addHit(bx, 3, #extraTopBtn.lbl, 1, extraTopBtn.act)
        end

        local listTop = 4
        local listBot = h - 3
        local visible = math.max(1, listBot - listTop + 1)
        local maxScroll = math.max(0, #items - visible)
        local hasScrollBar = (maxScroll > 0)
        local rowW = hasScrollBar and (w - 3) or (w - 2)

        if #items == 0 then
            writeAt(2, listTop + 1, trunc(emptyHint, w - 2), th.muted, th.bg)
        else
            state.selected = clamp(state.selected, 1, #items)
            if state.selected <= state.scroll then state.scroll = state.selected - 1 end
            if state.selected > state.scroll + visible then state.scroll = state.selected - visible end
            state.scroll = clamp(state.scroll, 0, maxScroll)

            for i = 1, visible do
                local idx = state.scroll + i
                local y = listTop + i - 1
                if idx <= #items then
                    local isSel = (idx == state.selected)
                    local txt, fg, bg = renderRow(idx, items[idx], isSel, rowW)
                    writeAt(2, y, padRight(txt, rowW), fg, bg)
                    addHit(2, y, rowW, 1, rowAction, idx)
                end
            end

            if hasScrollBar then
                local trackH = math.max(1, visible - 2)
                local thumbPos = (trackH > 1) and math.floor((state.scroll / maxScroll) * (trackH - 1) + 0.5) or 0
                for sy = listTop, listBot do
                    if sy == listTop then
                        writeAt(w, sy, "^", colors.black, state.scroll > 0 and th.accent or colors.gray)
                        addHit(w, sy, 1, 1, "scroll_up")
                    elseif sy == listBot then
                        writeAt(w, sy, "v", colors.black, state.scroll < maxScroll and th.accent or colors.gray)
                        addHit(w, sy, 1, 1, "scroll_dn")
                    else
                        local ti = sy - (listTop + 1)
                        local isThumb = (ti == thumbPos)
                        writeAt(w, sy, isThumb and "#" or "|", isThumb and colors.black or th.muted, isThumb and th.warn or colors.gray)
                    end
                end
            end
        end

        fillLine(h - 1, th.bg, th.text, "")
        local x = 2
        for i = 1, #buttons do
            local b = buttons[i]
            local txt = "[" .. b.lbl .. "]"
            if x + #txt - 1 <= w - 1 then
                writeAt(x, h - 1, txt, b.fg or th.text, b.bg or th.panel)
                addHit(x, h - 1, #txt, 1, b.act)
                x = x + #txt + 1
            end
        end
    end

    local function drawCfg(w, h)
        local gpsTxt = cfg.x and string.format("%.0f, %.0f, %.0f (range %dm)", cfg.x, cfg.y, cfg.z, cfg.range)
            or "No GPS (uses PIN)"
        local rows = {
            { lbl = "Box Name:     " .. cfg.name, act = "cfg_name" },
            { lbl = "BT Pair PIN:  " .. cfg.pin .. "  (ID #" .. os.getComputerID() .. ")", act = "cfg_pin" },
            { lbl = "BT Range/GPS: " .. gpsTxt, act = "cfg_gps" },
            { lbl = "Connected BT: " .. (state.controllerName or "None (Tap to refresh)"), act = "cfg_bt" },
            { lbl = "Speakers:     " .. (#speakers > 0 and (#speakers .. " wired (mall mode)") or "NONE ATTACHED!"), act = "cfg_spk" },
            { lbl = "CaveVault DB: " .. #state.vaultSongs .. " songs (" .. (state.vaultCount or 0) .. " vaults)", act = "sync" },
            { lbl = "Hub Catalog:  " .. (state.hubConnected and ("Synced (" .. state.hubCount .. " songs)") or (state.hubID and ("Hub #" .. state.hubID) or "Searching...")), act = "sync" },
            { lbl = "Search API:   " .. (cfg.searchApi ~= "" and trunc(cfg.searchApi, 22) or "(default config)"), act = "cfg_sapi" },
            { lbl = "Stream API:   " .. (cfg.streamApi ~= "" and trunc(cfg.streamApi, 22) or "(default config)"), act = "cfg_stapi" },
            { lbl = "Check Software Update (Role 5)", act = "cfg_upd" },
        }
        drawListView(
            w, h,
            "Music Box Settings & Network",
            rows,
            "",
            {
                { lbl = "Edit", act = "cfg_exec", bg = th.accent, fg = colors.black },
                { lbl = "SyncAll", act = "sync", fg = colors.lime },
                { lbl = "RefSpk", act = "cfg_spk", fg = colors.cyan },
                { lbl = "Back", act = "go_player" },
            },
            function(idx, r, isSel)
                return " " .. r.lbl, isSel and colors.black or th.text, isSel and th.accent or th.bg
            end,
            "cfg_select"
        )
    end

    local function drawFooter(w, h)
        fillLine(h, th.panel, th.muted, "")
        if state.toast ~= "" and os.clock() < state.toastUntil then
            writeAt(2, h, trunc(state.toast, w - 2), th.warn, th.panel)
            return
        end
        local hint = (w >= 48)
            and " [Spc]Play [N]xt [S]tp [+/-]Vol [A]+URL [F]ind [R]Sync [Q]uit"
            or " [Spc] [N]xt [A]+URL [F]ind [R]Sync [Q]uit"
        writeAt(1, h, trunc(hint, w), th.muted, th.panel)
    end

    local function draw()
        Storage.drawBuffered(term, uiBuf, function()
            local w, h = term.getSize()
            hits = {}
            term.setBackgroundColor(th.bg)
            term.clear()
            drawHeader(w)
            drawTabs(w)

            if state.tab == "player" then
                drawPlayer(w, h)
            elseif state.tab == "songs" then
                local list = filteredSongs()
                local fLbl = (state.filterText ~= "") and ("Flt:" .. trunc(state.filterText, 8)) or "Filter"
                local title = (state.filterText ~= "") and ("Filter(" .. #list .. "): " .. state.filterText) or ("All Songs (" .. #list .. ")")
                drawListView(
                    w, h,
                    title,
                    list,
                    state.filterText ~= "" and "No matching songs." or "No songs yet. Tap [+URL] or [Sync].",
                    {
                        { lbl = "Play", act = "s_play", bg = th.ok, fg = colors.black },
                        { lbl = "+Q", act = "s_queue" },
                        { lbl = "All>Q", act = "s_playall", fg = colors.lime },
                        { lbl = "Vault", act = "s_vault", fg = colors.cyan },
                        { lbl = "+URL", act = "add_url", fg = th.accent },
                        { lbl = "Sync", act = "sync", fg = colors.yellow },
                        { lbl = "Del", act = "s_del", fg = th.err },
                    },
                    function(idx, trk, isSel, iw)
                        local vHit = (trk.vaultSongId ~= nil) or (findVaultMatch(trk) ~= nil)
                        local mark = vHit and "*" or "+"
                        local label = trk.title or "Track"
                        if trk.artist and trk.artist ~= "" and iw >= 24 then
                            local ar = trunc(trk.artist, 12)
                            label = trunc(label, iw - #ar - 5) .. " - " .. ar
                        end
                        local fg = isSel and colors.black or (vHit and colors.cyan or th.text)
                        local bg = isSel and th.accent or th.bg
                        return mark .. " " .. label, fg, bg
                    end,
                    "s_select",
                    { lbl = "[" .. fLbl .. "]", act = (state.filterText ~= "" and "s_clrfilter" or "s_filter"), fg = colors.black, bg = colors.yellow }
                )
            elseif state.tab == "queue" then
                drawListView(
                    w, h,
                    "Queue (" .. #state.queue .. ")",
                    state.queue,
                    "Queue empty. Add songs from Songs or Find.",
                    {
                        { lbl = "Play", act = "q_play", bg = th.ok, fg = colors.black },
                        { lbl = "Up", act = "q_up" },
                        { lbl = "Dn", act = "q_down" },
                        { lbl = "Rm", act = "q_del", fg = th.err },
                        { lbl = "Clr", act = "q_clr", fg = th.warn },
                    },
                    function(idx, trk, isSel)
                        local mark = (idx == state.qIndex) and "> " or "  "
                        local fg = isSel and colors.black or ((idx == state.qIndex) and th.ok or th.text)
                        local bg = isSel and th.accent or th.bg
                        if isSel and idx == state.qIndex then bg = colors.lime; fg = colors.black end
                        return mark .. (trk.title or "Track"), fg, bg
                    end,
                    "q_select"
                )
            elseif state.tab == "search" then
                local title = state.searchQuery ~= "" and ("Find: " .. trunc(state.searchQuery, 20)) or "Search YouTube / Stream"
                drawListView(
                    w, h,
                    title,
                    state.searchResults,
                    state.searchPendingUrl and "Searching..." or "Tap [Search] or [+URL] below!",
                    {
                        { lbl = "Search", act = "search", bg = th.accent, fg = colors.black },
                        { lbl = "Play", act = "sr_play", bg = th.ok, fg = colors.black },
                        { lbl = "+Q", act = "sr_queue" },
                        { lbl = "Save", act = "sr_save", fg = colors.cyan },
                        { lbl = "+URL", act = "add_url", fg = colors.yellow },
                    },
                    function(idx, trk, isSel, iw)
                        local label = trk.title or "Result"
                        if trk.artist and trk.artist ~= "" and iw >= 24 then
                            local ar = trunc(trk.artist, 12)
                            label = trunc(label, iw - #ar - 5) .. " - " .. ar
                        end
                        return " " .. label, isSel and colors.black or th.text, isSel and th.accent or th.bg
                    end,
                    "sr_select"
                )
            elseif state.tab == "cfg" then
                drawCfg(w, h)
            end

            drawFooter(w, h)
        end)
    end

    -- ============================================================
    -- Action Handlers
    -- ============================================================

    local function isDoubleTap(key)
        local now = os.clock()
        if state.lastTapKey == key and (now - state.lastTapTime) < 0.45 then
            state.lastTapKey = nil
            return true
        end
        state.lastTapKey = key
        state.lastTapTime = now
        return false
    end

    local function runCfgItem(idx)
        if idx == 1 then
            local nm = promptInput("Box Name", "Enter speaker box name:", cfg.name, "")
            if nm and nm ~= "" then cfg.name = trunc(nm, 22); saveConfig(cfg); setToast("Renamed!", 1.5) end
        elseif idx == 2 then
            local pn = promptInput("Pair PIN", "New 4-digit PIN:", cfg.pin, "Digits only (0000-9999)")
            if pn and pn:match("^%d%d%d%d$") then cfg.pin = pn; saveConfig(cfg); setToast("PIN updated!", 1.5) end
        elseif idx == 3 then
            local rg = promptInput("Bluetooth Range", "Range in blocks (2-64):", tostring(cfg.range), "")
            if rg and tonumber(rg) then cfg.range = clamp(math.floor(tonumber(rg)), 2, 64) end
            if tryAutoGps(cfg) then
                setToast("GPS: " .. cfg.x .. "," .. cfg.y .. "," .. cfg.z, 2.0)
            else
                saveConfig(cfg)
                setToast("Range saved (no GPS)", 1.8)
            end
        elseif idx == 4 then
            if state.controllerID then
                state.controllerID = nil
                state.controllerName = nil
                setToast("BT disconnected", 1.6)
            else
                setToast("Ready for CaveMusic BT", 1.6)
            end
        elseif idx == 5 then
            speakers = findSpeakers()
            modems = openModems()
            setToast("Speakers: " .. #speakers .. " | Modems: " .. #modems, 1.8)
        elseif idx == 6 or idx == 7 then
            syncAllSources(true)
            setToast("Syncing Vault & Hub...", 2.0)
        elseif idx == 8 then
            local v = promptInput("Search API URL", "JSON endpoint ({q} optional):", cfg.searchApi, "Blank uses config default")
            if v ~= nil then cfg.searchApi = trim(v); saveConfig(cfg); setToast("Search API saved", 1.5) end
        elseif idx == 9 then
            local v = promptInput("Stream API URL", "Stream endpoint ({id} optional):", cfg.streamApi, "Blank uses config default")
            if v ~= nil then cfg.streamApi = trim(v); saveConfig(cfg); setToast("Stream API saved", 1.5) end
        elseif idx == 10 then
            stopPlayback()
            local uOk2, Updater2 = pcall(require, "cave.os.updater")
            if uOk2 and Updater2 then
                Updater2.autoCheckAndUpdate("music_box", true)
            else
                setToast("Updater missing", 1.8)
            end
        end
    end

    local function handleAction(act, data)
        if act == "quit" then
            running = false
        elseif act == "tab" then
            state.tab = data
            state.scroll = 0
            state.selected = 1
        elseif act == "go_songs" then
            state.tab = "songs"; state.scroll = 0; state.selected = 1
        elseif act == "go_player" then
            state.tab = "player"
        elseif act == "toggle" then
            togglePlayPause()
        elseif act == "stop" then
            stopPlayback()
        elseif act == "next" then
            playNext(false)
        elseif act == "prev" then
            playPrev()
        elseif act == "vol_up" then
            adjustVolume(0.1)
        elseif act == "vol_down" then
            adjustVolume(-0.1)
        elseif act == "loop" then
            cycleLoop()
        elseif act == "shuffle" then
            toggleShuffle()
        elseif act == "add_url" then
            modalAddUrl()
        elseif act == "search" then
            startSearch()
        elseif act == "sync" then
            syncAllSources(true)
            setToast("Syncing Vault DB & Hub...", 2.0)
        elseif act == "vault_cur" then
            local trk = currentTrack()
            if trk then sendSaveToVault(trk) end

        -- Songs Tab actions
        elseif act == "s_select" then
            state.selected = data
            local list = filteredSongs()
            if isDoubleTap("s:" .. data) and list[data] then
                enqueue(list[data], true)
                state.tab = "player"
            end
        elseif act == "s_play" then
            local list = filteredSongs()
            if list[state.selected] then
                enqueue(list[state.selected], true)
                state.tab = "player"
            end
        elseif act == "s_queue" then
            local list = filteredSongs()
            if list[state.selected] then
                enqueue(list[state.selected], false)
            end
        elseif act == "s_playall" then
            local list = filteredSongs()
            if #list == 0 then
                setToast("No songs to play", 1.6)
                return
            end
            state.queue = {}
            for i = 1, math.min(#list, MAX_QUEUE) do
                local c = cleanTrack(list[i])
                if c then state.queue[#state.queue + 1] = c end
            end
            if cfg.shuffle and #state.queue > 1 then
                for i = #state.queue, 2, -1 do
                    local j = math.random(1, i)
                    state.queue[i], state.queue[j] = state.queue[j], state.queue[i]
                end
            end
            startTrackAt(1)
            state.tab = "player"
        elseif act == "s_vault" then
            local list = filteredSongs()
            if list[state.selected] then sendSaveToVault(list[state.selected]) end
        elseif act == "s_filter" then
            modalFilterSongs()
        elseif act == "s_clrfilter" then
            state.filterText = ""
            state.selected = 1
            state.scroll = 0
        elseif act == "s_del" then
            local list = filteredSongs()
            local trk = list[state.selected]
            if trk then
                local k = songKey(trk.url, trk.ytId, trk.vaultSongId)
                if k then boxLib.hidden[k] = true end
                for i = #boxLib.songs, 1, -1 do
                    local s = boxLib.songs[i]
                    if s == trk or (k and songKey(s.url, s.ytId, s.vaultSongId) == k) then
                        table.remove(boxLib.songs, i)
                        break
                    end
                end
                saveBoxLibrary(boxLib)
                state.selected = math.max(1, math.min(state.selected, #filteredSongs()))
                setToast("Removed from Box", 1.5)
            end

        -- Queue actions
        elseif act == "q_select" then
            state.selected = data
            if isDoubleTap("q:" .. data) and state.queue[data] then
                startTrackAt(data)
                state.tab = "player"
            end
        elseif act == "q_play" then
            if state.queue[state.selected] then
                startTrackAt(state.selected)
                state.tab = "player"
            end
        elseif act == "q_up" then
            local i = state.selected
            if i > 1 and state.queue[i] then
                state.queue[i], state.queue[i - 1] = state.queue[i - 1], state.queue[i]
                if state.qIndex == i then state.qIndex = i - 1
                elseif state.qIndex == i - 1 then state.qIndex = i end
                state.selected = i - 1
                sendStatus()
            end
        elseif act == "q_down" then
            local i = state.selected
            if i < #state.queue and state.queue[i] then
                state.queue[i], state.queue[i + 1] = state.queue[i + 1], state.queue[i]
                if state.qIndex == i then state.qIndex = i + 1
                elseif state.qIndex == i + 1 then state.qIndex = i end
                state.selected = i + 1
                sendStatus()
            end
        elseif act == "q_del" then
            local i = state.selected
            if state.queue[i] then
                table.remove(state.queue, i)
                if #state.queue == 0 then
                    state.qIndex = 0
                    stopPlayback()
                elseif i == state.qIndex then
                    state.qIndex = math.min(i, #state.queue)
                    if state.status == "playing" or state.status == "loading" then
                        startTrackAt(state.qIndex)
                    end
                elseif i < state.qIndex then
                    state.qIndex = state.qIndex - 1
                end
                state.selected = math.max(1, math.min(state.selected, #state.queue))
                sendStatus()
            end
        elseif act == "q_clr" then
            state.queue = {}
            state.qIndex = 0
            stopPlayback()
            setToast("Queue cleared", 1.5)

        -- Search results actions
        elseif act == "sr_select" then
            state.selected = data
            if isDoubleTap("sr:" .. data) and state.searchResults[data] then
                enqueue(state.searchResults[data], true)
                state.tab = "player"
            end
        elseif act == "sr_play" then
            local trk = state.searchResults[state.selected]
            if trk then enqueue(trk, true); state.tab = "player" end
        elseif act == "sr_queue" then
            local trk = state.searchResults[state.selected]
            if trk then enqueue(trk, false) end
        elseif act == "sr_save" then
            local trk = state.searchResults[state.selected]
            if trk then
                local _, msg = saveBoxSong(trk, true)
                setToast(msg, 2.0)
            end

        -- Cfg actions
        elseif act == "cfg_select" then
            state.selected = data
            if isDoubleTap("c:" .. data) then runCfgItem(data) end
        elseif act == "cfg_exec" then
            runCfgItem(state.selected)
        elseif act == "cfg_spk" then
            runCfgItem(5)
        end
        state.dirty = true
    end

    -- ============================================================
    -- Background Event Dispatcher & Startup Sync
    -- ============================================================

    state.lastAudioAtMs = nowMs()
    state.lastHbAtMs = nowMs()
    state.lastSyncAtMs = nowMs()
    audioTimer = os.startTimer(0.20)
    hbTimer = os.startTimer(0.5)
    syncTimer = os.startTimer(25)

    -- Immediate non-blocking discovery of all Vaults + Hub catalog
    syncAllSources(true)

    handleBgEvent = function(ev, p1, p2, p3)
        if ev == "rednet_message" then
            local senderID, msg, proto = p1, p2, p3
            if proto == BOX_PROTOCOL and type(msg) == "table" then
                handleBoxMessage(senderID, msg)
                return true
            elseif proto == VAULT_PROTOCOL and type(msg) == "table" then
                if msg.cmd == "db_pong" then
                    state.vaultGatewayID = msg.vaultID or senderID
                    state.vaultCount = tonumber(msg.vaultCount) or math.max(1, state.vaultCount)
                    if #state.pendingVaultSaves > 0 then
                        local list = state.pendingVaultSaves
                        state.pendingVaultSaves = {}
                        for i = 1, #list do
                            pcall(rednet.send, state.vaultGatewayID, {
                                cmd = "save",
                                url = list[i].url,
                                title = list[i].title,
                            }, VAULT_PROTOCOL)
                        end
                    end
                    state.dirty = true
                elseif msg.cmd == "db_list_reply" and type(msg.songs) == "table" then
                    state.vaultGatewayID = msg.vaultID or senderID
                    state.vaultCount = tonumber(msg.vaultCount) or 1
                    state.vaultSongs = msg.songs
                    local mapped = {}
                    for i = 1, #msg.songs do
                        local s = msg.songs[i]
                        if type(s) == "table" and s.id and s.kind ~= "video" then
                            mapped[#mapped + 1] = {
                                id = "v_" .. tostring(s.id),
                                title = s.title or tostring(s.id),
                                url = s.sourceUrl,
                                ytId = s.ytId,
                                duration = s.duration,
                                vaultID = s.vaultID or state.vaultGatewayID,
                                vaultSongId = tostring(s.id),
                                vaultRate = s.rate,
                                vaultFactor = s.factor,
                            }
                        end
                    end
                    local _, changed = mergeTracksIntoBox(mapped, true)
                    if changed then
                        pushTracksToHub(mapped, false)
                    end
                    state.dirty = true
                elseif msg.cmd == "vault_saved" then
                    if msg.ok and type(msg.song) == "table" and msg.kind ~= "video" and msg.song.kind ~= "video" then
                        mergeTracksIntoBox({ {
                            title = msg.song.title,
                            url = msg.sourceUrl or msg.song.sourceUrl,
                            ytId = msg.song.ytId,
                            duration = msg.song.duration,
                            vaultID = msg.vaultID or senderID,
                            vaultSongId = tostring(msg.song.id),
                            vaultRate = msg.song.rate,
                            vaultFactor = msg.song.factor,
                        } }, false)
                        setToast(msg.already and "Already in Vault DB" or ("Saved in Vault #" .. tostring(msg.vaultID or senderID)), 2.2)
                        pcall(rednet.broadcast, { cmd = "db_list" }, VAULT_PROTOCOL)
                    elseif not msg.ok then
                        setToast("Vault err: " .. trunc(tostring(msg.error or "full"), 16), 2.5)
                    end
                elseif msg.cmd == "vault_chunk" and state.vaultFetch and tostring(msg.id) == state.vaultFetch.id then
                    local vf = state.vaultFetch
                    vf.expected = msg.total or 1
                    vf.factor = tonumber(msg.factor) or vf.factor or 4
                    if msg.seq and not vf.pieces[msg.seq] then
                        vf.pieces[msg.seq] = msg.data or ""
                        vf.got = vf.got + 1
                    end
                    vf.timer = os.startTimer(10.0)
                    if vf.got >= vf.expected then
                        local blob = table.concat(vf.pieces)
                        local fac = vf.factor or 4
                        local trkRef = vf.trk
                        state.vaultFetch = nil
                        if #blob > 0 and blob:sub(1, 4) ~= "CVF1" then
                            state.vaultMemData = blob
                            state.vaultMemPos = 1
                            state.vaultFactor = fac
                            state.bytesRead = 0
                            state.totalBytes = #blob
                            state.eof = false
                            state.pendingBuf = nil
                            state.resumeQueue = {}
                            state.inFlight = {}
                            state.inFlightStartMs = nil
                            state.samplesPlayed = 0
                            state.lastPushMs = nowMs()
                            state.waitingSpeaker = false
                            state.status = "playing"
                            state.statusMsg = ""
                            state.dirty = true
                            decoder = makeDecoder()
                            sendStatus()
                            local r = pumpAudio()
                            if r == "eof" then playNext(true) end
                        else
                            startHttpStream(trkRef)
                        end
                    end
                elseif msg.cmd == "vault_error" and state.vaultFetch and tostring(msg.id) == state.vaultFetch.id then
                    local trkRef = state.vaultFetch.trk
                    state.vaultFetch = nil
                    startHttpStream(trkRef)
                end
                return true
            elseif (proto == config.network.hubProtocol or proto == config.network.legacyProtocol or proto == config.network.legacyPebbleHubProtocol) and type(msg) == "table" then
                if msg.type == "server_announcement" then
                    local wasUnknown = (state.hubID ~= senderID)
                    state.hubID = senderID
                    state.hubConnected = true
                    pcall(Storage.saveTable, LAST_HUB_PATH, {
                        serverID = senderID,
                        serverName = msg.payload and msg.payload.name or config.network.serverDisplayName,
                        at = Storage.nowEpoch(),
                    })
                    if wasUnknown or state.hubCount == 0 then
                        pushTracksToHub(boxLib.songs, true)
                    end
                    state.dirty = true
                elseif msg.type == "music_catalog" and type(msg.payload) == "table" then
                    state.hubID = senderID
                    state.hubConnected = true
                    local p = msg.payload
                    if type(p.songs) == "table" then
                        state.hubCount = tonumber(p.total) or #p.songs
                        mergeTracksIntoBox(p.songs, true)
                    end
                    state.dirty = true
                end
                return true
            end
            return false

        elseif ev == "speaker_audio_empty" then
            if state.status == "playing" then
                local primaryName = primarySpeakerName(speakers)
                if not p1 or not primaryName or p1 == primaryName then
                    flushInFlightAsPlayed()
                    state.waitingSpeaker = false
                    local r = pumpAudio()
                    if r == "eof" then playNext(true) end
                end
            end
            return true

        elseif ev == "http_success" then
            local url, handle = p1, p2
            if state.searchPendingUrl and url == state.searchPendingUrl then
                state.searchPendingUrl = nil
                state.searchTimer = nil
                local okR, raw = pcall(handle.readAll)
                pcall(handle.close)
                if okR and raw then
                    local results, err = parseSearchResults(raw, cfg)
                    if results then
                        state.searchResults = results
                        setToast("Found " .. #results .. " tracks", 2.0)
                    else
                        setToast(err or "Search failed", 2.4)
                    end
                else
                    setToast("Empty API reply", 2.0)
                end
                state.dirty = true
            elseif state.chunk and state.chunk.pendingUrl and url == state.chunk.pendingUrl then
                local ch = state.chunk
                ch.pendingUrl = nil
                state.loadTimer = nil
                if ch.phase == "prepare" then
                    local okR, raw = pcall(handle.readAll)
                    pcall(handle.close)
                    local okJ, parsed = false, nil
                    if okR and type(raw) == "string" and textutils and textutils.unserializeJSON then
                        okJ, parsed = pcall(textutils.unserializeJSON, raw)
                    end
                    if okJ and type(parsed) == "table" and parsed.status == "ready" then
                        ch.totalSize = tonumber(parsed.size) or nil
                        if ch.totalSize and ch.totalSize > 0 then state.totalBytes = ch.totalSize end
                        ch.chunkSize = math.max(16384, math.min(262144, tonumber(parsed.chunkSize) or DL_CHUNK_SIZE))
                        ch.serverDone = true
                        ch.filling = true
                        ch.phase = "chunk"
                        ch.retries = 0
                        ch.nextOffset = 0
                        requestNextChunk()
                    elseif okJ and type(parsed) == "table" and parsed.status == "preparing" then
                        local dt = math.floor(math.max(0, nowMs() - ch.prepStartMs) / 1000)
                        if dt < 150 then
                            ch.retries = 0
                            state.statusMsg = "Converting... (" .. dt .. "s)"
                            ch.pollTimer = os.startTimer(3.0)
                            state.dirty = true
                            sendStatus()
                        else
                            closeStream()
                            state.status = "error"
                            state.statusMsg = "Convert timeout (150s)"
                            state.dirty = true
                            sendStatus()
                        end
                    elseif okJ and type(parsed) == "table" and parsed.status == "error" then
                        closeStream()
                        state.status = "error"
                        state.statusMsg = trunc(tostring(parsed.error or "Server error"), 24)
                        state.dirty = true
                        sendStatus()
                    else
                        local fb = ch.fallbackUrl
                        state.chunk = nil
                        local okReq, reqErr = safeHttpRequest(fb, true)
                        if not okReq then
                            state.status = "error"
                            state.statusMsg = trunc(reqErr or "HTTP blocked", 24)
                        else
                            state.activeUrl = fb
                            state.status = "loading"
                            state.statusMsg = "Converting (~35-60s)..."
                            state.loadTimer = os.startTimer(125)
                        end
                        state.dirty = true
                        sendStatus()
                    end
                elseif ch.phase == "chunk" then
                    local xDone = getRespHeader(handle, "x-done")
                    local isDone = (xDone == nil) or (xDone == "1") or (xDone:lower() == "true")
                    ch.serverDone = isDone
                    local xTotal = tonumber(getRespHeader(handle, "x-total-size"))
                    if xTotal and xTotal > 0 then
                        ch.totalSize = xTotal
                        state.totalBytes = xTotal
                    end
                    local okR, raw = pcall(handle.readAll)
                    pcall(handle.close)
                    ch.retries = 0
                    local reqSize = ch.lastReqSize or ch.chunkSize or DL_CHUNK_SIZE
                    if okR and raw and #raw > 0 then
                        ch.dataQueue[#ch.dataQueue + 1] = raw
                        ch.nextOffset = ch.nextOffset + #raw
                        if isDone and ((ch.totalSize and ch.nextOffset >= ch.totalSize) or (#raw < reqSize)) then
                            ch.eof = true
                        end
                    elseif isDone then
                        ch.eof = true
                    else
                        ch.pollTimer = os.startTimer(1.5)
                    end
                    if not ch.started then
                        if #ch.dataQueue > 0 then
                            ch.started = true
                            state.bytesRead = 0
                            state.eof = false
                            state.pendingBuf = nil
                            state.resumeQueue = {}
                            state.inFlight = {}
                            state.inFlightStartMs = nil
                            state.samplesPlayed = 0
                            state.lastPushMs = nowMs()
                            state.waitingSpeaker = false
                            state.status = "playing"
                            state.statusMsg = ""
                            state.dirty = true
                            sendStatus()
                            local r = pumpAudio()
                            if r == "eof" then playNext(true) end
                            maybePrefetchChunk()
                        elseif ch.eof then
                            closeStream()
                            state.status = "error"
                            state.statusMsg = "Empty stream (YT err)"
                            state.dirty = true
                            sendStatus()
                        else
                            state.statusMsg = "Buffering live..."
                            state.dirty = true
                            sendStatus()
                        end
                    else
                        if state.status == "playing" and not state.waitingSpeaker and #ch.dataQueue > 0 then
                            local r = pumpAudio()
                            if r == "eof" then playNext(true) end
                        end
                        maybePrefetchChunk()
                    end
                end
            elseif state.activeUrl and url == state.activeUrl then
                state.resp = handle
                state.loadTimer = nil
                state.bytesRead = 0
                local len = extractContentLength(handle)
                if len and len > 0 then state.totalBytes = len end
                state.eof = false
                state.pendingBuf = nil
                state.resumeQueue = {}
                state.inFlight = {}
                state.inFlightStartMs = nil
                state.samplesPlayed = 0
                state.lastPushMs = nowMs()
                state.waitingSpeaker = false
                state.status = "playing"
                state.dirty = true
                sendStatus()
                local r = pumpAudio()
                if r == "eof" then playNext(true) end
            else
                pcall(handle.close)
            end
            return true

        elseif ev == "http_failure" then
            local url, errMsg = p1, p2
            if state.searchPendingUrl and url == state.searchPendingUrl then
                state.searchPendingUrl = nil
                state.searchTimer = nil
                setToast("Search failed: " .. trunc(errMsg or "err", 14), 2.5)
            elseif state.chunk and state.chunk.pendingUrl and url == state.chunk.pendingUrl then
                local ch = state.chunk
                ch.pendingUrl = nil
                state.loadTimer = nil
                local em = tostring(errMsg or "HTTP failed")
                if ch.phase == "prepare" then
                    local lower = em:lower()
                    if lower:find("not found", 1, true) or lower:find("404", 1, true) then
                        local fb = ch.fallbackUrl
                        state.chunk = nil
                        local okReq, reqErr = safeHttpRequest(fb, true)
                        if not okReq then
                            state.status = "error"
                            state.statusMsg = trunc(reqErr or "HTTP blocked", 24)
                        else
                            state.activeUrl = fb
                            state.status = "loading"
                            state.statusMsg = "Converting (~35-60s)..."
                            state.loadTimer = os.startTimer(125)
                        end
                        state.dirty = true
                        sendStatus()
                    elseif ch.retries < 2 then
                        ch.retries = ch.retries + 1
                        state.statusMsg = "Waking server..."
                        ch.pollTimer = os.startTimer(2.5)
                        state.dirty = true
                        sendStatus()
                    else
                        closeStream()
                        state.status = "error"
                        state.statusMsg = trunc(em, 24)
                        state.dirty = true
                        sendStatus()
                    end
                elseif ch.retries < 4 then
                    ch.retries = ch.retries + 1
                    ch.pollTimer = os.startTimer(1.0)
                else
                    closeStream()
                    state.status = "error"
                    state.statusMsg = trunc("Chunk: " .. em, 24)
                    state.dirty = true
                    sendStatus()
                end
            elseif state.activeUrl and url == state.activeUrl then
                closeStream()
                state.status = "error"
                state.statusMsg = trunc(errMsg or "HTTP failed", 24)
                state.dirty = true
                sendStatus()
            end
            return true

        elseif ev == "timer" then
            if p1 == audioTimer then
                state.lastAudioAtMs = nowMs()
                state.eqTick = state.eqTick + 1
                if state.status == "playing" then
                    for i = 1, #state.eqBars do
                        state.eqBars[i] = math.random(1, 3)
                    end
                    if state.chunk and state.chunk.phase == "chunk" and state.chunk.pendingUrl and (nowMs() - (state.chunk.pendingAtMs or 0)) >= 20000 then
                        state.chunk.pendingUrl = nil
                        state.chunk.retries = (state.chunk.retries or 0) + 1
                        if state.chunk.retries <= 5 then
                            requestNextChunk()
                        end
                    end
                    if state.waitingSpeaker then
                        state.waitingSpeaker = false
                    end
                    if #state.inFlight > 0 and (nowMs() - (state.lastPushMs or 0)) >= 4500 then
                        speakers = findSpeakers()
                        flushInFlightAsPlayed()
                    end
                    local r = pumpAudio()
                    if r == "eof" then playNext(true) end
                    maybePrefetchChunk()
                    if state.tab == "player" then state.dirty = true end
                elseif state.status == "loading" then
                    if state.chunk and state.chunk.phase == "chunk" and state.chunk.pendingUrl and (nowMs() - (state.chunk.pendingAtMs or 0)) >= 20000 then
                        state.chunk.pendingUrl = nil
                        state.chunk.retries = (state.chunk.retries or 0) + 1
                        if state.chunk.retries <= 5 then
                            requestNextChunk()
                        end
                    end
                    if state.tab == "player" then state.dirty = true end
                elseif state.toast ~= "" and os.clock() >= state.toastUntil then
                    state.toast = ""
                    state.dirty = true
                end
                audioTimer = os.startTimer(0.20)
            elseif p1 == hbTimer then
                state.lastHbAtMs = nowMs()
                if state.controllerID then
                    sendStatus(state.controllerID)
                end
                hbTimer = os.startTimer(0.5)
            elseif p1 == syncTimer then
                state.lastSyncAtMs = nowMs()
                syncAllSources(false)
                syncTimer = os.startTimer(25)
            elseif state.chunk and state.chunk.pollTimer and p1 == state.chunk.pollTimer then
                local ch = state.chunk
                ch.pollTimer = nil
                if ch.phase == "prepare" then
                    local prepUrl = ch.base .. "/prepare?id=" .. urlEncode(ch.id)
                    local okReq, reqErr = safeHttpRequest(prepUrl, false)
                    if okReq then
                        ch.pendingUrl = prepUrl
                        ch.pendingAtMs = nowMs()
                        state.activeUrl = prepUrl
                        state.loadTimer = os.startTimer(45)
                    else
                        closeStream()
                        state.status = "error"
                        state.statusMsg = trunc(reqErr or "HTTP blocked", 24)
                        state.dirty = true
                        sendStatus()
                    end
                else
                    requestNextChunk()
                end
            elseif state.loadTimer and p1 == state.loadTimer then
                if state.status == "loading" then
                    closeStream()
                    state.status = "error"
                    state.statusMsg = "Connect timeout"
                    state.dirty = true
                    sendStatus()
                end
            elseif state.searchTimer and p1 == state.searchTimer then
                state.searchPendingUrl = nil
                state.searchTimer = nil
                setToast("Search timed out", 2.2)
            elseif state.vaultFetch and p1 == state.vaultFetch.timer then
                local trkRef = state.vaultFetch.trk
                state.vaultFetch = nil
                startHttpStream(trkRef)
            end
            return true

        elseif ev == "peripheral" or ev == "peripheral_detach" then
            speakers = findSpeakers()
            modems = openModems()
            state.dirty = true
            return true
        end
        return false
    end

    local function loop()
        while running do
            ensureTimers()
            if state.dirty then
                draw()
                state.dirty = false
            end
            local ev, p1, p2, p3 = os.pullEvent()

            if handleBgEvent(ev, p1, p2, p3) then
                -- handled cleanly in background dispatcher
            elseif ev == "term_resize" then
                state.dirty = true
            elseif ev == "mouse_click" then
                for i = #hits, 1, -1 do
                    local hb = hits[i]
                    if p2 >= hb.x and p2 < hb.x + hb.w and p3 >= hb.y and p3 < hb.y + hb.h then
                        if hb.action == "scroll_up" then
                            state.selected = math.max(1, state.selected - 1)
                        elseif hb.action == "scroll_dn" then
                            state.selected = state.selected + 1
                        else
                            handleAction(hb.action, hb.data)
                        end
                        state.dirty = true
                        break
                    end
                end
            elseif ev == "mouse_scroll" then
                if state.tab == "player" then
                    adjustVolume(p1 < 0 and 0.1 or -0.1)
                else
                    state.selected = math.max(1, state.selected + (p1 > 0 and 1 or -1))
                end
                state.dirty = true
            elseif ev == "key" then
                state.dirty = true
                if p1 == keys.space then
                    togglePlayPause()
                elseif p1 == keys.up then
                    if state.tab == "player" then adjustVolume(0.1)
                    else state.selected = math.max(1, state.selected - 1) end
                elseif p1 == keys.down then
                    if state.tab == "player" then adjustVolume(-0.1)
                    else state.selected = state.selected + 1 end
                elseif p1 == keys.left then
                    if state.tab == "player" then playPrev() end
                elseif p1 == keys.right then
                    if state.tab == "player" then playNext(false) end
                elseif p1 == keys.enter then
                    if state.tab == "songs" then handleAction("s_play")
                    elseif state.tab == "queue" then handleAction("q_play")
                    elseif state.tab == "search" then handleAction("sr_play")
                    elseif state.tab == "cfg" then handleAction("cfg_exec")
                    end
                elseif p1 == keys.backspace then
                    if state.tab ~= "player" then
                        state.tab = "player"
                    end
                end
            elseif ev == "char" then
                local ch = tostring(p1):lower()
                if ch == "q" then
                    running = false
                elseif ch == "n" then
                    playNext(false)
                elseif ch == "b" then
                    playPrev()
                elseif ch == "s" then
                    stopPlayback()
                elseif ch == "l" then
                    cycleLoop()
                elseif ch == "h" then
                    toggleShuffle()
                elseif ch == "+" or ch == "=" then
                    adjustVolume(0.1)
                elseif ch == "-" or ch == "_" then
                    adjustVolume(-0.1)
                elseif ch == "a" then
                    modalAddUrl()
                elseif ch == "f" or ch == "/" then
                    if state.tab == "songs" then modalFilterSongs() else startSearch() end
                elseif ch == "r" then
                    handleAction("sync")
                elseif ch == "v" then
                    handleAction("vault_cur")
                elseif ch == "u" then
                    runCfgItem(10)
                elseif ch == "c" then
                    state.tab = "cfg"; state.selected = 1; state.scroll = 0
                elseif ch == "1" then
                    state.tab = "player"
                elseif ch == "2" then
                    state.tab = "songs"; state.selected = 1; state.scroll = 0
                elseif ch == "3" then
                    state.tab = "queue"; state.selected = 1; state.scroll = 0
                elseif ch == "4" then
                    state.tab = "search"; state.selected = 1; state.scroll = 0
                elseif ch == "5" then
                    state.tab = "cfg"; state.selected = 1; state.scroll = 0
                end
                state.dirty = true
            end
        end
    end

    local ok, err = pcall(loop)
    closeStream()
    stopAllSpeakers(speakers)
    if not ok then error(err, 0) end
end

return MusicBox

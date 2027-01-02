-- cave/apps/music.lua
-- CaveMusic: DFPWM streaming music player with Queue, Saved Songs, Playlists,
-- Bluetooth Speaker Box remote control (within 10 blocks), and Song/Playlist Sharing.
-- Built for CaveOS (26x20 Advanced Pocket Computers & 51x19 CaveDesktop terminals).
-- Works out of the box with direct .dfpwm URLs (no API key required).
-- Optional user-configured JSON Search API URL enables track search.

local Storage = require("cave.shared.storage")
local Notify = require("cave.os.notify")
local ClientNet = require("cave.chess.client_net")
local Protocol = require("cave.shared.protocol")
local Crypto = require("cave.shared.crypto")
local config = require("cave.shared.config")

local MusicApp = {}

local LIB_PATH = "/cave_data/music_library.tbl"
local INBOX_PATH = "/cave_data/music_inbox.tbl"
local DISMISSED_PATH = "/cave_data/music_inbox_dismissed.tbl"
local LAST_HUB_PATH = (config.paths and config.paths.lastHub) or "/cave_data/last_hub.tbl"
local BOX_PROTOCOL = "cave_music_box"
local SHARE_PROTOCOL = "cave_music_share"
local VAULT_PROTOCOL = "cave_music_vault"
local DFPWM_BYTES_PER_SEC = 6000 -- 48kHz, 1 bit per sample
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
local MAX_PLAYLISTS = 40
local MAX_INBOX = 60
local LOOP_MODES = { "off", "queue", "song" }

local function safeTheme(theme)
    local ui = (type(theme) == "table" and type(theme.interface) == "table") and theme.interface or {}
    return {
        bg = ui.background or colors.black,
        panel = ui.panel or colors.gray,
        text = ui.text or colors.white,
        muted = ui.muted or colors.lightGray,
        accent = ui.accent or colors.lime,
        warn = ui.warning or colors.yellow,
        err = ui.error or colors.red,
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
    if #s < n then
        return s .. string.rep(" ", n - #s)
    end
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

local function urlEncode(s)
    s = tostring(s or "")
    s = s:gsub("\n", "\r\n")
    s = s:gsub("([^%w %-%_%.%~])", function(c)
        return string.format("%%%02X", string.byte(c))
    end)
    s = s:gsub(" ", "+")
    return s
end

local function isValidHttpUrl(url)
    if type(url) ~= "string" then return false end
    local u = trim(url)
    return u:match("^https?://.+") ~= nil
end

local function isValidPlayUrl(url)
    if type(url) ~= "string" then return false end
    local u = trim(url)
    return u:match("^https?://.+") ~= nil or u:match("^vault://.+") ~= nil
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
    if id and #id >= 6 and #id <= 20 then
        return id
    end
    return nil
end

local function songKey(url, ytId, vaultSongId)
    local y = ytId or extractYouTubeId(url)
    if y then return "yt:" .. y end
    local u = trim(url or "")
    if u ~= "" then return "url:" .. u end
    if vaultSongId then return "vs:" .. tostring(vaultSongId) end
    return nil
end

local function isGenericTitle(title)
    local t = trim(title or "")
    if t == "" or t == "Track" or t == "Untitled Track" then return true end
    if t:match("^YouTube [%w_%-]+$") then return true end
    return false
end

local function getEffectiveSearchApi(lib)
    local custom = trim(lib and lib.searchApi or "")
    if custom ~= "" then return custom end
    local def = (config.music and trim(config.music.defaultSearchApi or "")) or ""
    return def
end

local function getEffectiveStreamApi(lib)
    local custom = trim(lib and lib.streamApi or "")
    if custom ~= "" then return custom end
    local def = (config.music and trim(config.music.defaultStreamApi or "")) or ""
    return def
end

local function resolvePlayUrl(rawUrl, lib)
    local u = trim(rawUrl or "")
    local ytId = extractYouTubeId(u)
    if not ytId then
        return u, nil
    end
    local tpl = getEffectiveStreamApi(lib)
    if tpl == "" then
        return nil, "Set Stream API in [CFG]"
    end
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
    if ytId then
        return "YouTube " .. ytId
    end
    local u = trim(url)
    u = u:gsub("[?#].*$", "")
    local tail = u:match("([^/]+)$") or u
    tail = tail:gsub("%.dfpwm$", ""):gsub("%.DFPWM$", "")
    tail = tail:gsub("%%20", " "):gsub("[_%-]+", " ")
    tail = trim(tail)
    if tail == "" then return "Untitled Track" end
    return trunc(tail, 36)
end

local function newId(prefix)
    return Storage.randomId(prefix or "trk")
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

local function getMyCoords()
    if not gps or not gps.locate then return nil, nil, nil end
    local ok, x, y, z = pcall(gps.locate, 0.8)
    if ok and tonumber(x) and tonumber(y) and tonumber(z) then
        return x, y, z
    end
    return nil, nil, nil
end

local function openRednetModems()
    if not peripheral or not peripheral.getNames or not rednet then return false end
    local any = false
    for _, name in ipairs(peripheral.getNames()) do
        if peripheral.getType(name) == "modem" then
            if pcall(rednet.open, name) then any = true end
        end
    end
    return any
end

-- ============================================================
-- Library & Inbox Persistence
-- ============================================================

local function defaultLibrary()
    return {
        volume = 1.0, -- 0.0 .. 3.0 (displayed as 0% .. 300%)
        loop = "off", -- "off" | "queue" | "song"
        shuffle = false,
        autoSave = false,
        searchApi = "",
        streamApi = "",
        songs = {},
        playlists = {},
        hidden = {},
    }
end

local function loadLibrary()
    local d = Storage.loadTable(LIB_PATH, nil)
    local def = defaultLibrary()
    if type(d) ~= "table" then return def end
    d.volume = clamp(tonumber(d.volume) or 1.0, 0.0, 3.0)
    if d.loop ~= "off" and d.loop ~= "queue" and d.loop ~= "song" then
        d.loop = "off"
    end
    d.shuffle = (d.shuffle == true)
    d.autoSave = (d.autoSave == true)
    d.searchApi = type(d.searchApi) == "string" and d.searchApi or ""
    d.streamApi = type(d.streamApi) == "string" and d.streamApi or ""
    if type(d.songs) ~= "table" then d.songs = {} end
    if type(d.playlists) ~= "table" then d.playlists = {} end
    if type(d.hidden) ~= "table" then d.hidden = {} end
    return d
end

local function saveLibrary(lib)
    return Storage.saveTable(LIB_PATH, lib)
end

local function loadInbox()
    local d = Storage.loadTable(INBOX_PATH, nil)
    if type(d) ~= "table" then return {} end
    return d
end

local function saveInbox(items)
    while #items > MAX_INBOX do table.remove(items, 1) end
    return Storage.saveTable(INBOX_PATH, items)
end

local function loadDismissedIds()
    local d = Storage.loadTable(DISMISSED_PATH, nil)
    if type(d) ~= "table" then return {} end
    return d
end

local function saveDismissedIds(tbl)
    return Storage.saveTable(DISMISSED_PATH, tbl)
end

local function findSongByUrl(lib, url, ytId, vaultSongId)
    local k = songKey(url, ytId, vaultSongId)
    local needle = trim(url)
    for i = 1, #lib.songs do
        local s = lib.songs[i]
        if trim(s.url) == needle or (k and songKey(s.url, s.ytId, s.vaultSongId) == k) then
            return i, s
        end
    end
    return nil, nil
end

local function cloneTrack(t)
    local url = trim(t.url or t.sourceUrl or "")
    if url == "" and type(t.ytId) == "string" and t.ytId ~= "" then
        url = "https://youtu.be/" .. trim(t.ytId)
    end
    if url == "" and t.vaultSongId then
        url = "vault://" .. tostring(t.vaultID or 0) .. "/" .. tostring(t.vaultSongId)
    end
    return {
        id = t.id or newId("trk"),
        title = trim(t.title or "") ~= "" and trunc(trim(t.title), 40) or guessTitleFromUrl(url),
        artist = trunc(trim(t.artist or ""), 28),
        url = url,
        ytId = t.ytId or extractYouTubeId(url),
        duration = tonumber(t.duration),
        vaultID = tonumber(t.vaultID),
        vaultSongId = t.vaultSongId and tostring(t.vaultSongId) or nil,
        vaultRate = tonumber(t.vaultRate),
        vaultFactor = tonumber(t.vaultFactor),
    }
end

local function saveSong(lib, track)
    if not track then return false, "Invalid URL" end
    local entry = cloneTrack(track)
    if not isValidPlayUrl(entry.url) then
        return false, "Invalid URL"
    end
    local k = songKey(entry.url, entry.ytId, entry.vaultSongId)
    if k and lib.hidden then lib.hidden[k] = nil end
    local idx = findSongByUrl(lib, entry.url, entry.ytId, entry.vaultSongId)
    entry.addedAt = Storage.nowEpoch()
    if idx then
        local cur = lib.songs[idx]
        if not isGenericTitle(entry.title) or isGenericTitle(cur.title) then
            cur.title = entry.title
        end
        if entry.artist ~= "" then cur.artist = entry.artist end
        cur.duration = entry.duration or cur.duration
        if entry.vaultSongId then
            cur.vaultSongId = entry.vaultSongId
            cur.vaultID = entry.vaultID or cur.vaultID
            cur.vaultRate = entry.vaultRate or cur.vaultRate
            cur.vaultFactor = entry.vaultFactor or cur.vaultFactor
        end
        if entry.ytId and entry.url:find("youtu", 1, true) and not tostring(cur.url):find("youtu", 1, true) then
            cur.url = entry.url
        end
        saveLibrary(lib)
        return true, "Updated saved song"
    end
    if #lib.songs >= MAX_SONGS then
        return false, "Library full (" .. MAX_SONGS .. ")"
    end
    lib.songs[#lib.songs + 1] = entry
    saveLibrary(lib)
    return true, "Saved to Songs"
end

-- ============================================================
-- Speaker & DFPWM Streaming Engine
-- ============================================================

local function findSpeakers()
    local list = {}
    if not peripheral or not peripheral.find then return list end
    local found = { peripheral.find("speaker") }
    for i = 1, #found do
        local s = found[i]
        if type(s) == "table" and type(s.playAudio) == "function" then
            local name = nil
            if peripheral.getName then
                local ok, nm = pcall(peripheral.getName, s)
                if ok then name = nm end
            end
            list[#list + 1] = { periph = s, name = name or ("speaker_" .. i) }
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

local function stopAllSpeakers(speakers)
    local seen = {}
    for i = 1, #speakers do
        local sp = speakers[i] and speakers[i].periph
        if sp and type(sp.stop) == "function" and not seen[sp] then
            seen[sp] = true
            pcall(sp.stop)
        end
    end
    local fresh = findSpeakers()
    for i = 1, #fresh do
        local sp = fresh[i] and fresh[i].periph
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

local function parseSearchResults(raw, lib)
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
            local effStream = getEffectiveStreamApi(lib)
            if url == "" and id ~= "" and effStream ~= "" then
                if effStream:find("{id}", 1, true) then
                    url = effStream:gsub("{id}", urlEncode(id))
                elseif effStream:find("?", 1, true) then
                    url = effStream .. "&id=" .. urlEncode(id)
                else
                    url = effStream .. urlEncode(id)
                end
            end
            local title = trim(it.title or it.name or "")
            local artist = trim(it.artist or it.channel or it.author or "")
            if title ~= "" and isValidHttpUrl(url) then
                out[#out + 1] = {
                    id = newId("s"),
                    title = trunc(title, 40),
                    artist = trunc(artist, 28),
                    url = url,
                    duration = tonumber(it.duration or it.lengthSeconds),
                }
            end
        end
    end
    return out, nil
end

-- ============================================================
-- Main App Runner
-- ============================================================

function MusicApp.run(settings, theme)
    local th = safeTheme(theme)
    local lib = loadLibrary()
    local inbox = loadInbox()
    local speakers = findSpeakers()
    local decoder = makeDecoder()
    local myName = (type(settings) == "table" and trim(settings.username or "") ~= "") and trim(settings.username) or ("PC#" .. os.getComputerID())
    local hasModem = openRednetModems()

    local state = {
        tab = "player",        -- "player" | "queue" | "songs" | "playlists" | "playlist_view" | "search" | "bt" | "inbox"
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
        lastAnimAtMs = 0,
        waitingSpeaker = false,
        eof = false,
        bytesRead = 0,
        totalBytes = nil,
        loadTimer = nil,
        eqTick = 0,
        eqBars = { 1, 2, 1, 3, 2, 1 },
        scroll = 0,
        selected = 1,
        openPlaylistId = nil,
        searchQuery = "",
        searchResults = {},
        searchPendingUrl = nil,
        searchTimer = nil,
        lastTapKey = nil,
        lastTapTime = 0,
        -- Bluetooth Box state
        bt = nil,              -- { id, name, range, x, y, z, dist, status, title, artist, url, elapsed, total, volume, loop, shuffle, qIndex, qLen, queue }
        btBoxes = {},          -- discovered boxes
        btScanning = false,
        btScanTimer = nil,
        btMyCoords = nil,
        btMyCoordsAt = 0,
        -- Song Vault Database + Hub Global Catalog state
        vaultGatewayID = nil,
        vaultPingTimer = nil,
        pendingVaultSaves = {},
        vaultSongs = {},
        vaultMemData = nil,
        vaultMemPos = 1,
        vaultFactor = 1,
        vaultFetch = nil,
        hubID = (function()
            local c = Storage.loadTable(LAST_HUB_PATH, nil)
            return (type(c) == "table" and tonumber(c.serverID)) or nil
        end)(),
        lastCatalogSyncAt = 0,
    }

    local hits = {}
    local uiBuf = {}
    local running = true
    local animTimer = nil
    local handleBgEvent

    local function ensureAnimTimer()
        local now = nowMs()
        if not animTimer or (now - (state.lastAnimAtMs or 0)) >= 450 then
            state.lastAnimAtMs = now
            animTimer = os.startTimer(0.20)
        end
    end

    local function setToast(msg, secs)
        state.toast = tostring(msg or "")
        state.toastUntil = os.clock() + (secs or 2.2)
    end

    local function addHit(x, y, w, h, action, data)
        hits[#hits + 1] = { x = x, y = y, w = w, h = h, action = action, data = data }
    end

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

    local function stopLocalPlayback(keepMsg)
        closeStream()
        stopAllSpeakers(speakers)
        if not state.bt then
            state.status = "stopped"
            state.bytesRead = 0
            state.totalBytes = nil
            if not keepMsg then state.statusMsg = "" end
        end
    end

    local function sendBoxCmd(payload)
        if not state.bt or not rednet then return false end
        openRednetModems()
        payload.from = myName
        local ok = pcall(rednet.send, state.bt.id, payload, BOX_PROTOCOL)
        return ok
    end

    local function applyBoxStatus(st)
        if not state.bt or type(st) ~= "table" then return end
        state.bt.status = st.status or state.bt.status or "stopped"
        state.bt.statusMsg = st.statusMsg or ""
        state.bt.title = st.title or ""
        state.bt.artist = st.artist or ""
        state.bt.url = st.url or ""
        state.bt.elapsed = tonumber(st.elapsed) or 0
        state.bt.total = tonumber(st.total)
        state.bt.volume = tonumber(st.volume) or state.bt.volume or 1.0
        state.bt.loop = st.loop or state.bt.loop or "off"
        state.bt.shuffle = (st.shuffle == true)
        state.bt.qIndex = tonumber(st.qIndex) or 0
        state.bt.qLen = tonumber(st.qLen) or 0
        if type(st.queue) == "table" then
            state.bt.queue = st.queue
        end
        if st.x ~= nil then
            state.bt.x, state.bt.y, state.bt.z = st.x, st.y, st.z
        end
        if state.btMyCoords and state.bt.x ~= nil then
            state.bt.dist = calcDist(state.btMyCoords[1], state.btMyCoords[2], state.btMyCoords[3], state.bt.x, state.bt.y, state.bt.z)
        end
    end

    local function activeQueue()
        if state.bt then return state.bt.queue or {} end
        return state.queue
    end

    local function activeQIndex()
        if state.bt then return state.bt.qIndex or 0 end
        return state.qIndex
    end

    local function activeVolume()
        if state.bt then return state.bt.volume or 1.0 end
        return lib.volume
    end

    local function activeLoop()
        if state.bt then return state.bt.loop or "off" end
        return lib.loop
    end

    local function activeShuffle()
        if state.bt then return state.bt.shuffle == true end
        return lib.shuffle == true
    end

    local function activeStatus()
        if state.bt then return state.bt.status or "stopped" end
        return state.status
    end

    local function activeStatusMsg()
        if state.bt then return state.bt.statusMsg or "" end
        return state.statusMsg
    end

    local function currentTrack()
        if state.bt then
            if state.bt.url and state.bt.url ~= "" then
                return {
                    title = state.bt.title ~= "" and state.bt.title or guessTitleFromUrl(state.bt.url),
                    artist = state.bt.artist or "",
                    url = state.bt.url,
                    duration = state.bt.total,
                }
            end
            return nil
        end
        if state.qIndex >= 1 and state.qIndex <= #state.queue then
            return state.queue[state.qIndex]
        end
        return nil
    end

    local function getOpenPlaylist()
        if not state.openPlaylistId then return nil, nil end
        for i = 1, #lib.playlists do
            if lib.playlists[i].id == state.openPlaylistId then
                return i, lib.playlists[i]
            end
        end
        return nil, nil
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

    local function localElapsedSec()
        local samples = state.samplesPlayed or 0
        if state.status == "playing" and state.inFlightStartMs and #state.inFlight > 0 then
            local totalIn = inFlightSampleCount()
            local dtMs = math.max(0, nowMs() - state.inFlightStartMs)
            local adv = math.min(totalIn, math.floor(dtMs * (PCM_RATE / 1000)))
            samples = samples + adv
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
                -- Only advance past chunks that definitely finished playing
                state.samplesPlayed = (state.samplesPlayed or 0) + blen
                remToSkip = remToSkip - blen
            else
                -- Keep the entire active chunk from sample 1 so resume never skips ahead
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

    local function pushPendingToSpeakers()
        if not state.pendingBuf then return true end
        if #speakers == 0 then return true end
        local primary = speakers[1].periph
        local ok, accepted = pcall(primary.playAudio, state.pendingBuf, lib.volume)
        if not ok then
            speakers = findSpeakers()
            if #speakers == 0 then
                state.status = "error"
                state.statusMsg = "Speaker lost"
                closeStream()
                return false
            end
            return false
        end
        if not accepted then
            state.waitingSpeaker = true
            return false
        end
        for i = 2, #speakers do
            pcall(speakers[i].periph.playAudio, state.pendingBuf, lib.volume)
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
                state.statusMsg = trunc(reqErr or "Chunk err", 22)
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
        if state.bt or state.status ~= "playing" or (not state.resp and not state.vaultMemData and not state.chunk) then return end
        if not decoder then
            state.status = "error"
            state.statusMsg = "No DFPWM decoder"
            closeStream()
            return
        end
        if #speakers == 0 then
            speakers = findSpeakers()
            if #speakers == 0 then
                state.status = "error"
                state.statusMsg = "No speaker attached"
                closeStream()
                return
            end
        end
        if state.pendingBuf then
            if not pushPendingToSpeakers() then return end
        end
        if #state.resumeQueue > 0 then
            state.pendingBuf = table.remove(state.resumeQueue, 1)
            pushPendingToSpeakers()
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
                setToast("Server sent 0 bytes!", 2.8)
                return "error"
            end
            return "eof"
        end
        state.bytesRead = state.bytesRead + #chunk
        local okD, buf = pcall(decoder, chunk)
        if not okD or not buf then
            state.status = "error"
            state.statusMsg = "Bad DFPWM audio data"
            closeStream()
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
        pushPendingToSpeakers()
    end

    local function pumpAudio()
        for _ = 1, MAX_PUMP_BURST do
            if state.bt or state.status ~= "playing" or state.waitingSpeaker then break end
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

    local function findVaultMatch(trk)
        if not trk then return nil, nil end
        if trk.vaultSongId then
            local target = state.vaultGatewayID or trk.vaultID
            if target then return tostring(trk.vaultSongId), target end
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
        local _, saved = findSongByUrl(lib, trk.url, trk.ytId, trk.vaultSongId)
        if saved and saved.vaultSongId then
            return tostring(saved.vaultSongId), state.vaultGatewayID or saved.vaultID
        end
        return nil, nil
    end

    local function pushCatalogNonBlocking(trackList, wantCatalog)
        if not openRednetModems() or not rednet then return end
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
                pcall(rednet.send, hubId, Protocol.makeEnvelope("music_catalog_request", { boxName = myName }), config.network.hubProtocol)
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
            pcall(rednet.send, hubId, Protocol.makeEnvelope("music_catalog_sync", {
                source = "music_app",
                boxName = myName,
                songs = slice,
                wantCatalog = (wantCatalog == true and p == totalPages),
            }), config.network.hubProtocol)
        end
    end

    local function mergeCatalogTracks(incoming, clearHidden)
        if clearHidden then lib.hidden = {} end
        if type(incoming) ~= "table" or #incoming == 0 then return 0 end
        local added = 0
        local changed = false
        for i = 1, #incoming do
            local c = cloneTrack(incoming[i])
            if isValidPlayUrl(c.url) then
                local k = songKey(c.url, c.ytId, c.vaultSongId)
                if k and (clearHidden or not lib.hidden[k]) then
                    local idx, cur = findSongByUrl(lib, c.url, c.ytId, c.vaultSongId)
                    if cur then
                        if not isGenericTitle(c.title) and isGenericTitle(cur.title) then
                            cur.title = c.title; changed = true
                        end
                        if c.artist ~= "" and trim(cur.artist or "") == "" then
                            cur.artist = c.artist; changed = true
                        end
                        if c.duration and c.duration > 0 and not cur.duration then
                            cur.duration = c.duration; changed = true
                        end
                        if c.vaultSongId and not cur.vaultSongId then
                            cur.vaultSongId = c.vaultSongId
                            cur.vaultID = c.vaultID
                            cur.vaultRate = c.vaultRate
                            cur.vaultFactor = c.vaultFactor
                            changed = true
                        end
                        if isValidHttpUrl(c.url) and not isValidHttpUrl(cur.url) then
                            cur.url = c.url; changed = true
                        elseif c.ytId and c.url:find("youtu", 1, true) and not tostring(cur.url):find("youtu", 1, true) then
                            cur.url = c.url; changed = true
                        end
                    elseif #lib.songs < MAX_SONGS then
                        c.addedAt = Storage.nowEpoch()
                        lib.songs[#lib.songs + 1] = c
                        added = added + 1
                        changed = true
                    end
                end
            end
        end
        if changed then saveLibrary(lib) end
        return added
    end

    local function syncAllSourcesNonBlocking(pushLocal)
        if not openRednetModems() or not rednet then return end
        state.lastCatalogSyncAt = os.clock()
        local myId = os.getComputerID()
        local nowMs = tostring(math.floor(os.clock() * 1000))
        pcall(rednet.broadcast, { cmd = "db_ping", srcID = myId, originID = myId, msgId = myId .. "_mp_" .. nowMs, hops = 0, maxHops = 32 }, VAULT_PROTOCOL)
        pcall(rednet.broadcast, { cmd = "db_list", srcID = myId, originID = myId, msgId = myId .. "_ml_" .. nowMs, hops = 0, maxHops = 32 }, VAULT_PROTOCOL)
        if not state.hubID and rednet.lookup then
            local found = rednet.lookup(config.network.hubProtocol, config.network.serverHostname)
            if found then state.hubID = found end
        end
        if not state.hubID then
            pcall(rednet.broadcast, Protocol.makeEnvelope("discover_request", { version = config.version }), config.network.hubProtocol)
        else
            if pushLocal then
                pushCatalogNonBlocking(lib.songs, true)
            else
                pcall(rednet.send, state.hubID, Protocol.makeEnvelope("music_catalog_request", { boxName = myName }), config.network.hubProtocol)
            end
        end
    end

    local function sendSaveToVault(trk)
        if not trk or not isValidHttpUrl(trk.url) then return end
        if not openRednetModems() or not rednet then return end
        if state.vaultGatewayID then
            pcall(rednet.send, state.vaultGatewayID, {
                cmd = "save",
                url = trim(trk.url),
                title = trk.title,
            }, VAULT_PROTOCOL)
            setToast("Sending to Vault DB...", 2.0)
        else
            state.pendingVaultSaves[#state.pendingVaultSaves + 1] = {
                url = trim(trk.url),
                title = trk.title,
            }
            pcall(rednet.broadcast, { cmd = "db_ping" }, VAULT_PROTOCOL)
            if not state.vaultPingTimer then
                state.vaultPingTimer = os.startTimer(2.5)
            end
        end
    end

    local function saveAndVaultSong(targetLib, trk)
        local ok, msg = saveSong(targetLib, trk)
        if ok then
            sendSaveToVault(trk)
            pushCatalogNonBlocking({ trk }, false)
        end
        return ok, msg
    end

    local function startLegacyStream(playUrl)
        local okReq, reqErr = safeHttpRequest(playUrl, true)
        if not okReq then
            state.status = "error"
            state.statusMsg = trunc(reqErr or "HTTP blocked", 22)
            return
        end
        state.chunk = nil
        state.activeUrl = playUrl
        state.status = "loading"
        state.statusMsg = "Converting (~35-60s)..."
        state.loadTimer = os.startTimer(125)
    end

    local function startHttpStream(trk)
        if not http or not http.request then
            state.status = "error"
            state.statusMsg = "HTTP API disabled"
            return
        end
        if not isValidHttpUrl(trk.url) then
            state.status = "error"
            state.statusMsg = "Invalid http(s) URL"
            return
        end
        local playUrl, ytErr = resolvePlayUrl(trk.url, lib)
        if not playUrl then
            state.status = "error"
            state.statusMsg = ytErr or "Set Stream API in [CFG]"
            return
        end
        decoder = makeDecoder()
        local ytId = extractYouTubeId(trk.url)
        local base = ytId and extractApiBase(getEffectiveStreamApi(lib)) or nil
        if ytId and base then
            local prepUrl = base .. "/prepare?id=" .. urlEncode(ytId)
            local okReq, reqErr = safeHttpRequest(prepUrl, false)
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
                return
            end
        end
        startLegacyStream(playUrl)
    end

    local function startTrackAt(idx)
        if state.bt then
            sendBoxCmd({ cmd = "jump", index = idx })
            return
        end
        if idx < 1 or idx > #state.queue then
            stopLocalPlayback(true)
            state.statusMsg = "Queue empty"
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
            state.statusMsg = "Attach speaker or [BT]"
            return
        end
        if not decoder then
            decoder = makeDecoder()
            if not decoder then
                state.status = "error"
                state.statusMsg = "Missing cc.audio.dfpwm"
                return
            end
        end

        if lib.autoSave then
            saveAndVaultSong(lib, trk)
        end

        -- Try streaming directly from the Song Vault DB first if already saved there
        local vSongId, vTarget = findVaultMatch(trk)
        if vSongId and vTarget and openRednetModems() and rednet then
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
            pcall(rednet.send, vTarget, { cmd = "get", id = tostring(vSongId) }, VAULT_PROTOCOL)
            return
        end

        startHttpStream(trk)
    end

    local function enqueue(track, playNow)
        if not track or not isValidPlayUrl(track.url) then
            setToast("Need http(s) URL", 2.0)
            return false
        end
        local item = cloneTrack(track)
        if state.bt then
            local resolved = resolvePlayUrl(item.url, lib)
            if resolved then item.url = resolved end
            sendBoxCmd({ cmd = "add_track", track = item, playNow = (playNow == true) })
            setToast(playNow and "Sent to Box!" or "Queued on Box!", 1.8)
            return true
        end
        if #state.queue >= MAX_QUEUE then
            setToast("Queue full!", 2.0)
            return false
        end
        state.queue[#state.queue + 1] = item
        if playNow or state.qIndex == 0 then
            startTrackAt(#state.queue)
        else
            setToast("Queued: " .. trunc(item.title, 14), 1.8)
        end
        return true
    end

    local function playNext(auto)
        if state.bt then
            sendBoxCmd({ cmd = "next" })
            return
        end
        if #state.queue == 0 then
            stopLocalPlayback(true)
            return
        end
        if auto and lib.loop == "song" and state.qIndex >= 1 then
            startTrackAt(state.qIndex)
            return
        end
        if lib.shuffle and #state.queue > 1 then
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
        elseif lib.loop == "queue" or not auto then
            startTrackAt(1)
        else
            stopLocalPlayback(true)
            state.statusMsg = "End of queue"
        end
    end

    local function playPrev()
        if state.bt then
            sendBoxCmd({ cmd = "prev" })
            return
        end
        if #state.queue == 0 then return end
        if localElapsedSec() > 3 then
            startTrackAt(state.qIndex)
        elseif state.qIndex > 1 then
            startTrackAt(state.qIndex - 1)
        else
            startTrackAt(#state.queue)
        end
    end

    local function togglePlayPause()
        if state.bt then
            sendBoxCmd({ cmd = "toggle" })
            return
        end
        if state.status == "playing" then
            snapshotPauseBuffers()
            state.status = "paused"
            state.waitingSpeaker = false
            stopAllSpeakers(speakers)
            setToast("Paused", 1.2)
        elseif state.status == "paused" then
            state.status = "playing"
            state.waitingSpeaker = false
            setToast("Resumed", 1.2)
            local r = pumpAudio()
            if r == "eof" then playNext(true) end
        elseif state.status == "loading" then
            stopLocalPlayback(true)
            state.statusMsg = "Canceled"
        else
            if #state.queue > 0 then
                local idx = state.qIndex >= 1 and state.qIndex or 1
                startTrackAt(idx)
            elseif #lib.songs > 0 then
                enqueue(lib.songs[1], true)
            else
                setToast("Add a URL first!", 2.0)
            end
        end
    end

    local function stopPlayback()
        if state.bt then
            sendBoxCmd({ cmd = "stop" })
            setToast("Box stopped", 1.2)
            return
        end
        stopLocalPlayback(true)
        setToast("Stopped", 1.2)
    end

    local function cycleLoop()
        local curMode = activeLoop()
        local cur = 1
        for i = 1, #LOOP_MODES do
            if LOOP_MODES[i] == curMode then cur = i end
        end
        local nxt = LOOP_MODES[(cur % #LOOP_MODES) + 1]
        if state.bt then
            sendBoxCmd({ cmd = "loop", loop = nxt })
        else
            lib.loop = nxt
            saveLibrary(lib)
        end
        setToast("Loop: " .. nxt:upper(), 1.4)
    end

    local function toggleShuffle()
        local nxt = not activeShuffle()
        if state.bt then
            sendBoxCmd({ cmd = "shuffle", shuffle = nxt })
        else
            lib.shuffle = nxt
            saveLibrary(lib)
        end
        setToast("Shuffle: " .. (nxt and "ON" or "OFF"), 1.4)
    end

    local function adjustVolume(delta)
        local nxt = clamp(math.floor((activeVolume() + delta) * 100 + 0.5) / 100, 0.0, 3.0)
        if state.bt then
            state.bt.volume = nxt
            sendBoxCmd({ cmd = "volume", volume = nxt })
        else
            lib.volume = nxt
            saveLibrary(lib)
        end
        setToast("Vol: " .. math.floor(nxt * 100 + 0.5) .. "%", 1.0)
    end

    local function disconnectBox()
        if state.bt then
            sendBoxCmd({ cmd = "unpair" })
            local nm = state.bt.name
            state.bt = nil
            setToast("Disconnected " .. trunc(nm, 10), 1.8)
        end
    end

    -- ============================================================
    -- Modal Input Prompts (Notify-safe)
    -- ============================================================

    local function promptInput(title, label, defaultVal, hint)
        local w, h = term.getSize()
        local val = tostring(defaultVal or "")
        local cursor = #val
        local needsRedraw = true
        Notify.setInputBusy(true)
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
                fillLine(h, th.panel, th.muted, " Enter=OK  Esc/Tap=Cancel")
                Notify.drawBanner(term, theme)
            end)
            term.setCursorPos(3 + math.min(boxW - 1, cursor - scrollX), 6)
            term.setTextColor(th.text)
            term.setBackgroundColor(th.panel)
            term.setCursorBlink(true)
        end
        local res = nil
        while true do
            ensureAnimTimer()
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
                local nAct = Notify.handleClick(p1, p2, p3)
                if nAct == "dismissed" then
                    needsRedraw = true
                elseif not nAct and p3 == h then
                    res = nil
                    break
                end
            elseif ev == "cave_notify" or ev == "cave_notify_expire" then
                needsRedraw = true
            elseif handleBgEvent then
                handleBgEvent(ev, p1, p2, p3)
            end
        end
        term.setCursorBlink(false)
        Notify.setInputBusy(false)
        ensureAnimTimer()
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
                fillLine(h, th.panel, th.muted, " [C/X] Cancel")
                Notify.drawBanner(term, theme)
            end)
        end
        while true do
            ensureAnimTimer()
            if needsRedraw then
                renderMenu()
                needsRedraw = false
            end
            local ev, p1, p2, p3 = os.pullEvent()
            if ev == "mouse_click" then
                local nAct = Notify.handleClick(p1, p2, p3)
                if nAct == "dismissed" then
                    needsRedraw = true
                elseif not nAct then
                    if p3 == h then ensureAnimTimer(); return nil end
                    for i = 1, #rowHits do
                        if p3 == rowHits[i].y and p2 >= 2 and p2 <= w - 1 then
                            ensureAnimTimer()
                            return rowHits[i].val
                        end
                    end
                end
            elseif ev == "char" then
                local ch = tostring(p1):lower()
                if ch == "c" or ch == "x" or ch == "q" then ensureAnimTimer(); return nil end
                local num = tonumber(ch)
                if num and options[num] then ensureAnimTimer(); return options[num].value end
            elseif ev == "key" then
                if p1 == keys.backspace or p1 == keys.escape then ensureAnimTimer(); return nil end
            elseif ev == "cave_notify" or ev == "cave_notify_expire" then
                needsRedraw = true
            elseif handleBgEvent then
                handleBgEvent(ev, p1, p2, p3)
            end
        end
    end

    -- ============================================================
    -- Bluetooth Speaker Box Discovery & Pairing
    -- ============================================================

    local function sortBtBoxes()
        table.sort(state.btBoxes, function(a, b)
            local aConn = (state.bt and state.bt.id == a.boxID) and 1 or 0
            local bConn = (state.bt and state.bt.id == b.boxID) and 1 or 0
            if aConn ~= bConn then return aConn > bConn end

            local aIn = (a.dist ~= nil and a.dist <= (a.range or 10)) and 1 or 0
            local bIn = (b.dist ~= nil and b.dist <= (b.range or 10)) and 1 or 0
            if aIn ~= bIn then return aIn > bIn end

            if a.dist ~= nil and b.dist ~= nil then
                if a.dist ~= b.dist then return a.dist < b.dist end
            elseif (a.dist ~= nil) ~= (b.dist ~= nil) then
                return a.dist ~= nil
            end
            return tostring(a.name or "") < tostring(b.name or "")
        end)
    end

    local function scanForBoxes()
        hasModem = openRednetModems()
        if not hasModem or not rednet then
            setToast("No Ender Modem!", 2.2)
            return
        end
        state.btBoxes = {}
        state.btScanning = true
        setToast("Scanning BT boxes...", 1.5)
        local mx, my, mz = getMyCoords()
        ensureAnimTimer()
        if mx then
            state.btMyCoords = { mx, my, mz }
            state.btMyCoordsAt = os.clock()
        else
            state.btMyCoords = nil
            state.btMyCoordsAt = 0
        end
        pcall(rednet.broadcast, { cmd = "discover", x = mx, y = my, z = mz, from = myName }, BOX_PROTOCOL)
        state.btScanTimer = os.startTimer(1.4)
    end

    local function pairWithBox(box)
        if not box then return end
        local mx, my, mz
        if state.btMyCoords and (os.clock() - (state.btMyCoordsAt or 0)) < 15 then
            mx, my, mz = state.btMyCoords[1], state.btMyCoords[2], state.btMyCoords[3]
        else
            mx, my, mz = getMyCoords()
            if mx then
                state.btMyCoords = { mx, my, mz }
                state.btMyCoordsAt = os.clock()
            end
        end
        local pin = nil
        if box.needsPin or (box.hasGps and not mx) then
            pin = promptInput("Pair " .. box.name, "4-digit PIN on Box:", "", "Shown on Box screen")
            if not pin or pin == "" then return end
        elseif box.dist ~= nil and box.dist > (box.range or 10) then
            setToast(string.format("Too far! %.0fm > %dm", box.dist, box.range or 10), 2.5)
            return
        end
        pcall(rednet.send, box.boxID, {
            cmd = "pair",
            from = myName,
            x = mx, y = my, z = mz,
            pin = pin,
        }, BOX_PROTOCOL)
        setToast("Connecting...", 2.0)
    end

    -- ============================================================
    -- Sharing & Inbox (Hub Persistent + Live P2P Rednet)
    -- ============================================================

    local function withHub(fn)
        if not ClientNet.ensureModem() then
            return false, "No Ender Modem"
        end
        local net = ClientNet.new()
        local ok, err = ClientNet.connectAndJoin(net, settings and settings.username, 3.5, settings and settings.authToken)
        if not ok then
            return false, tostring(err or "Hub offline")
        end
        local r1, r2 = fn(net)
        ClientNet.disconnect(net)
        ensureAnimTimer()
        return r1, r2
    end

    local function waitHubReply(net, reqId, expectedType, timeoutSec)
        local timer = os.startTimer(timeoutSec or 3.5)
        while true do
            local ev, p1, p2, p3 = os.pullEvent()
            if ev == "rednet_message" and p1 == net.serverID and type(p2) == "table"
                and (not reqId or not p2.requestID or p2.requestID == reqId)
                and (p2.type == expectedType or p2.type == "error") then
                return p2
            elseif ev == "timer" and p1 == timer then
                return nil
            elseif handleBgEvent then
                handleBgEvent(ev, p1, p2, p3)
            end
        end
    end

    local function fetchInboxFromHub()
        setToast("Checking inbox...", 1.5)
        local ok, res = withHub(function(net)
            local okSend, reqId = ClientNet.send(net, "music_inbox_request", {})
            if not okSend then
                return false, tostring(reqId or "Send failed")
            end
            local env = waitHubReply(net, reqId, "music_inbox", 3.5)
            if env and env.type == "music_inbox" then
                return true, (env.payload and env.payload.items) or {}
            elseif env and env.type == "error" then
                return false, (env.payload and env.payload.message) or "Error"
            end
            return false, "Hub timeout"
        end)
        if ok and type(res) == "table" then
            -- Merge Hub items into local inbox (dedupe by id, skip locally dismissed shares)
            local dismissed = loadDismissedIds()
            local seen = {}
            local merged = {}
            for i = 1, #res do
                local it = res[i]
                if type(it) == "table" and it.id and not dismissed[it.id] then
                    seen[it.id] = true
                    merged[#merged + 1] = it
                end
            end
            for i = 1, #inbox do
                local it = inbox[i]
                if type(it) == "table" and (not it.id or not seen[it.id]) and it.localOnly then
                    merged[#merged + 1] = it
                end
            end
            inbox = merged
            saveInbox(inbox)
            setToast("Inbox: " .. #inbox .. " items", 1.8)
        else
            setToast(tostring(res or "Offline"), 2.0)
        end
    end

    local function shareItem(kind, itemData)
        local mode = chooseAction("Share " .. (kind == "playlist" and "Playlist" or "Song"), trunc(itemData.name or itemData.title or "", 22), {
            { label = "Player DM (in Chats)", value = "player", bg = th.accent, fg = colors.black },
            { label = "Everyone (in Chats)", value = "all", bg = colors.cyan, fg = colors.black },
            { label = "Beam Nearby (P2P)", value = "p2p" },
        })
        if not mode then return end

        local target = "all"
        if mode == "player" or mode == "p2p" then
            local p = promptInput("Recipient", "Player username:", "", mode == "p2p" and "Name or 'all'" or "Exact name")
            if not p or p == "" then return end
            target = p
            if target:lower() == "everyone" then target = "all" end
        end

        local cleanTracks = nil
        if kind == "playlist" and type(itemData.tracks) == "table" then
            cleanTracks = {}
            for i = 1, math.min(#itemData.tracks, 40) do
                local t = itemData.tracks[i]
                if type(t) == "table" and isValidHttpUrl(t.url) then
                    cleanTracks[#cleanTracks + 1] = {
                        title = trunc(trim(t.title or "Track"), 40),
                        artist = trunc(trim(t.artist or ""), 28),
                        url = trim(t.url),
                    }
                end
            end
            if #cleanTracks == 0 then
                setToast("No valid tracks", 1.8)
                return
            end
        elseif kind ~= "playlist" and not isValidHttpUrl(itemData.url) then
            setToast("Invalid song URL", 1.8)
            return
        end

        local pkg = {
            id = newId("shr"),
            kind = kind,
            from = myName,
            to = target,
            name = kind == "playlist" and itemData.name or itemData.title,
            artist = kind == "song" and (itemData.artist or "") or "",
            url = kind == "song" and itemData.url or "",
            tracks = cleanTracks,
            at = Storage.nowEpoch(),
        }

        if mode == "p2p" then
            if not openRednetModems() or not rednet then
                setToast("No Ender Modem!", 2.0)
                return
            end
            pcall(rednet.broadcast, { cmd = "share", item = pkg }, SHARE_PROTOCOL)
            setToast("Beamed to " .. trunc(target, 10), 2.0)
            return
        end

        local ok, msg = withHub(function(net)
            local okSend, reqId = ClientNet.send(net, "music_share_send", {
                target = target,
                kind = kind,
                name = pkg.name,
                artist = pkg.artist,
                url = pkg.url,
                tracks = pkg.tracks,
            })
            if not okSend then
                return false, tostring(reqId or "Send failed")
            end
            local env = waitHubReply(net, reqId, "music_share_result", 3.5)
            if env and env.type == "music_share_result" then
                local p = env.payload or {}
                if p.chatText and p.threadID then
                    local msgPayload = { threadID = p.threadID, text = tostring(p.chatText) }
                    if p.threadKind == "dm" and p.target then msgPayload.peer = p.target end
                    ClientNet.send(net, "msg_send", msgPayload)
                    os.sleep(0.15)
                end
                return true, p.message or "Shared!"
            elseif env and env.type == "error" then
                return false, (env.payload and env.payload.message) or "Failed"
            end
            return false, "Hub timeout"
        end)
        setToast(ok and tostring(msg) or ("Err: " .. trunc(tostring(msg), 16)), 2.4)
    end

    local function deleteInboxItem(item)
        if not item then return end
        for i = #inbox, 1, -1 do
            if inbox[i] == item or (item.id and inbox[i].id == item.id) then
                table.remove(inbox, i)
                break
            end
        end
        saveInbox(inbox)
        if item.id and not item.localOnly then
            local dismissed = loadDismissedIds()
            dismissed[item.id] = true
            local keysList = {}
            for k in pairs(dismissed) do keysList[#keysList + 1] = k end
            if #keysList > 100 then
                for i = 1, #keysList - 100 do dismissed[keysList[i]] = nil end
            end
            saveDismissedIds(dismissed)
            withHub(function(net)
                ClientNet.send(net, "music_inbox_delete", { id = item.id })
                return true
            end)
        end
    end

    local function loadPlaylistToQueue(pl, shuffleIt, startNow)
        if not pl or not pl.tracks or #pl.tracks == 0 then
            setToast("Playlist is empty", 1.8)
            return
        end
        local list = {}
        for i = 1, #pl.tracks do
            list[#list + 1] = cloneTrack(pl.tracks[i])
        end
        if shuffleIt then
            for i = #list, 2, -1 do
                local j = math.random(1, i)
                list[i], list[j] = list[j], list[i]
            end
        end
        if state.bt then
            if startNow then
                sendBoxCmd({
                    cmd = "load_queue",
                    queue = list,
                    index = 1,
                    volume = state.bt.volume,
                    loop = state.bt.loop,
                    shuffle = shuffleIt,
                })
                state.tab = "player"
                setToast("Sent list to Box!", 1.8)
            else
                for i = 1, #list do
                    sendBoxCmd({ cmd = "add_track", track = list[i], playNow = false })
                end
                setToast("Queued " .. #list .. " on Box", 1.8)
            end
            return
        end
        if startNow then
            state.queue = list
            startTrackAt(1)
            state.tab = "player"
        else
            for i = 1, #list do
                if #state.queue < MAX_QUEUE then
                    state.queue[#state.queue + 1] = list[i]
                end
            end
            setToast("Queued " .. #list .. " tracks", 1.8)
        end
    end

    -- ============================================================
    -- Add / Save / Config / Search Modals
    -- ============================================================

    local function modalAddUrl(targetPlaylist)
        local url = promptInput("Add Song URL", "Paste YouTube or .dfpwm:", "", "youtu.be / .dfpwm link")
        if not url or url == "" then return end
        if not isValidHttpUrl(url) then
            setToast("URL must start http(s)://", 2.4)
            return
        end
        local isYt = (extractYouTubeId(url) ~= nil)
        if isYt and getEffectiveStreamApi(lib) == "" then
            setToast("Need Stream API in [CFG]", 2.8)
        end
        local guessed = guessTitleFromUrl(url)
        local title = promptInput("Track Title", "Song title:", guessed, isYt and "Name this YouTube song" or "Leave blank for filename")
        if title == nil then return end
        if title == "" then title = guessed end
        local artist = promptInput("Artist / Tag", "Artist (optional):", "", "Leave blank to skip")
        if artist == nil then return end

        local trk = cloneTrack({ title = title, artist = artist, url = url })
        if targetPlaylist then
            targetPlaylist.tracks[#targetPlaylist.tracks + 1] = trk
            saveLibrary(lib)
            local act = chooseAction("Added to Playlist", trunc(trk.title, 24), {
                { label = "Also Save to Songs", value = "save", bg = colors.green, fg = colors.black },
                { label = "Play Now", value = "play", bg = th.accent, fg = colors.black },
                { label = "Done", value = "done" },
            })
            if act == "save" then
                local _, msg = saveAndVaultSong(lib, trk)
                setToast(msg, 2.0)
            elseif act == "play" then
                enqueue(trk, true)
                state.tab = "player"
            end
            return
        end

        local act = chooseAction("Add Track", trunc(trk.title, 24), {
            { label = "Play & Save Song", value = "playsave", bg = th.accent, fg = colors.black },
            { label = "Play Now (no save)", value = "play" },
            { label = "Add to Queue", value = "queue" },
            { label = "Save to Songs Only", value = "save", bg = colors.cyan, fg = colors.black },
        })
        if act == "playsave" then
            saveAndVaultSong(lib, trk)
            enqueue(trk, true)
            state.tab = "player"
        elseif act == "play" then
            enqueue(trk, true)
            state.tab = "player"
        elseif act == "queue" then
            enqueue(trk, false)
        elseif act == "save" then
            local _, msg = saveAndVaultSong(lib, trk)
            setToast(msg, 2.0)
        end
    end

    local function modalSaveCurrent()
        local trk = currentTrack()
        if not trk then
            setToast("Nothing playing", 1.8)
            return
        end
        local title = promptInput("Save Song", "Title:", trk.title, "")
        if title == nil then return end
        if title == "" then title = trk.title end
        local artist = promptInput("Save Song", "Artist (optional):", trk.artist or "", "")
        if artist == nil then return end
        local entry = cloneTrack({ title = title, artist = artist, url = trk.url, duration = trk.duration })
        if not state.bt then
            trk.title = entry.title
            trk.artist = entry.artist
        end
        local ok, msg = saveAndVaultSong(lib, entry)
        setToast(msg, 2.0)
        if ok and #lib.playlists > 0 then
            local opts = {}
            for i = 1, math.min(5, #lib.playlists) do
                opts[#opts + 1] = { label = trunc(lib.playlists[i].name, 20), value = lib.playlists[i].id }
            end
            local pick = chooseAction("Also Add to Playlist?", trunc(entry.title, 22), opts)
            if pick then
                for i = 1, #lib.playlists do
                    if lib.playlists[i].id == pick then
                        lib.playlists[i].tracks[#lib.playlists[i].tracks + 1] = cloneTrack(entry)
                        saveLibrary(lib)
                        setToast("Added to " .. trunc(lib.playlists[i].name, 12), 2.0)
                        break
                    end
                end
            end
        end
    end

    local function modalAddToPlaylist(trk)
        if not trk then return end
        if #lib.playlists == 0 then
            local name = promptInput("New Playlist", "Create first playlist:", "Favorites", "")
            if not name or name == "" then return end
            lib.playlists[#lib.playlists + 1] = {
                id = newId("pl"),
                name = trunc(name, 24),
                tracks = { cloneTrack(trk) },
            }
            saveLibrary(lib)
            setToast("Created & added!", 2.0)
            return
        end
        local opts = {
            { label = "+ New Playlist", value = "__new__", bg = th.accent, fg = colors.black },
        }
        for i = 1, math.min(6, #lib.playlists) do
            local pl = lib.playlists[i]
            opts[#opts + 1] = {
                label = trunc(pl.name, 16) .. " (" .. #pl.tracks .. ")",
                value = pl.id,
            }
        end
        local pick = chooseAction("Add to Playlist", trunc(trk.title, 22), opts)
        if not pick then return end
        if pick == "__new__" then
            local name = promptInput("New Playlist", "Playlist name:", "", "")
            if not name or name == "" then return end
            lib.playlists[#lib.playlists + 1] = {
                id = newId("pl"),
                name = trunc(name, 24),
                tracks = { cloneTrack(trk) },
            }
            saveLibrary(lib)
            setToast("Created & added!", 2.0)
            return
        end
        for i = 1, #lib.playlists do
            if lib.playlists[i].id == pick then
                lib.playlists[i].tracks[#lib.playlists[i].tracks + 1] = cloneTrack(trk)
                saveLibrary(lib)
                setToast("Added to " .. trunc(lib.playlists[i].name, 12), 2.0)
                return
            end
        end
    end

    local function modalConfig()
        while true do
            local autoLbl = lib.autoSave and "ON" or "OFF"
            local srchLbl = lib.searchApi ~= "" and trunc(lib.searchApi, 14) or (getEffectiveSearchApi(lib) ~= "" and "(default)" or "(none)")
            local strmLbl = lib.streamApi ~= "" and trunc(lib.streamApi, 14) or (getEffectiveStreamApi(lib) ~= "" and "(default)" or "(none)")
            local act = chooseAction("CaveMusic Config", "Direct .dfpwm needs no key", {
                { label = "Auto-Save: " .. autoLbl, value = "auto" },
                { label = "Sync All Songs (" .. #lib.songs .. ")", value = "sync_all", bg = colors.lime, fg = colors.black },
                { label = "Search API: " .. srchLbl, value = "search" },
                { label = "Stream API: " .. strmLbl, value = "stream" },
                { label = "Refresh Speakers (" .. #speakers .. ")", value = "spk" },
                { label = "Shared Inbox (" .. #inbox .. ")", value = "inbox", bg = colors.cyan, fg = colors.black },
                { label = "Bluetooth Boxes", value = "bt", bg = th.accent, fg = colors.black },
            })
            if not act then return end
            if act == "auto" then
                lib.autoSave = not lib.autoSave
                saveLibrary(lib)
                setToast("Auto-Save: " .. (lib.autoSave and "ON" or "OFF"), 1.5)
            elseif act == "sync_all" then
                lib.hidden = {}
                saveLibrary(lib)
                syncAllSourcesNonBlocking(true)
                setToast("Syncing Vault DB & Hub...", 2.2)
                return
            elseif act == "search" then
                local v = promptInput("Search API URL", "JSON endpoint ({q} optional):", lib.searchApi, "Blank to clear")
                if v ~= nil then
                    lib.searchApi = v
                    saveLibrary(lib)
                    setToast(v == "" and "Search API cleared" or "Search API saved", 1.8)
                end
            elseif act == "stream" then
                local v = promptInput("Stream URL Template", "Base URL ({id} optional):", lib.streamApi, "Blank to clear")
                if v ~= nil then
                    lib.streamApi = v
                    saveLibrary(lib)
                    setToast(v == "" and "Stream API cleared" or "Stream API saved", 1.8)
                end
            elseif act == "spk" then
                speakers = findSpeakers()
                setToast("Speakers found: " .. #speakers, 1.8)
            elseif act == "inbox" then
                state.tab = "inbox"
                state.selected = 1
                state.scroll = 0
                fetchInboxFromHub()
                return
            elseif act == "bt" then
                state.tab = "bt"
                state.selected = 1
                state.scroll = 0
                scanForBoxes()
                return
            end
        end
    end

    local function startSearch()
        local activeSearchApi = getEffectiveSearchApi(lib)
        if activeSearchApi == "" then
            local go = chooseAction("No Search API Set", "Direct .dfpwm needs no key", {
                { label = "Add URL / YouTube Link", value = "url", bg = th.accent, fg = colors.black },
                { label = "Set Search API URL", value = "cfg" },
            })
            if go == "url" then
                modalAddUrl(nil)
            elseif go == "cfg" then
                modalConfig()
            end
            return
        end
        local q = promptInput("Search Music", "Song or artist:", state.searchQuery, "")
        if not q or q == "" then return end
        state.searchQuery = q
        local tpl = activeSearchApi
        local url
        if tpl:find("{q}", 1, true) then
            url = tpl:gsub("{q}", urlEncode(q))
        elseif tpl:find("?", 1, true) then
            url = tpl .. "&q=" .. urlEncode(q)
        else
            url = tpl .. "?q=" .. urlEncode(q)
        end
        if not http or not http.request then
            setToast("HTTP API disabled", 2.0)
            return
        end
        local ok, reqErr = safeHttpRequest(url, false)
        if not ok then
            setToast("Search err: " .. trunc(reqErr or "blocked", 12), 2.4)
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

    -- ============================================================
    -- Rendering (Adapts cleanly to 26x20 Pocket & 51x19 Desktop)
    -- ============================================================

    local function drawHeader(w)
        fillLine(1, th.panel, th.accent, "")
        writeAt(2, 1, "CaveMusic", th.accent, th.panel)
        local btTxt, btCol
        if state.bt then
            if state.bt.dist then
                btTxt = string.format("BT:%dm", math.floor(state.bt.dist + 0.5))
            else
                btTxt = "BT:ON"
            end
            btCol = colors.lime
        else
            btTxt = (#speakers > 1) and ("[" .. #speakers .. "S|BT]") or "[BT]"
            btCol = (#speakers > 0) and colors.cyan or th.warn
        end
        writeAt(w - 3 - #btTxt, 1, btTxt, btCol, th.panel)
        addHit(w - 3 - #btTxt, 1, #btTxt, 1, "open_bt")
        writeAt(w - 2, 1, "[X]", th.err, th.panel)
        addHit(w - 2, 1, 3, 1, "quit")
    end

    local function drawTabs(w)
        fillLine(2, th.bg, th.muted, "")
        local qLen = #activeQueue()
        local tabs = {
            { id = "player", lbl = "Play" },
            { id = "queue", lbl = "Q:" .. qLen },
            { id = "songs", lbl = "Song" },
            { id = "playlists", lbl = "List" },
        }
        local avail = math.max(12, w - 2)
        local x = 2
        for i = 1, #tabs do
            local t = tabs[i]
            local active = (state.tab == t.id) or (state.tab == "playlist_view" and t.id == "playlists")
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

    local function drawFooter(w, h)
        fillLine(h, th.panel, th.muted, "")
        if state.toast ~= "" and os.clock() < state.toastUntil then
            writeAt(2, h, trunc(state.toast, w - 2), th.warn, th.panel)
            return
        end
        local inLbl = #inbox > 0 and ("IN" .. #inbox) or "IN"
        local btns = {
            { lbl = "+URL", act = "add_url", fg = th.accent },
            { lbl = "SAV", act = "save_cur", fg = colors.cyan },
            { lbl = inLbl, act = "open_inbox", fg = #inbox > 0 and colors.lime or th.text },
            { lbl = "CFG", act = "config", fg = th.text },
        }
        local x = 2
        for i = 1, #btns do
            local b = btns[i]
            local txt = "[" .. b.lbl .. "]"
            if x + #txt - 1 <= w then
                writeAt(x, h, txt, b.fg, th.panel)
                addHit(x, h, #txt, 1, b.act)
                x = x + #txt + 1
            end
        end
    end

    local function drawPlayer(w, h)
        local trk = currentTrack()
        local innerW = w - 2
        local st = activeStatus()
        local stMsg = activeStatusMsg()
        local q = activeQueue()
        local qi = activeQIndex()

        for y = 4, 7 do
            writeAt(2, y, string.rep(" ", innerW), th.text, th.panel)
        end
        local stLabel = "STOPPED"
        local stColor = th.muted
        if st == "playing" then stLabel = "PLAYING"; stColor = colors.lime
        elseif st == "paused" then stLabel = "PAUSED"; stColor = th.warn
        elseif st == "loading" then stLabel = "BUFFERING"; stColor = colors.cyan
        elseif st == "error" then stLabel = "ERROR"; stColor = th.err
        end
        if state.bt then
            stLabel = stLabel .. " >" .. trunc(state.bt.name, 7)
        end
        writeAt(3, 4, trunc(stLabel, innerW - 6), stColor, th.panel)
        if #q > 0 then
            local qPos = qi .. "/" .. #q
            writeAt(w - #qPos - 1, 4, qPos, th.muted, th.panel)
        end

        if trk then
            writeAt(3, 5, trunc(trk.title, innerW - 2), th.text, th.panel)
            local sub = trk.artist ~= "" and trk.artist or trunc(trk.url, innerW - 2)
            writeAt(3, 6, trunc(sub, innerW - 2), th.muted, th.panel)
            if st == "error" and stMsg ~= "" then
                writeAt(3, 7, trunc(stMsg, innerW - 2), th.err, th.panel)
            elseif st == "loading" then
                local loadTxt = state.vaultFetch and "Loading from Vault DB..."
                    or (stMsg ~= "" and stMsg or "Converting (~35-60s)...")
                writeAt(3, 7, trunc(loadTxt, innerW - 2), colors.cyan, th.panel)
            else
                local _, savedSong = findSongByUrl(lib, trk.url)
                local tag = (savedSong and savedSong.vaultSongId) and "* Saved in Vault DB"
                    or (savedSong and "* Saved in Library" or "  Tap SAV or [Shr] share")
                writeAt(3, 7, trunc(tag, innerW - 2), (savedSong and savedSong.vaultSongId) and colors.cyan or (savedSong and th.accent or th.muted), th.panel)
            end
        else
            writeAt(3, 5, state.bt and ("Box: " .. trunc(state.bt.name, 16)) or "No track loaded", th.muted, th.panel)
            writeAt(3, 6, (#speakers == 0 and not state.bt) and "Tap [BT] to connect box" or "Tap [+URL] or Songs", th.text, th.panel)
            if stMsg ~= "" then
                writeAt(3, 7, trunc(stMsg, innerW - 2), th.err, th.panel)
            else
                writeAt(3, 7, #lib.songs .. " songs, " .. #lib.playlists .. " lists", th.accent, th.panel)
            end
        end

        -- Mini Equalizer (rows 9..10)
        local eqRowBase = 9
        local barCount = math.min(10, math.max(6, math.floor((innerW - 2) / 3)))
        local eqStart = math.floor((w - barCount * 3) / 2) + 1
        for i = 1, barCount do
            local level = 0
            if st == "playing" then
                level = ((state.eqBars[((i - 1) % #state.eqBars) + 1] + (i % 2)) % 3) + 1
            elseif st == "loading" then
                level = ((state.eqTick + i) % 2) + 1
            end
            local bx = eqStart + (i - 1) * 3
            local colTop = (level >= 3) and th.warn or colors.cyan
            local colBot = (level >= 1) and (state.bt and colors.cyan or th.accent) or th.panel
            writeAt(bx, eqRowBase, (level >= 3) and "##" or (level == 2 and "__" or "  "), colTop, th.bg)
            writeAt(bx, eqRowBase + 1, (level >= 1) and "##" or "..", colBot, th.bg)
        end

        -- Progress Bar (rows 12..13)
        local bps = state.vaultMemData and math.max(1, DFPWM_BYTES_PER_SEC / math.max(1, state.vaultFactor or 1)) or DFPWM_BYTES_PER_SEC
        local elapsed = state.bt and (state.bt.elapsed or 0) or localElapsedSec()
        local totalSec = state.bt and state.bt.total or (state.totalBytes and (state.totalBytes / bps) or nil)
        local barW = innerW - 2
        local ratio = 0
        local timeRight = "STREAM"
        if totalSec and totalSec > 0 then
            ratio = clamp(elapsed / totalSec, 0, 1)
            timeRight = fmtTime(totalSec)
        elseif st == "playing" or st == "paused" then
            ratio = (elapsed % 30) / 30
        end
        local filled = math.floor(barW * ratio + 0.5)
        if filled > 0 then
            local barDone = (st == "playing" or st == "paused") and (string.rep("=", math.max(0, filled - 1)) .. ">") or string.rep("=", filled)
            writeAt(3, 12, barDone, state.bt and colors.cyan or th.accent, th.bg)
        end
        writeAt(3 + filled, 12, string.rep("-", math.max(0, barW - filled)), th.panel, th.bg)
        writeAt(3, 13, fmtTime(elapsed), th.muted, th.bg)
        writeAt(w - #timeRight - 1, 13, timeRight, th.muted, th.bg)

        -- Transport Controls (row 15)
        local ppLbl = (st == "playing" or st == "loading") and "PAUS" or "PLAY"
        local controls = {
            { lbl = "|<", act = "prev", bg = th.panel, fg = th.text },
            { lbl = ppLbl, act = "toggle", bg = th.accent, fg = colors.black },
            { lbl = "[]", act = "stop", bg = th.panel, fg = th.err },
            { lbl = ">|", act = "next", bg = th.panel, fg = th.text },
        }
        local totalCW = 0
        for i = 1, #controls do totalCW = totalCW + #controls[i].lbl + 2 + 1 end
        local cx = math.max(2, math.floor((w - totalCW + 1) / 2) + 1)
        for i = 1, #controls do
            local c = controls[i]
            local txt = " " .. c.lbl .. " "
            writeAt(cx, 15, txt, c.fg, c.bg)
            addHit(cx, 15, #txt, 1, c.act)
            cx = cx + #txt + 1
        end

        -- Volume Control (row 17)
        if h >= 19 then
            local vol = activeVolume()
            local volPct = math.floor(vol * 100 + 0.5)
            writeAt(2, 17, "[-]", th.text, th.panel)
            addHit(2, 17, 3, 1, "vol_down")
            writeAt(w - 3, 17, "[+]", th.text, th.panel)
            addHit(w - 3, 17, 3, 1, "vol_up")
            local vbW = math.max(4, w - 15)
            local vf = math.floor(vbW * clamp(vol / 3.0, 0, 1) + 0.5)
            writeAt(6, 17, string.rep("#", vf), (volPct > 150) and th.warn or colors.cyan, th.bg)
            writeAt(6 + vf, 17, string.rep("-", math.max(0, vbW - vf)), th.panel, th.bg)
            local vp = string.format("%3d%%", volPct)
            writeAt(w - 8, 17, vp, th.text, th.bg)
        end

        -- Loop, Shuffle & Share row (row 18)
        if h >= 20 then
            local lp = activeLoop()
            local lpShort = (lp == "queue") and "QUE" or ((lp == "song") and "SNG" or "OFF")
            local lpTxt = " Lp:" .. lpShort .. " "
            local lpBg = (lp ~= "off") and colors.cyan or th.panel
            local lpFg = (lp ~= "off") and colors.black or th.muted
            writeAt(2, 18, lpTxt, lpFg, lpBg)
            addHit(2, 18, #lpTxt, 1, "loop")

            local sh = activeShuffle()
            local shTxt = " Shf:" .. (sh and "ON" or "OF") .. " "
            local shBg = sh and colors.lime or th.panel
            local shFg = sh and colors.black or th.muted
            writeAt(2 + #lpTxt + 1, 18, shTxt, shFg, shBg)
            addHit(2 + #lpTxt + 1, 18, #shTxt, 1, "shuffle")

            local shrTxt = " Shr "
            writeAt(w - #shrTxt, 18, shrTxt, colors.black, colors.yellow)
            addHit(w - #shrTxt, 18, #shrTxt, 1, "share_cur")
        end
    end

    local function drawListView(w, h, title, items, emptyHint, buttons, renderRow, rowAction)
        fillLine(3, th.bg, th.accent, " " .. trunc(title, w - 2))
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
            if x + #txt - 1 <= w then
                writeAt(x, h - 1, txt, b.fg or th.text, b.bg or th.panel)
                addHit(x, h - 1, #txt, 1, b.act)
                x = x + #txt + 1
            end
        end
    end

    local function draw()
        if state.tab == "playlist_view" and not getOpenPlaylist() then
            state.tab = "playlists"
        end
        Storage.drawBuffered(term, uiBuf, function()
            local w, h = term.getSize()
            hits = {}
            term.setBackgroundColor(th.bg)
            term.clear()
            drawHeader(w)
            drawTabs(w)

            if state.tab == "player" then
                drawPlayer(w, h)
        elseif state.tab == "queue" then
            local q = activeQueue()
            local qi = activeQIndex()
            drawListView(
                w, h,
                (state.bt and "Box Queue (" or "Queue (") .. #q .. ")",
                q,
                "Empty. Tap [+URL] or Songs.",
                {
                    { lbl = "Go", act = "q_play", bg = th.accent, fg = colors.black },
                    { lbl = "Up", act = "q_up" },
                    { lbl = "Dn", act = "q_down" },
                    { lbl = "Rm", act = "q_del", fg = th.err },
                    { lbl = "Cl", act = "q_clr", fg = th.warn },
                },
                function(idx, trk, isSel)
                    local mark = (idx == qi) and "> " or "  "
                    local fg = isSel and colors.black or ((idx == qi) and th.accent or th.text)
                    local bg = isSel and th.accent or th.bg
                    if isSel and idx == qi then bg = colors.lime; fg = colors.black end
                    return mark .. (trk.title or "Track"), fg, bg
                end,
                "q_select"
            )
        elseif state.tab == "songs" then
            drawListView(
                w, h,
                "Saved Songs (" .. #lib.songs .. ")",
                lib.songs,
                "No saved songs yet.",
                {
                    { lbl = "Go", act = "s_play", bg = th.accent, fg = colors.black },
                    { lbl = ">Q", act = "s_queue" },
                    { lbl = "+P", act = "s_to_pl", fg = colors.cyan },
                    { lbl = "Sh", act = "s_share", fg = colors.yellow },
                    { lbl = "Rm", act = "s_del", fg = th.err },
                },
                function(idx, trk, isSel, iw)
                    local mark = trk.vaultSongId and "*" or " "
                    local label = trk.title
                    if trk.artist and trk.artist ~= "" and iw >= 20 then
                        label = trunc(trk.title, iw - 8) .. " -" .. trunc(trk.artist, 6)
                    end
                    return mark .. label, isSel and colors.black or (trk.vaultSongId and colors.cyan or th.text), isSel and th.accent or th.bg
                end,
                "s_select"
            )
        elseif state.tab == "playlists" then
            drawListView(
                w, h,
                "Playlists (" .. #lib.playlists .. ")",
                lib.playlists,
                "No playlists. Tap [Nw].",
                {
                    { lbl = "Op", act = "pl_open", bg = th.accent, fg = colors.black },
                    { lbl = "Go", act = "pl_play", fg = colors.lime },
                    { lbl = "Nw", act = "pl_new", fg = colors.cyan },
                    { lbl = "Sh", act = "pl_share", fg = colors.yellow },
                    { lbl = "Rm", act = "pl_del", fg = th.err },
                },
                function(idx, pl, isSel, iw)
                    local cnt = "(" .. #pl.tracks .. ")"
                    return " " .. padRight(pl.name, iw - #cnt - 2) .. cnt, isSel and colors.black or th.text, isSel and th.accent or th.bg
                end,
                "pl_select"
            )
        elseif state.tab == "playlist_view" then
            local _, pl = getOpenPlaylist()
            if not pl then
                state.tab = "playlists"
                return draw()
            end
            drawListView(
                w, h,
                pl.name .. " (" .. #pl.tracks .. ")",
                pl.tracks,
                "Empty. Tap [+].",
                {
                    { lbl = "All", act = "plv_all", bg = th.accent, fg = colors.black },
                    { lbl = "Shf", act = "plv_shf", fg = colors.lime },
                    { lbl = "+", act = "plv_add", fg = colors.cyan },
                    { lbl = "Rm", act = "plv_rem", fg = th.err },
                    { lbl = "Bk", act = "plv_back" },
                },
                function(idx, trk, isSel)
                    return " " .. trk.title, isSel and colors.black or th.text, isSel and th.accent or th.bg
                end,
                "plv_select"
            )
        elseif state.tab == "bt" then
            local btTitle = state.bt and ("BT: " .. trunc(state.bt.name, 14)) or "Tap a Box or Connect"
            local btns = state.bt and {
                { lbl = "Discon", act = "bt_disc", bg = th.warn, fg = colors.black },
                { lbl = "Scan", act = "bt_scan", fg = colors.cyan },
                { lbl = "Back", act = "sr_back" },
            } or {
                { lbl = "Connect", act = "bt_conn", bg = th.accent, fg = colors.black },
                { lbl = "Scan", act = "bt_scan", fg = colors.cyan },
                { lbl = "Back", act = "sr_back" },
            }
            drawListView(
                w, h,
                btTitle,
                state.btBoxes,
                state.btScanning and "Scanning nearby boxes..." or "No Box found. Run Role 5.",
                btns,
                function(idx, box, isSel, iw)
                    local tag
                    local isConn = (state.bt and state.bt.id == box.boxID)
                    local isFar = false
                    if isConn then
                        tag = "*ON"
                    elseif box.dist ~= nil then
                        if box.dist <= (box.range or 10) then
                            tag = string.format("%dm", math.floor(box.dist + 0.5))
                        else
                            isFar = true
                            tag = string.format("%dm!", math.floor(box.dist + 0.5))
                        end
                    else
                        tag = "PIN"
                    end
                    local line = " " .. padRight(box.name, iw - #tag - 2) .. tag
                    local fg = isSel and colors.black or (isFar and th.err or (isConn and colors.lime or th.text))
                    local bg = isSel and th.accent or th.bg
                    return line, fg, bg
                end,
                "bt_select"
            )
        elseif state.tab == "inbox" then
            drawListView(
                w, h,
                "Shared Inbox (" .. #inbox .. ")",
                inbox,
                "No shared music yet.",
                {
                    { lbl = "Get", act = "in_import", bg = th.accent, fg = colors.black },
                    { lbl = "Go", act = "in_play", fg = colors.lime },
                    { lbl = "Ref", act = "in_refresh", fg = colors.cyan },
                    { lbl = "Rm", act = "in_del", fg = th.err },
                    { lbl = "Bk", act = "sr_back" },
                },
                function(idx, it, isSel, iw)
                    local k = (it.kind == "playlist") and "[L]" or "[S]"
                    local from = trunc(it.from or "?", 6)
                    local line = " " .. k .. " " .. padRight(it.name or "Music", iw - #from - 6) .. " " .. from
                    return line, isSel and colors.black or th.text, isSel and th.accent or th.bg
                end,
                "in_select"
            )
        elseif state.tab == "search" then
            drawListView(
                w, h,
                "Search: " .. trunc(state.searchQuery, 14),
                state.searchResults,
                state.searchPendingUrl and "Searching..." or "No results found.",
                {
                    { lbl = "Go", act = "sr_play", bg = th.accent, fg = colors.black },
                    { lbl = ">Q", act = "sr_queue" },
                    { lbl = "Sav", act = "sr_save", fg = colors.cyan },
                    { lbl = "Bk", act = "sr_back" },
                },
                function(idx, trk, isSel)
                    return " " .. trk.title, isSel and colors.black or th.text, isSel and th.accent or th.bg
                end,
                "sr_select"
            )
        end

            drawFooter(w, h)
            Notify.drawBanner(term, theme)
        end)
    end

    -- ============================================================
    -- Action Dispatcher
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

    local function importInboxItem(it, playNow)
        if not it then return end
        if it.kind == "playlist" and type(it.tracks) == "table" and #it.tracks > 0 then
            local name = trunc(trim(it.name or "Shared List"), 24)
            local tracks = {}
            for i = 1, #it.tracks do
                if isValidHttpUrl(it.tracks[i].url) then
                    tracks[#tracks + 1] = cloneTrack(it.tracks[i])
                end
            end
            if #tracks == 0 then setToast("Empty playlist", 1.8); return end
            local pl = { id = newId("pl"), name = name, tracks = tracks }
            if playNow then
                loadPlaylistToQueue(pl, false, true)
            else
                if #lib.playlists >= MAX_PLAYLISTS then
                    setToast("Max playlists full", 2.0); return
                end
                lib.playlists[#lib.playlists + 1] = pl
                saveLibrary(lib)
                setToast("Saved list (" .. #tracks .. ")", 2.0)
            end
        elseif isValidHttpUrl(it.url) then
            local trk = cloneTrack({ title = it.name, artist = it.artist, url = it.url })
            if playNow then
                enqueue(trk, true)
                state.tab = "player"
            else
                local _, msg = saveAndVaultSong(lib, trk)
                setToast(msg, 2.0)
            end
        else
            setToast("Invalid shared item", 2.0)
        end
    end

    local function handleAction(act, data)
        if act == "quit" then
            running = false
        elseif act == "tab" then
            state.tab = data
            state.scroll = 0
            state.selected = 1
            if data == "songs" and (os.clock() - (state.lastCatalogSyncAt or 0)) >= 20 then
                syncAllSourcesNonBlocking(false)
            end
        elseif act == "open_bt" then
            state.tab = "bt"
            state.scroll = 0
            state.selected = 1
            scanForBoxes()
        elseif act == "open_inbox" then
            state.tab = "inbox"
            state.scroll = 0
            state.selected = 1
            fetchInboxFromHub()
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
            modalAddUrl(nil)
        elseif act == "save_cur" then
            modalSaveCurrent()
        elseif act == "share_cur" then
            local trk = currentTrack()
            if trk then shareItem("song", trk) else setToast("Nothing playing", 1.6) end
        elseif act == "search" then
            startSearch()
        elseif act == "config" then
            modalConfig()

        -- Bluetooth actions (single-tap connect!)
        elseif act == "bt_select" then
            state.selected = data
            local box = state.btBoxes[data]
            if box then
                if state.bt and state.bt.id == box.boxID then
                    setToast("Connected. Tap [Discon]", 1.8)
                else
                    pairWithBox(box)
                end
            end
        elseif act == "bt_scan" then
            scanForBoxes()
        elseif act == "bt_conn" then
            local box = state.btBoxes[state.selected] or state.btBoxes[1]
            if box then
                pairWithBox(box)
            else
                scanForBoxes()
            end
        elseif act == "bt_disc" then
            disconnectBox()

        -- Inbox actions
        elseif act == "in_select" then
            state.selected = data
            if isDoubleTap("in:" .. data) and inbox[data] then
                importInboxItem(inbox[data], true)
            end
        elseif act == "in_import" then
            importInboxItem(inbox[state.selected], false)
        elseif act == "in_play" then
            importInboxItem(inbox[state.selected], true)
        elseif act == "in_refresh" then
            fetchInboxFromHub()
        elseif act == "in_del" then
            if inbox[state.selected] then
                deleteInboxItem(inbox[state.selected])
                state.selected = math.max(1, math.min(state.selected, #inbox))
                setToast("Removed", 1.4)
            end

        -- Queue actions
        elseif act == "q_select" then
            state.selected = data
            if isDoubleTap("q:" .. data) then
                startTrackAt(data)
                state.tab = "player"
            end
        elseif act == "q_play" then
            local q = activeQueue()
            if q[state.selected] then
                startTrackAt(state.selected)
                state.tab = "player"
            end
        elseif act == "q_up" then
            if state.bt then setToast("Reorder local queue", 1.5); return end
            local i = state.selected
            if i > 1 and state.queue[i] then
                state.queue[i], state.queue[i - 1] = state.queue[i - 1], state.queue[i]
                if state.qIndex == i then state.qIndex = i - 1
                elseif state.qIndex == i - 1 then state.qIndex = i end
                state.selected = i - 1
            end
        elseif act == "q_down" then
            if state.bt then setToast("Reorder local queue", 1.5); return end
            local i = state.selected
            if i < #state.queue and state.queue[i] then
                state.queue[i], state.queue[i + 1] = state.queue[i + 1], state.queue[i]
                if state.qIndex == i then state.qIndex = i + 1
                elseif state.qIndex == i + 1 then state.qIndex = i end
                state.selected = i + 1
            end
        elseif act == "q_del" then
            if state.bt then
                sendBoxCmd({ cmd = "remove", index = state.selected })
                return
            end
            local i = state.selected
            if state.queue[i] then
                table.remove(state.queue, i)
                if #state.queue == 0 then
                    state.qIndex = 0
                    stopLocalPlayback(true)
                elseif i == state.qIndex then
                    state.qIndex = math.min(i, #state.queue)
                    if state.status == "playing" or state.status == "loading" then
                        startTrackAt(state.qIndex)
                    end
                elseif i < state.qIndex then
                    state.qIndex = state.qIndex - 1
                end
                state.selected = math.max(1, math.min(state.selected, #state.queue))
            end
        elseif act == "q_clr" then
            if state.bt then
                sendBoxCmd({ cmd = "clear" })
                setToast("Box queue cleared", 1.5)
                return
            end
            state.queue = {}
            state.qIndex = 0
            stopLocalPlayback(true)
            setToast("Queue cleared", 1.5)

        -- Saved Songs actions
        elseif act == "s_select" then
            state.selected = data
            if isDoubleTap("s:" .. data) and lib.songs[data] then
                enqueue(lib.songs[data], true)
                state.tab = "player"
            end
        elseif act == "s_play" then
            if lib.songs[state.selected] then
                enqueue(lib.songs[state.selected], true)
                state.tab = "player"
            end
        elseif act == "s_queue" then
            if lib.songs[state.selected] then enqueue(lib.songs[state.selected], false) end
        elseif act == "s_to_pl" then
            if lib.songs[state.selected] then modalAddToPlaylist(lib.songs[state.selected]) end
        elseif act == "s_share" then
            if lib.songs[state.selected] then shareItem("song", lib.songs[state.selected]) end
        elseif act == "s_del" then
            if lib.songs[state.selected] then
                local rem = lib.songs[state.selected]
                local k = songKey(rem.url, rem.ytId, rem.vaultSongId)
                if k then lib.hidden[k] = true end
                table.remove(lib.songs, state.selected)
                saveLibrary(lib)
                state.selected = math.max(1, math.min(state.selected, #lib.songs))
                setToast("Removed song", 1.5)
            end

        -- Playlists list actions
        elseif act == "pl_select" then
            state.selected = data
            if isDoubleTap("pl:" .. data) and lib.playlists[data] then
                state.openPlaylistId = lib.playlists[data].id
                state.tab = "playlist_view"
                state.selected = 1
                state.scroll = 0
            end
        elseif act == "pl_open" then
            local pl = lib.playlists[state.selected]
            if pl then
                state.openPlaylistId = pl.id
                state.tab = "playlist_view"
                state.selected = 1
                state.scroll = 0
            end
        elseif act == "pl_play" then
            local pl = lib.playlists[state.selected]
            if pl then loadPlaylistToQueue(pl, false, true) end
        elseif act == "pl_new" then
            if #lib.playlists >= MAX_PLAYLISTS then
                setToast("Max playlists reached", 2.0)
                return
            end
            local name = promptInput("New Playlist", "Playlist name:", "", "")
            if name and name ~= "" then
                lib.playlists[#lib.playlists + 1] = {
                    id = newId("pl"),
                    name = trunc(name, 24),
                    tracks = {},
                }
                saveLibrary(lib)
                state.selected = #lib.playlists
                setToast("Playlist created", 1.6)
            end
        elseif act == "pl_share" then
            local pl = lib.playlists[state.selected]
            if pl then
                if #pl.tracks == 0 then setToast("Playlist is empty", 1.8)
                else shareItem("playlist", pl) end
            end
        elseif act == "pl_del" then
            if lib.playlists[state.selected] then
                table.remove(lib.playlists, state.selected)
                saveLibrary(lib)
                state.selected = math.max(1, math.min(state.selected, #lib.playlists))
                setToast("Deleted playlist", 1.5)
            end

        -- Inside Playlist actions
        elseif act == "plv_select" then
            state.selected = data
            local _, pl = getOpenPlaylist()
            if pl and isDoubleTap("plv:" .. data) and pl.tracks[data] then
                enqueue(pl.tracks[data], true)
                state.tab = "player"
            end
        elseif act == "plv_all" then
            local _, pl = getOpenPlaylist()
            if pl then loadPlaylistToQueue(pl, false, true) end
        elseif act == "plv_shf" then
            local _, pl = getOpenPlaylist()
            if pl then loadPlaylistToQueue(pl, true, true) end
        elseif act == "plv_add" then
            local _, pl = getOpenPlaylist()
            if not pl then return end
            local opts = {
                { label = "Paste New DFPWM URL", value = "url", bg = th.accent, fg = colors.black },
            }
            if #lib.songs > 0 then
                opts[#opts + 1] = { label = "Pick from Saved Songs", value = "saved", bg = colors.cyan, fg = colors.black }
            end
            local mode = chooseAction("Add to Playlist", trunc(pl.name, 22), opts)
            if mode == "url" then
                modalAddUrl(pl)
            elseif mode == "saved" then
                local sOpts = {}
                local start = math.max(1, #lib.songs - 5)
                for i = #lib.songs, start, -1 do
                    sOpts[#sOpts + 1] = { label = trunc(lib.songs[i].title, 20), value = i }
                end
                local pick = chooseAction("Pick Saved Song", "Recent saved songs", sOpts)
                if pick and lib.songs[pick] then
                    pl.tracks[#pl.tracks + 1] = cloneTrack(lib.songs[pick])
                    saveLibrary(lib)
                    setToast("Added to playlist", 1.6)
                end
            end
        elseif act == "plv_rem" then
            local _, pl = getOpenPlaylist()
            if pl and pl.tracks[state.selected] then
                table.remove(pl.tracks, state.selected)
                saveLibrary(lib)
                state.selected = math.max(1, math.min(state.selected, #pl.tracks))
                setToast("Removed from list", 1.4)
            end
        elseif act == "plv_back" then
            state.tab = "playlists"
            state.selected = 1
            state.scroll = 0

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
                local _, msg = saveAndVaultSong(lib, trk)
                setToast(msg, 2.0)
            end
        elseif act == "sr_back" then
            state.tab = "player"
            state.selected = 1
            state.scroll = 0
        end
    end

    -- ============================================================
    -- Main Event Loop (non-blocking audio + Bluetooth + P2P share)
    -- ============================================================

    state.lastAnimAtMs = nowMs()
    animTimer = os.startTimer(0.20)
    syncAllSourcesNonBlocking(true)

    handleBgEvent = function(ev, p1, p2, p3)
        if ev == "rednet_message" then
            local senderID, msg, proto = p1, p2, p3
            if proto == BOX_PROTOCOL and type(msg) == "table" then
                if msg.cmd == "discover_reply" then
                    local exists = false
                    for i = 1, #state.btBoxes do
                        if state.btBoxes[i].boxID == msg.boxID then
                            state.btBoxes[i] = msg
                            exists = true
                            break
                        end
                    end
                    if not exists then
                        state.btBoxes[#state.btBoxes + 1] = msg
                    end
                    sortBtBoxes()
                    state.selected = 1
                elseif msg.cmd == "pair_result" then
                    if msg.ok then
                        local handoffQ = state.queue
                        local handoffIdx = state.qIndex >= 1 and state.qIndex or 1
                        local hadLocal = (#handoffQ > 0 and state.status ~= "stopped")
                        stopLocalPlayback(true)
                        state.bt = {
                            id = msg.boxID,
                            name = msg.name or ("Box#" .. msg.boxID),
                            range = msg.range or 10,
                            dist = msg.dist,
                            status = "stopped",
                            queue = {},
                        }
                        if msg.state then applyBoxStatus(msg.state) end
                        if hadLocal then
                            sendBoxCmd({
                                cmd = "load_queue",
                                queue = handoffQ,
                                index = handoffIdx,
                                volume = lib.volume,
                                loop = lib.loop,
                                shuffle = lib.shuffle,
                            })
                            setToast("Streaming on " .. trunc(state.bt.name, 9) .. "!", 2.2)
                        else
                            setToast("Paired: " .. trunc(state.bt.name, 12), 2.0)
                        end
                        state.tab = "player"
                    else
                        setToast(trunc(msg.error or "Pair failed", 24), 2.6)
                    end
                elseif msg.cmd == "status" and state.bt and msg.boxID == state.bt.id then
                    applyBoxStatus(msg)
                end
            elseif proto == SHARE_PROTOCOL and type(msg) == "table" and msg.cmd == "share" and type(msg.item) == "table" then
                local it = msg.item
                local target = trim(it.to or "all"):lower()
                if target == "all" or target == myName:lower() then
                    it.localOnly = true
                    inbox[#inbox + 1] = it
                    saveInbox(inbox)
                    setToast("Got: " .. trunc(it.name or "song", 14) .. " [IN]", 3.0)
                end
            elseif proto == VAULT_PROTOCOL and type(msg) == "table" then
                if msg.cmd == "db_pong" then
                    if msg.isHost or not state.vaultGatewayIsHost then
                        state.vaultGatewayID = msg.vaultID or senderID
                        state.vaultGatewayIsHost = (msg.isHost == true)
                    end
                    state.vaultPingTimer = nil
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
                        setToast("Sending to Vault #" .. state.vaultGatewayID, 2.0)
                    end
                elseif msg.cmd == "db_list_reply" and type(msg.songs) == "table" then
                    if msg.isHost or not state.vaultGatewayIsHost then
                        state.vaultGatewayID = msg.vaultID or senderID
                        state.vaultGatewayIsHost = (msg.isHost == true)
                    end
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
                    local added = mergeCatalogTracks(mapped, false)
                    if added > 0 then
                        pushCatalogNonBlocking(mapped, false)
                        setToast("Synced +" .. added .. " from Vault", 2.0)
                    end
                elseif msg.cmd == "vault_saved" then
                    if msg.ok and type(msg.song) == "table" and msg.kind ~= "video" and msg.song.kind ~= "video" then
                        local matchUrl = trim(msg.sourceUrl or msg.song.sourceUrl or "")
                        if matchUrl ~= "" then
                            local sIdx = findSongByUrl(lib, matchUrl, msg.song.ytId, msg.song.id)
                            if sIdx and lib.songs[sIdx] then
                                lib.songs[sIdx].vaultID = msg.vaultID or senderID
                                lib.songs[sIdx].vaultSongId = msg.song.id
                                lib.songs[sIdx].vaultRate = msg.song.rate
                                lib.songs[sIdx].vaultFactor = msg.song.factor
                                saveLibrary(lib)
                            end
                        end
                        if msg.already then
                            setToast("Already in Vault #" .. tostring(msg.vaultID or senderID), 2.2)
                        else
                            setToast("Stored in Vault #" .. tostring(msg.vaultID or senderID), 2.4)
                        end
                    elseif not msg.ok then
                        setToast("DB err: " .. trunc(tostring(msg.error or "full"), 16), 2.8)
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
                            decoder = makeDecoder()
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
            elseif (proto == config.network.hubProtocol or proto == config.network.legacyProtocol or proto == config.network.legacyPebbleHubProtocol) and type(msg) == "table" then
                if msg.type == "server_announcement" then
                    local wasUnknown = (state.hubID ~= senderID)
                    state.hubID = senderID
                    if wasUnknown then
                        pushCatalogNonBlocking(lib.songs, true)
                    end
                elseif msg.type == "music_catalog" and type(msg.payload) == "table" then
                    state.hubID = senderID
                    local p = msg.payload
                    if type(p.songs) == "table" then
                        local added = mergeCatalogTracks(p.songs, false)
                        if added > 0 then
                            setToast("Synced +" .. added .. " songs!", 1.8)
                        end
                    end
                end
            end
            return true

        elseif ev == "speaker_audio_empty" then
            if not state.bt and state.status == "playing" then
                local primaryName = speakers[1] and speakers[1].name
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
                    local results, err = parseSearchResults(raw, lib)
                    if results then
                        state.searchResults = results
                        setToast("Found " .. #results .. " tracks", 2.0)
                    else
                        setToast(err or "Search failed", 2.4)
                    end
                else
                    setToast("Empty API reply", 2.0)
                end
            elseif not state.bt and state.chunk and state.chunk.pendingUrl and url == state.chunk.pendingUrl then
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
                        else
                            closeStream()
                            state.status = "error"
                            state.statusMsg = "Convert timeout (150s)"
                        end
                    elseif okJ and type(parsed) == "table" and parsed.status == "error" then
                        closeStream()
                        state.status = "error"
                        state.statusMsg = trunc(tostring(parsed.error or "Server error"), 22)
                    else
                        local fb = ch.fallbackUrl
                        state.chunk = nil
                        startLegacyStream(fb)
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
                            local r = pumpAudio()
                            if r == "eof" then playNext(true) end
                            maybePrefetchChunk()
                        elseif ch.eof then
                            closeStream()
                            state.status = "error"
                            state.statusMsg = "Empty stream (YT err)"
                            setToast("Server sent 0 bytes!", 2.8)
                        else
                            state.statusMsg = "Buffering live..."
                        end
                    else
                        if state.status == "playing" and not state.waitingSpeaker and #ch.dataQueue > 0 then
                            local r = pumpAudio()
                            if r == "eof" then playNext(true) end
                        end
                        maybePrefetchChunk()
                    end
                end
            elseif not state.bt and state.activeUrl and url == state.activeUrl then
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
                setToast("Search failed: " .. trunc(errMsg or "err", 12), 2.5)
            elseif not state.bt and state.chunk and state.chunk.pendingUrl and url == state.chunk.pendingUrl then
                local ch = state.chunk
                ch.pendingUrl = nil
                state.loadTimer = nil
                local em = tostring(errMsg or "HTTP failed")
                if ch.phase == "prepare" then
                    local lower = em:lower()
                    if lower:find("not found", 1, true) or lower:find("404", 1, true) then
                        local fb = ch.fallbackUrl
                        state.chunk = nil
                        startLegacyStream(fb)
                    elseif ch.retries < 2 then
                        ch.retries = ch.retries + 1
                        state.statusMsg = "Waking server..."
                        ch.pollTimer = os.startTimer(2.5)
                    else
                        closeStream()
                        state.status = "error"
                        state.statusMsg = trunc(em, 22)
                        setToast("Stream failed", 2.2)
                    end
                elseif ch.retries < 4 then
                    ch.retries = ch.retries + 1
                    ch.pollTimer = os.startTimer(1.0)
                else
                    closeStream()
                    state.status = "error"
                    state.statusMsg = trunc("Chunk: " .. em, 22)
                    setToast("Chunk failed", 2.2)
                end
            elseif not state.bt and state.activeUrl and url == state.activeUrl then
                closeStream()
                state.status = "error"
                state.statusMsg = trunc(errMsg or "HTTP failed", 22)
                setToast("Stream failed", 2.2)
            end
            return true

        elseif ev == "timer" then
            if p1 == animTimer then
                state.lastAnimAtMs = nowMs()
                state.eqTick = state.eqTick + 1
                local st = activeStatus()
                if st == "playing" then
                    for i = 1, #state.eqBars do
                        state.eqBars[i] = math.random(1, 3)
                    end
                    if not state.bt then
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
                    end
                elseif st == "loading" and not state.bt and state.chunk and state.chunk.phase == "chunk" and state.chunk.pendingUrl and (nowMs() - (state.chunk.pendingAtMs or 0)) >= 20000 then
                    state.chunk.pendingUrl = nil
                    state.chunk.retries = (state.chunk.retries or 0) + 1
                    if state.chunk.retries <= 5 then
                        requestNextChunk()
                    end
                end
                animTimer = os.startTimer(0.20)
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
                        state.statusMsg = trunc(reqErr or "HTTP blocked", 22)
                    end
                else
                    requestNextChunk()
                end
            elseif state.btScanTimer and p1 == state.btScanTimer then
                state.btScanning = false
                state.btScanTimer = nil
                if #state.btBoxes == 0 then
                    setToast("No BT boxes found", 2.0)
                else
                    setToast("Found " .. #state.btBoxes .. " box(es)", 1.8)
                end
            elseif state.loadTimer and p1 == state.loadTimer then
                if not state.bt and state.status == "loading" then
                    closeStream()
                    state.status = "error"
                    state.statusMsg = "Connect timeout"
                end
            elseif state.searchTimer and p1 == state.searchTimer then
                state.searchPendingUrl = nil
                state.searchTimer = nil
                setToast("Search timed out", 2.2)
            elseif state.vaultPingTimer and p1 == state.vaultPingTimer then
                state.vaultPingTimer = nil
                state.pendingVaultSaves = {}
            elseif state.vaultFetch and p1 == state.vaultFetch.timer then
                local trkRef = state.vaultFetch.trk
                state.vaultFetch = nil
                startHttpStream(trkRef)
            end
            return true

        elseif ev == "peripheral" or ev == "peripheral_detach" then
            speakers = findSpeakers()
            hasModem = openRednetModems()
            return true
        end
        return false
    end

    local function runLoop()
        local dirty = true
        while running do
            ensureAnimTimer()
            if dirty then
                draw()
                dirty = false
            end
            local ev, p1, p2, p3 = os.pullEvent()
            local wasToast = (state.toast ~= "" and os.clock() < state.toastUntil)

            if handleBgEvent(ev, p1, p2, p3) then
                if ev == "timer" and p1 == animTimer then
                    local st = activeStatus()
                    if st == "playing" or st == "loading" then
                        dirty = true
                    elseif state.toast ~= "" and os.clock() >= state.toastUntil then
                        state.toast = ""
                        dirty = true
                    end
                elseif ev == "rednet_message" then
                    if type(p2) == "table" and (p3 == BOX_PROTOCOL or p3 == SHARE_PROTOCOL or p3 == VAULT_PROTOCOL or p3 == config.network.hubProtocol) then
                        dirty = true
                    end
                else
                    dirty = true
                end
            elseif ev == "cave_notify" or ev == "cave_notify_expire" then
                dirty = true
            elseif ev == "mouse_click" then
                local nAct = Notify.handleClick(p1, p2, p3)
                if nAct == "dismissed" then
                    dirty = true
                elseif not nAct then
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
                            dirty = true
                            break
                        end
                    end
                end

            elseif ev == "mouse_scroll" then
                if state.tab == "player" then
                    adjustVolume(p1 < 0 and 0.1 or -0.1)
                else
                    state.selected = math.max(1, state.selected + (p1 > 0 and 1 or -1))
                end
                dirty = true

            elseif ev == "key" then
                dirty = true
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
                    if state.tab == "queue" then handleAction("q_play")
                    elseif state.tab == "songs" then handleAction("s_play")
                    elseif state.tab == "playlists" then handleAction("pl_open")
                    elseif state.tab == "playlist_view" then handleAction("plv_all")
                    elseif state.tab == "search" then handleAction("sr_play")
                    elseif state.tab == "bt" then handleAction("bt_conn")
                    elseif state.tab == "inbox" then handleAction("in_play")
                    end
                elseif p1 == keys.backspace then
                    if state.tab == "playlist_view" then handleAction("plv_back")
                    elseif state.tab == "search" or state.tab == "bt" or state.tab == "inbox" then handleAction("sr_back")
                    else running = false end
                end

            elseif ev == "char" then
                local ch = tostring(p1):lower()
                if ch == "q" then
                    running = false
                elseif ch == "p" then
                    togglePlayPause()
                elseif ch == "n" then
                    playNext(false)
                elseif ch == "b" then
                    handleAction("open_bt")
                elseif ch == "i" then
                    handleAction("open_inbox")
                elseif ch == "l" then
                    cycleLoop()
                elseif ch == "s" then
                    toggleShuffle()
                elseif ch == "a" then
                    modalAddUrl(nil)
                elseif ch == "+" or ch == "=" then
                    adjustVolume(0.1)
                elseif ch == "-" or ch == "_" then
                    adjustVolume(-0.1)
                elseif ch == "c" then
                    modalConfig()
                elseif ch == "1" then
                    state.tab = "player"
                elseif ch == "2" then
                    state.tab = "queue"; state.selected = 1
                elseif ch == "3" then
                    state.tab = "songs"; state.selected = 1
                    if (os.clock() - (state.lastCatalogSyncAt or 0)) >= 20 then
                        syncAllSourcesNonBlocking(false)
                    end
                elseif ch == "4" then
                    state.tab = "playlists"; state.selected = 1
                end

            end
        end
    end

    local okRun, errRun = pcall(runLoop)
    closeStream()
    stopAllSpeakers(speakers)
    if not okRun then
        error(errRun, 0)
    end
end

return MusicApp

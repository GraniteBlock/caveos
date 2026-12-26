-- cave/server/music_box.lua
-- CaveMusic Bluetooth Speaker Box (Role 5).
-- Attach a Speaker (direct or wired cable) + Ender Modem (or Wireless Modem).
-- Players within range (default 10 blocks via GPS, or 4-digit PIN when GPS
-- is unavailable) can connect from CaveMusic to stream and remote-control audio.

local Storage = require("cave.shared.storage")
local Transport = require("cave.shared.transport")
local config = require("cave.shared.config")

local MusicBox = {}

MusicBox.PROTOCOL = "cave_music_box"
local CONFIG_PATH = "/cave_data/music_box.tbl"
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
local LOOP_MODES = { "off", "queue", "song" }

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
    return string.format("%d:%02d", m, s)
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
    if id and #id >= 6 and #id <= 20 then return id end
    return nil
end

local function urlEncode(s)
    s = tostring(s or "")
    s = s:gsub("([^%w %-%_%.%~])", function(c)
        return string.format("%%%02X", string.byte(c))
    end)
    return (s:gsub(" ", "+"))
end

local function resolvePlayUrl(rawUrl)
    local u = trim(rawUrl or "")
    local ytId = extractYouTubeId(u)
    if not ytId then return u, nil end
    local tpl = (config.music and trim(config.music.defaultStreamApi or "")) or ""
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

local function cleanTrack(t)
    if type(t) ~= "table" or not isValidHttpUrl(t.url) then return nil end
    return {
        id = tostring(t.id or Storage.randomId("bt")),
        title = trunc(trim(t.title or "Track"), 40),
        artist = trunc(trim(t.artist or ""), 28),
        url = trim(t.url),
        duration = tonumber(t.duration),
    }
end

function MusicBox.run()
    local uOk, Updater = pcall(require, "cave.os.updater")
    if uOk and Updater then
        pcall(Updater.autoCheckAndUpdate, "music_box", false)
    end
    local cfg = loadConfig()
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

    local state = {
        queue = {},
        qIndex = 0,
        status = "stopped", -- "stopped" | "loading" | "playing" | "paused" | "error"
        statusMsg = "",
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
        waitingSpeaker = false,
        eof = false,
        bytesRead = 0,
        totalBytes = nil,
        loadTimer = nil,
        controllerID = nil,
        controllerName = nil,
        controllerSeen = 0,
        notice = (#speakers == 0 and "Attach a Speaker!") or (#modems == 0 and "Attach Ender Modem!") or "Ready for Bluetooth pair",
    }

    local running = true
    local audioTimer = nil
    local hbTimer = nil
    local handleBgEvent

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
            total = state.totalBytes and (state.totalBytes / DFPWM_BYTES_PER_SEC) or nil,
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
            pcall(rednet.send, id, buildStatusPayload(), MusicBox.PROTOCOL)
        end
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
    end

    local function stopPlayback()
        closeStream()
        stopAllSpeakers(speakers)
        state.status = "stopped"
        state.bytesRead = 0
        state.totalBytes = nil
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
        if state.status ~= "playing" or (not state.resp and not state.chunk) then return end
        if #speakers == 0 then
            speakers = findSpeakers()
            if #speakers == 0 then
                state.status = "error"
                state.statusMsg = "No speaker attached"
                closeStream()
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
        if state.chunk then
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
            sendStatus()
            return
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
            sendStatus()
            return
        end
        if not http or not http.request then
            state.status = "error"
            state.statusMsg = "HTTP API disabled"
            sendStatus()
            return
        end
        if not isValidHttpUrl(trk.url) then
            state.status = "error"
            state.statusMsg = "Invalid URL"
            sendStatus()
            return
        end

        local playUrl, ytErr = resolvePlayUrl(trk.url)
        if not playUrl then
            state.status = "error"
            state.statusMsg = ytErr or "No Stream API"
            sendStatus()
            return
        end

        local function startLegacyBoxStream()
            local okReq, reqErr = safeHttpRequest(playUrl, true)
            if not okReq then
                state.status = "error"
                state.statusMsg = trunc(reqErr or "HTTP blocked", 24)
                sendStatus()
                return
            end
            state.chunk = nil
            state.activeUrl = playUrl
            state.status = "loading"
            state.statusMsg = "Converting (~35-60s)..."
            state.loadTimer = os.startTimer(125)
            sendStatus()
        end

        decoder = makeDecoder()
        local ytId = extractYouTubeId(trk.url)
        local tpl = (config.music and trim(config.music.defaultStreamApi or "")) or ""
        local base = ytId and extractApiBase(tpl) or nil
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
                sendStatus()
                return
            end
        end
        startLegacyBoxStream()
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

    local function togglePlayPause()
        if state.status == "playing" then
            snapshotPauseBuffers()
            state.status = "paused"
            state.waitingSpeaker = false
            stopAllSpeakers(speakers)
            sendStatus()
        elseif state.status == "paused" then
            state.status = "playing"
            state.waitingSpeaker = false
            sendStatus()
            local r = pumpAudio()
            if r == "eof" then playNext(true) end
        elseif state.status == "loading" then
            stopPlayback()
        elseif #state.queue > 0 then
            startTrackAt(state.qIndex >= 1 and state.qIndex or 1)
        end
    end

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

    local function handleMessage(senderID, msg)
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
            }, MusicBox.PROTOCOL)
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
                pcall(rednet.send, senderID, { cmd = "pair_result", ok = false, reason = reason, error = errText, dist = dist }, MusicBox.PROTOCOL)
                return
            end
            state.controllerID = senderID
            state.controllerName = trunc(trim(msg.from or ("PC #" .. senderID)), 16)
            state.controllerSeen = os.clock()
            state.notice = "Connected: " .. state.controllerName
            pcall(rednet.send, senderID, {
                cmd = "pair_result",
                ok = true,
                boxID = os.getComputerID(),
                name = cfg.name,
                range = cfg.range,
                dist = dist,
                via = reason,
                state = buildStatusPayload(),
            }, MusicBox.PROTOCOL)
            return
        end

        if cmd == "unpair" then
            if state.controllerID == senderID then
                state.controllerID = nil
                state.controllerName = nil
                state.notice = "Device disconnected"
            end
            return
        end

        -- Control commands: require active controller (or matching range/PIN check)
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
                local idx = clamp(math.floor(tonumber(msg.index) or 1), 1, #state.queue)
                if msg.volume ~= nil then cfg.volume = clamp(tonumber(msg.volume) or cfg.volume, 0.0, 3.0) end
                if msg.loop == "off" or msg.loop == "queue" or msg.loop == "song" then cfg.loop = msg.loop end
                if msg.shuffle ~= nil then cfg.shuffle = (msg.shuffle == true) end
                saveConfig(cfg)
                startTrackAt(idx)
                state.notice = "Streaming from " .. (state.controllerName or "phone")
            end
        elseif cmd == "add_track" then
            local c = cleanTrack(msg.track)
            if c and #state.queue < MAX_QUEUE then
                state.queue[#state.queue + 1] = c
                if msg.playNow or state.qIndex == 0 then
                    startTrackAt(#state.queue)
                else
                    sendStatus(senderID)
                end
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
            sendStatus(senderID)
        elseif cmd == "loop" then
            if msg.loop == "off" or msg.loop == "queue" or msg.loop == "song" then
                cfg.loop = msg.loop
                saveConfig(cfg)
                sendStatus(senderID)
            end
        elseif cmd == "shuffle" then
            cfg.shuffle = (msg.shuffle == true)
            saveConfig(cfg)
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
                sendStatus(senderID)
            end
        elseif cmd == "clear" then
            state.queue = {}
            state.qIndex = 0
            stopPlayback()
        end
    end

    local function draw()
        local w, h = term.getSize()
        local bg = colors.black
        local panel = colors.gray
        local accent = colors.cyan
        local fg = colors.white
        local muted = colors.lightGray

        term.setBackgroundColor(bg)
        term.clear()

        -- Header
        term.setCursorPos(1, 1)
        term.setBackgroundColor(panel)
        term.setTextColor(accent)
        term.write(padRight(" CaveMusic Box  [" .. cfg.name .. "]", w))

        local function line(y, label, val, valCol)
            if y >= h then return end
            term.setCursorPos(2, y)
            term.setBackgroundColor(bg)
            term.setTextColor(muted)
            term.write(label)
            term.setTextColor(valCol or fg)
            term.write(trunc(tostring(val), w - #label - 2))
        end

        line(3, "Status:   ", state.status:upper() .. (state.statusMsg ~= "" and (" (" .. state.statusMsg .. ")") or ""),
            state.status == "playing" and colors.lime or (state.status == "error" and colors.red or colors.yellow))
        line(4, "Speakers: ", #speakers > 0 and (#speakers == 1 and "1 ready" or (#speakers .. " wired (mall mode)")) or "NONE ATTACHED!",
            #speakers > 0 and colors.lime or colors.red)
        line(5, "Modem:    ", #modems > 0 and ("Ready (" .. #modems .. ")") or "NONE ATTACHED!",
            #modems > 0 and colors.lime or colors.red)
        local gpsTxt = cfg.x and string.format("%.0f, %.0f, %.0f (range %dm)", cfg.x, cfg.y, cfg.z, cfg.range)
            or ("No GPS (use PIN to pair)")
        line(6, "Location: ", gpsTxt, cfg.x and colors.cyan or colors.yellow)
        line(7, "Pair PIN: ", cfg.pin .. "  (ID #" .. os.getComputerID() .. ")", colors.lime)
        line(8, "Device:   ", state.controllerName or "Waiting for CaveMusic...", state.controllerName and colors.lime or muted)

        -- Now Playing Card
        local trk = currentTrack()
        for y = 10, 13 do
            if y < h - 1 then
                term.setCursorPos(2, y)
                term.setBackgroundColor(panel)
                term.write(string.rep(" ", math.max(1, w - 2)))
            end
        end
        if h >= 15 then
            term.setCursorPos(3, 10)
            term.setBackgroundColor(panel)
            term.setTextColor(accent)
            term.write(trunc(trk and trk.title or "Nothing playing", w - 4))
            term.setCursorPos(3, 11)
            term.setTextColor(muted)
            term.write(trunc(trk and (trk.artist ~= "" and trk.artist or trk.url) or "Connect within " .. cfg.range .. "m on your phone", w - 4))

            local elapsed = getElapsedSec()
            local barW = math.max(8, w - 18)
            local ratio = 0
            local right = "STREAM"
            if state.totalBytes and state.totalBytes > 0 then
                local totalSec = state.totalBytes / DFPWM_BYTES_PER_SEC
                ratio = clamp(elapsed / totalSec, 0, 1)
                right = fmtTime(totalSec)
            elseif state.status == "playing" or state.status == "paused" then
                ratio = (elapsed % 30) / 30
            end
            local filled = math.floor(barW * ratio + 0.5)
            term.setCursorPos(3, 12)
            term.setTextColor(colors.lime)
            term.write(string.rep("=", filled))
            term.setTextColor(colors.lightGray)
            term.write(string.rep("-", math.max(0, barW - filled)))
            term.setTextColor(fg)
            term.write(" " .. fmtTime(elapsed) .. "/" .. right)

            term.setCursorPos(3, 13)
            term.setTextColor(colors.yellow)
            term.write(string.format("Vol: %d%%   Loop: %s   Shf: %s   Q: %d/%d",
                math.floor(cfg.volume * 100 + 0.5),
                cfg.loop:upper(),
                cfg.shuffle and "ON" or "OF",
                state.qIndex, #state.queue))
        end

        if h >= 17 then
            line(15, "Note: ", state.notice, muted)
        end

        term.setCursorPos(1, h)
        term.setBackgroundColor(panel)
        term.setTextColor(muted)
        term.write(padRight(" [Spc] [N]xt [S]tp [+/-]Vol [U]Upd [C]fg [Q]uit", w))
    end

    local function readLineKeepAlive()
        local sx, sy = term.getCursorPos()
        local val = ""
        term.setCursorBlink(true)
        while true do
            ensureTimers()
            term.setCursorPos(sx, sy)
            local w = term.getSize()
            term.write(padRight(val, math.max(1, w - sx + 1)))
            term.setCursorPos(math.min(w, sx + #val), sy)
            local ev, p1, p2, p3 = os.pullEvent()
            if ev == "char" then
                val = val .. tostring(p1)
            elseif ev == "paste" then
                val = val .. tostring(p1 or ""):gsub("[\r\n]+", " ")
            elseif ev == "key" then
                if p1 == keys.enter then
                    break
                elseif p1 == keys.backspace and #val > 0 then
                    val = val:sub(1, #val - 1)
                elseif p1 == keys.escape then
                    val = ""
                    break
                end
            elseif handleBgEvent then
                handleBgEvent(ev, p1, p2, p3)
            end
        end
        term.setCursorBlink(false)
        print("")
        return val
    end

    local function waitKeepAlive(secs)
        local doneAt = nowMs() + math.floor((secs or 1.0) * 1000)
        local wt = os.startTimer(secs or 1.0)
        while nowMs() < doneAt do
            ensureTimers()
            local ev, p1, p2, p3 = os.pullEvent()
            if ev == "timer" and p1 == wt then
                break
            elseif handleBgEvent then
                handleBgEvent(ev, p1, p2, p3)
            end
        end
    end

    local function configMenu()
        term.setBackgroundColor(colors.black)
        term.clear()
        term.setCursorPos(1, 1)
        term.setTextColor(colors.cyan)
        print("=== CaveMusic Box Config ===")
        term.setTextColor(colors.white)
        print("")
        write("Box Name [" .. cfg.name .. "]: ")
        local nm = trim(readLineKeepAlive())
        if nm ~= "" then cfg.name = trunc(nm, 22) end

        write("Range in blocks [" .. cfg.range .. "]: ")
        local rg = tonumber(readLineKeepAlive())
        if rg then cfg.range = clamp(math.floor(rg), 2, 64) end

        write("New 4-digit PIN [" .. cfg.pin .. "]: ")
        local pn = trim(readLineKeepAlive())
        if pn:match("^%d%d%d%d$") then cfg.pin = pn end

        write("Refresh GPS coords? [y/N]: ")
        local gf = trim(readLineKeepAlive()):lower()
        if gf == "y" then
            if tryAutoGps(cfg) then
                print("GPS updated: " .. cfg.x .. ", " .. cfg.y .. ", " .. cfg.z)
            else
                print("No GPS signal. Enter coords manually or blank to skip:")
                write("X: "); local mx = tonumber(readLineKeepAlive())
                write("Y: "); local my = tonumber(readLineKeepAlive())
                write("Z: "); local mz = tonumber(readLineKeepAlive())
                if mx and my and mz then
                    cfg.x, cfg.y, cfg.z = mx, my, mz
                    print("Manual coords saved!")
                end
            end
            waitKeepAlive(1.0)
        end
        saveConfig(cfg)
        ensureTimers()
        state.notice = "Config saved"
    end

    state.lastAudioAtMs = nowMs()
    state.lastHbAtMs = nowMs()
    audioTimer = os.startTimer(0.20)
    hbTimer = os.startTimer(0.5)

    handleBgEvent = function(ev, p1, p2, p3)
        if ev == "rednet_message" then
            local senderID, msg, proto = p1, p2, p3
            if proto == MusicBox.PROTOCOL then
                handleMessage(senderID, msg)
            end
            return true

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
            if state.chunk and state.chunk.pendingUrl and url == state.chunk.pendingUrl then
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
                            sendStatus()
                        else
                            closeStream()
                            state.status = "error"
                            state.statusMsg = "Convert timeout (150s)"
                            sendStatus()
                        end
                    elseif okJ and type(parsed) == "table" and parsed.status == "error" then
                        closeStream()
                        state.status = "error"
                        state.statusMsg = trunc(tostring(parsed.error or "Server error"), 24)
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
                            sendStatus()
                            local r = pumpAudio()
                            if r == "eof" then playNext(true) end
                            maybePrefetchChunk()
                        elseif ch.eof then
                            closeStream()
                            state.status = "error"
                            state.statusMsg = "Empty stream (YT err)"
                            sendStatus()
                        else
                            state.statusMsg = "Buffering live..."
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
                sendStatus()
                local r = pumpAudio()
                if r == "eof" then playNext(true) end
            else
                pcall(handle.close)
            end
            return true

        elseif ev == "http_failure" then
            local url, errMsg = p1, p2
            if state.chunk and state.chunk.pendingUrl and url == state.chunk.pendingUrl then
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
                        sendStatus()
                    elseif ch.retries < 2 then
                        ch.retries = ch.retries + 1
                        state.statusMsg = "Waking server..."
                        ch.pollTimer = os.startTimer(2.5)
                        sendStatus()
                    else
                        closeStream()
                        state.status = "error"
                        state.statusMsg = trunc(em, 24)
                        sendStatus()
                    end
                elseif ch.retries < 4 then
                    ch.retries = ch.retries + 1
                    ch.pollTimer = os.startTimer(1.0)
                else
                    closeStream()
                    state.status = "error"
                    state.statusMsg = trunc("Chunk: " .. em, 24)
                    sendStatus()
                end
            elseif state.activeUrl and url == state.activeUrl then
                closeStream()
                state.status = "error"
                state.statusMsg = trunc(errMsg or "HTTP failed", 24)
                sendStatus()
            end
            return true

        elseif ev == "timer" then
            if p1 == audioTimer then
                state.lastAudioAtMs = nowMs()
                if state.status == "playing" then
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
                elseif state.status == "loading" and state.chunk and state.chunk.phase == "chunk" and state.chunk.pendingUrl and (nowMs() - (state.chunk.pendingAtMs or 0)) >= 20000 then
                    state.chunk.pendingUrl = nil
                    state.chunk.retries = (state.chunk.retries or 0) + 1
                    if state.chunk.retries <= 5 then
                        requestNextChunk()
                    end
                end
                audioTimer = os.startTimer(0.20)
            elseif p1 == hbTimer then
                state.lastHbAtMs = nowMs()
                if state.controllerID then
                    sendStatus(state.controllerID)
                end
                hbTimer = os.startTimer(0.5)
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
                    sendStatus()
                end
            end
            return true

        elseif ev == "peripheral" or ev == "peripheral_detach" then
            speakers = findSpeakers()
            modems = openModems()
            return true
        end
        return false
    end

    local function loop()
        while running do
            ensureTimers()
            draw()
            local ev, p1, p2, p3 = os.pullEvent()

            if handleBgEvent(ev, p1, p2, p3) then
                -- handled in background dispatcher
            elseif ev == "key" then
                if p1 == keys.space then togglePlayPause() end
            elseif ev == "char" then
                local ch = tostring(p1):lower()
                if ch == "q" then running = false
                elseif ch == "n" then playNext(false)
                elseif ch == "b" then playPrev()
                elseif ch == "s" then stopPlayback()
                elseif ch == "+" or ch == "=" then
                    cfg.volume = clamp(math.floor((cfg.volume + 0.1) * 100 + 0.5) / 100, 0.0, 3.0)
                    saveConfig(cfg); sendStatus()
                elseif ch == "-" or ch == "_" then
                    cfg.volume = clamp(math.floor((cfg.volume - 0.1) * 100 + 0.5) / 100, 0.0, 3.0)
                    saveConfig(cfg); sendStatus()
                elseif ch == "l" then
                    local cur = 1
                    for i = 1, #LOOP_MODES do if LOOP_MODES[i] == cfg.loop then cur = i end end
                    cfg.loop = LOOP_MODES[(cur % #LOOP_MODES) + 1]
                    saveConfig(cfg); sendStatus()
                elseif ch == "u" then
                    stopPlayback()
                    local uOk2, Updater2 = pcall(require, "cave.os.updater")
                    if uOk2 and Updater2 then
                        Updater2.autoCheckAndUpdate("music_box", true)
                    else
                        state.notice = "Updater module missing"
                    end
                elseif ch == "c" then
                    configMenu()
                end
            end
        end
    end

    local ok, err = pcall(loop)
    closeStream()
    stopAllSpeakers(speakers)
    if not ok then error(err, 0) end
end

return MusicBox

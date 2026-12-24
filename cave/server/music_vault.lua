-- cave/server/music_vault.lua
-- CaveVault: ultra-lightweight standalone Song Vault (crunchy 12kHz DFPWM).
-- Zero CaveOS library dependencies! Total install footprint is ~30 KB so ~97%
-- of a default 1 MB computer stays free for storing songs (~3 songs each).
--
-- Connect ANY number of Vault computers in a long row using Wired Modems +
-- Networking Cable (or Ender/Wireless Modems). Every Vault automatically shares
-- its song list, shows combined free space, routes new [S] saves to whichever
-- computer in the row has the most free space, and streams songs across the row!
--
-- Storage rates:
--   12000 Hz (factor 4, crunchy):  1,500 B/s (~270 KB / 3 min, ~360 KB / 4 min)
--   16000 Hz (factor 3, lo-fi):    2,000 B/s (~360 KB / 3 min, ~480 KB / 4 min)
--   24000 Hz (factor 2, FM):       3,000 B/s (~540 KB / 3 min, ~720 KB / 4 min)
--   48000 Hz (factor 1, full):     6,000 B/s (~1.08 MB / 3 min, ~1.44 MB / 4 min)

local VAULT_PROTO = "cave_music_vault"
local SONGS_DIR = "/songs"
local INDEX_PATH = "/songs/index.tbl"
local CFG_PATH = "/songs/vault.tbl"
local DEFAULT_STREAM_API = "https://cavemusic.onrender.com/stream?id={id}"
local RATES = { 12000, 16000, 24000, 48000 }
local RATE_LABELS = { [12000] = "12k", [16000] = "16k", [24000] = "24k", [48000] = "48k" }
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
    s = s:gsub("([^%w %-%_%.%~])", function(c)
        return string.format("%%%02X", string.byte(c))
    end)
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

local function resolveUrl(rawUrl, streamApi)
    local u = trim(rawUrl or "")
    local ytId = extractYouTubeId(u)
    if not ytId then return u, nil end
    local tpl = trim(streamApi or "")
    if tpl == "" then tpl = DEFAULT_STREAM_API end
    if tpl:find("{id}", 1, true) then
        return (tpl:gsub("{id}", urlEncode(ytId))), nil
    elseif tpl:find("?", 1, true) then
        return tpl .. "&id=" .. urlEncode(ytId), nil
    else
        return tpl .. urlEncode(ytId), nil
    end
end

local function guessTitle(url)
    local ytId = extractYouTubeId(url)
    if ytId then return "YT " .. ytId end
    local u = trim(url or ""):gsub("[?#].*$", "")
    local tail = (u:match("([^/]+)$") or u):gsub("%.dfpwm$", ""):gsub("%%20", " "):gsub("[_%-]+", " ")
    tail = trim(tail)
    return tail ~= "" and trunc(tail, 28) or "Song"
end

local function safeId(seed)
    local s = tostring(seed or (os.epoch and os.epoch("utc")) or math.floor(os.clock() * 1000))
    s = s:gsub("[^%w_%-]", "")
    if #s > 16 then s = s:sub(1, 16) end
    if s == "" then s = "s" .. tostring(math.random(1000, 9999)) end
    return s
end

local function ensureDir(d)
    if d ~= "" and d ~= "/" and fs and not fs.exists(d) then fs.makeDir(d) end
end

local function loadTbl(path, def)
    if not fs or not fs.exists(path) then return def end
    local fh = fs.open(path, "r")
    if not fh then return def end
    local raw = fh.readAll()
    fh.close()
    local ok, t = pcall(textutils.unserialize, raw)
    if ok and type(t) == "table" then return t end
    return def
end

local function saveTbl(path, tbl)
    ensureDir(fs.getDir(path))
    local fh = fs.open(path, "w")
    if not fh then return false end
    fh.write(textutils.serialize(tbl))
    fh.close()
    return true
end

local function rateFactor(rate)
    rate = tonumber(rate) or 12000
    if rate <= 12000 then return 4, 12000 end
    if rate <= 16000 then return 3, 16000 end
    if rate <= 24000 then return 2, 24000 end
    return 1, 48000
end

local function bytesPerSec(rate)
    local factor = rateFactor(rate)
    return math.floor(6000 / factor)
end

local function freeBytes()
    if fs and fs.getFreeSpace then
        local ok, n = pcall(fs.getFreeSpace, "/")
        if ok and tonumber(n) then return math.max(0, math.floor(n)) end
    end
    return 0
end

local function findSpeakers()
    local list = {}
    if not peripheral or not peripheral.find then return list end
    local found = { peripheral.find("speaker") }
    for i = 1, #found do
        if type(found[i]) == "table" and type(found[i].playAudio) == "function" then
            list[#list + 1] = found[i]
        end
    end
    return list
end

local function stopSpeakers(speakers)
    for i = 1, #speakers do
        if type(speakers[i].stop) == "function" then pcall(speakers[i].stop) end
    end
end

local function openModems()
    local n = 0
    if not peripheral or not peripheral.getNames or not rednet then return 0 end
    for _, name in ipairs(peripheral.getNames()) do
        if peripheral.getType(name) == "modem" then
            if pcall(rednet.open, name) then n = n + 1 end
        end
    end
    return n
end

local function yieldOnce()
    os.queueEvent("vault_y")
    os.pullEvent("vault_y")
end

-- ============================================================
-- Load Vault Config, Local Song Index & Row Cluster State
-- ============================================================

ensureDir(SONGS_DIR)
local cfg = loadTbl(CFG_PATH, {})
if type(cfg.name) ~= "string" or trim(cfg.name) == "" then
    cfg.name = "Vault-" .. tostring(MY_ID)
end
cfg.rate = select(2, rateFactor(cfg.rate or 12000))
cfg.volume = clamp(tonumber(cfg.volume) or 1.0, 0.0, 3.0)
cfg.streamApi = type(cfg.streamApi) == "string" and cfg.streamApi or DEFAULT_STREAM_API
saveTbl(CFG_PATH, cfg)

local index = loadTbl(INDEX_PATH, {})
local peers = {} -- [vaultID] = { vaultID, name, free, rate, songs = {}, seen = clock }

local function listLocalSongs()
    local out = {}
    for id, s in pairs(index) do
        if type(s) == "table" and s.file and fs.exists(s.file) then
            out[#out + 1] = s
        else
            index[id] = nil
        end
    end
    table.sort(out, function(a, b) return tostring(a.title or "") < tostring(b.title or "") end)
    return out
end

local function saveSongList()
    saveTbl(INDEX_PATH, index)
end

local function buildListPayload()
    local songs = listLocalSongs()
    local summary = {}
    for i = 1, #songs do
        local s = songs[i]
        summary[#summary + 1] = {
            id = s.id,
            title = s.title,
            rate = s.rate,
            factor = s.factor,
            size = s.size,
            duration = s.duration,
        }
    end
    return {
        cmd = "vault_list",
        vaultID = MY_ID,
        name = cfg.name,
        rate = cfg.rate,
        free = freeBytes(),
        songs = summary,
    }
end

local function broadcastList()
    if rednet and rednet.isOpen and rednet.isOpen() then
        pcall(rednet.broadcast, buildListPayload(), VAULT_PROTO)
    end
end

local function scanCluster()
    openModems()
    if rednet and rednet.isOpen and rednet.isOpen() then
        pcall(rednet.broadcast, { cmd = "list", from = MY_ID }, VAULT_PROTO)
    end
end

-- Returns combined song list across this Vault + all linked Vaults in the row,
-- plus total vault count and combined free bytes.
local function getClusterSongs()
    local all = {}
    local localSongs = listLocalSongs()
    local totalFree = freeBytes()
    local vaultCount = 1

    for i = 1, #localSongs do
        local s = localSongs[i]
        all[#all + 1] = {
            id = s.id,
            title = s.title,
            rate = s.rate,
            factor = s.factor,
            size = s.size,
            duration = s.duration,
            file = s.file,
            vaultID = MY_ID,
            vaultName = cfg.name,
            isLocal = true,
        }
    end

    local now = os.clock()
    for pid, info in pairs(peers) do
        if pid ~= MY_ID and type(info) == "table" and (now - (info.seen or 0)) < 120 then
            vaultCount = vaultCount + 1
            totalFree = totalFree + (tonumber(info.free) or 0)
            if type(info.songs) == "table" then
                for i = 1, #info.songs do
                    local s = info.songs[i]
                    if type(s) == "table" and s.id then
                        all[#all + 1] = {
                            id = s.id,
                            title = s.title or s.id,
                            rate = s.rate or 12000,
                            factor = s.factor or 4,
                            size = s.size or 0,
                            duration = s.duration or 0,
                            vaultID = pid,
                            vaultName = info.name or ("Vault-" .. pid),
                            isLocal = false,
                        }
                    end
                end
            end
        end
    end

    table.sort(all, function(a, b)
        local ta, tb = tostring(a.title or ""):lower(), tostring(b.title or ""):lower()
        if ta ~= tb then return ta < tb end
        return (a.vaultID or 0) < (b.vaultID or 0)
    end)
    return all, vaultCount, totalFree
end

local function pickBestVaultForSave()
    local bestID = MY_ID
    local bestFree = freeBytes()
    local now = os.clock()
    for pid, info in pairs(peers) do
        if pid ~= MY_ID and type(info) == "table" and (now - (info.seen or 0)) < 120 then
            local pf = tonumber(info.free) or 0
            if pf > bestFree then
                bestFree = pf
                bestID = pid
            end
        end
    end
    return bestID, bestFree
end

-- ============================================================
-- Audio Import: Download 48kHz DFPWM -> Crunch to 12kHz/16kHz/24kHz
-- ============================================================

local function convertAndSave(rawUrl, title, targetRate, onStatus)
    if not http or not http.request then
        return false, "HTTP disabled"
    end
    local okMod, dfpwm = pcall(require, "cc.audio.dfpwm")
    if not okMod or type(dfpwm) ~= "table" or not dfpwm.make_decoder or not dfpwm.make_encoder then
        return false, "Missing cc.audio.dfpwm"
    end
    local playUrl, rErr = resolveUrl(rawUrl, cfg.streamApi)
    if not playUrl or not playUrl:match("^https?://.+") then
        return false, rErr or "Bad http(s) URL"
    end

    local factor, normRate = rateFactor(targetRate or cfg.rate)
    local id = safeId(extractYouTubeId(rawUrl) or tostring(math.random(10000, 99999)))
    if index[id] then
        id = safeId(id .. tostring(math.random(10, 99)))
    end
    local outPath = SONGS_DIR .. "/" .. id .. ".cdf"
    local tmpPath = outPath .. ".tmp"

    if onStatus then onStatus("Downloading (~20-40s)...") end
    local okReq = pcall(http.request, { url = playUrl, binary = true, timeout = 60 })
    if not okReq then return false, "HTTP blocked" end

    local timer = os.startTimer(65)
    local handle = nil
    while true do
        local ev, a, b = os.pullEvent()
        if ev == "http_success" and a == playUrl then
            handle = b
            break
        elseif ev == "http_failure" and a == playUrl then
            return false, trunc(tostring(b or "HTTP failed"), 26)
        elseif ev == "timer" and a == timer then
            return false, "Server timeout (65s)"
        end
    end

    if fs.exists(tmpPath) then fs.delete(tmpPath) end
    local outFh = fs.open(tmpPath, "wb")
    if not outFh then
        pcall(handle.close)
        return false, "Disk full (free " .. freeBytes() .. "B)"
    end

    local decoder = dfpwm.make_decoder()
    local encoder = dfpwm.make_encoder()
    local carry = {}
    local carryN = 0
    local downBuf = {}
    local downN = 0
    local totalIn = 0
    local totalOut = 0
    local diskErr = nil
    local lastYield = os.clock()

    if onStatus then onStatus("Crunching to " .. (RATE_LABELS[normRate] or "12k") .. "...") end

    while true do
        local okR, chunk = pcall(handle.read, 8192)
        if not okR or not chunk or #chunk == 0 then break end
        totalIn = totalIn + #chunk

        if factor == 1 then
            if freeBytes() < #chunk + 2048 then
                diskErr = "Disk full"
                break
            end
            local okW = pcall(outFh.write, chunk)
            if not okW then diskErr = "Disk full"; break end
            totalOut = totalOut + #chunk
        else
            local okD, pcm = pcall(decoder, chunk)
            if not okD or type(pcm) ~= "table" then
                diskErr = "Bad DFPWM stream"
                break
            end
            local n = #pcm
            for i = 1, n do
                carryN = carryN + 1
                carry[carryN] = pcm[i]
                if carryN == factor then
                    local sum = 0
                    for k = 1, factor do sum = sum + carry[k] end
                    local avg = math.floor(sum / factor + 0.5)
                    if avg < -128 then avg = -128 elseif avg > 127 then avg = 127 end
                    downN = downN + 1
                    downBuf[downN] = avg
                    carryN = 0
                end
            end
            local flushN = math.floor(downN / 8) * 8
            if flushN > 0 then
                local rem = downN - flushN
                local nextBuf = {}
                if rem > 0 then
                    for i = 1, rem do nextBuf[i] = downBuf[flushN + i] end
                    for i = flushN + 1, downN do downBuf[i] = nil end
                end
                local encoded = encoder(downBuf)
                if encoded and #encoded > 0 then
                    if freeBytes() < #encoded + 2048 then
                        diskErr = "Disk full"
                        break
                    end
                    local okW = pcall(outFh.write, encoded)
                    if not okW then diskErr = "Disk full"; break end
                    totalOut = totalOut + #encoded
                end
                downBuf = nextBuf
                downN = rem
            end
        end

        if os.clock() - lastYield > 1.5 then
            if onStatus then
                onStatus(string.format("Saved %dKB (free %dKB)", math.floor(totalOut / 1024), math.floor(freeBytes() / 1024)))
            end
            yieldOnce()
            lastYield = os.clock()
        end
    end

    pcall(handle.close)
    pcall(outFh.close)

    if diskErr then
        if fs.exists(tmpPath) then fs.delete(tmpPath) end
        return false, diskErr .. " (" .. math.floor(totalOut / 1024) .. "KB)"
    end
    if totalIn == 0 or totalOut == 0 then
        if fs.exists(tmpPath) then fs.delete(tmpPath) end
        return false, "Empty stream (YT err)"
    end

    if fs.exists(outPath) then fs.delete(outPath) end
    fs.move(tmpPath, outPath)

    local finalTitle = trim(title or "")
    if finalTitle == "" then finalTitle = guessTitle(rawUrl) end
    local entry = {
        id = id,
        title = trunc(finalTitle, 28),
        rate = normRate,
        factor = factor,
        size = totalOut,
        duration = math.floor(totalOut / bytesPerSec(normRate)),
        file = outPath,
    }
    index[id] = entry
    saveSongList()
    broadcastList()
    return true, entry
end

-- ============================================================
-- Playback Engine (Local file OR streamed over cable from peer Vault!)
-- ============================================================

local speakers = findSpeakers()
openModems()
local playState = {
    song = nil,
    fh = nil,          -- local file handle
    memData = nil,     -- remote song bytes received over cable
    memPos = 1,
    decoder = nil,
    factor = 4,
    pending = nil,
    waiting = false,
    playing = false,
}

local function stopLocal()
    if playState.fh then
        pcall(playState.fh.close)
        playState.fh = nil
    end
    stopSpeakers(speakers)
    playState.song = nil
    playState.memData = nil
    playState.memPos = 1
    playState.decoder = nil
    playState.pending = nil
    playState.waiting = false
    playState.playing = false
end

local function readNextBytes(n)
    if playState.fh then
        return playState.fh.read(n)
    elseif playState.memData then
        if playState.memPos > #playState.memData then return nil end
        local chunk = playState.memData:sub(playState.memPos, playState.memPos + n - 1)
        playState.memPos = playState.memPos + #chunk
        return chunk
    end
    return nil
end

local function pumpLocal()
    if not playState.playing then return end
    if #speakers == 0 then
        speakers = findSpeakers()
        if #speakers == 0 then
            stopLocal()
            return "No speaker attached"
        end
    end
    if playState.pending then
        local ok, acc = pcall(speakers[1].playAudio, playState.pending, cfg.volume)
        if not ok then
            stopLocal()
            return "Speaker error"
        end
        if not acc then
            playState.waiting = true
            return
        end
        for i = 2, #speakers do
            pcall(speakers[i].playAudio, playState.pending, cfg.volume)
        end
        playState.pending = nil
        playState.waiting = false
    end

    local factor = playState.factor
    local readBytes = math.floor((12 * 1024) / factor)
    if readBytes < 512 then readBytes = 512 end
    local chunk = readNextBytes(readBytes)
    if not chunk or #chunk == 0 then
        stopLocal()
        return "Finished"
    end
    local pcm = playState.decoder(chunk)
    if not pcm or #pcm == 0 then
        stopLocal()
        return "Bad audio"
    end

    local outBuf = pcm
    if factor > 1 then
        outBuf = {}
        local j = 0
        for i = 1, #pcm do
            local s = pcm[i]
            for _ = 1, factor do
                j = j + 1
                outBuf[j] = s
            end
        end
    end
    playState.pending = outBuf
    local ok, acc = pcall(speakers[1].playAudio, outBuf, cfg.volume)
    if ok and acc then
        for i = 2, #speakers do
            pcall(speakers[i].playAudio, outBuf, cfg.volume)
        end
        playState.pending = nil
        playState.waiting = false
    else
        playState.waiting = true
    end
end

local function startLocalSong(song)
    stopLocal()
    if not song or not song.file or not fs.exists(song.file) then
        return "File missing"
    end
    speakers = findSpeakers()
    if #speakers == 0 then return "Attach a speaker!" end
    local okMod, dfpwm = pcall(require, "cc.audio.dfpwm")
    if not okMod or not dfpwm.make_decoder then return "Missing cc.audio.dfpwm" end
    local fh = fs.open(song.file, "rb")
    if not fh then return "Cannot read file" end
    playState.song = song
    playState.fh = fh
    playState.decoder = dfpwm.make_decoder()
    playState.factor = select(1, rateFactor(song.rate or 12000))
    playState.playing = true
    pumpLocal()
    return "Playing: " .. trunc(song.title, 18)
end

local function startMemorySong(songMeta, rawData)
    stopLocal()
    if not rawData or #rawData == 0 then return "Empty remote song" end
    speakers = findSpeakers()
    if #speakers == 0 then return "Attach a speaker!" end
    local okMod, dfpwm = pcall(require, "cc.audio.dfpwm")
    if not okMod or not dfpwm.make_decoder then return "Missing cc.audio.dfpwm" end
    playState.song = songMeta
    playState.memData = rawData
    playState.memPos = 1
    playState.decoder = dfpwm.make_decoder()
    playState.factor = select(1, rateFactor(songMeta.rate or 12000))
    playState.playing = true
    pumpLocal()
    return "Playing (row): " .. trunc(songMeta.title, 14)
end

local function sendSongChunks(senderID, id)
    local s = index[id]
    if not s or not s.file or not fs.exists(s.file) then
        rednet.send(senderID, { cmd = "vault_error", id = id, error = "Song not found" }, VAULT_PROTO)
        return
    end
    local fh = fs.open(s.file, "rb")
    if not fh then
        rednet.send(senderID, { cmd = "vault_error", id = id, error = "Read failed" }, VAULT_PROTO)
        return
    end
    local data = fh.readAll() or ""
    fh.close()
    local CHUNK = 16384
    local total = math.max(1, math.ceil(#data / CHUNK))
    for seq = 1, total do
        local startPos = (seq - 1) * CHUNK + 1
        local piece = data:sub(startPos, startPos + CHUNK - 1)
        rednet.send(senderID, {
            cmd = "vault_chunk",
            vaultID = MY_ID,
            id = s.id,
            title = s.title,
            rate = s.rate,
            factor = s.factor,
            seq = seq,
            total = total,
            data = piece,
        }, VAULT_PROTO)
        if seq % 4 == 0 then os.sleep(0.05) end
    end
end

local function fetchAndPlayRemote(song, onStatus)
    openModems()
    if not rednet or not rednet.isOpen or not rednet.isOpen() then
        return "No modem attached"
    end
    if onStatus then onStatus("Loading from #" .. song.vaultID .. "...") end
    rednet.send(song.vaultID, { cmd = "get", id = song.id }, VAULT_PROTO)
    local pieces = {}
    local expected = nil
    local got = 0
    local meta = { id = song.id, title = song.title, rate = song.rate, vaultID = song.vaultID }
    local timer = os.startTimer(8)
    while true do
        local ev, p1, p2, p3 = os.pullEvent()
        if ev == "rednet_message" and p3 == VAULT_PROTO and type(p2) == "table" then
            if p2.cmd == "vault_chunk" and p2.id == song.id and p2.vaultID == song.vaultID then
                expected = p2.total or 1
                if p2.seq and not pieces[p2.seq] then
                    pieces[p2.seq] = p2.data or ""
                    got = got + 1
                end
                timer = os.startTimer(8)
                if got >= expected then
                    return startMemorySong(meta, table.concat(pieces))
                end
            elseif p2.cmd == "vault_error" and p2.id == song.id then
                return p2.error or "Remote read failed"
            elseif p2.cmd == "vault_list" and p2.vaultID and p2.vaultID ~= MY_ID then
                p2.seen = os.clock()
                peers[p2.vaultID] = p2
            end
        elseif ev == "timer" and p1 == timer then
            return "Vault #" .. song.vaultID .. " timeout"
        end
    end
end

-- ============================================================
-- Compact UI
-- ============================================================

local selected = 1
local scroll = 0
local status = "Ready (" .. (RATE_LABELS[cfg.rate] or "12k") .. " crunchy)"
local running = true

local function draw()
    local w, h = term.getSize()
    local songs, vaultCount, totalFree = getClusterSongs()
    local estLeft = math.floor(totalFree / (bytesPerSec(cfg.rate) * 210))

    term.setBackgroundColor(colors.black)
    term.clear()

    term.setCursorPos(1, 1)
    term.setBackgroundColor(colors.gray)
    term.setTextColor(colors.lime)
    local hdr = (vaultCount > 1)
        and (" Vault: " .. cfg.name .. " (" .. vaultCount .. " row) [" .. (RATE_LABELS[cfg.rate] or "12k") .. "]")
        or (" Vault: " .. cfg.name .. " [" .. (RATE_LABELS[cfg.rate] or "12k") .. "]")
    term.write(padRight(hdr, w))

    term.setCursorPos(2, 2)
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.cyan)
    term.write(trunc(string.format("%dKB free (~%d songs) | %d stored", math.floor(totalFree / 1024), estLeft, #songs), w - 2))

    local listTop = 4
    local listBot = h - 3
    local vis = math.max(1, listBot - listTop + 1)

    if #songs == 0 then
        term.setCursorPos(2, listTop)
        term.setTextColor(colors.lightGray)
        term.write("Empty! Press [S] to store a song.")
    else
        selected = clamp(selected, 1, #songs)
        if selected <= scroll then scroll = selected - 1 end
        if selected > scroll + vis then scroll = selected - vis end
        for i = 1, vis do
            local idx = scroll + i
            if idx <= #songs then
                local s = songs[idx]
                local isSel = (idx == selected)
                local isPlay = (playState.playing and playState.song and playState.song.id == s.id and playState.song.vaultID == s.vaultID)
                local loc = (vaultCount > 1) and ("#" .. tostring(s.vaultID) .. " ") or ""
                local tag = string.format(" %s%dK", loc, math.floor((s.size or 0) / 1024))
                local line = (isPlay and "> " or "  ") .. padRight(s.title, w - #tag - 4) .. tag
                term.setCursorPos(2, listTop + i - 1)
                term.setBackgroundColor(isSel and colors.lime or colors.black)
                term.setTextColor(isSel and colors.black or (isPlay and colors.cyan or (s.isLocal and colors.white or colors.lightGray)))
                term.write(padRight(line, w - 2))
            end
        end
    end

    term.setBackgroundColor(colors.black)
    term.setCursorPos(2, h - 1)
    term.setTextColor(colors.yellow)
    term.write(trunc(status, w - 2))

    term.setCursorPos(1, h)
    term.setBackgroundColor(colors.gray)
    term.setTextColor(colors.white)
    local keysBar = (w >= 46)
        and " [S]Save [P]Play [D]Del [F]Row [R]Rate [N]Name [Q]X"
        or " [S]Sv [P]Pl [D]Dl [F]Row [R]Rt [Q]X"
    term.write(padRight(keysBar, w))
end

local function prompt(label)
    local w = term.getSize()
    term.setBackgroundColor(colors.black)
    term.clear()
    term.setCursorPos(2, 2)
    term.setTextColor(colors.lime)
    term.write(trunc(label, w - 2))
    term.setCursorPos(2, 4)
    term.setTextColor(colors.white)
    term.setCursorBlink(true)
    local ok, val = pcall(read)
    term.setCursorBlink(false)
    if not ok then return nil end
    return trim(val or "")
end

local function showProgress(msg)
    local w, h = term.getSize()
    term.setCursorPos(2, h - 1)
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.cyan)
    term.write(padRight(msg, w - 2))
end

-- Announce self & discover any linked Vaults in the row immediately on boot.
broadcastList()
scanCluster()

local tickTimer = os.startTimer(0.25)
local syncTimer = os.startTimer(30)

while running do
    draw()
    local ev, p1, p2, p3 = os.pullEvent()

    if ev == "speaker_audio_empty" then
        if playState.playing then
            playState.waiting = false
            local msg = pumpLocal()
            if msg then status = msg end
        end

    elseif ev == "timer" then
        if p1 == tickTimer then
            if playState.playing and not playState.waiting then
                local msg = pumpLocal()
                if msg then status = msg end
            end
            tickTimer = os.startTimer(0.25)
        elseif p1 == syncTimer then
            scanCluster()
            broadcastList()
            syncTimer = os.startTimer(30)
        end

    elseif ev == "rednet_message" and p3 == VAULT_PROTO and type(p2) == "table" then
        local senderID, msg = p1, p2
        if senderID ~= MY_ID then
            if msg.cmd == "list" then
                rednet.send(senderID, buildListPayload(), VAULT_PROTO)
            elseif msg.cmd == "vault_list" and msg.vaultID and msg.vaultID ~= MY_ID then
                msg.seen = os.clock()
                peers[msg.vaultID] = msg
            elseif msg.cmd == "get" and msg.id then
                status = "Serving song to #" .. senderID
                draw()
                sendSongChunks(senderID, tostring(msg.id))
                status = "Sent song to #" .. senderID
            elseif msg.cmd == "play" and msg.id then
                local s = index[tostring(msg.id)]
                if s then status = startLocalSong(s) end
                rednet.send(senderID, { cmd = "vault_status", status = status }, VAULT_PROTO)
            elseif msg.cmd == "stop" then
                stopLocal()
                status = "Stopped by #" .. senderID
                rednet.send(senderID, { cmd = "vault_status", status = status }, VAULT_PROTO)
            elseif msg.cmd == "delete" and msg.id then
                local id = tostring(msg.id)
                local s = index[id]
                if s then
                    if playState.song and playState.song.id == id and playState.song.vaultID == MY_ID then stopLocal() end
                    if s.file and fs.exists(s.file) then fs.delete(s.file) end
                    index[id] = nil
                    saveSongList()
                    status = "Deleted " .. trunc(s.title, 14)
                    broadcastList()
                end
                rednet.send(senderID, buildListPayload(), VAULT_PROTO)
            elseif msg.cmd == "save" and msg.url then
                local ok, res = convertAndSave(msg.url, msg.title, msg.rate or cfg.rate, showProgress)
                if ok then
                    status = "Saved: " .. trunc(res.title, 14)
                    rednet.send(senderID, { cmd = "vault_saved", ok = true, song = res, free = freeBytes() }, VAULT_PROTO)
                else
                    status = "Err: " .. trunc(tostring(res), 20)
                    rednet.send(senderID, { cmd = "vault_saved", ok = false, error = tostring(res) }, VAULT_PROTO)
                end
            elseif msg.cmd == "vault_saved" then
                if msg.ok and msg.song then
                    status = "Saved on #" .. senderID .. ": " .. trunc(msg.song.title, 12)
                    if peers[senderID] and msg.free then peers[senderID].free = msg.free end
                    scanCluster()
                else
                    status = "Save err #" .. senderID .. ": " .. trunc(tostring(msg.error or "fail"), 14)
                end
            end
        end

    elseif ev == "peripheral" or ev == "peripheral_detach" then
        speakers = findSpeakers()
        openModems()
        scanCluster()

    elseif ev == "key" then
        if p1 == keys.up then selected = math.max(1, selected - 1)
        elseif p1 == keys.down then selected = selected + 1
        elseif p1 == keys.space or p1 == keys.enter then
            local songs = getClusterSongs()
            if playState.playing then
                stopLocal(); status = "Stopped"
            elseif songs[selected] then
                local s = songs[selected]
                if s.isLocal then status = startLocalSong(s)
                else status = fetchAndPlayRemote(s, showProgress) end
            end
        end

    elseif ev == "char" then
        local ch = tostring(p1):lower()
        if ch == "q" then
            running = false
        elseif ch == "f" then
            scanCluster()
            broadcastList()
            status = "Scanning Vault row..."
        elseif ch == "s" then
            local url = prompt("Paste YouTube or .dfpwm URL:")
            if url and url ~= "" then
                local title = prompt("Song title (blank = auto):")
                local bestID, bestFree = pickBestVaultForSave()
                if bestID == MY_ID then
                    local ok, res = convertAndSave(url, title, cfg.rate, showProgress)
                    if ok then
                        status = string.format("Saved %s (%dKB)", trunc(res.title, 12), math.floor(res.size / 1024))
                    else
                        status = "Err: " .. trunc(tostring(res), 22)
                    end
                else
                    showProgress("Saving to Vault #" .. bestID .. " (" .. math.floor(bestFree / 1024) .. "KB)...")
                    rednet.send(bestID, { cmd = "save", url = url, title = title, rate = cfg.rate }, VAULT_PROTO)
                    status = "Sent save to Vault #" .. bestID
                end
            end
        elseif ch == "p" then
            local songs = getClusterSongs()
            if playState.playing then
                stopLocal(); status = "Stopped"
            elseif songs[selected] then
                local s = songs[selected]
                if s.isLocal then status = startLocalSong(s)
                else status = fetchAndPlayRemote(s, showProgress) end
            else
                status = "No song selected"
            end
        elseif ch == "d" then
            local songs = getClusterSongs()
            local s = songs[selected]
            if s then
                if playState.song and playState.song.id == s.id and playState.song.vaultID == s.vaultID then stopLocal() end
                if s.isLocal then
                    if s.file and fs.exists(s.file) then fs.delete(s.file) end
                    index[s.id] = nil
                    saveSongList()
                    broadcastList()
                    status = "Deleted " .. trunc(s.title, 14)
                else
                    rednet.send(s.vaultID, { cmd = "delete", id = s.id }, VAULT_PROTO)
                    status = "Deleted on #" .. s.vaultID
                end
                selected = math.max(1, selected - 1)
            end
        elseif ch == "r" then
            local cur = 1
            for i = 1, #RATES do if RATES[i] == cfg.rate then cur = i end end
            cfg.rate = RATES[(cur % #RATES) + 1]
            saveTbl(CFG_PATH, cfg)
            broadcastList()
            status = "Rate: " .. (RATE_LABELS[cfg.rate] or "12k") .. " (" .. bytesPerSec(cfg.rate) .. " B/s)"
        elseif ch == "n" then
            local nm = prompt("Vault name:")
            if nm and nm ~= "" then
                cfg.name = trunc(nm, 18)
                saveTbl(CFG_PATH, cfg)
                broadcastList()
                status = "Renamed: " .. cfg.name
            end
        elseif ch == "+" or ch == "=" then
            cfg.volume = clamp(math.floor((cfg.volume + 0.2) * 10 + 0.5) / 10, 0.0, 3.0)
            saveTbl(CFG_PATH, cfg)
            status = "Vol: " .. math.floor(cfg.volume * 100 + 0.5) .. "%"
        elseif ch == "-" or ch == "_" then
            cfg.volume = clamp(math.floor((cfg.volume - 0.2) * 10 + 0.5) / 10, 0.0, 3.0)
            saveTbl(CFG_PATH, cfg)
            status = "Vol: " .. math.floor(cfg.volume * 100 + 0.5) .. "%"
        end
    end
end

stopLocal()

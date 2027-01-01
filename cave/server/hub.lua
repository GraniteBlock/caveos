-- cave/server/hub.lua
-- Authoritative Cave Home Server Hub.
-- Hosts 3+ concurrent game lobbies over an Ender Modem (Rednet) and optionally
-- distributes lobby execution to wired Worker Computers with automatic failover.

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")
local Auth = require("cave.shared.auth")
local Transport = require("cave.shared.transport")
local Protocol = require("cave.shared.protocol")
local Registry = require("cave.server.games.plugin_registry")
local Sessions = require("cave.server.sessions")
local Challenges = require("cave.server.challenges")
local Lobby = require("cave.server.lobby")
local Cluster = require("cave.server.cluster")
local ServerPersistence = require("cave.server.persistence")
local Console = require("cave.server.console")
local Wordle = require("cave.shared.wordle")
local Poker = require("cave.server.poker")
local CasinoTables = require("cave.server.casino_tables")
local okShops, Shops = pcall(require, "cave.server.shops")
if not okShops or type(Shops) ~= "table" then Shops = nil end
local okStorageSync, StorageSync = pcall(require, "cave.server.storage_sync")
if not okStorageSync or type(StorageSync) ~= "table" then StorageSync = nil end
local okWerewolf, Werewolf = pcall(require, "cave.server.werewolf")
if not okWerewolf or type(Werewolf) ~= "table" then Werewolf = nil end
local okCaveopoly, Caveopoly = pcall(require, "cave.server.caveopoly")
if not okCaveopoly or type(Caveopoly) ~= "table" then Caveopoly = nil end
local okTycoon, Tycoon = pcall(require, "cave.server.tycoon")
if not okTycoon or type(Tycoon) ~= "table" then Tycoon = nil end

local Hub = {}

function Hub.run()
    math.randomseed(Storage.nowEpoch() % 2147483647)
    local myID = os.getComputerID and os.getComputerID() or 0

    if config.updater and config.updater.enabledOnBoot then
        local uOk, Updater = pcall(require, "cave.os.updater")
        if uOk and Updater then
            pcall(Updater.autoCheckAndUpdate, "hub", false)
        end
    end

    local wirelessOk, wirelessInfo = Transport.openWireless()
    local wiredOk, wiredInfo = Transport.openWired()

    -- Enforce single Home Server Hub across the entire Rednet network.
    local function findOtherHub()
        if not wirelessOk then return nil end
        local all = Transport.lookupAllServers(config.network.serverHostname)
        for i = 1, #all do
            if all[i] ~= myID then return all[i] end
        end
        return nil
    end

    if wirelessOk then
        local existingHub = findOtherHub()
        if not existingHub then
            -- Brief listen window catches a Hub that is announcing right as we boot.
            local checkTimer = os.startTimer(1.5)
            while true do
                local ev, a, b, c = os.pullEvent()
                if ev == "rednet_message"
                    and (c == config.network.hubProtocol
                        or c == config.network.legacyProtocol
                        or c == config.network.legacyPebbleHubProtocol
                        or c == config.network.legacyPebbleProtocol)
                    and type(b) == "table" and b.type == "server_announcement"
                    and a ~= myID then
                    existingHub = a
                    break
                elseif ev == "timer" and a == checkTimer then
                    break
                end
            end
        end

        if existingHub then
            Transport.closeAll()
            term.setBackgroundColor(colors.black)
            term.clear()
            term.setCursorPos(2, 2)
            term.setTextColor(colors.red)
            print("Only ONE Home Server allowed!")
            term.setCursorPos(2, 4)
            term.setTextColor(colors.white)
            print("Active Hub found: ID #" .. tostring(existingHub))
            term.setCursorPos(2, 6)
            term.setTextColor(colors.lightGray)
            print("Stop that computer first or")
            term.setCursorPos(2, 7)
            print("turn this one into a Worker.")
            term.setCursorPos(2, 9)
            term.setTextColor(colors.yellow)
            print("Press any key to exit.")
            Storage.log("WARN", "Blocked duplicate Home Server start; Hub #" .. tostring(existingHub) .. " already active")
            Storage.waitAnyKey()
            return
        end

        Transport.hostServer(config.network.serverHostname)
    end

    local storageState = StorageSync and StorageSync.newState() or nil
    local autoRestoredMsg = nil
    if StorageSync and wiredOk then
        local needRes = StorageSync.needsBootRestore()
        if needRes then
            local rOk, rCntOrErr, rVault = StorageSync.pullSnapshot(storageState, 2.5)
            if rOk then
                autoRestoredMsg = "Auto-restored " .. tostring(rCntOrErr) .. " file(s) from Vault #" .. tostring(rVault or "?")
            end
        end
    end

    Registry.loadDefaults()

    local migratedCount = Storage.migrateLegacyData()
    local sessions = Sessions.new()
    local challenges = Challenges.new()
    local lobbies = Lobby.newManager()
    local cluster = Cluster.new()
    local playerStats = ServerPersistence.loadPlayers()
    local accounts = Storage.loadTable(config.paths.serverAccounts, {})
    local loginFailures = {} -- "cid:lowerName" -> { count, lockedUntil }
    local expFailures = {}   -- tostring(senderID) -> { count, lockedUntil }
    local regByComputer = {} -- tostring(senderID) -> { windowStart, count }
    local chatHistory = Storage.loadTable(config.paths.serverChat, {})
    local mailboxes = Storage.loadTable(config.paths.serverMail, {})
    local groups = Storage.loadTable(config.paths.serverGroups, {})
    local dms = Storage.loadTable(config.paths.serverDms, {})
    local chatPubKeys = Storage.loadTable(config.paths.serverChatKeys, {})
    if type(chatPubKeys) ~= "table" then chatPubKeys = {} end
    -- Remove any legacy Hub moderation key left over from CaveOS 2.1.33/2.1.34
    if fs and fs.exists and fs.exists("/cave_data/server/hub_mod_key.tbl") then
        pcall(fs.delete, "/cave_data/server/hub_mod_key.tbl")
    end
    local locations = Storage.loadTable(config.paths.serverLocations, {})
    local wordleData = Storage.loadTable(config.paths.serverWordle, { players = {}, dailyBoards = {} })
    if type(wordleData.players) ~= "table" then wordleData.players = {} end
    if type(wordleData.dailyBoards) ~= "table" then wordleData.dailyBoards = {} end
    local defaultOwner = (config.admin and config.admin.defaultOwner) or "Granite"
    local adminState = Storage.loadTable(config.paths.serverAdmin, {
        ownerUsername = defaultOwner,
        admins = {},
        shopkeeps = {},
        muted = {},
        banned = {},
        maintenance = false,
        maintenanceMsg = "Server maintenance in progress",
        expEnabled = true,
        expPasswordHash = nil,
        expPasswordSalt = nil,
        setupPasswordHash = nil,
        setupPasswordSalt = nil,
    })
    if type(adminState.ownerUsername) ~= "string" or adminState.ownerUsername == "" then adminState.ownerUsername = defaultOwner end
    if type(adminState.admins) ~= "table" then adminState.admins = {} end
    if type(adminState.shopkeeps) ~= "table" then adminState.shopkeeps = {} end
    if type(adminState.muted) ~= "table" then adminState.muted = {} end
    if type(adminState.banned) ~= "table" then adminState.banned = {} end
    adminState.maintenance = (adminState.maintenance == true)
    adminState.expEnabled = true
    local coinsState = Storage.loadTable(config.paths.serverCoins, {
        balances = {},
        txLog = {},
        lastDaily = {},
        totalMinted = 0,
    })
    if type(coinsState.balances) ~= "table" then coinsState.balances = {} end
    if type(coinsState.txLog) ~= "table" then coinsState.txLog = {} end
    if type(coinsState.lastDaily) ~= "table" then coinsState.lastDaily = {} end
    if type(coinsState.starterByComputer) ~= "table" then coinsState.starterByComputer = {} end
    coinsState.totalMinted = tonumber(coinsState.totalMinted) or 0
    local marketState = Storage.loadTable(config.paths.serverMarket, {
        nextId = 1,
        listings = {},
    })
    if type(marketState.listings) ~= "table" then marketState.listings = {} end
    marketState.nextId = math.floor(tonumber(marketState.nextId) or 1)
    local pokerState = Poker.newState()
    local casinoTablesState = CasinoTables.newState()
    local wolfState = Werewolf and Werewolf.newState() or nil
    local opolyState = Caveopoly and Caveopoly.newState() or nil
    local tycoonState = Tycoon and Tycoon.newState() or nil
    local shopsState = Shops and Shops.newState() or { byId = {}, byCode = {}, pending = {}, nextOrder = 1 }
    local musicSharesState = Storage.loadTable(config.paths.serverMusicShares, { items = {} })
    if type(musicSharesState.items) ~= "table" then musicSharesState.items = {} end
    local musicCatalogState = Storage.loadTable(config.paths.serverMusicCatalog, { songs = {} })
    if type(musicCatalogState.songs) ~= "table" then musicCatalogState.songs = {} end

    local function extractCatYtId(rawUrl)
        if type(rawUrl) ~= "string" then return nil end
        local u = rawUrl:gsub("^%s+", ""):gsub("%s+$", "")
        local id = u:match("youtu%.be/([%w_%-]+)")
            or u:match("[?&]v=([%w_%-]+)")
            or u:match("youtube%.com/shorts/([%w_%-]+)")
            or u:match("youtube%.com/embed/([%w_%-]+)")
            or u:match("youtube%.com/live/([%w_%-]+)")
            or u:match("[?&]id=([%w_%-]+)")
        if id and #id >= 6 and #id <= 20 then return id end
        return nil
    end

    local function catalogSongKey(url, ytId)
        local y = ytId or extractCatYtId(url)
        if y then return "yt:" .. y end
        return "url:" .. tostring(url or ""):gsub("^%s+", ""):gsub("%s+$", "")
    end

    local function isGenericMusicTitle(title)
        local t = tostring(title or ""):gsub("^%s+", ""):gsub("%s+$", "")
        if t == "" or t == "Track" or t == "Untitled Track" then return true end
        if t:match("^YouTube [%w_%-]+$") then return true end
        return false
    end

    local function upsertMusicCatalog(entries, addedBy)
        if type(entries) ~= "table" or #entries == 0 then return false end
        local byKey = {}
        for i = 1, #musicCatalogState.songs do
            local existing = musicCatalogState.songs[i]
            if type(existing) == "table" and existing.url then
                byKey[catalogSongKey(existing.url, existing.ytId)] = existing
            end
        end
        local changed = false
        local now = Storage.nowEpoch()
        local cap = math.min(#entries, 60)
        for i = 1, cap do
            local t = entries[i]
            if type(t) == "table" then
                local url = type(t.url) == "string" and t.url:gsub("^%s+", ""):gsub("%s+$", "") or ""
                if url == "" and type(t.ytId) == "string" and t.ytId ~= "" then
                    url = "https://youtu.be/" .. t.ytId
                end
                if url:match("^https?://.+") then
                    url = url:sub(1, 400)
                    local ytId = extractCatYtId(url)
                    local key = catalogSongKey(url, ytId)
                    local title = tostring(t.title or "Track"):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 40)
                    local artist = type(t.artist) == "string" and t.artist:gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 28) or ""
                    local dur = tonumber(t.duration)
                    local cur = byKey[key]
                    if cur then
                        if not isGenericMusicTitle(title) and isGenericMusicTitle(cur.title) then
                            cur.title = title
                            changed = true
                        end
                        if artist ~= "" and (not cur.artist or cur.artist == "") then
                            cur.artist = artist
                            changed = true
                        end
                        if dur and dur > 0 and not cur.duration then
                            cur.duration = dur
                            changed = true
                        end
                        if t.vaultSongId and not cur.vaultSongId then
                            cur.vaultSongId = tostring(t.vaultSongId)
                            cur.vaultID = tonumber(t.vaultID)
                            cur.vaultRate = tonumber(t.vaultRate)
                            cur.vaultFactor = tonumber(t.vaultFactor)
                            changed = true
                        end
                        if ytId and url:find("youtu", 1, true) and not tostring(cur.url):find("youtu", 1, true) then
                            cur.url = url
                            changed = true
                        end
                        if ytId and not cur.ytId then
                            cur.ytId = ytId
                            changed = true
                        end
                    else
                        local entry = {
                            id = type(t.id) == "string" and t.id:sub(1, 32) or Storage.randomId("cat"),
                            title = (title ~= "") and title or "Untitled Track",
                            artist = artist,
                            url = url,
                            ytId = ytId,
                            duration = (dur and dur > 0) and dur or nil,
                            vaultID = tonumber(t.vaultID),
                            vaultSongId = t.vaultSongId and tostring(t.vaultSongId) or nil,
                            vaultRate = tonumber(t.vaultRate),
                            vaultFactor = tonumber(t.vaultFactor),
                            addedBy = tostring(addedBy or t.addedBy or ""):sub(1, 24),
                            updatedAt = now,
                        }
                        musicCatalogState.songs[#musicCatalogState.songs + 1] = entry
                        byKey[key] = entry
                        changed = true
                    end
                end
            end
        end
        while #musicCatalogState.songs > 500 do
            table.remove(musicCatalogState.songs, 1)
            changed = true
        end
        if changed then
            Storage.saveTable(config.paths.serverMusicCatalog, musicCatalogState)
        end
        return changed
    end

    -- Backfill global catalog from any existing public ("all") shares on startup
    for i = 1, #musicSharesState.items do
        local it = musicSharesState.items[i]
        if type(it) == "table" and it.to == "all" then
            if it.kind == "playlist" and type(it.tracks) == "table" then
                upsertMusicCatalog(it.tracks, it.from)
            elseif it.url then
                upsertMusicCatalog({ { title = it.name, artist = it.artist, url = it.url } }, it.from)
            end
        end
    end
    local bootTime = Storage.nowEpoch()
    local lastChatAt = {}
    local lastGpsSaveAt = {}
    local consoleView = "lobbies"
    local playerCursor = 1
    local chatCursor = 1
    local chatMsgScroll = 0
    local activeAdminChatID = nil
    local statusBanner = ""
    local logs = {}

    local function pushLog(msg)
        logs[#logs + 1] = tostring(msg)
        if #logs > 8 then table.remove(logs, 1) end
        Storage.log("INFO", msg)
    end

    -- Restore configured lobby count as universal ("any") sequential lobbies ("Lobby 1", "Lobby 2", ...).
    local savedState = ServerPersistence.loadHubState()
    if savedState and type(savedState.lobbies) == "table" then
        for i = 1, #savedState.lobbies do
            local entry = savedState.lobbies[i]
            if entry and entry.id then
                Lobby.create(lobbies, { gameID = "any" })
            end
        end
    end
    Lobby.ensureDefaultLobbies(lobbies, Registry)
    ServerPersistence.saveHubState(lobbies)

    if wirelessOk then
        pushLog("Hosting " .. config.network.serverHostname .. " on " .. tostring(wirelessInfo))
    else
        pushLog("ERROR: " .. tostring(wirelessInfo))
    end
    if wiredOk then
        pushLog("Cluster bus ready on " .. tostring(wiredInfo))
    end
    if migratedCount > 0 then
        pushLog("Migrated " .. tostring(migratedCount) .. " legacy /pebble_data file(s)")
    end
    if StorageSync and storageState then
        Storage.onAfterWrite = function(path, raw)
            StorageSync.mirrorFile(storageState, path, raw)
        end
    end
    pushLog("Lobbies open: " .. tostring(#lobbies.order))
    if autoRestoredMsg then
        pushLog(autoRestoredMsg)
        statusBanner = autoRestoredMsg
    end

    local monitor = nil
    if peripheral and peripheral.find then
        local ok, m = pcall(peripheral.find, "monitor")
        if ok and m then
            monitor = m
            pcall(monitor.setTextScale, 0.5)
        end
    end

    local clientProtocols = {} -- computerID -> last protocol seen ("cave_hub" | "pebble_hub" | ...)

    local function sendNet(targetID, msg)
        local proto = (targetID and clientProtocols[targetID]) or Transport.PROTOCOL
        return Transport.send(targetID, msg, proto)
    end

    local function sendToSession(session, msg)
        if session and session.connected then
            sendNet(session.computerID, msg)
        end
    end

    local function broadcastLobby(lobby)
        local snap = Lobby.buildSnapshot(lobby, Registry, sessions, Sessions, challenges, Challenges)
        local env = Protocol.makeEnvelope("lobby_snapshot", snap, {
            gameID = lobby.gameID,
            lobbyID = lobby.id,
        })
        for sid in pairs(lobby.members) do
            local s = Sessions.get(sessions, sid)
            if s and s.connected then
                sendNet(s.computerID, env)
            end
        end
    end

    local function broadcastMatch(match, plugin, eventType, message)
        local snap = plugin.getPublicSnapshot(match)
        snap.eventMessage = message
        local playerEnv = Protocol.makeEnvelope(eventType or "position_update", snap, {
            gameID = match.gameID,
            lobbyID = match.lobbyID,
            matchID = match.id,
        })
        if match.white then
            local ws = Sessions.get(sessions, match.white.sessionID)
            if ws and ws.connected then sendNet(ws.computerID, playerEnv) end
        end
        if match.black then
            local bs = Sessions.get(sessions, match.black.sessionID)
            if bs and bs.connected then sendNet(bs.computerID, playerEnv) end
        end
        if match.spectators then
            local specEnv = Protocol.makeEnvelope("spectator_update", snap, {
                gameID = match.gameID,
                lobbyID = match.lobbyID,
                matchID = match.id,
            })
            for spSid in pairs(match.spectators) do
                local ss = Sessions.get(sessions, spSid)
                if ss and ss.connected then sendNet(ss.computerID, specEnv) end
            end
        end
    end

    local function announceServer()
        if not Transport.hasWireless() then return end
        local payload = {
            version = config.version,
            name = config.network.serverDisplayName,
            hostname = config.network.serverHostname,
            online = Sessions.countOnline(sessions),
            lobbies = #lobbies.order,
            games = Registry.list(),
            workers = Cluster.countWorkers(cluster),
        }
        local env = Protocol.makeEnvelope("server_announcement", payload)
        Transport.broadcast(env, Transport.PROTOCOL)
        if config.network.legacyPebbleHubProtocol then
            Transport.broadcast(env, config.network.legacyPebbleHubProtocol)
        end
    end

    local phonePresence = {}

    local function recordPhonePresence(username, computerID, nowMs)
        if type(username) ~= "string" or username == "" or not computerID then return end
        phonePresence[username:lower()] = {
            username = username,
            computerID = computerID,
            lastSeen = nowMs or Storage.nowEpoch(),
        }
    end

    local function buildGpsList()
        local out = {}
        local now = Storage.nowEpoch()
        for lower, loc in pairs(locations) do
            if type(loc) == "table" and type(loc.x) == "number" and type(loc.y) == "number" and type(loc.z) == "number" then
                local s = Sessions.findByUsername(sessions, loc.username or lower)
                local pp = phonePresence[lower]
                local ppAlive = (pp ~= nil and (now - (pp.lastSeen or 0)) <= 90000)
                local isOnline = ((s ~= nil and s.connected) or ppAlive) and true or false
                out[#out + 1] = {
                    username = loc.username or lower,
                    x = loc.x,
                    y = loc.y,
                    z = loc.z,
                    updatedAt = loc.updatedAt or 0,
                    online = isOnline,
                    status = (s and s.connected) and s.status or (ppAlive and "ONLINE" or "OFFLINE"),
                }
            end
        end
        table.sort(out, function(a, b)
            if a.online ~= b.online then return a.online end
            return a.username:lower() < b.username:lower()
        end)
        return out
    end

    local function dmThreadId(userA, userB)
        local a = tostring(userA):lower()
        local b = tostring(userB):lower()
        if a > b then a, b = b, a end
        return "dm:" .. a .. ":" .. b
    end

    local function canAccessThread(threadID, lowerUser)
        if threadID == "global" then return true end
        if type(threadID) ~= "string" then return false end
        local a, b = threadID:match("^dm:([a-z0-9_]+):([a-z0-9_]+)$")
        if a and b then
            return lowerUser == a or lowerUser == b
        end
        local g = groups[threadID]
        if g and type(g.members) == "table" and g.members[lowerUser] ~= nil then
            return true
        end
        return false
    end

    local function getThreadMessages(threadID)
        if threadID == "global" then return chatHistory end
        local a, b = threadID:match("^dm:([a-z0-9_]+):([a-z0-9_]+)$")
        if a and b then
            local key = a .. ":" .. b
            return (dms[key] and dms[key].messages) or {}
        end
        local g = groups[threadID]
        return (g and g.messages) or {}
    end

    local function buildThreadsFor(session)
        local lower = session.username:lower()
        local out = {}
        local lastGlobal = chatHistory[#chatHistory]
        local function previewText(txt)
            local s = tostring(txt or "")
            if s:sub(1, 5) == "ENC1:" then return s end
            if s:sub(1, 7) == "DOODLE:" then return "[Doodle]" end
            if s:sub(1, 6) == "MUSIC:" then return "[Music]" end
            return s
        end
        out[#out + 1] = {
            id = "global",
            kind = "global",
            name = "Everyone",
            memberCount = Sessions.countOnline(sessions),
            lastSender = lastGlobal and tostring(lastGlobal.sender or "") or nil,
            lastText = lastGlobal and previewText(lastGlobal.text) or "Shared encrypted chat",
            lastAt = lastGlobal and (lastGlobal.at or 0) or 0,
        }
        -- Custom group chats where this user is a member
        for gid, g in pairs(groups) do
            if type(g) == "table" and type(g.members) == "table" and g.members[lower] ~= nil then
                local mCount = 0
                local mNames = {}
                for _, disp in pairs(g.members) do
                    mCount = mCount + 1
                    mNames[#mNames + 1] = disp
                end
                table.sort(mNames, function(x, y) return x:lower() < y:lower() end)
                local msgs = g.messages or {}
                local lastM = msgs[#msgs]
                out[#out + 1] = {
                    id = gid,
                    kind = "group",
                    name = g.name or "Group",
                    memberCount = mCount,
                    members = mNames,
                    hasWrappedKey = (type(g.wrappedKeys) == "table" and g.wrappedKeys[lower] ~= nil) or false,
                    lastSender = lastM and tostring(lastM.sender or "") or nil,
                    lastText = lastM and previewText(lastM.text) or "No messages yet",
                    lastAt = lastM and (lastM.at or 0) or (g.createdAt or 0),
                }
            end
        end
        -- Direct message threads involving this user & all registered accounts & connected players
        local seenDmPeers = {}
        for key, conv in pairs(dms) do
            local a, b = key:match("^([a-z0-9_]+):([a-z0-9_]+)$")
            if a and b and (lower == a or lower == b) and type(conv) == "table" then
                local peerKey = (lower == a) and b or a
                seenDmPeers[peerKey] = true
                local peerName = (conv.users and conv.users[peerKey]) or peerKey
                local msgs = conv.messages or {}
                local lastM = msgs[#msgs]
                local pk = chatPubKeys[peerKey]
                out[#out + 1] = {
                    id = "dm:" .. key,
                    kind = "dm",
                    name = peerName,
                    peer = peerName,
                    peerPub = (type(pk) == "table" and pk.pub) or nil,
                    memberCount = 2,
                    lastSender = lastM and tostring(lastM.sender or "") or nil,
                    lastText = lastM and previewText(lastM.text) or "Start encrypted chat",
                    lastAt = lastM and (lastM.at or 0) or 0,
                }
            end
        end

        -- Gather all candidate peers across connected sessions, phone presence, accounts, locations, and stats
        local candidatePeers = {}

        if sessions and sessions.byId then
            for _, s in pairs(sessions.byId) do
                if type(s) == "table" and s.username and s.username ~= "" then
                    local sLower = tostring(s.username):lower()
                    candidatePeers[sLower] = candidatePeers[sLower] or s.username
                end
            end
        end

        if phonePresence then
            for pLower, pp in pairs(phonePresence) do
                if type(pp) == "table" and pp.username and pp.username ~= "" then
                    local pl = tostring(pLower):lower()
                    candidatePeers[pl] = candidatePeers[pl] or pp.username
                end
            end
        end

        if accounts then
            for lAcc, acct in pairs(accounts) do
                if type(acct) == "table" and acct.username and acct.username ~= "" then
                    local la = tostring(lAcc):lower()
                    candidatePeers[la] = candidatePeers[la] or acct.username
                elseif type(lAcc) == "string" and lAcc ~= "" then
                    candidatePeers[lAcc:lower()] = candidatePeers[lAcc:lower()] or lAcc
                end
            end
        end

        if locations then
            for lLower, loc in pairs(locations) do
                if type(loc) == "table" and loc.username and loc.username ~= "" then
                    local ll = tostring(lLower):lower()
                    candidatePeers[ll] = candidatePeers[ll] or loc.username
                end
            end
        end

        if playerStats and type(playerStats) == "table" then
            for pLower, pData in pairs(playerStats) do
                if type(pData) == "table" and pData.username and pData.username ~= "" then
                    local pl = tostring(pLower):lower()
                    candidatePeers[pl] = candidatePeers[pl] or pData.username
                elseif type(pLower) == "string" and pLower ~= "" then
                    candidatePeers[pLower:lower()] = candidatePeers[pLower:lower()] or pLower
                end
            end
        end

        local sortedCandidateKeys = {}
        for pLower in pairs(candidatePeers) do
            if pLower ~= lower and not seenDmPeers[pLower] then
                sortedCandidateKeys[#sortedCandidateKeys + 1] = pLower
            end
        end
        table.sort(sortedCandidateKeys)

        for _, pLower in ipairs(sortedCandidateKeys) do
            local peerName = candidatePeers[pLower] or pLower
            seenDmPeers[pLower] = true
            local tid = dmThreadId(lower, pLower)
            local pk = chatPubKeys[pLower]
            out[#out + 1] = {
                id = tid,
                kind = "dm",
                name = peerName,
                peer = peerName,
                peerPub = (type(pk) == "table" and pk.pub) or nil,
                memberCount = 2,
                lastText = "Tap to chat",
                lastAt = 0,
            }
        end
        table.sort(out, function(x, y)
            if x.kind == y.kind then
                if x.kind == "global" then return false end
            elseif x.kind == "global" then
                return true
            elseif y.kind == "global" then
                return false
            end
            local ax, ay = tonumber(x.lastAt) or 0, tonumber(y.lastAt) or 0
            if ax ~= ay then return ax > ay end
            return tostring(x.name or ""):lower() < tostring(y.name or ""):lower()
        end)
        return out
    end

    local function saveAdmin()
        Storage.saveTable(config.paths.serverAdmin, adminState)
    end

    local function saveCoins()
        Storage.saveTable(config.paths.serverCoins, coinsState)
    end

    local function saveMarket()
        Storage.saveTable(config.paths.serverMarket, marketState)
    end

    local function flushPersistentData()
        ServerPersistence.saveHubState(lobbies)
        Storage.saveTable(config.paths.serverChat, chatHistory)
        Storage.saveTable(config.paths.serverGroups, groups)
        Storage.saveTable(config.paths.serverDms, dms)
        Storage.saveTable(config.paths.serverChatKeys, chatPubKeys)
        Storage.saveTable(config.paths.serverMail, mailboxes)
        Storage.saveTable(config.paths.serverAccounts, accounts)
        Storage.saveTable(config.paths.serverLocations, locations)
        Storage.saveTable(config.paths.serverWordle, wordleData)
        saveAdmin()
        saveCoins()
        saveMarket()
    end

    local function buildMarketList(catFilter)
        local out = {}
        local filt = type(catFilter) == "string" and catFilter:upper() or "ALL"
        for i = #marketState.listings, 1, -1 do
            local item = marketState.listings[i]
            if type(item) == "table" and item.status ~= "closed" then
                if filt == "ALL" or item.category == filt then
                    out[#out + 1] = item
                end
            end
        end
        return out
    end

    local function findMarketListing(id)
        for i = 1, #marketState.listings do
            if marketState.listings[i].id == id then
                return marketState.listings[i], i
            end
        end
        return nil, nil
    end

    local function bjMakeDeck()
        local suits = { "S", "H", "D", "C" }
        local ranks = { "A", "2", "3", "4", "5", "6", "7", "8", "9", "T", "J", "Q", "K" }
        local d = {}
        for _, s in ipairs(suits) do
            for _, r in ipairs(ranks) do
                d[#d + 1] = r .. s
            end
        end
        for i = #d, 2, -1 do
            local j = math.random(1, i)
            d[i], d[j] = d[j], d[i]
        end
        return d
    end

    local function bjValue(hand)
        local total = 0
        local aces = 0
        for i = 1, #hand do
            local r = tostring(hand[i]):sub(1, 1)
            if r == "A" then
                total = total + 11
                aces = aces + 1
            elseif r == "T" or r == "J" or r == "Q" or r == "K" then
                total = total + 10
            else
                total = total + (tonumber(r) or 0)
            end
        end
        while total > 21 and aces > 0 do
            total = total - 10
            aces = aces - 1
        end
        return total
    end

    local function bjPublicState(hand, hideDealer)
        local dCards = {}
        for i = 1, #hand.dealer do
            if hideDealer and i == 2 then
                dCards[#dCards + 1] = "??"
            else
                dCards[#dCards + 1] = hand.dealer[i]
            end
        end
        return {
            active = hand.active,
            bet = hand.bet,
            player = hand.player,
            dealer = dCards,
            playerVal = bjValue(hand.player),
            dealerVal = hideDealer and bjValue({ hand.dealer[1] }) or bjValue(hand.dealer),
            canDouble = (hand.active and #hand.player == 2 and hand.doubled ~= true),
            outcome = hand.outcome,
            message = hand.message or "",
            payout = hand.payout or 0,
            delta = hand.delta or 0,
        }
    end

    local function getRole(username)
        local l = tostring(username or ""):lower()
        if l == "" then return "player" end
        if l == tostring(adminState.ownerUsername or "Granite"):lower() then
            return "owner"
        end
        if adminState.admins[l] ~= nil then
            return "admin"
        end
        return "player"
    end

    local function isShopkeep(username)
        local l = tostring(username or ""):lower()
        if l == "" then return false end
        if getRole(username) == "owner" then return true end
        return adminState.shopkeeps[l] ~= nil
    end

    local function isOwnerSession(session)
        return session ~= nil and getRole(session.username) == "owner"
    end

    local function isAdminSession(session)
        if not session then return false end
        local r = getRole(session.username)
        return r == "owner" or r == "admin"
    end

    local function countAdmins()
        local c = 0
        for _ in pairs(adminState.admins) do c = c + 1 end
        return c
    end

    local function countAccounts()
        local c = 0
        for _ in pairs(accounts) do c = c + 1 end
        return c
    end

    local function currentDayKey()
        local ms = Storage.nowEpoch()
        return tostring(math.floor(ms / 86400000))
    end

    local function ensureCoinWallet(username, starterComputerID)
        local l = tostring(username or ""):lower()
        if l == "" then return 0 end
        if coinsState.balances[l] == nil then
            local cidKey = starterComputerID and tostring(starterComputerID) or nil
            local grantedCount = cidKey and (tonumber(coinsState.starterByComputer[cidKey]) or 0) or 999
            local canStarter = (cidKey ~= nil and grantedCount < 2)
            local starter = canStarter and ((config.admin and config.admin.starterCoinBalance) or 100) or 0
            coinsState.balances[l] = starter
            if starter > 0 then
                coinsState.starterByComputer[cidKey] = grantedCount + 1
                coinsState.totalMinted = (coinsState.totalMinted or 0) + starter
            end
            saveCoins()
        end
        return math.floor(tonumber(coinsState.balances[l]) or 0)
    end

    local function pushCoinTx(fromName, toName, amount, note)
        coinsState.txLog[#coinsState.txLog + 1] = {
            id = Storage.randomId("tx"),
            from = tostring(fromName or "CaveCorp"),
            to = tostring(toName or "?"),
            amount = math.floor(tonumber(amount) or 0),
            note = tostring(note or ""):sub(1, 32),
            at = Storage.nowEpoch(),
        }
        while #coinsState.txLog > 40 do
            table.remove(coinsState.txLog, 1)
        end
    end

    local function buildTopCoins(limit)
        local out = {}
        for l, bal in pairs(coinsState.balances) do
            if accounts[l] or Sessions.findByUsername(sessions, l) then
                local disp = (accounts[l] and accounts[l].username) or l
                out[#out + 1] = { username = disp, balance = math.floor(tonumber(bal) or 0) }
            end
        end
        table.sort(out, function(a, b)
            if a.balance ~= b.balance then return a.balance > b.balance end
            return tostring(a.username):lower() < tostring(b.username):lower()
        end)
        local maxN = limit or 15
        while #out > maxN do table.remove(out) end
        return out
    end

    local function verifyExpPasswordToken(pwToken)
        if not adminState.expPasswordHash or not adminState.expPasswordSalt then
            return false, "Experimental password not set yet"
        end
        if type(pwToken) ~= "string" or #pwToken < 16 then
            return false, "Invalid password"
        end
        if Auth.verifyServer(pwToken, adminState.expPasswordSalt, adminState.expPasswordHash) then
            return true
        end
        return false, "Wrong experimental password"
    end

    local function canAccessCoins(session)
        if adminState.expEnabled then return true end
        if session and session.expUnlocked == true then return true end
        return false
    end

    local function maskEncryptedText(txt)
        local s = tostring(txt or "")
        if s:sub(1, 5) == "ENC1:" then
            local ct = s:match("^ENC1:[^:]+:[^:]+:(.*)$") or s:sub(6)
            if #ct > 14 then
                return "[ENC] " .. ct:sub(1, 6) .. ".." .. ct:sub(-6)
            end
            return "[ENC] " .. ct
        end
        return "[Legacy hidden]"
    end

    local function getEncryptedThreadMessages(threadID)
        local raw = getThreadMessages(threadID)
        local out = {}
        for i = 1, #raw do
            local m = raw[i]
            if type(m) == "table" then
                out[#out + 1] = {
                    id = m.id,
                    threadID = m.threadID or threadID,
                    sender = tostring(m.sender or "?"),
                    text = maskEncryptedText(m.text),
                    at = m.at,
                }
            end
        end
        return out
    end

    local function buildAllThreadsForAdmin()
        local out = {}
        local lastGlobal = chatHistory[#chatHistory]
        out[#out + 1] = {
            id = "global",
            kind = "global",
            name = "Everyone",
            msgCount = #chatHistory,
            lastText = lastGlobal and (tostring(lastGlobal.sender or "?") .. ": " .. maskEncryptedText(lastGlobal.text)) or "No messages yet",
            lastAt = lastGlobal and (lastGlobal.at or 0) or 0,
        }
        for gid, g in pairs(groups) do
            if type(g) == "table" then
                local msgs = g.messages or {}
                local lastM = msgs[#msgs]
                out[#out + 1] = {
                    id = gid,
                    kind = "group",
                    name = g.name or gid,
                    msgCount = #msgs,
                    lastText = lastM and (tostring(lastM.sender or "?") .. ": " .. maskEncryptedText(lastM.text)) or "No messages yet",
                    lastAt = lastM and (lastM.at or 0) or (g.createdAt or 0),
                }
            end
        end
        for key, conv in pairs(dms) do
            if type(conv) == "table" then
                local a, b = key:match("^([a-z0-9_]+):([a-z0-9_]+)$")
                local nameA = (a and conv.users and conv.users[a]) or a or "?"
                local nameB = (b and conv.users and conv.users[b]) or b or "?"
                local msgs = conv.messages or {}
                local lastM = msgs[#msgs]
                out[#out + 1] = {
                    id = "dm:" .. key,
                    kind = "dm",
                    name = nameA .. " <-> " .. nameB,
                    msgCount = #msgs,
                    lastText = lastM and (tostring(lastM.sender or "?") .. ": " .. maskEncryptedText(lastM.text)) or "No messages yet",
                    lastAt = lastM and (lastM.at or 0) or 0,
                }
            end
        end
        table.sort(out, function(x, y)
            if x.kind == "global" then return true end
            if y.kind == "global" then return false end
            if (x.lastAt or 0) ~= (y.lastAt or 0) then return (x.lastAt or 0) > (y.lastAt or 0) end
            return tostring(x.name):lower() < tostring(y.name):lower()
        end)
        return out
    end

    local function countRelayedMessages()
        local total = #chatHistory
        for _, g in pairs(groups) do
            if type(g) == "table" and type(g.messages) == "table" then
                total = total + #g.messages
            end
        end
        for _, conv in pairs(dms) do
            if type(conv) == "table" and type(conv.messages) == "table" then
                total = total + #conv.messages
            end
        end
        return total
    end

    local function countChatKeys()
        local n = 0
        for _, v in pairs(chatPubKeys) do
            if type(v) == "table" and type(v.pub) == "string" and #v.pub == 64 then
                n = n + 1
            end
        end
        return n
    end

    local function buildAdminPlayers()
        local map = {}
        local function touch(uName)
            if type(uName) ~= "string" or uName == "" then return nil end
            local l = uName:lower()
            if not map[l] then
                map[l] = {
                    username = uName,
                    role = getRole(uName),
                    isShopkeep = isShopkeep(uName),
                    online = false,
                    computerID = nil,
                    status = "OFFLINE",
                    muted = (adminState.muted[l] == true),
                    banned = (adminState.banned[l] ~= nil),
                    coins = math.floor(tonumber(coinsState.balances[l]) or 0),
                }
            end
            return map[l]
        end
        for l, acct in pairs(accounts) do
            touch((type(acct) == "table" and acct.username) or l)
        end
        for _, s in pairs(sessions.byId) do
            if type(s) == "table" and s.username then
                local e = touch(s.username)
                if e then
                    e.username = s.username
                    e.online = (s.connected == true)
                    e.computerID = s.computerID
                    e.status = s.connected and (s.status or "ONLINE") or "OFFLINE"
                end
            end
        end
        for _, pp in pairs(phonePresence) do
            if type(pp) == "table" and pp.username then
                local e = touch(pp.username)
                if e and (Storage.nowEpoch() - (pp.lastSeen or 0)) <= 90000 then
                    e.online = true
                    if not e.computerID then e.computerID = pp.computerID end
                    if e.status == "OFFLINE" then e.status = "PHONE" end
                end
            end
        end
        local out = {}
        for _, e in pairs(map) do out[#out + 1] = e end
        table.sort(out, function(a, b)
            local ra = a.role == "owner" and 0 or (a.role == "admin" and 1 or 2)
            local rb = b.role == "owner" and 0 or (b.role == "admin" and 1 or 2)
            if ra ~= rb then return ra < rb end
            if a.online ~= b.online then return a.online end
            return tostring(a.username):lower() < tostring(b.username):lower()
        end)
        return out
    end

    local function buildAdminStatus(session)
        local adminList = {}
        for _, disp in pairs(adminState.admins) do adminList[#adminList + 1] = disp end
        table.sort(adminList, function(a, b) return tostring(a):lower() < tostring(b):lower() end)
        local shopkeepList = {}
        for _, disp in pairs(adminState.shopkeeps) do shopkeepList[#shopkeepList + 1] = disp end
        table.sort(shopkeepList, function(a, b) return tostring(a):lower() < tostring(b):lower() end)
        return {
            role = session and getRole(session.username) or "owner",
            isShopkeep = session and isShopkeep(session.username) or true,
            ownerUsername = adminState.ownerUsername,
            admins = adminList,
            shopkeeps = shopkeepList,
            maintenance = adminState.maintenance,
            maintenanceMsg = adminState.maintenanceMsg,
            expEnabled = adminState.expEnabled,
            expHasPassword = (adminState.expPasswordHash ~= nil and adminState.expPasswordSalt ~= nil),
            totalMinted = coinsState.totalMinted or 0,
            onlineCount = Sessions.countOnline(sessions),
            accountCount = countAccounts(),
            lobbyCount = #lobbies.order,
            uptimeSec = math.max(0, math.floor((Storage.nowEpoch() - bootTime) / 1000)),
            logs = logs,
        }
    end

    local function buildCoinsState(session, computerID)
        local lower = session.username:lower()
        local bal = ensureCoinWallet(session.username, computerID or session.computerID)
        local day = currentDayKey()
        local dailyReady = (coinsState.lastDaily[lower] ~= day)
        return {
            balance = bal,
            totalMinted = coinsState.totalMinted or 0,
            dailyAmount = (config.admin and config.admin.dailyCoinReward) or 25,
            dailyReady = dailyReady,
            expEnabled = adminState.expEnabled,
            leaderboard = buildTopCoins(15),
            txLog = coinsState.txLog,
        }
    end

    local function broadcastAlert(senderName, text)
        local clean = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, 160)
        if clean == "" then return false, "Broadcast message is empty" end
        local now = Storage.nowEpoch()
        local env = Protocol.makeEnvelope("admin_broadcast", {
            id = Storage.randomId("bcast"),
            title = "CaveCorp Alert",
            sender = tostring(senderName or adminState.ownerUsername or "CaveCorp"),
            text = clean,
            at = now,
        }, { success = true })
        local sent = {}
        for _, s in pairs(sessions.byId) do
            if s.connected and s.computerID then
                sendToSession(s, env)
                sent[s.computerID] = true
            end
        end
        for _, pp in pairs(phonePresence) do
            if pp.computerID and (now - (pp.lastSeen or 0)) <= 90000 and not sent[pp.computerID] then
                sendNet(pp.computerID, env)
                sent[pp.computerID] = true
            end
        end
        pushLog("Broadcast: " .. clean:sub(1, 32))
        return true, "Broadcast sent"
    end

    local function kickUserByName(targetName, reason)
        local s = Sessions.findByUsername(sessions, targetName)
        if not s then return false, "User not currently online" end
        if s.connected and s.computerID then
            sendToSession(s, Protocol.makeEnvelope("error", {
                code = "kicked",
                message = tostring(reason or "Kicked by CaveCorp admin"),
            }, { success = false }))
            sendToSession(s, Protocol.makeEnvelope("admin_broadcast", {
                id = Storage.randomId("kick"),
                title = "Disconnected",
                sender = "CaveCorp",
                text = tostring(reason or "Kicked by admin"),
                at = Storage.nowEpoch(),
            }, { success = false }))
        end
        Sessions.remove(sessions, s.sessionID)
        pushLog("Kicked: " .. targetName)
        return true, "Kicked " .. targetName
    end

    local function pushRoleUpdate(who)
        if type(who) ~= "string" or who == "" then return end
        local rPayload = {
            role = getRole(who),
            isShopkeep = isShopkeep(who),
            ownerUsername = adminState.ownerUsername,
            expEnabled = adminState.expEnabled,
        }
        local ts = Sessions.findByUsername(sessions, who)
        if ts and ts.connected and ts.computerID then
            sendToSession(ts, Protocol.makeEnvelope("role_update", rPayload, { success = true }))
        end
        local tpp = phonePresence[who:lower()]
        if tpp and tpp.computerID then
            sendNet(tpp.computerID, Protocol.makeEnvelope("role_update", rPayload, { success = true }))
        end
    end

    local function performAdminAction(actorName, actorIsOwner, action, p)
        p = type(p) == "table" and p or {}
        local target = type(p.username) == "string" and p.username:gsub("^%s+", ""):gsub("%s+$", "") or ""
        local tLower = target:lower()

        if action == "broadcast" then
            return broadcastAlert(actorName, p.text)
        elseif action == "add_lobby" then
            local nl, lErr = Lobby.create(lobbies, { gameID = "any" })
            if not nl then return false, tostring(lErr) end
            Cluster.assignLobby(cluster, nl)
            ServerPersistence.saveHubState(lobbies)
            broadcastLobbyList()
            pushLog("Added " .. nl.name .. " (" .. actorName .. ")")
            return true, "Created " .. nl.name
        elseif action == "kick" then
            if target == "" then return false, "Username required" end
            if getRole(target) == "owner" and not actorIsOwner then return false, "Cannot kick Owner" end
            if CasinoTables and CasinoTables.revokeByUser then
                CasinoTables.revokeByUser(casinoTablesState, target, { sendNet = sendNet }, "Kicked by " .. actorName)
            end
            return kickUserByName(target, p.reason or ("Kicked by " .. actorName))
        elseif action == "mute" then
            if target == "" then return false, "Username required" end
            if getRole(target) == "owner" then return false, "Cannot mute Owner" end
            adminState.muted[tLower] = true
            saveAdmin()
            pushLog("Muted: " .. target)
            return true, "Muted " .. target
        elseif action == "unmute" then
            if target == "" then return false, "Username required" end
            adminState.muted[tLower] = nil
            saveAdmin()
            pushLog("Unmuted: " .. target)
            return true, "Unmuted " .. target
        elseif action == "ban" then
            if target == "" then return false, "Username required" end
            if getRole(target) == "owner" then return false, "Cannot ban Owner" end
            if getRole(target) == "admin" and not actorIsOwner then return false, "Only Owner can ban Admin" end
            adminState.banned[tLower] = { by = actorName, at = Storage.nowEpoch(), reason = tostring(p.reason or "Banned") }
            saveAdmin()
            if CasinoTables and CasinoTables.revokeByUser then
                CasinoTables.revokeByUser(casinoTablesState, target, { sendNet = sendNet }, "Banned by CaveCorp")
            end
            kickUserByName(target, "Banned by CaveCorp")
            pushLog("Banned: " .. target)
            return true, "Banned " .. target
        elseif action == "unban" then
            if target == "" then return false, "Username required" end
            adminState.banned[tLower] = nil
            saveAdmin()
            pushLog("Unbanned: " .. target)
            return true, "Unbanned " .. target
        elseif action == "set_admin" then
            if not actorIsOwner then return false, "Owner only" end
            local okU, uErr = Storage.isValidUsername(target)
            if not okU then return false, tostring(uErr) end
            if tLower == tostring(adminState.ownerUsername or ""):lower() then
                return false, "Already Owner"
            end
            adminState.admins[tLower] = (accounts[tLower] and accounts[tLower].username) or target
            saveAdmin()
            pushRoleUpdate(target)
            pushLog("Admin added: " .. target)
            return true, target .. " is now Admin"
        elseif action == "remove_admin" then
            if not actorIsOwner then return false, "Owner only" end
            if target == "" then return false, "Username required" end
            adminState.admins[tLower] = nil
            saveAdmin()
            pushRoleUpdate(target)
            pushLog("Admin removed: " .. target)
            return true, "Removed Admin: " .. target
        elseif action == "set_shopkeep" then
            if not actorIsOwner then return false, "Owner only" end
            local okU, uErr = Storage.isValidUsername(target)
            if not okU then return false, tostring(uErr) end
            adminState.shopkeeps[tLower] = (accounts[tLower] and accounts[tLower].username) or target
            saveAdmin()
            pushRoleUpdate(target)
            pushLog("Shopkeep verified: " .. target)
            return true, target .. " is now a Shopkeep"
        elseif action == "remove_shopkeep" then
            if not actorIsOwner then return false, "Owner only" end
            if target == "" then return false, "Username required" end
            if tLower == tostring(adminState.ownerUsername or ""):lower() then
                return false, "Owner always has Shopkeep access"
            end
            adminState.shopkeeps[tLower] = nil
            saveAdmin()
            pushRoleUpdate(target)
            pushLog("Shopkeep removed: " .. target)
            return true, "Removed Shopkeep: " .. target
        elseif action == "set_owner" then
            if not actorIsOwner then return false, "Owner only" end
            local okU, uErr = Storage.isValidUsername(target)
            if not okU then return false, tostring(uErr) end
            local oldOwner = adminState.ownerUsername
            adminState.ownerUsername = target
            saveAdmin()
            pushRoleUpdate(oldOwner)
            pushRoleUpdate(target)
            pushLog("Owner changed to: " .. target)
            return true, "Owner is now " .. target
        elseif action == "reset_password" then
            if not actorIsOwner then return false, "Owner only" end
            if target == "" or not accounts[tLower] then return false, "Account not found" end
            accounts[tLower] = nil
            Storage.saveTable(config.paths.serverAccounts, accounts)
            if CasinoTables and CasinoTables.revokeByUser then
                CasinoTables.revokeByUser(casinoTablesState, target, { sendNet = sendNet }, "Password reset")
            end
            kickUserByName(target, "Password reset. Rejoin to set new pass.")
            pushLog("Password reset: " .. target)
            return true, "Reset password for " .. target
        elseif action == "delete_account" then
            if target == "" then return false, "Username required" end
            if tLower == tostring(actorName or ""):lower() then return false, "Cannot delete yourself" end
            local targetRole = getRole(target)
            if targetRole == "owner" then return false, "Cannot delete Owner" end
            if targetRole == "admin" and not actorIsOwner then return false, "Only Owner can delete Admin" end
            local hasData = accounts[tLower] or coinsState.balances[tLower] or playerStats[tLower] or locations[tLower]
                or mailboxes[tLower] or adminState.admins[tLower] or adminState.shopkeeps[tLower] or adminState.muted[tLower] or adminState.banned[tLower]
                or wordleData.players[tLower] or phonePresence[tLower] or Sessions.findByUsername(sessions, target)
            if not hasData then return false, "Account not found" end
            if CasinoTables and CasinoTables.revokeByUser then
                CasinoTables.revokeByUser(casinoTablesState, target, { sendNet = sendNet }, "Account deleted")
            end
            Poker.leaveOrCashout(pokerState, target, "Account deleted", sessions, {
                coinsState = coinsState,
                ensureCoinWallet = ensureCoinWallet,
                pushCoinTx = pushCoinTx,
                saveCoins = saveCoins,
                sendNet = sendNet,
            })
            kickUserByName(target, "Account deleted by " .. tostring(actorName or "admin"))
            accounts[tLower] = nil
            coinsState.balances[tLower] = nil
            coinsState.lastDaily[tLower] = nil
            adminState.admins[tLower] = nil
            adminState.shopkeeps[tLower] = nil
            adminState.muted[tLower] = nil
            adminState.banned[tLower] = nil
            locations[tLower] = nil
            mailboxes[tLower] = nil
            playerStats[tLower] = nil
            wordleData.players[tLower] = nil
            phonePresence[tLower] = nil
            flushPersistentData()
            ServerPersistence.savePlayers(playerStats)
            pushLog("Deleted acct: " .. target .. " (" .. tostring(actorName or "?") .. ")")
            return true, "Deleted " .. target
        elseif action == "set_maintenance" then
            if not actorIsOwner then return false, "Owner only" end
            adminState.maintenance = (p.enabled == true)
            if type(p.message) == "string" and p.message ~= "" then
                adminState.maintenanceMsg = p.message:sub(1, 80)
            end
            saveAdmin()
            pushLog("Maintenance: " .. (adminState.maintenance and "ON" or "OFF"))
            return true, "Maintenance " .. (adminState.maintenance and "ENABLED" or "OFF")
        elseif action == "exp_set_password" then
            if not actorIsOwner then return false, "Owner only" end
            local pwTok = p.passwordToken
            if type(pwTok) ~= "string" or #pwTok < 16 then return false, "Password too short" end
            local hash, salt = Auth.hashForServer(pwTok)
            adminState.expPasswordHash = hash
            adminState.expPasswordSalt = salt
            saveAdmin()
            pushLog("Experimental password updated")
            return true, "Experimental password saved"
        elseif action == "setup_set_password" then
            if not actorIsOwner then return false, "Owner only" end
            local pwTok = p.passwordToken
            if type(pwTok) ~= "string" or #pwTok < 16 then return false, "Password too short" end
            local hash, salt = Auth.hashForServer(pwTok)
            adminState.setupPasswordHash = hash
            adminState.setupPasswordSalt = salt
            saveAdmin()
            pushLog("CaveCorp Setup password updated")
            return true, "Setup password saved"
        elseif action == "exp_toggle" then
            if not actorIsOwner then return false, "Owner only" end
            if not adminState.expPasswordHash or not adminState.expPasswordSalt then
                return false, "Set experimental password first"
            end
            if not p.skipPasswordCheck then
                local okPw, pwErr = verifyExpPasswordToken(p.passwordToken)
                if not okPw then return false, pwErr end
            end
            adminState.expEnabled = not adminState.expEnabled
            saveAdmin()
            pushLog("Exp Mode (Coins): " .. (adminState.expEnabled and "ON" or "LOCKED"))
            return true, "Exp Mode: " .. (adminState.expEnabled and "ON" or "LOCKED")
        elseif action == "coins_set" then
            if not actorIsOwner then return false, "Owner only" end
            if target == "" then return false, "Username required" end
            if not accounts[tLower] and not Sessions.findByUsername(sessions, target) then
                return false, "Player account not found"
            end
            local amt = Storage.safeInt(p.amount, 0, 10000000)
            if not amt then return false, "Invalid amount" end
            local prev = math.floor(tonumber(coinsState.balances[tLower]) or 0)
            coinsState.balances[tLower] = amt
            coinsState.totalMinted = math.max(0, (coinsState.totalMinted or 0) + (amt - prev))
            pushCoinTx("CaveCorp", target, amt - prev, "Owner adjust")
            saveCoins()
            pushLog("Set " .. target .. " = C$" .. amt)
            return true, target .. " now has C$" .. amt
        elseif action == "coins_mint" then
            if not actorIsOwner then return false, "Owner only" end
            if target == "" then return false, "Username required" end
            if not accounts[tLower] and not Sessions.findByUsername(sessions, target) then
                return false, "Player account not found"
            end
            local amt = Storage.safeInt(p.amount, 1, 1000000)
            if not amt then return false, "Invalid amount" end
            local cur = ensureCoinWallet(target)
            coinsState.balances[tLower] = cur + amt
            coinsState.totalMinted = (coinsState.totalMinted or 0) + amt
            pushCoinTx("CaveCorp", target, amt, "Mint")
            saveCoins()
            pushLog("Minted C$" .. amt .. " -> " .. target)
            return true, "Minted C$" .. amt .. " to " .. target
        end
        return false, "Unknown admin action"
    end

    local function renderConsole()
        local activeChatObj = nil
        local chatThreads = nil
        local relayedMsgCount = 0
        local chatKeyCount = 0
        if consoleView == "chats" then
            chatThreads = buildAllThreadsForAdmin()
            relayedMsgCount = countRelayedMessages()
            chatKeyCount = countChatKeys()
            if activeAdminChatID then
                local tName = activeAdminChatID
                for i = 1, #chatThreads do
                    if chatThreads[i].id == activeAdminChatID then tName = chatThreads[i].name; break end
                end
                activeChatObj = { id = activeAdminChatID, name = tName, messages = getEncryptedThreadMessages(activeAdminChatID) }
            end
        end
        local state = {
            computerID = os.getComputerID and os.getComputerID() or 0,
            wirelessSide = wirelessOk and wirelessInfo or nil,
            wiredSide = wiredOk and wiredInfo or nil,
            workers = Cluster.listWorkers(cluster),
            vaultCount = (StorageSync and storageState) and StorageSync.countNodes(storageState) or 0,
            onlineCount = Sessions.countOnline(sessions),
            accountCount = countAccounts(),
            adminCount = countAdmins(),
            ownerUsername = adminState.ownerUsername,
            maintenance = adminState.maintenance,
            expEnabled = adminState.expEnabled,
            expHasPassword = (adminState.expPasswordHash ~= nil and adminState.expPasswordSalt ~= nil),
            setupHasPassword = (adminState.setupPasswordHash ~= nil and adminState.setupPasswordSalt ~= nil),
            totalMinted = coinsState.totalMinted or 0,
            topCoins = (consoleView == "exp") and buildTopCoins(6) or nil,
            lobbies = Lobby.listSummaries(lobbies, Registry, sessions, Sessions),
            players = (consoleView == "players") and buildAdminPlayers() or nil,
            playerCursor = playerCursor,
            chatThreads = chatThreads,
            chatCursor = chatCursor,
            chatMsgScroll = chatMsgScroll,
            activeChat = activeChatObj,
            relayedMsgCount = relayedMsgCount,
            chatKeyCount = chatKeyCount,
            gpsList = buildGpsList(),
            view = consoleView,
            statusBanner = statusBanner,
            uptimeSec = math.max(0, math.floor((Storage.nowEpoch() - bootTime) / 1000)),
            plugins = Registry.getIds(),
            logs = logs,
        }
        Console.draw(term, state)
        if monitor then
            pcall(Console.draw, monitor, state)
        end
    end

    local function sendReply(senderID, session, requestID, msg)
        if session then
            Sessions.recordResponse(session, requestID, msg)
        end
        sendNet(senderID, msg)
    end

    local function sendLobbyList(senderID, requestID)
        local env = Protocol.makeEnvelope("lobby_list", {
            serverName = config.network.serverDisplayName,
            online = Sessions.countOnline(sessions),
            games = Registry.list(),
            lobbies = Lobby.listSummaries(lobbies, Registry, sessions, Sessions),
            workers = Cluster.countWorkers(cluster),
        }, { requestID = requestID, success = true })
        sendNet(senderID, env)
    end

    local function broadcastLobbyList()
        local env = Protocol.makeEnvelope("lobby_list", {
            serverName = config.network.serverDisplayName,
            online = Sessions.countOnline(sessions),
            games = Registry.list(),
            lobbies = Lobby.listSummaries(lobbies, Registry, sessions, Sessions),
            workers = Cluster.countWorkers(cluster),
        }, { success = true })
        for _, s in pairs(sessions.byId) do
            if s.connected and not s.lobbyID and not s.activeMatchID then
                sendNet(s.computerID, env)
            end
        end
    end

    local function findMatchInLobbies(matchID)
        for i = 1, #lobbies.order do
            local lobby = lobbies.byId[lobbies.order[i]]
            if lobby and lobby.matches[matchID] then
                return lobby, lobby.matches[matchID]
            end
        end
        return nil, nil
    end

    local ops = {
        sendNet = sendNet,
        sendToSession = sendToSession,
        broadcastLobby = broadcastLobby,
        broadcastMatch = broadcastMatch,
        recordPhonePresence = recordPhonePresence,
        buildGpsList = buildGpsList,
        getGpsCoords = function(username)
            local l = tostring(username or ""):lower()
            local loc = locations[l]
            if type(loc) == "table" and type(loc.x) == "number" and type(loc.y) == "number" and type(loc.z) == "number" then
                return { x = math.floor(loc.x + 0.5), y = math.floor(loc.y + 0.5), z = math.floor(loc.z + 0.5) }
            end
            return nil
        end,
        dmThreadId = dmThreadId,
        canAccessThread = canAccessThread,
        getThreadMessages = getThreadMessages,
        buildThreadsFor = buildThreadsFor,
        saveCoins = saveCoins,
        saveMarket = saveMarket,
        buildMarketList = buildMarketList,
        findMarketListing = findMarketListing,
        bjMakeDeck = bjMakeDeck,
        bjValue = bjValue,
        bjPublicState = bjPublicState,
        getRole = getRole,
        isShopkeep = isShopkeep,
        verifyShopOwner = function(ownerName, authToken)
            local l = tostring(ownerName or ""):lower()
            local acct = accounts[l]
            if not acct or type(authToken) ~= "string" or #authToken < 16 then
                return false
            end
            return Auth.verifyServer(authToken, acct.salt, acct.hash)
        end,
        isOwnerSession = isOwnerSession,
        isAdminSession = isAdminSession,
        currentDayKey = currentDayKey,
        ensureCoinWallet = ensureCoinWallet,
        pushCoinTx = pushCoinTx,
        verifyExpPasswordToken = verifyExpPasswordToken,
        canAccessCoins = canAccessCoins,
        buildAllThreadsForAdmin = buildAllThreadsForAdmin,
        getEncryptedThreadMessages = getEncryptedThreadMessages,
        countRelayedMessages = countRelayedMessages,
        countChatKeys = countChatKeys,
        buildAdminPlayers = buildAdminPlayers,
        buildAdminStatus = buildAdminStatus,
        buildCoinsState = buildCoinsState,
        performAdminAction = performAdminAction,
        renderConsole = renderConsole,
        sendReply = sendReply,
        sendLobbyList = sendLobbyList,
        broadcastLobbyList = broadcastLobbyList,
        findMatchInLobbies = findMatchInLobbies,
        pushLog = pushLog,
        coinsState = coinsState,
        accounts = accounts,
    }
    ops.pokerHandle = function(senderID, session, msg)
        return Poker.handleMessage(pokerState, senderID, session, msg, sessions, ops)
    end
    ops.pokerLeave = function(username, reason)
        return Poker.leaveOrCashout(pokerState, username, reason, sessions, ops)
    end

    local function handleMessage(senderID, msg)
        local valid, err = Protocol.validate(msg)
        if not valid then
            ops.sendNet(senderID, Protocol.makeError(msg and msg.requestID, "bad_message", err))
            return
        end

        local payload = msg.payload or {}
        local mtype = msg.type

        if mtype == "discover_request" then
            ops.sendNet(senderID, Protocol.makeEnvelope("server_announcement", {
                version = config.version,
                name = config.network.serverDisplayName,
                hostname = config.network.serverHostname,
                online = Sessions.countOnline(sessions),
                lobbies = #lobbies.order,
                games = Registry.list(),
                workers = Cluster.countWorkers(cluster),
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "setup_auth_verify" then
            local hasPw = (adminState.setupPasswordHash ~= nil and adminState.setupPasswordSalt ~= nil)
            if not hasPw then
                ops.sendNet(senderID, Protocol.makeEnvelope("setup_auth_result", {
                    ok = false,
                    hasPassword = false,
                    message = "No Setup Password set on Hub yet! Press [5] then [I] on the Hub.",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local nowS = Storage.nowEpoch()
            local fk = "setup:" .. tostring(senderID)
            local fi = loginFailures[fk]
            if fi and fi.lockedUntil and nowS < fi.lockedUntil then
                ops.sendNet(senderID, Protocol.makeEnvelope("setup_auth_result", {
                    ok = false,
                    hasPassword = true,
                    message = "Too many attempts. Wait a few seconds.",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local pwTok = payload.passwordToken
            if type(pwTok) == "string" and #pwTok >= 16 and Auth.verifyServer(pwTok, adminState.setupPasswordSalt, adminState.setupPasswordHash) then
                loginFailures[fk] = nil
                ops.pushLog("Authorized CaveCorp install from PC #" .. tostring(senderID))
                ops.sendNet(senderID, Protocol.makeEnvelope("setup_auth_result", {
                    ok = true,
                    hasPassword = true,
                    message = "Authorized",
                }, { requestID = msg.requestID, success = true }))
            else
                local cnt = (fi and fi.count or 0) + 1
                loginFailures[fk] = (cnt >= 5) and { count = 0, lockedUntil = nowS + 15000 } or { count = cnt, lockedUntil = nil }
                ops.pushLog("Denied CaveCorp install from PC #" .. tostring(senderID))
                ops.sendNet(senderID, Protocol.makeEnvelope("setup_auth_result", {
                    ok = false,
                    hasPassword = true,
                    message = "Wrong CaveCorp Setup Password",
                }, { requestID = msg.requestID, success = false }))
            end
            return
        end

        if mtype == "join_request" then
            local validName, nameErr = Storage.isValidUsername(payload.username)
            if not validName then
                ops.sendNet(senderID, Protocol.makeEnvelope("join_result", {
                    message = nameErr,
                }, { requestID = msg.requestID, success = false }))
                return
            end

            local lowerUser = payload.username:lower()
            if adminState.banned[lowerUser] ~= nil then
                ops.sendNet(senderID, Protocol.makeEnvelope("join_result", {
                    message = "You are banned from CaveCorp",
                    code = "banned",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            if adminState.maintenance and ops.getRole(payload.username) == "player" then
                ops.sendNet(senderID, Protocol.makeEnvelope("join_result", {
                    message = tostring(adminState.maintenanceMsg or "Server maintenance"),
                    code = "maintenance",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local authToken = payload.authToken
            if type(authToken) ~= "string" or #authToken < 16 then
                ops.sendNet(senderID, Protocol.makeEnvelope("join_result", {
                    message = "Password required (update CaveOS)",
                    code = "auth_required",
                }, { requestID = msg.requestID, success = false }))
                return
            end

            local nowMs = Storage.nowEpoch()
            local failKey = tostring(senderID) .. ":" .. lowerUser
            local failInfo = loginFailures[failKey]
            if failInfo and failInfo.lockedUntil and nowMs < failInfo.lockedUntil then
                local waitSec = math.ceil((failInfo.lockedUntil - nowMs) / 1000)
                ops.sendNet(senderID, Protocol.makeEnvelope("join_result", {
                    message = "Too many tries. Wait " .. tostring(waitSec) .. "s",
                    code = "rate_limited",
                }, { requestID = msg.requestID, success = false }))
                return
            end

            local acct = accounts[lowerUser]
            if not acct then
                local rk = tostring(senderID)
                local ri = regByComputer[rk]
                if not ri or (nowMs - (ri.windowStart or 0)) > 600000 then
                    ri = { windowStart = nowMs, count = 0 }
                end
                if ri.count >= 4 then
                    ops.sendNet(senderID, Protocol.makeEnvelope("join_result", {
                        message = "Registration limit reached on this device. Try later.",
                        code = "rate_limited",
                    }, { requestID = msg.requestID, success = false }))
                    return
                end
                ri.count = ri.count + 1
                regByComputer[rk] = ri
                -- First login claims and locks this username with a salted hash.
                local hash, salt = Auth.hashForServer(authToken)
                accounts[lowerUser] = {
                    username = payload.username,
                    salt = salt,
                    hash = hash,
                    createdAt = nowMs,
                    updatedAt = nowMs,
                }
                Storage.saveTable(config.paths.serverAccounts, accounts)
                ops.pushLog("Registered account: " .. payload.username)
            else
                local okPw = Auth.verifyServer(authToken, acct.salt, acct.hash)
                if not okPw then
                    local count = (failInfo and failInfo.count or 0) + 1
                    local maxFails = (config.profiles and config.profiles.maxFailedLogins) or 5
                    local lockMs = ((config.profiles and config.profiles.lockoutSeconds) or 15) * 1000
                    if count >= maxFails then
                        loginFailures[failKey] = { count = 0, lockedUntil = nowMs + lockMs }
                        ops.pushLog("Login locked: " .. payload.username .. " (#" .. senderID .. ")")
                    else
                        loginFailures[failKey] = { count = count, lockedUntil = nil }
                    end
                    ops.sendNet(senderID, Protocol.makeEnvelope("join_result", {
                        message = "Wrong password for this username",
                        code = "bad_password",
                    }, { requestID = msg.requestID, success = false }))
                    return
                end
                loginFailures[failKey] = nil
            end

            -- Password verified: if the player switched Pocket Computers while idle, reclaim their old session seamlessly.
            local prevOwner = Sessions.findByUsername(sessions, payload.username)
            if prevOwner and prevOwner.computerID ~= senderID and not prevOwner.activeMatchID then
                if prevOwner.lobbyID then
                    local prevL = Lobby.get(lobbies, prevOwner.lobbyID)
                    if prevL then
                        Lobby.leave(lobbies, prevL.id, prevOwner)
                        ops.broadcastLobby(prevL)
                    end
                end
                Sessions.remove(sessions, prevOwner.sessionID)
            end

            local session, regErr, reconnected = Sessions.register(sessions, senderID, payload.username, msg.sessionID)
            if not session then
                ops.sendNet(senderID, Protocol.makeEnvelope("join_result", {
                    message = regErr,
                }, { requestID = msg.requestID, success = false }))
                return
            end
            ops.recordPhonePresence(session.username, senderID, nowMs)

            local resumeSnap = nil
            local resumeLobby = nil
            if reconnected and session.activeMatchID then
                local l, m = ops.findMatchInLobbies(session.activeMatchID)
                if l and m and m.status ~= "checkmate" and m.status ~= "stalemate" and m.status ~= "draw" and m.status ~= "resigned" and m.status ~= "abandoned" then
                    local plugin = Registry.get(m.gameID or l.gameID)
                    if plugin and plugin.onReconnect then
                        plugin.onReconnect(m, session.sessionID, senderID, Storage.nowEpoch())
                    end
                    if plugin then
                        session.status = "IN GAME"
                        resumeSnap = plugin.getPublicSnapshot(m)
                        resumeLobby = l.id
                        ops.broadcastMatch(m, plugin, "position_update", session.username .. " reconnected")
                    end
                else
                    session.activeMatchID = nil
                end
            end

            if reconnected and not resumeSnap then
                -- Clear stale queue / challenge / offline status so the player can rejoin immediately.
                local cancelled = Challenges.cancelFor(challenges, session.sessionID, sessions, Sessions)
                session.spectatingMatchID = nil
                session.status = "AVAILABLE"
                if session.lobbyID then
                    local prevLobby = Lobby.get(lobbies, session.lobbyID)
                    if prevLobby and (#cancelled > 0 or prevLobby.members[session.sessionID]) then
                        ops.broadcastLobby(prevLobby)
                    end
                end
            end

            ops.pushLog((reconnected and "Reconnected: " or "Joined: ") .. session.username .. " (#" .. senderID .. ")")
            ops.sendNet(senderID, Protocol.makeEnvelope("join_result", {
                sessionID = session.sessionID,
                username = session.username,
                reconnected = reconnected and true or false,
                serverName = config.network.serverDisplayName,
                games = Registry.list(),
                lobbies = Lobby.listSummaries(lobbies, Registry, sessions, Sessions),
                profile = ServerPersistence.getProfile(playerStats, session.username),
                resumeMatch = resumeSnap,
                resumeLobbyID = resumeLobby,
                role = getRole(session.username),
                isShopkeep = isShopkeep(session.username),
            }, { requestID = msg.requestID, sessionID = session.sessionID, success = true }))

            -- Push updated thread list containing the newly joined player to all other online sessions
            for _, otherSession in pairs(sessions.byId) do
                if otherSession and otherSession.connected and otherSession.sessionID ~= session.sessionID then
                    ops.sendToSession(otherSession, Protocol.makeEnvelope("msg_threads", {
                        threads = ops.buildThreadsFor(otherSession),
                    }, { success = true }))
                end
            end
            return
        end

        if mtype == "lobby_list_request" then
            ops.sendLobbyList(senderID, msg.requestID)
            return
        end

        if mtype == "gps_update" then
            local authSession = msg.sessionID and Sessions.authenticate(sessions, senderID, msg.sessionID) or nil
            local targetUsername = authSession and authSession.username or payload.username
            local nowReg = Storage.nowEpoch()
            if not authSession then
                local validU = Storage.isValidUsername(targetUsername)
                local tok = payload.authToken
                if not validU or type(tok) ~= "string" or #tok < 16 then return end
                local lowerCheck = targetUsername:lower()
                if adminState.banned[lowerCheck] ~= nil then return end
                if adminState.maintenance and ops.getRole(targetUsername) == "player" then return end
                local failKey = tostring(senderID) .. ":" .. lowerCheck
                local failInfo = loginFailures[failKey]
                if failInfo and failInfo.lockedUntil and nowReg < failInfo.lockedUntil then return end
                local acct = accounts[lowerCheck]
                if not acct then
                    local rk = tostring(senderID)
                    local ri = regByComputer[rk]
                    if not ri or (nowReg - (ri.windowStart or 0)) > 600000 then
                        ri = { windowStart = nowReg, count = 0 }
                    end
                    if ri.count >= 4 then return end
                    ri.count = ri.count + 1
                    regByComputer[rk] = ri
                    local hash, salt = Auth.hashForServer(tok)
                    accounts[lowerCheck] = {
                        username = targetUsername,
                        salt = salt,
                        hash = hash,
                        createdAt = nowReg,
                        updatedAt = nowReg,
                    }
                    Storage.saveTable(config.paths.serverAccounts, accounts)
                    ops.pushLog("Registered account: " .. targetUsername)
                elseif not Auth.verifyServer(tok, acct.salt, acct.hash) then
                    local count = (failInfo and failInfo.count or 0) + 1
                    loginFailures[failKey] = (count >= 5) and { count = 0, lockedUntil = nowReg + 15000 } or { count = count, lockedUntil = nil }
                    return
                else
                    loginFailures[failKey] = nil
                end
            else
                if adminState.banned[targetUsername:lower()] ~= nil then return end
                Sessions.touch(authSession)
            end

            local x = Storage.safeCoord(payload.x)
            local y = Storage.safeCoord(payload.y)
            local z = Storage.safeCoord(payload.z)
            if not x or not y or not z then return end
            x = math.floor(x * 10 + 0.5) / 10
            y = math.floor(y * 10 + 0.5) / 10
            z = math.floor(z * 10 + 0.5) / 10
            local lower = targetUsername:lower()
            local now = Storage.nowEpoch()
            ops.recordPhonePresence(targetUsername, senderID, now)
            local prev = locations[lower]
            locations[lower] = {
                username = targetUsername,
                x = x,
                y = y,
                z = z,
                sharing = true,
                updatedAt = now,
            }
            local moved = (not prev) or (not prev.x) or (math.abs(prev.x - x) + math.abs(prev.y - y) + math.abs(prev.z - z) >= 3)
            if moved or not lastGpsSaveAt[lower] or (now - lastGpsSaveAt[lower]) >= 15000 then
                lastGpsSaveAt[lower] = now
                Storage.saveTable(config.paths.serverLocations, locations)
            end
            return
        end

        if mtype == "notify_ping" then
            local authSession = msg.sessionID and Sessions.authenticate(sessions, senderID, msg.sessionID) or nil
            local targetUsername = authSession and authSession.username or payload.username
            local now = Storage.nowEpoch()
            if not authSession then
                local validU = Storage.isValidUsername(targetUsername)
                local tok = payload.authToken
                if not validU or type(tok) ~= "string" or #tok < 16 then return end
                local lowerCheck = targetUsername:lower()
                if adminState.banned[lowerCheck] ~= nil then return end
                if adminState.maintenance and ops.getRole(targetUsername) == "player" then return end
                local failKey = tostring(senderID) .. ":" .. lowerCheck
                local failInfo = loginFailures[failKey]
                if failInfo and failInfo.lockedUntil and now < failInfo.lockedUntil then return end
                local acct = accounts[lowerCheck]
                if not acct then
                    local rk = tostring(senderID)
                    local ri = regByComputer[rk]
                    if not ri or (now - (ri.windowStart or 0)) > 600000 then
                        ri = { windowStart = now, count = 0 }
                    end
                    if ri.count >= 4 then return end
                    ri.count = ri.count + 1
                    regByComputer[rk] = ri
                    local hash, salt = Auth.hashForServer(tok)
                    accounts[lowerCheck] = {
                        username = targetUsername,
                        salt = salt,
                        hash = hash,
                        createdAt = now,
                        updatedAt = now,
                    }
                    Storage.saveTable(config.paths.serverAccounts, accounts)
                    ops.pushLog("Registered account: " .. targetUsername)
                elseif not Auth.verifyServer(tok, acct.salt, acct.hash) then
                    local count = (failInfo and failInfo.count or 0) + 1
                    loginFailures[failKey] = (count >= 5) and { count = 0, lockedUntil = now + 15000 } or { count = count, lockedUntil = nil }
                    return
                else
                    loginFailures[failKey] = nil
                end
            else
                if adminState.banned[targetUsername:lower()] ~= nil then return end
                Sessions.touch(authSession, now)
            end
            ops.recordPhonePresence(targetUsername, senderID, now)
            ops.sendNet(senderID, Protocol.makeEnvelope("role_update", {
                role = ops.getRole(targetUsername),
                isShopkeep = isShopkeep(targetUsername),
                ownerUsername = adminState.ownerUsername,
                expEnabled = adminState.expEnabled,
            }, { success = true }))
            return
        end

        if mtype == "casino_table_register" then
            CasinoTables.registerKiosk(casinoTablesState, senderID, payload, Storage.nowEpoch(), ops)
            return
        end

        if mtype == "shop_register" then
            if Shops then Shops.register(shopsState, senderID, payload, Storage.nowEpoch(), ops) end
            return
        end

        if mtype == "shop_dispense_ack" then
            if Shops then Shops.handleDispenseAck(shopsState, senderID, payload, ops) end
            return
        end

        if mtype == "shop_order_status" then
            if Shops and Shops.handleOrderStatus then Shops.handleOrderStatus(shopsState, senderID, payload, ops) end
            return
        end

        if (mtype == "opoly_list" or mtype == "opoly_watch" or mtype == "opoly_unwatch") and Caveopoly and opolyState and Caveopoly.handlePublicMessage then
            Caveopoly.handlePublicMessage(opolyState, senderID, msg, sessions, ops)
            return
        end

        if mtype == "music_catalog_request" or mtype == "music_catalog_sync" then
            local authSess = msg.sessionID and Sessions.authenticate(sessions, senderID, msg.sessionID) or nil
            if authSess then
                if adminState.banned[authSess.username:lower()] ~= nil then
                    ops.sendNet(senderID, Protocol.makeError(msg.requestID, "banned", "You are banned from CaveCorp"))
                    return
                end
                Sessions.touch(authSess)
            end
            if mtype == "music_catalog_sync" and type(payload.songs) == "table" and #payload.songs > 0 then
                local addedBy = authSess and authSess.username or tostring(payload.boxName or ("Box#" .. tostring(senderID)))
                upsertMusicCatalog(payload.songs, addedBy)
            end
            if mtype == "music_catalog_request" or payload.wantCatalog ~= false then
                local allSongs = musicCatalogState.songs
                local total = #allSongs
                local pageSize = 40
                local pages = math.max(1, math.ceil(total / pageSize))
                for p = 1, pages do
                    local slice = {}
                    local startIdx = (p - 1) * pageSize + 1
                    local endIdx = math.min(total, p * pageSize)
                    for idx = startIdx, endIdx do
                        slice[#slice + 1] = allSongs[idx]
                    end
                    local env = Protocol.makeEnvelope("music_catalog", {
                        page = p,
                        pages = pages,
                        total = total,
                        done = (p == pages),
                        songs = slice,
                        serverName = config.network.serverDisplayName,
                    }, { requestID = msg.requestID, success = true })
                    if authSess then
                        ops.sendReply(senderID, authSess, msg.requestID, env)
                    else
                        ops.sendNet(senderID, env)
                    end
                end
            end
            return
        end

        -- Remaining messages require EITHER a valid session OR an authorized CaveTable tableGrant from the monitor's kiosk.
        local session = Sessions.authenticate(sessions, senderID, msg.sessionID)
        local delGrant = nil
        if not session and type(payload.tableGrant) == "string"
            and (mtype == "casino_bet_request" or mtype == "blackjack_action" or mtype:sub(1, 6) == "poker_" or mtype == "casino_unlink_table") then
            session, delGrant = CasinoTables.resolveDelegatedSession(casinoTablesState, senderID, payload)
        end
        if not session then
            ops.sendNet(senderID, Protocol.makeError(msg.requestID, "auth_required", "Valid session required"))
            return
        end
        if adminState.banned[session.username:lower()] ~= nil then
            if CasinoTables and CasinoTables.revokeByUser then
                CasinoTables.revokeByUser(casinoTablesState, session.username, ops, "Banned by CaveCorp")
            end
            ops.sendNet(senderID, Protocol.makeError(msg.requestID, "banned", "You are banned from CaveCorp"))
            return
        end
        if not delGrant then
            Sessions.touch(session)
        end

        -- Duplicate request protection
        if mtype ~= "heartbeat" and msg.requestID then
            local isDup, cached = Sessions.checkDuplicate(session, msg.requestID)
            if isDup then
                ops.sendNet(senderID, cached)
                return
            end
        end

        -- Enforce spectator read-only permissions server-side.
        if session.status == "SPECTATING" and not Protocol.SPECTATOR_ALLOWED[mtype] then
            if mtype == "move_request" or mtype == "resign_request" or mtype == "draw_offer" or mtype == "draw_response" or mtype == "action_request" then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "forbidden", "Spectators have read-only access"))
                return
            end
        end

        if mtype == "heartbeat" then
            return
        end

        if mtype == "profile_request" then
            local env = Protocol.makeEnvelope("profile_snapshot", ServerPersistence.getProfile(playerStats, session.username), {
                requestID = msg.requestID,
                success = true,
            })
            ops.sendReply(senderID, session, msg.requestID, env)
            return
        end

        if mtype == "password_change_request" then
            local oldToken = payload.oldToken
            local newToken = payload.newToken
            if type(oldToken) ~= "string" or type(newToken) ~= "string" or #newToken < 16 then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("password_change_result", {
                    message = "Invalid password data",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local lowerUser = session.username:lower()
            local acct = accounts[lowerUser]
            if not acct or not Auth.verifyServer(oldToken, acct.salt, acct.hash) then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("password_change_result", {
                    message = "Current password incorrect",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local newHash, newSalt = Auth.hashForServer(newToken)
            acct.salt = newSalt
            acct.hash = newHash
            acct.updatedAt = Storage.nowEpoch()
            Storage.saveTable(config.paths.serverAccounts, accounts)
            ops.pushLog("Password updated: " .. session.username)
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("password_change_result", {
                message = "Password updated",
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "chat_history_request" then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("chat_history", {
                messages = chatHistory,
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "chat_send" then
            if adminState.muted[session.username:lower()] then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "muted", "You are muted"))
                return
            end
            local text = type(payload.text) == "string" and payload.text:gsub("^%s+", ""):gsub("%s+$", "") or ""
            if text == "" then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "empty_message", "Message is empty"))
                return
            end
            local isPlainDoodle = (text:sub(1, 7) == "DOODLE:" and #text == 103 and text:sub(8, 103):lower():match("^[0-9a-f]+$") ~= nil)
            local isPlainMusic = (text:sub(1, 6) == "MUSIC:" and #text <= 160)
            if text:sub(1, 5) ~= "ENC1:" and not isPlainDoodle and not isPlainMusic then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "encryption_required", "Update CaveOS to send encrypted messages"))
                return
            end
            if #text > 900 then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "too_long", "Message too long"))
                return
            end
            local now = Storage.nowEpoch()
            if lastChatAt[session.sessionID] and (now - lastChatAt[session.sessionID]) < 500 then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "rate_limit", "Slow down a moment"))
                return
            end
            lastChatAt[session.sessionID] = now
            local entry = {
                id = Storage.randomId("msg"),
                threadID = "global",
                sender = session.username,
                text = text,
                at = now,
            }
            chatHistory[#chatHistory + 1] = entry
            if #chatHistory > 40 then table.remove(chatHistory, 1) end
            Storage.saveTable(config.paths.serverChat, chatHistory)
            local broadcastEnv = Protocol.makeEnvelope("chat_message", {
                id = entry.id,
                sender = entry.sender,
                text = entry.text,
                at = entry.at,
            }, { success = true })
            for _, s in pairs(sessions.byId) do
                if s.connected then ops.sendToSession(s, broadcastEnv) end
            end
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("action_result", {
                message = "Sent",
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "mail_list_request" then
            local key = session.username:lower()
            local inbox = mailboxes[key] or {}
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("mail_list", {
                messages = inbox,
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "mail_send" then
            local recipient = type(payload.to) == "string" and payload.to:gsub("^%s+", ""):gsub("%s+$", "") or ""
            local body = type(payload.body) == "string" and payload.body:gsub("^%s+", ""):gsub("%s+$", "") or ""
            local validName = Storage.isValidUsername(recipient)
            if not validName then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("mail_result", {
                    message = "Invalid username",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            if body == "" then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("mail_result", {
                    message = "Message is empty",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local key = recipient:lower()
            if not mailboxes[key] then mailboxes[key] = {} end
            local item = {
                id = Storage.randomId("mail"),
                from = session.username,
                to = recipient,
                body = body:sub(1, 160),
                at = Storage.nowEpoch(),
            }
            table.insert(mailboxes[key], 1, item)
            if #mailboxes[key] > 25 then table.remove(mailboxes[key]) end
            Storage.saveTable(config.paths.serverMail, mailboxes)
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("mail_result", {
                message = "Sent to " .. recipient,
            }, { requestID = msg.requestID, success = true }))
            local onlineTarget = Sessions.findByUsername(sessions, recipient)
            if onlineTarget and onlineTarget.connected and onlineTarget.sessionID ~= session.sessionID then
                ops.sendToSession(onlineTarget, Protocol.makeEnvelope("mail_result", {
                    message = "New mail from " .. session.username,
                }, { success = true }))
            end
            return
        end

        if mtype == "mail_delete" then
            local key = session.username:lower()
            local inbox = mailboxes[key]
            local deleted = false
            if inbox and payload.id then
                for i = #inbox, 1, -1 do
                    if inbox[i].id == payload.id then
                        table.remove(inbox, i)
                        deleted = true
                        break
                    end
                end
                if deleted then
                    Storage.saveTable(config.paths.serverMail, mailboxes)
                end
            end
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("mail_result", {
                message = deleted and "Deleted" or "Not found",
            }, { requestID = msg.requestID, success = deleted }))
            return
        end

        if mtype == "chat_pubkey_set" then
            local pub = type(payload.pubKey) == "string" and payload.pubKey:lower() or ""
            if #pub ~= 64 or not pub:match("^[0-9a-f]+$") then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "bad_key", "Invalid public key"))
                return
            end
            local lower = session.username:lower()
            chatPubKeys[lower] = {
                pub = pub,
                updatedAt = Storage.nowEpoch(),
            }
            Storage.saveTable(config.paths.serverChatKeys, chatPubKeys)
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("action_result", {
                message = "Key registered",
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "chat_pubkey_request" then
            local target = type(payload.username) == "string" and payload.username:gsub("^%s+", ""):gsub("%s+$", "") or ""
            local tLower = target:lower()
            local rec = chatPubKeys[tLower]
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("chat_pubkey_response", {
                username = target,
                pubKey = (type(rec) == "table" and type(rec.pub) == "string" and #rec.pub == 64) and rec.pub or nil,
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "msg_group_key_get" then
            local gid = type(payload.threadID) == "string" and payload.threadID or ""
            local g = groups[gid]
            local lower = session.username:lower()
            if not g or not g.members or g.members[lower] == nil then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "forbidden", "Not a group member"))
                return
            end
            local wk = (type(g.wrappedKeys) == "table") and g.wrappedKeys[lower] or nil
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_group_key_data", {
                threadID = gid,
                wrappedKey = wk,
            }, { requestID = msg.requestID, success = (wk ~= nil) }))
            return
        end

        if mtype == "msg_group_key_set" then
            local gid = type(payload.threadID) == "string" and payload.threadID or ""
            local target = type(payload.username) == "string" and payload.username:gsub("^%s+", ""):gsub("%s+$", "") or ""
            local tLower = target:lower()
            local wk = payload.wrappedKey
            local g = groups[gid]
            local lower = session.username:lower()
            if not g or not g.members or g.members[lower] == nil or g.members[tLower] == nil then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "forbidden", "Not a group member"))
                return
            end
            if type(wk) ~= "table"
                or type(wk.fromPub) ~= "string" or #wk.fromPub ~= 64 or not wk.fromPub:match("^[0-9a-fA-F]+$")
                or type(wk.ct) ~= "string" or wk.ct:sub(1, 5) ~= "ENC1:" or #wk.ct > 400
            then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "bad_key", "Invalid wrapped key"))
                return
            end
            if type(g.wrappedKeys) ~= "table" then g.wrappedKeys = {} end
            g.wrappedKeys[tLower] = {
                from = session.username,
                fromPub = wk.fromPub:lower(),
                ct = wk.ct,
            }
            Storage.saveTable(config.paths.serverGroups, groups)
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("action_result", {
                message = "Key shared",
                threadID = gid,
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "msg_threads_request" then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_threads", {
                threads = ops.buildThreadsFor(session),
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "msg_history_request" then
            local tid = type(payload.threadID) == "string" and payload.threadID or "global"
            local lower = session.username:lower()
            if not ops.canAccessThread(tid, lower) then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "forbidden", "No access to chat"))
                return
            end
            local info = { id = tid, name = "Everyone", kind = "global" }
            if tid == "global" then
                info.memberCount = Sessions.countOnline(sessions)
            elseif groups[tid] then
                local g = groups[tid]
                local mNames = {}
                for _, disp in pairs(g.members or {}) do mNames[#mNames + 1] = disp end
                table.sort(mNames, function(x, y) return x:lower() < y:lower() end)
                info.kind = "group"
                info.name = g.name or "Group"
                info.members = mNames
                info.memberCount = #mNames
            else
                local a, b = tid:match("^dm:([a-z0-9_]+):([a-z0-9_]+)$")
                if a and b then
                    local key = a .. ":" .. b
                    local peerKey = (lower == a) and b or a
                    info.kind = "dm"
                    local dispName = (dms[key] and dms[key].users and dms[key].users[peerKey])
                    if not dispName or dispName == peerKey then
                        local s = Sessions.findByUsername(sessions, peerKey)
                        if s and s.username then
                            dispName = s.username
                        elseif phonePresence[peerKey] and phonePresence[peerKey].username then
                            dispName = phonePresence[peerKey].username
                        elseif accounts[peerKey] and accounts[peerKey].username then
                            dispName = accounts[peerKey].username
                        else
                            dispName = peerKey
                        end
                    end
                    info.name = dispName
                    info.peer = dispName
                    local pk = chatPubKeys[peerKey]
                    info.peerPub = (type(pk) == "table" and pk.pub) or nil
                end
            end
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_history", {
                thread = info,
                messages = ops.getThreadMessages(tid),
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "msg_send" then
            if adminState.muted[session.username:lower()] then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "muted", "You are muted by CaveCorp"))
                return
            end
            local tid = type(payload.threadID) == "string" and payload.threadID or "global"
            local text = type(payload.text) == "string" and payload.text:gsub("^%s+", ""):gsub("%s+$", "") or ""
            if text == "" then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "empty_message", "Message is empty"))
                return
            end
            local now = Storage.nowEpoch()
            if lastChatAt[session.sessionID] and (now - lastChatAt[session.sessionID]) < 400 then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "rate_limit", "Slow down a moment"))
                return
            end
            local lower = session.username:lower()

            -- Allow starting a new DM directly by sending to "dm:<target>" or passing payload.peer
            if payload.peer and type(payload.peer) == "string" then
                local peer = payload.peer:gsub("^%s+", ""):gsub("%s+$", "")
                if not Storage.isValidUsername(peer) then
                    ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "bad_user", "Invalid username"))
                    return
                end
                if peer:lower() == lower then
                    ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "self_dm", "Pick another player"))
                    return
                end
                tid = ops.dmThreadId(session.username, peer)
                local key = tid:sub(4)
                if not dms[key] then
                    dms[key] = { users = { [lower] = session.username, [peer:lower()] = peer }, messages = {} }
                end
            end

            if not ops.canAccessThread(tid, lower) then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "forbidden", "Not a member of this chat"))
                return
            end

            local isPlainDoodle = (text:sub(1, 7) == "DOODLE:" and #text == 103 and text:sub(8, 103):lower():match("^[0-9a-f]+$") ~= nil)
            local isPlainMusic = (text:sub(1, 6) == "MUSIC:" and #text <= 160)
            if text:sub(1, 5) ~= "ENC1:" and not isPlainDoodle and not isPlainMusic then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "encryption_required", "Update CaveOS to send encrypted messages"))
                return
            end
            if #text > 900 then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "too_long", "Message too large"))
                return
            end

            lastChatAt[session.sessionID] = now
            local entry = {
                id = Storage.randomId("m"),
                threadID = tid,
                sender = session.username,
                text = text,
                at = now,
            }

            local notifyPayload = {
                id = entry.id,
                threadID = entry.threadID,
                sender = entry.sender,
                text = entry.text,
                at = entry.at,
                threadKind = (tid == "global" and "global") or (groups[tid] and "group") or "dm",
                threadName = (tid == "global" and "Everyone") or (groups[tid] and (groups[tid].name or "Group")) or session.username,
            }
            local pushEnv = Protocol.makeEnvelope("msg_received", notifyPayload, { success = true })
            local sentComputers = {}

            local function deliverNotifyToUser(userLower)
                local ms = Sessions.findByUsername(sessions, userLower)
                if ms and ms.connected and ms.computerID then
                    ops.sendToSession(ms, pushEnv)
                    sentComputers[ms.computerID] = true
                end
                local pp = phonePresence[userLower]
                if pp and pp.computerID and (now - (pp.lastSeen or 0)) <= 90000 and not sentComputers[pp.computerID] then
                    ops.sendNet(pp.computerID, pushEnv)
                    sentComputers[pp.computerID] = true
                end
            end

            if tid == "global" then
                chatHistory[#chatHistory + 1] = entry
                if #chatHistory > 60 then table.remove(chatHistory, 1) end
                local sOk, sErr = Storage.saveTable(config.paths.serverChat, chatHistory)
                if not sOk then ops.pushLog("Chat save err: " .. tostring(sErr)) end
                local legacyEnv = Protocol.makeEnvelope("chat_message", entry, { success = true })
                for _, s in pairs(sessions.byId) do
                    if s.connected then
                        ops.sendToSession(s, pushEnv)
                        ops.sendToSession(s, legacyEnv)
                        if s.computerID then sentComputers[s.computerID] = true end
                    end
                end
                for _, pp in pairs(phonePresence) do
                    if pp.computerID and (now - (pp.lastSeen or 0)) <= 90000 and not sentComputers[pp.computerID] then
                        ops.sendNet(pp.computerID, pushEnv)
                        sentComputers[pp.computerID] = true
                    end
                end
            elseif groups[tid] then
                local g = groups[tid]
                if not g.messages then g.messages = {} end
                g.messages[#g.messages + 1] = entry
                if #g.messages > 60 then table.remove(g.messages, 1) end
                local sOk, sErr = Storage.saveTable(config.paths.serverGroups, groups)
                if not sOk then ops.pushLog("Group save err: " .. tostring(sErr)) end
                for memberKey in pairs(g.members) do
                    deliverNotifyToUser(memberKey)
                end
            else
                local a, b = tid:match("^dm:([a-z0-9_]+):([a-z0-9_]+)$")
                local key = a .. ":" .. b
                if not dms[key] then
                    dms[key] = { users = { [a] = a, [b] = b }, messages = {} }
                end
                if not dms[key].users then dms[key].users = {} end
                dms[key].users[lower] = session.username
                if not dms[key].messages then dms[key].messages = {} end
                dms[key].messages[#dms[key].messages + 1] = entry
                if #dms[key].messages > 60 then table.remove(dms[key].messages, 1) end
                local sOk, sErr = Storage.saveTable(config.paths.serverDms, dms)
                if not sOk then ops.pushLog("DM save err: " .. tostring(sErr)) end
                deliverNotifyToUser(a)
                if b ~= a then deliverNotifyToUser(b) end
            end

            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("action_result", {
                message = "Sent",
                threadID = tid,
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "msg_create_group" then
            local name = type(payload.name) == "string" and payload.name:gsub("^%s+", ""):gsub("%s+$", "") or ""
            if #name < 1 then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_group_result", {
                    message = "Group name required",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            name = name:sub(1, 18)
            local gid = Storage.randomId("grp")
            local members = { [session.username:lower()] = session.username }
            local added = 0
            if type(payload.members) == "table" then
                for i = 1, math.min(#payload.members, 20) do
                    local rawName = payload.members[i]
                    if type(rawName) == "string" then
                        local clean = rawName:gsub("^%s+", ""):gsub("%s+$", "")
                        if Storage.isValidUsername(clean) and not members[clean:lower()] then
                            members[clean:lower()] = clean
                            added = added + 1
                        end
                    end
                end
            end
            local wrappedKeys = {}
            if type(payload.wrappedKeys) == "table" then
                for mk, wk in pairs(payload.wrappedKeys) do
                    local mkL = tostring(mk):lower()
                    if members[mkL] ~= nil and type(wk) == "table"
                        and type(wk.fromPub) == "string" and #wk.fromPub == 64 and wk.fromPub:match("^[0-9a-fA-F]+$")
                        and type(wk.ct) == "string" and wk.ct:sub(1, 5) == "ENC1:" and #wk.ct <= 400
                    then
                        wrappedKeys[mkL] = {
                            from = session.username,
                            fromPub = wk.fromPub:lower(),
                            ct = wk.ct,
                        }
                    end
                end
            end
            groups[gid] = {
                id = gid,
                name = name,
                members = members,
                wrappedKeys = wrappedKeys,
                messages = {},
                createdBy = session.username,
                createdAt = Storage.nowEpoch(),
            }
            Storage.saveTable(config.paths.serverGroups, groups)
            ops.pushLog("Encrypted group created")
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_group_result", {
                message = "Group created",
                threadID = gid,
                threads = ops.buildThreadsFor(session),
            }, { requestID = msg.requestID, success = true }))
            -- Notify added online members
            for mk in pairs(members) do
                if mk ~= session.username:lower() then
                    local ms = Sessions.findByUsername(sessions, mk)
                    if ms and ms.connected then
                        ops.sendToSession(ms, Protocol.makeEnvelope("msg_threads", { threads = ops.buildThreadsFor(ms) }, { success = true }))
                    end
                end
            end
            return
        end

        if mtype == "msg_group_add" then
            local gid = payload.threadID
            local g = gid and groups[gid]
            local lower = session.username:lower()
            if not g or not g.members or g.members[lower] == nil then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_group_result", {
                    message = "Group not found",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local newUser = type(payload.username) == "string" and payload.username:gsub("^%s+", ""):gsub("%s+$", "") or ""
            if not Storage.isValidUsername(newUser) then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_group_result", {
                    message = "Invalid username",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            g.members[newUser:lower()] = newUser
            Storage.saveTable(config.paths.serverGroups, groups)
            local ms = Sessions.findByUsername(sessions, newUser)
            if ms and ms.connected then
                ops.sendToSession(ms, Protocol.makeEnvelope("msg_threads", { threads = ops.buildThreadsFor(ms) }, { success = true }))
            end
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_group_result", {
                message = "Added " .. newUser,
                threadID = gid,
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "msg_group_leave" then
            local gid = payload.threadID
            local g = gid and groups[gid]
            local lower = session.username:lower()
            if g and g.members and g.members[lower] ~= nil then
                g.members[lower] = nil
                local remaining = 0
                for _ in pairs(g.members) do remaining = remaining + 1 end
                if remaining == 0 then groups[gid] = nil end
                Storage.saveTable(config.paths.serverGroups, groups)
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_group_result", {
                    message = "Left group",
                    threads = ops.buildThreadsFor(session),
                }, { requestID = msg.requestID, success = true }))
            else
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_group_result", {
                    message = "Group not found",
                }, { requestID = msg.requestID, success = false }))
            end
            return
        end

        -- (gps_update is handled above for both session & authenticated background tracking)

        if mtype == "gps_list_request" then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("gps_list", {
                locations = ops.buildGpsList(),
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "directory_request" then
            local online = {}
            for _, s in pairs(sessions.byId) do
                if s.connected then
                    online[#online + 1] = {
                        username = s.username,
                        status = s.status,
                        role = ops.getRole(s.username),
                    }
                end
            end
            table.sort(online, function(a, b) return a.username:lower() < b.username:lower() end)

            local leaders = {}
            for _, stats in pairs(playerStats) do
                if type(stats) == "table" and stats.username then
                    leaders[#leaders + 1] = {
                        username = stats.username,
                        role = ops.getRole(stats.username),
                        wins = stats.wins or 0,
                        losses = stats.losses or 0,
                        draws = stats.draws or 0,
                        gamesPlayed = stats.gamesPlayed or 0,
                    }
                end
            end
            table.sort(leaders, function(a, b)
                if (a.wins or 0) ~= (b.wins or 0) then return (a.wins or 0) > (b.wins or 0) end
                return a.username:lower() < b.username:lower()
            end)
            while #leaders > 15 do table.remove(leaders) end

            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("directory_snapshot", {
                online = online,
                leaders = leaders,
            }, { requestID = msg.requestID, success = true }))
            return
        end

        local function ensureWordlePlayer(username)
            local lower = tostring(username or ""):lower()
            local p = wordleData.players[lower]
            if type(p) ~= "table" then
                p = {
                    username = username,
                    stats = {
                        dailyPlayed = 0,
                        dailyWins = 0,
                        dailyStreak = 0,
                        dailyBest = 0,
                        lastDailyWinKey = 0,
                        infPlayed = 0,
                        infWins = 0,
                        infStreak = 0,
                        infBest = 0,
                    },
                    daily = nil,
                    infinite = nil,
                }
                wordleData.players[lower] = p
            end
            p.username = username
            if type(p.stats) ~= "table" then
                p.stats = {
                    dailyPlayed = 0, dailyWins = 0, dailyStreak = 0, dailyBest = 0, lastDailyWinKey = 0,
                    infPlayed = 0, infWins = 0, infStreak = 0, infBest = 0,
                }
            end
            local dayKey = Wordle.getDayKey()
            if type(p.daily) ~= "table" or p.daily.dayKey ~= dayKey then
                p.daily = {
                    dayKey = dayKey,
                    secret = Wordle.pickDailyWord(dayKey),
                    guesses = {},
                    status = "playing",
                }
                Storage.saveTable(config.paths.serverWordle, wordleData)
            end
            if type(p.infinite) ~= "table" or type(p.infinite.secret) ~= "string" then
                p.infinite = {
                    round = 1,
                    secret = Wordle.pickInfiniteWord(nil, #Wordle.WORDS),
                    guesses = {},
                    status = "playing",
                }
                Storage.saveTable(config.paths.serverWordle, wordleData)
            end
            return p, dayKey
        end

        local function buildWordlePayload(username, reqMode)
            local mode = (reqMode == "infinite") and "infinite" or "daily"
            local p, dayKey = ensureWordlePlayer(username)
            local cur = (mode == "daily") and p.daily or p.infinite

            local dailyLeaders = {}
            local dayBoard = wordleData.dailyBoards[tostring(dayKey)]
            if type(dayBoard) == "table" then
                for _, row in pairs(dayBoard) do
                    if type(row) == "table" and row.username then
                        dailyLeaders[#dailyLeaders + 1] = {
                            username = row.username,
                            tries = row.tries or 6,
                            won = row.won == true,
                            updatedAt = row.updatedAt or 0,
                        }
                    end
                end
            end
            table.sort(dailyLeaders, function(a, b)
                if a.won ~= b.won then return a.won end
                if a.tries ~= b.tries then return a.tries < b.tries end
                return (a.updatedAt or 0) < (b.updatedAt or 0)
            end)
            while #dailyLeaders > 10 do table.remove(dailyLeaders) end

            local infLeaders = {}
            for _, pl in pairs(wordleData.players) do
                if type(pl) == "table" and pl.username and type(pl.stats) == "table" then
                    if (pl.stats.infWins or 0) > 0 or (pl.stats.infBest or 0) > 0 then
                        infLeaders[#infLeaders + 1] = {
                            username = pl.username,
                            bestStreak = pl.stats.infBest or 0,
                            curStreak = pl.stats.infStreak or 0,
                            wins = pl.stats.infWins or 0,
                        }
                    end
                end
            end
            table.sort(infLeaders, function(a, b)
                if a.bestStreak ~= b.bestStreak then return a.bestStreak > b.bestStreak end
                if a.wins ~= b.wins then return a.wins > b.wins end
                return a.username:lower() < b.username:lower()
            end)
            while #infLeaders > 10 do table.remove(infLeaders) end

            local outGuesses = {}
            for i = 1, #(cur.guesses or {}) do
                local g = cur.guesses[i]
                outGuesses[i] = { word = g.word, eval = g.eval }
            end

            return {
                mode = mode,
                dayKey = dayKey,
                dateLabel = Wordle.formatDate(),
                roundNumber = (mode == "infinite") and (cur.round or 1) or 1,
                guesses = outGuesses,
                status = cur.status or "playing",
                answer = (cur.status == "won" or cur.status == "lost") and cur.secret or nil,
                stats = {
                    dailyPlayed = p.stats.dailyPlayed or 0,
                    dailyWins = p.stats.dailyWins or 0,
                    dailyStreak = p.stats.dailyStreak or 0,
                    dailyBest = p.stats.dailyBest or 0,
                    infPlayed = p.stats.infPlayed or 0,
                    infWins = p.stats.infWins or 0,
                    infStreak = p.stats.infStreak or 0,
                    infBest = p.stats.infBest or 0,
                },
                dailyLeaders = dailyLeaders,
                infLeaders = infLeaders,
            }
        end

        if mtype == "wordle_state_request" then
            local mode = (payload.mode == "infinite") and "infinite" or "daily"
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("wordle_state", buildWordlePayload(session.username, mode), {
                requestID = msg.requestID,
                success = true,
            }))
            return
        end

        if mtype == "wordle_guess" then
            local mode = (payload.mode == "infinite") and "infinite" or "daily"
            local p, dayKey = ensureWordlePlayer(session.username)
            local cur = (mode == "daily") and p.daily or p.infinite
            if cur.status ~= "playing" then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("wordle_state", buildWordlePayload(session.username, mode), {
                    requestID = msg.requestID,
                    success = true,
                }))
                return
            end
            local okWord, cleanOrErr = Wordle.isValidGuess(payload.guess)
            if not okWord then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "invalid_word", cleanOrErr))
                return
            end
            local word = cleanOrErr
            local eval = Wordle.evaluate(word, cur.secret)
            cur.guesses[#cur.guesses + 1] = { word = word, eval = eval }

            if word == cur.secret then
                cur.status = "won"
                if mode == "daily" then
                    p.stats.dailyPlayed = (p.stats.dailyPlayed or 0) + 1
                    p.stats.dailyWins = (p.stats.dailyWins or 0) + 1
                    if p.stats.lastDailyWinKey == (dayKey - 1) then
                        p.stats.dailyStreak = (p.stats.dailyStreak or 0) + 1
                    elseif p.stats.lastDailyWinKey ~= dayKey then
                        p.stats.dailyStreak = 1
                    end
                    p.stats.lastDailyWinKey = dayKey
                    if p.stats.dailyStreak > (p.stats.dailyBest or 0) then
                        p.stats.dailyBest = p.stats.dailyStreak
                    end
                    local dk = tostring(dayKey)
                    if type(wordleData.dailyBoards[dk]) ~= "table" then
                        wordleData.dailyBoards[dk] = {}
                    end
                    wordleData.dailyBoards[dk][session.username:lower()] = {
                        username = session.username,
                        tries = #cur.guesses,
                        won = true,
                        updatedAt = Storage.nowEpoch(),
                    }
                    ops.pushLog(session.username .. " solved Daily Wordle in " .. tostring(#cur.guesses) .. "/6")
                else
                    p.stats.infPlayed = (p.stats.infPlayed or 0) + 1
                    p.stats.infWins = (p.stats.infWins or 0) + 1
                    p.stats.infStreak = (p.stats.infStreak or 0) + 1
                    if p.stats.infStreak > (p.stats.infBest or 0) then
                        p.stats.infBest = p.stats.infStreak
                    end
                end
            elseif #cur.guesses >= 6 then
                cur.status = "lost"
                if mode == "daily" then
                    p.stats.dailyPlayed = (p.stats.dailyPlayed or 0) + 1
                    p.stats.dailyStreak = 0
                    local dk = tostring(dayKey)
                    if type(wordleData.dailyBoards[dk]) ~= "table" then
                        wordleData.dailyBoards[dk] = {}
                    end
                    wordleData.dailyBoards[dk][session.username:lower()] = {
                        username = session.username,
                        tries = 7,
                        won = false,
                        updatedAt = Storage.nowEpoch(),
                    }
                else
                    p.stats.infPlayed = (p.stats.infPlayed or 0) + 1
                    p.stats.infStreak = 0
                end
            end

            Storage.saveTable(config.paths.serverWordle, wordleData)
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("wordle_state", buildWordlePayload(session.username, mode), {
                requestID = msg.requestID,
                success = true,
            }))
            return
        end

        if mtype == "wordle_next" then
            local p = ensureWordlePlayer(session.username)
            local prev = p.infinite
            if prev and prev.status == "playing" and #(prev.guesses or {}) > 0 then
                p.stats.infPlayed = (p.stats.infPlayed or 0) + 1
                p.stats.infStreak = 0
            end
            local nextRound = ((prev and prev.round) or 0) + 1
            p.infinite = {
                round = nextRound,
                secret = Wordle.pickInfiniteWord(prev and prev.secret, nextRound),
                guesses = {},
                status = "playing",
            }
            Storage.saveTable(config.paths.serverWordle, wordleData)
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("wordle_state", buildWordlePayload(session.username, "infinite"), {
                requestID = msg.requestID,
                success = true,
            }))
            return
        end

        -- CaveCorp Admin Console & Owner Remote Access
        if mtype == "admin_status_request" then
            if not ops.isAdminSession(session) then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("admin_status", {
                    authorized = false,
                    role = ops.getRole(session.username),
                    ownerUsername = adminState.ownerUsername,
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local st = ops.buildAdminStatus(session)
            st.authorized = true
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("admin_status", st, {
                requestID = msg.requestID,
                success = true,
            }))
            return
        end

        if mtype == "admin_players_request" then
            if not ops.isAdminSession(session) then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "forbidden", "Admin/Owner only"))
                return
            end
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("admin_players", {
                players = ops.buildAdminPlayers(),
                ownerUsername = adminState.ownerUsername,
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "admin_chat_threads_request" then
            if not ops.isAdminSession(session) then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "forbidden", "Admin/Owner only"))
                return
            end
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("admin_chat_threads", {
                threads = ops.buildAllThreadsForAdmin(),
                encrypted = true,
                relayedMsgCount = ops.countRelayedMessages(),
                chatKeyCount = ops.countChatKeys(),
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "admin_chat_history_request" then
            if not ops.isAdminSession(session) then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "forbidden", "Admin/Owner only"))
                return
            end
            local tid = type(payload.threadID) == "string" and payload.threadID or "global"
            local tName = "Encrypted"
            for _, t in ipairs(ops.buildAllThreadsForAdmin()) do
                if t.id == tid then tName = t.name; break end
            end
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("admin_chat_history", {
                threadID = tid,
                threadName = tName,
                encrypted = true,
                messages = ops.getEncryptedThreadMessages(tid),
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "admin_action" then
            if not ops.isAdminSession(session) then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("admin_result", {
                    message = "Admin/Owner access required",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local actOk, actMsg = ops.performAdminAction(session.username, ops.isOwnerSession(session), tostring(payload.action or ""), payload)
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("admin_result", {
                action = payload.action,
                message = actMsg,
                status = ops.buildAdminStatus(session),
            }, { requestID = msg.requestID, success = actOk }))
            ops.renderConsole()
            return
        end

        -- Password-Locked Experimental Mode (CaveCoins ONLY right now)
        if mtype == "exp_status_request" then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("exp_status", {
                expEnabled = adminState.expEnabled,
                expHasPassword = (adminState.expPasswordHash ~= nil and adminState.expPasswordSalt ~= nil),
                sessionUnlocked = (session.expUnlocked == true),
                features = { "cavecoins", "pebblecoins" },
                role = ops.getRole(session.username),
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "exp_unlock_request" then
            local nowMs = Storage.nowEpoch()
            local eKey = tostring(senderID)
            local eFail = expFailures[eKey]
            if eFail and eFail.lockedUntil and nowMs < eFail.lockedUntil then
                local waitSec = math.ceil((eFail.lockedUntil - nowMs) / 1000)
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("exp_unlock_result", {
                    unlocked = false,
                    message = "Too many tries. Wait " .. tostring(waitSec) .. "s",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local okPw, pwErr = ops.verifyExpPasswordToken(payload.passwordToken)
            if okPw then
                expFailures[eKey] = nil
                session.expUnlocked = true
                ops.pushLog("Exp unlocked by " .. session.username)
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("exp_unlock_result", {
                    unlocked = true,
                    message = "Experimental mode unlocked",
                }, { requestID = msg.requestID, success = true }))
            else
                local cnt = (eFail and eFail.count or 0) + 1
                expFailures[eKey] = (cnt >= 5) and { count = 0, lockedUntil = nowMs + 15000 } or { count = cnt, lockedUntil = nil }
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("exp_unlock_result", {
                    unlocked = false,
                    message = pwErr or "Wrong password",
                }, { requestID = msg.requestID, success = false }))
            end
            return
        end

        if mtype == "coins_state_request" then
            if not ops.canAccessCoins(session) then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("coins_result", {
                    message = "Experimental mode locked",
                    locked = true,
                }, { requestID = msg.requestID, success = false }))
                return
            end
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("coins_state", ops.buildCoinsState(session, senderID), {
                requestID = msg.requestID,
                success = true,
            }))
            return
        end

        if mtype == "coins_claim_daily" then
            if not ops.canAccessCoins(session) then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("coins_result", {
                    message = "Experimental mode locked",
                    locked = true,
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local lower = session.username:lower()
            local day = ops.currentDayKey()
            if coinsState.lastDaily[lower] == day then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("coins_result", {
                    message = "Daily already claimed today",
                    state = ops.buildCoinsState(session, senderID),
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local reward = (config.admin and config.admin.dailyCoinReward) or 25
            local cur = ops.ensureCoinWallet(session.username, senderID)
            coinsState.balances[lower] = cur + reward
            coinsState.lastDaily[lower] = day
            coinsState.totalMinted = (coinsState.totalMinted or 0) + reward
            ops.pushCoinTx("Daily", session.username, reward, "Check-in")
            ops.saveCoins()
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("coins_result", {
                message = "Claimed +C$" .. reward .. "!",
                state = ops.buildCoinsState(session, senderID),
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "coins_send" then
            if not ops.canAccessCoins(session) then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("coins_result", {
                    message = "Experimental mode locked",
                    locked = true,
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local toName = type(payload.to) == "string" and payload.to:gsub("^%s+", ""):gsub("%s+$", "") or ""
            local maxTx = (config.admin and config.admin.maxCoinTx) or 1000000
            local amt = Storage.safeInt(payload.amount, 1, maxTx)
            if not Storage.isValidUsername(toName) then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("coins_result", { message = "Invalid recipient" }, { requestID = msg.requestID, success = false }))
                return
            end
            if toName:lower() == session.username:lower() then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("coins_result", { message = "Pick another player" }, { requestID = msg.requestID, success = false }))
                return
            end
            if not amt then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("coins_result", { message = "Invalid amount" }, { requestID = msg.requestID, success = false }))
                return
            end
            local fromLower = session.username:lower()
            local toLower = toName:lower()
            if not accounts[toLower] and not Sessions.findByUsername(sessions, toName) then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("coins_result", { message = "Player account not found" }, { requestID = msg.requestID, success = false }))
                return
            end
            local fromBal = ops.ensureCoinWallet(session.username, senderID)
            if fromBal < amt then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("coins_result", { message = "Not enough CaveCoins" }, { requestID = msg.requestID, success = false }))
                return
            end
            local toBal = ops.ensureCoinWallet(toName)
            coinsState.balances[fromLower] = fromBal - amt
            coinsState.balances[toLower] = toBal + amt
            ops.pushCoinTx(session.username, toName, amt, tostring(payload.note or "Transfer"):sub(1, 20))
            ops.saveCoins()
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("coins_result", {
                message = "Sent C$" .. amt .. " to " .. toName,
                state = ops.buildCoinsState(session, senderID),
            }, { requestID = msg.requestID, success = true }))
            return
        end

        -- Market & Jobs Board (WTB / WTS / SVC / JOB -- strictly listings & DMs, zero inventory access)
        if mtype == "market_list_request" then
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("market_list", {
                listings = ops.buildMarketList(payload.category),
                filter = payload.category or "ALL",
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "market_post" then
            if adminState.muted[session.username:lower()] then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("market_result", { message = "You are muted" }, { requestID = msg.requestID, success = false }))
                return
            end
            local cat = tostring(payload.category or "WTS"):upper()
            if cat ~= "WTB" and cat ~= "WTS" and cat ~= "SVC" and cat ~= "JOB" then
                cat = "WTS"
            end
            local maxT = (config.market and config.market.maxTitleLen) or 28
            local maxD = (config.market and config.market.maxDescLen) or 80
            local maxP = (config.market and config.market.maxPriceLen) or 20
            local maxL = (config.market and config.market.maxListings) or 80
            local title = tostring(payload.title or ""):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, maxT)
            local desc = tostring(payload.desc or ""):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, maxD)
            local price = tostring(payload.price or "Offer"):gsub("^%s+", ""):gsub("%s+$", ""):sub(1, maxP)
            local coinPrice = Storage.safeInt(payload.coinPrice, 0, 10000000) or 0
            if title == "" then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("market_result", { message = "Title required" }, { requestID = msg.requestID, success = false }))
                return
            end
            local entry = {
                id = "mk_" .. tostring(marketState.nextId),
                category = cat,
                title = title,
                desc = desc,
                price = (price ~= "" and price) or "Offer",
                coinPrice = coinPrice,
                author = session.username,
                status = "open",
                claimedBy = nil,
                createdAt = Storage.nowEpoch(),
            }
            marketState.nextId = marketState.nextId + 1
            marketState.listings[#marketState.listings + 1] = entry
            while #marketState.listings > maxL do
                table.remove(marketState.listings, 1)
            end
            ops.saveMarket()
            ops.pushLog("Market [" .. cat .. "] " .. session.username .. ": " .. title)
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("market_result", {
                message = "Posted #" .. entry.id:sub(4),
                listing = entry,
                listings = ops.buildMarketList("ALL"),
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "market_claim" then
            local lid = tostring(payload.id or "")
            local item = ops.findMarketListing(lid)
            if not item or item.status == "closed" then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("market_result", { message = "Listing not found" }, { requestID = msg.requestID, success = false }))
                return
            end
            if item.author:lower() == session.username:lower() then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("market_result", { message = "That is your listing" }, { requestID = msg.requestID, success = false }))
                return
            end
            if item.status == "claimed" then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("market_result", { message = "Claimed by " .. tostring(item.claimedBy) }, { requestID = msg.requestID, success = false }))
                return
            end
            item.status = "claimed"
            item.claimedBy = session.username
            ops.saveMarket()
            -- Notify poster via live banner if online
            local aLower = item.author:lower()
            local notice = Protocol.makeEnvelope("msg_received", {
                id = Storage.randomId("mk"),
                threadID = ops.dmThreadId(session.username, item.author),
                threadKind = "dm",
                threadName = session.username,
                sender = session.username,
                text = "[Market] Claimed: " .. item.title,
                at = Storage.nowEpoch(),
            }, { success = true })
            local aSess = Sessions.findByUsername(sessions, aLower)
            if aSess and aSess.connected then ops.sendToSession(aSess, notice) end
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("market_result", {
                message = "Claimed! DM " .. item.author,
                listing = item,
                listings = ops.buildMarketList("ALL"),
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "market_close" then
            local lid = tostring(payload.id or "")
            local item = ops.findMarketListing(lid)
            if not item then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("market_result", { message = "Listing not found" }, { requestID = msg.requestID, success = false }))
                return
            end
            local isOwnerOrStaff = (item.author:lower() == session.username:lower()) or ops.isAdminSession(session)
            if not isOwnerOrStaff then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("market_result", { message = "Only poster/admin" }, { requestID = msg.requestID, success = false }))
                return
            end
            item.status = "closed"
            ops.saveMarket()
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("market_result", {
                message = "Listing closed",
                listings = ops.buildMarketList("ALL"),
            }, { requestID = msg.requestID, success = true }))
            return
        end

        -- Server-Authoritative Gambling (CaveCoins when Experimental Mode is unlocked)
        if mtype == "casino_bet_request" then
            if not ops.canAccessCoins(session) then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("casino_bet_result", {
                    locked = true,
                    tableSide = payload.tableSide,
                    message = "Coins locked (use Chips)",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local minBet = (config.casino and config.casino.minBet) or 1
            local maxBet = (config.casino and config.casino.maxBet) or 100000
            local game = tostring(payload.game or "coinflip")
            local bet = Storage.safeInt(payload.bet, minBet, maxBet) or 0
            local rStakeErr = nil
            if game == "roulette" then
                bet, rStakeErr = CasinoTables.computeRouletteStake(payload, minBet, maxBet)
            end
            if rStakeErr or bet < minBet or bet > maxBet then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("casino_bet_result", {
                    tableSide = payload.tableSide,
                    message = rStakeErr or ("Bet C$" .. minBet .. "..C$" .. maxBet),
                    balance = ops.ensureCoinWallet(session.username, senderID),
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local lower = session.username:lower()
            local bal = ops.ensureCoinWallet(session.username, senderID)
            if bal < bet then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("casino_bet_result", {
                    tableSide = payload.tableSide,
                    message = "Not enough C$",
                    balance = bal,
                }, { requestID = msg.requestID, success = false }))
                return
            end

            local winMult = 0
            local payout = 0
            local detail = {}
            local msgText = "No luck!"

            if game == "coinflip" then
                local pick = tostring(payload.pick or "heads"):lower()
                local landed = (math.random(1, 2) == 1) and "heads" or "tails"
                detail.landed = landed
                detail.pick = pick
                if landed == pick then
                    winMult = 2
                    msgText = landed:upper() .. "! Won C$" .. (bet * 2)
                else
                    msgText = landed:upper() .. "! Lost C$" .. bet
                end
                payout = math.floor(bet * winMult)
            elseif game == "dice" then
                local mode = tostring(payload.mode or "high"):lower()
                local roll = math.random(1, 8)
                detail.roll = roll
                detail.mode = mode
                if mode == "low" and roll <= 4 then
                    winMult = 2
                    msgText = "Rolled " .. roll .. " (LOW) +C$" .. bet
                elseif mode == "high" and roll >= 5 then
                    winMult = 2
                    msgText = "Rolled " .. roll .. " (HIGH) +C$" .. bet
                elseif mode == "exact" and Storage.safeInt(payload.pick, 1, 8) == roll then
                    winMult = 5
                    msgText = "EXACT " .. roll .. "! Won C$" .. (bet * 5)
                else
                    msgText = "Rolled " .. roll .. "! Lost C$" .. bet
                end
                payout = math.floor(bet * winMult)
            elseif game == "slots" then
                local reel = {
                    "7", "D",
                    "G", "G", "C", "C",
                    "B", "B", "B", "L", "L", "L", "A", "A", "A",
                    "K", "K", "K", "K", "M", "M", "M", "M", "P", "P", "P", "P",
                }
                local r1 = reel[math.random(1, #reel)]
                local r2 = reel[math.random(1, #reel)]
                local r3 = reel[math.random(1, #reel)]
                detail.reels = { r1, r2, r3 }
                if r1 == "7" and r2 == "7" and r3 == "7" then
                    winMult = 15
                    msgText = "JACKPOT 777! +C$" .. (bet * 14)
                elseif r1 == "D" and r2 == "D" and r3 == "D" then
                    winMult = 10
                    msgText = "DIAMONDS! +C$" .. (bet * 9)
                elseif r1 == r2 and r2 == r3 then
                    winMult = 6
                    msgText = "TRIPLE " .. r1 .. "! +C$" .. (bet * 5)
                elseif r1 == r2 or r2 == r3 or r1 == r3 then
                    winMult = 2
                    msgText = "PAIR! +C$" .. bet
                else
                    msgText = r1 .. " " .. r2 .. " " .. r3 .. " - No match"
                end
                payout = math.floor(bet * winMult)
            elseif game == "roulette" then
                payout, detail, msgText = CasinoTables.spinRoulette(payload)
            elseif game == "craps" then
                payout, detail, msgText = CasinoTables.playCraps(bet, payload)
            elseif game == "chuck" then
                payout, detail, msgText = CasinoTables.playChuck(bet, payload)
            else
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("casino_bet_result", {
                    tableSide = payload.tableSide,
                    message = "Unknown casino game",
                    balance = bal,
                }, { requestID = msg.requestID, success = false }))
                return
            end

            local delta = payout - bet
            coinsState.balances[lower] = bal + delta
            if delta > 0 then
                coinsState.totalMinted = (coinsState.totalMinted or 0) + delta
                ops.pushCoinTx("Casino", session.username, delta, game)
            elseif delta < 0 then
                ops.pushCoinTx(session.username, "Casino", -delta, game)
            end
            ops.saveCoins()
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("casino_bet_result", {
                game = game,
                tableSide = payload.tableSide,
                bet = bet,
                payout = payout,
                delta = delta,
                won = (delta > 0),
                detail = detail,
                balance = coinsState.balances[lower],
                message = msgText,
            }, { requestID = msg.requestID, success = true }))
            if delGrant then
                CasinoTables.syncWalletPush(casinoTablesState, delGrant, ops, delta, msgText)
            end
            return
        end

        -- Server-Authoritative Blackjack (CaveCoins when Experimental Mode is unlocked)
        if mtype == "blackjack_action" then
            if not ops.canAccessCoins(session) then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("blackjack_state", {
                    locked = true,
                    message = "Coins locked (use Chips)",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local lower = session.username:lower()
            local act = tostring(payload.action or "status"):lower()
            local hand = session.bjHand

            local function finishBj(outcome, mult, msgTxt)
                hand.active = false
                hand.outcome = outcome
                hand.message = msgTxt
                local payout = math.floor(hand.bet * mult)
                hand.payout = payout
                hand.delta = payout - hand.bet
                if payout > 0 then
                    coinsState.balances[lower] = ops.ensureCoinWallet(session.username) + payout
                    if hand.delta > 0 then
                        coinsState.totalMinted = (coinsState.totalMinted or 0) + hand.delta
                        ops.pushCoinTx("Casino", session.username, hand.delta, "blackjack")
                    end
                    ops.saveCoins()
                else
                    ops.pushCoinTx(session.username, "Casino", hand.bet, "blackjack")
                    ops.saveCoins()
                end
            end

            if act == "deal" then
                if hand and hand.active then
                    local st = ops.bjPublicState(hand, true)
                    st.balance = ops.ensureCoinWallet(session.username, senderID)
                    st.tableSide = payload.tableSide
                    st.message = "Finish your active hand first"
                    ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("blackjack_state", st, { requestID = msg.requestID, success = false }))
                    return
                end
                local minBet = (config.casino and config.casino.minBet) or 1
                local maxBet = (config.casino and config.casino.maxBet) or 100000
                local bet = (payload.bet == nil) and minBet or (Storage.safeInt(payload.bet, minBet, maxBet) or -1)
                if bet < minBet or bet > maxBet then
                    ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("blackjack_state", {
                        message = "Bet C$" .. minBet .. "..C$" .. maxBet,
                        balance = ops.ensureCoinWallet(session.username, senderID),
                    }, { requestID = msg.requestID, success = false }))
                    return
                end
                local bal = ops.ensureCoinWallet(session.username, senderID)
                if bal < bet then
                    ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("blackjack_state", {
                        message = "Not enough C$",
                        balance = bal,
                    }, { requestID = msg.requestID, success = false }))
                    return
                end
                coinsState.balances[lower] = bal - bet
                ops.saveCoins()
                local deck = ops.bjMakeDeck()
                hand = {
                    active = true,
                    bet = bet,
                    doubled = false,
                    deck = deck,
                    player = { table.remove(deck), table.remove(deck) },
                    dealer = { table.remove(deck), table.remove(deck) },
                    outcome = nil,
                    message = "Your turn",
                }
                session.bjHand = hand
                local pv = ops.bjValue(hand.player)
                local dv = ops.bjValue(hand.dealer)
                if pv == 21 and dv == 21 then
                    finishBj("push", 1, "Push! Both Blackjack")
                elseif pv == 21 then
                    finishBj("blackjack", 2.5, "BLACKJACK! 3:2 Win")
                elseif dv == 21 then
                    finishBj("lose", 0, "Dealer Blackjack!")
                end
                local st = ops.bjPublicState(hand, hand.active)
                st.balance = ops.ensureCoinWallet(session.username)
                st.tableSide = payload.tableSide
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("blackjack_state", st, { requestID = msg.requestID, success = true }))
                if delGrant then
                    delGrant.bjHand = session.bjHand
                    CasinoTables.syncWalletPush(casinoTablesState, delGrant, ops, hand and hand.delta or nil, hand and hand.message or nil)
                end
                return
            elseif act == "hit" and hand and hand.active then
                hand.player[#hand.player + 1] = table.remove(hand.deck)
                if ops.bjValue(hand.player) > 21 then
                    finishBj("bust", 0, "Bust! Over 21")
                elseif ops.bjValue(hand.player) == 21 then
                    while ops.bjValue(hand.dealer) < 17 do
                        hand.dealer[#hand.dealer + 1] = table.remove(hand.deck)
                    end
                    local dv = ops.bjValue(hand.dealer)
                    if dv > 21 or dv < 21 then finishBj("win", 2, "21! You Win!")
                    else finishBj("push", 1, "Push at 21!") end
                end
            elseif act == "double" and hand and hand.active and #hand.player == 2 and not hand.doubled then
                local bal = ops.ensureCoinWallet(session.username)
                if bal < hand.bet then
                    local st = ops.bjPublicState(hand, true)
                    st.balance = bal
                    st.tableSide = payload.tableSide
                    st.message = "Need C$" .. hand.bet .. " to double"
                    ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("blackjack_state", st, { requestID = msg.requestID, success = false }))
                    return
                end
                coinsState.balances[lower] = bal - hand.bet
                hand.bet = hand.bet * 2
                hand.doubled = true
                ops.saveCoins()
                hand.player[#hand.player + 1] = table.remove(hand.deck)
                if ops.bjValue(hand.player) > 21 then
                    finishBj("bust", 0, "Bust on Double!")
                else
                    while ops.bjValue(hand.dealer) < 17 do
                        hand.dealer[#hand.dealer + 1] = table.remove(hand.deck)
                    end
                    local pv = ops.bjValue(hand.player)
                    local dv = ops.bjValue(hand.dealer)
                    if dv > 21 then finishBj("win", 2, "Dealer bust! Win!")
                    elseif pv > dv then finishBj("win", 2, "You beat " .. dv .. "!")
                    elseif pv < dv then finishBj("lose", 0, "Dealer " .. dv .. " wins")
                    else finishBj("push", 1, "Push!") end
                end
            elseif act == "stand" and hand and hand.active then
                while ops.bjValue(hand.dealer) < 17 do
                    hand.dealer[#hand.dealer + 1] = table.remove(hand.deck)
                end
                local pv = ops.bjValue(hand.player)
                local dv = ops.bjValue(hand.dealer)
                if dv > 21 then finishBj("win", 2, "Dealer bust! Win!")
                elseif pv > dv then finishBj("win", 2, "You beat " .. dv .. "!")
                elseif pv < dv then finishBj("lose", 0, "Dealer " .. dv .. " wins")
                else finishBj("push", 1, "Push!") end
            end

            if hand then
                local st = ops.bjPublicState(hand, hand.active)
                st.balance = ops.ensureCoinWallet(session.username)
                st.tableSide = payload.tableSide
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("blackjack_state", st, { requestID = msg.requestID, success = true }))
            else
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("blackjack_state", {
                    active = false,
                    tableSide = payload.tableSide,
                    balance = ops.ensureCoinWallet(session.username),
                    message = "Place bet to deal",
                }, { requestID = msg.requestID, success = true }))
            end
            if delGrant then
                delGrant.bjHand = session.bjHand
                CasinoTables.syncWalletPush(casinoTablesState, delGrant, ops, hand and not hand.active and hand.delta or nil, hand and hand.message or nil)
            end
            return
        end

        if mtype:sub(1, 6) == "poker_" then
            ops.pokerHandle(senderID, session, msg)
            if delGrant then
                CasinoTables.syncWalletPush(casinoTablesState, delGrant, ops, nil, nil)
            end
            return
        end

        if mtype:sub(1, 5) == "wolf_" and Werewolf and wolfState then
            Werewolf.handleMessage(wolfState, senderID, session, msg, sessions, ops)
            return
        end

        if mtype:sub(1, 6) == "opoly_" and Caveopoly and opolyState then
            Caveopoly.handleMessage(opolyState, senderID, session, msg, sessions, ops)
            return
        end

        if mtype:sub(1, 7) == "tycoon_" and Tycoon and tycoonState then
            Tycoon.handleMessage(tycoonState, senderID, session, msg, sessions, ops)
            return
        end

        if mtype == "casino_table_list_request" then
            CasinoTables.handleTableList(casinoTablesState, senderID, session, msg, ops)
            return
        end

        if mtype == "casino_link_table" then
            CasinoTables.linkPhone(casinoTablesState, senderID, session, payload, msg, ops, Storage.nowEpoch())
            return
        end

        if mtype == "casino_unlink_table" then
            CasinoTables.unlink(casinoTablesState, senderID, delGrant and nil or session, payload, msg, ops)
            return
        end

        if mtype == "shop_list_request" then
            if Shops then Shops.listPublic(shopsState, senderID, session, msg, Storage.nowEpoch(), ops) end
            return
        end

        if mtype == "shop_buy" then
            if Shops then Shops.buy(shopsState, senderID, session, msg, Storage.nowEpoch(), ops) end
            return
        end

        if mtype == "music_share_send" then
            local targetRaw = type(payload.target) == "string" and payload.target:gsub("^%s+", ""):gsub("%s+$", "") or "all"
            local targetLower = targetRaw:lower()
            if targetLower == "" or targetLower == "everyone" then targetLower = "all" end
            local kind = (payload.kind == "playlist") and "playlist" or "song"
            local name = type(payload.name) == "string" and payload.name:gsub("^%s+", ""):gsub("%s+$", "") or ""
            if name == "" then name = (kind == "playlist") and "Shared Playlist" or "Shared Song" end
            name = name:sub(1, 40)
            local item = {
                id = Storage.randomId("msh"),
                kind = kind,
                from = session.username,
                to = targetLower,
                name = name,
                at = Storage.nowEpoch(),
            }
            if kind == "playlist" then
                local clean = {}
                if type(payload.tracks) == "table" then
                    for i = 1, math.min(#payload.tracks, 40) do
                        local t = payload.tracks[i]
                        if type(t) == "table" and type(t.url) == "string" and t.url:match("^https?://.+") then
                            clean[#clean + 1] = {
                                id = Storage.randomId("trk"),
                                title = tostring(t.title or "Track"):sub(1, 40),
                                artist = tostring(t.artist or ""):sub(1, 28),
                                url = t.url:sub(1, 400),
                            }
                        end
                    end
                end
                if #clean == 0 then
                    ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "empty_playlist", "No valid tracks to share"))
                    return
                end
                item.tracks = clean
            else
                local url = type(payload.url) == "string" and payload.url:gsub("^%s+", ""):gsub("%s+$", "") or ""
                if not url:match("^https?://.+") then
                    ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "bad_url", "Invalid http(s) URL"))
                    return
                end
                item.url = url:sub(1, 400)
                item.artist = type(payload.artist) == "string" and payload.artist:sub(1, 28) or ""
            end
            musicSharesState.items[#musicSharesState.items + 1] = item
            while #musicSharesState.items > 150 do table.remove(musicSharesState.items, 1) end
            Storage.saveTable(config.paths.serverMusicShares, musicSharesState)

            if targetLower == "all" then
                if kind == "playlist" and type(item.tracks) == "table" then
                    upsertMusicCatalog(item.tracks, session.username)
                elseif item.url then
                    upsertMusicCatalog({ { title = item.name, artist = item.artist, url = item.url } }, session.username)
                end
            end

            -- Return card metadata so the sender's phone posts the plaintext MUSIC: card via msg_send (songs are unencrypted for simplicity).
            local shortTag = (kind == "playlist") and ("List:" .. name) or name
            local chatText = "MUSIC:" .. item.id .. "|" .. shortTag:sub(1, 32)
            local msgThreadID = "global"
            local msgThreadKind = "global"
            local peerPub = nil
            if targetLower ~= "all" then
                local lowerSender = session.username:lower()
                if targetLower ~= lowerSender then
                    msgThreadID = ops.dmThreadId(session.username, targetRaw)
                    msgThreadKind = "dm"
                    local pk = chatPubKeys[targetLower]
                    peerPub = (type(pk) == "table" and pk.pub) or nil
                end
            end

            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("music_share_result", {
                id = item.id,
                chatText = chatText,
                threadID = msgThreadID,
                threadKind = msgThreadKind,
                target = targetRaw,
                peerPub = peerPub,
                message = (targetLower == "all") and "Shared to Everyone!" or ("Sent to " .. targetRaw .. "!"),
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "music_share_get" then
            local id = type(payload.id) == "string" and payload.id or ""
            local found = nil
            for i = #musicSharesState.items, 1, -1 do
                local it = musicSharesState.items[i]
                if type(it) == "table" and it.id == id then
                    found = it
                    break
                end
            end
            if found then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("music_share_data", {
                    item = found,
                }, { requestID = msg.requestID, success = true }))
            else
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "not_found", "Shared track expired"))
            end
            return
        end

        if mtype == "music_inbox_request" then
            local lower = session.username:lower()
            local out = {}
            for i = #musicSharesState.items, 1, -1 do
                local it = musicSharesState.items[i]
                if type(it) == "table" and (it.to == "all" or it.to == lower) then
                    out[#out + 1] = it
                    if #out >= 40 then break end
                end
            end
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("music_inbox", {
                items = out,
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "music_inbox_delete" then
            local id = type(payload.id) == "string" and payload.id or ""
            local lower = session.username:lower()
            local changed = false
            for i = #musicSharesState.items, 1, -1 do
                local it = musicSharesState.items[i]
                if type(it) == "table" and it.id == id and it.to == lower then
                    table.remove(musicSharesState.items, i)
                    changed = true
                end
            end
            if changed then
                Storage.saveTable(config.paths.serverMusicShares, musicSharesState)
            end
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("music_share_result", {
                id = id,
                message = changed and "Deleted" or "Done",
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "lobby_create_request" then
            if not config.server.allowPlayerCreatedLobbies then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "disabled", "Lobby creation is disabled"))
                return
            end
            local gameID = payload.gameID or "any"
            if gameID ~= "any" and not Registry.get(gameID) then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "unknown_game", "Game not installed on server"))
                return
            end
            local newLobby, lErr = Lobby.create(lobbies, { gameID = "any" })
            if not newLobby then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "lobby_error", lErr))
                return
            end
            Cluster.assignLobby(cluster, newLobby)
            ServerPersistence.saveHubState(lobbies)
            ops.pushLog("Created " .. newLobby.name .. " (" .. gameID .. ")")
            ops.sendLobbyList(senderID, msg.requestID)
            ops.broadcastLobbyList()
            return
        end

        if mtype == "lobby_join_request" then
            local ok, lobbyOrErr = Lobby.join(lobbies, msg.lobbyID or payload.lobbyID, session)
            if not ok then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "lobby_error", lobbyOrErr))
                return
            end
            local snap = Lobby.buildSnapshot(lobbyOrErr, Registry, sessions, Sessions, challenges, Challenges)
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("lobby_snapshot", snap, {
                requestID = msg.requestID,
                gameID = lobbyOrErr.gameID,
                lobbyID = lobbyOrErr.id,
                success = true,
            }))
            ops.broadcastLobby(lobbyOrErr)
            ops.broadcastLobbyList()
            return
        end

        if mtype == "lobby_leave_request" then
            local lid = msg.lobbyID or payload.lobbyID or session.lobbyID
            Challenges.cancelFor(challenges, session.sessionID, sessions, Sessions)
            if session.spectatingMatchID then
                local sl, sm = ops.findMatchInLobbies(session.spectatingMatchID)
                if sl and sm then
                    local spPlugin = Registry.get(sm.gameID or sl.gameID)
                    if spPlugin then
                        spPlugin.onAction(sm, session, "spectate_leave", {})
                        ops.broadcastMatch(sm, spPlugin, "spectator_update", session.username .. " stopped spectating")
                    end
                end
                session.spectatingMatchID = nil
            end
            if lid then
                local lobby = Lobby.get(lobbies, lid)
                if lobby then
                    Lobby.leave(lobbies, lid, session)
                    ops.broadcastLobby(lobby)
                end
            end
            if session.status == "SPECTATING" or session.status == "CHALLENGED" then
                session.status = "AVAILABLE"
            end
            ops.sendLobbyList(senderID, msg.requestID)
            ops.broadcastLobbyList()
            return
        end

        if mtype == "leave_request" or mtype == "disconnect_notice" then
            Challenges.cancelFor(challenges, session.sessionID, sessions, Sessions)
            ops.pokerLeave(session.username, "Disconnect cashout")
            if session.activeMatchID then
                local l, m = ops.findMatchInLobbies(session.activeMatchID)
                if l and m then
                    local plugin = Registry.get(m.gameID or l.gameID)
                    if plugin and plugin.onDisconnect then
                        plugin.onDisconnect(m, session.sessionID, Storage.nowEpoch())
                        ops.broadcastMatch(m, plugin, "position_update", session.username .. " disconnected")
                    end
                end
            end
            if session.spectatingMatchID then
                local l, m = ops.findMatchInLobbies(session.spectatingMatchID)
                if l and m then
                    local plugin = Registry.get(m.gameID or l.gameID)
                    if plugin then
                        plugin.onAction(m, session, "spectate_leave", {})
                        ops.broadcastMatch(m, plugin, "spectator_update", session.username .. " left")
                    end
                end
                session.spectatingMatchID = nil
            end
            local prevLobby = session.lobbyID and Lobby.get(lobbies, session.lobbyID) or nil
            if prevLobby then Lobby.leave(lobbies, prevLobby.id, session) end
            Sessions.markDisconnected(session, Storage.nowEpoch())
            if prevLobby then
                ops.broadcastLobby(prevLobby)
                ops.broadcastLobbyList()
            end
            ops.pushLog("Left: " .. session.username)
            return
        end

        if mtype == "challenge_request" then
            local lobby = Lobby.get(lobbies, msg.lobbyID or session.lobbyID)
            if not lobby then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "no_lobby", "Join a lobby first"))
                return
            end
            local target = Sessions.findByUsername(sessions, payload.target)
            if not target then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "not_found", "Player not found"))
                return
            end
            if target.lobbyID ~= lobby.id then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "wrong_lobby", "Player is in another lobby"))
                return
            end
            local requestedGame = payload.gameID or msg.gameID or ((lobby.gameID ~= "any") and lobby.gameID or "chess")
            if not Registry.get(requestedGame) then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "unknown_game", "Game not installed on server"))
                return
            end
            local ch, chErr = Challenges.create(challenges, lobby.id, requestedGame, session, target)
            if not ch then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "challenge_error", chErr))
                return
            end
            local update = Protocol.makeEnvelope("challenge_update", {
                id = ch.id,
                challenger = ch.challengerUsername,
                target = ch.targetUsername,
                gameID = ch.gameID,
                status = ch.status,
                expiresAt = ch.expiresAt,
            }, { requestID = msg.requestID, lobbyID = lobby.id, gameID = ch.gameID, success = true })
            ops.sendReply(senderID, session, msg.requestID, update)
            ops.sendToSession(target, Protocol.makeEnvelope("challenge_received", {
                id = ch.id,
                challenger = ch.challengerUsername,
                gameID = ch.gameID,
                lobbyID = lobby.id,
                expiresAt = ch.expiresAt,
            }, { lobbyID = lobby.id, gameID = ch.gameID }))
            ops.broadcastLobby(lobby)
            return
        end

        if mtype == "challenge_response" then
            local ch, cErr = Challenges.respond(challenges, payload.challengeID, session.sessionID, payload.accepted == true, sessions, Sessions)
            if not ch then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "challenge_error", cErr))
                return
            end
            local lobby = Lobby.get(lobbies, ch.lobbyID)
            local challenger = Sessions.get(sessions, ch.challengerSessionID)
            local target = Sessions.get(sessions, ch.targetSessionID)

            local updateEnv = Protocol.makeEnvelope("challenge_update", {
                id = ch.id,
                challenger = ch.challengerUsername,
                target = ch.targetUsername,
                gameID = ch.gameID,
                status = ch.status,
                message = cErr,
            }, { requestID = msg.requestID, lobbyID = ch.lobbyID, gameID = ch.gameID, success = cErr == nil })
            ops.sendReply(senderID, session, msg.requestID, updateEnv)
            if challenger then ops.sendToSession(challenger, updateEnv) end

            if ch.status == "accepted" and lobby and challenger and target then
                local plugin = Registry.get(ch.gameID or lobby.gameID)
                if plugin then
                    -- Alternate colors randomly/fairly on new challenge acceptance.
                    local whiteP, blackP = challenger, target
                    if math.random(1, 2) == 2 then
                        whiteP, blackP = target, challenger
                    end
                    local match = plugin.createRoom({
                        lobbyID = lobby.id,
                        whitePlayer = whiteP,
                        blackPlayer = blackP,
                    })
                    lobby.matches[match.id] = match
                    whiteP.status = "IN GAME"
                    whiteP.activeMatchID = match.id
                    blackP.status = "IN GAME"
                    blackP.activeMatchID = match.id

                    -- Mirror task to assigned wired worker when available (Hub keeps authoritative copy for failover).
                    if lobby.workerID and Transport.hasWired() then
                        Cluster.send({
                            type = "lobby_event",
                            targetID = lobby.workerID,
                            lobbyID = lobby.id,
                            gameID = lobby.gameID,
                            event = "match_created",
                            matchID = match.id,
                        })
                    end

                    ops.pushLog("Match " .. match.id .. ": " .. whiteP.username .. " vs " .. blackP.username)
                    ops.broadcastMatch(match, plugin, "match_start", "Match started")
                    ops.broadcastLobby(lobby)
                end
            elseif lobby then
                ops.broadcastLobby(lobby)
            end
            return
        end

        if mtype == "spectate_request" then
            local lobby, match = ops.findMatchInLobbies(msg.matchID or payload.matchID)
            if not lobby or not match then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "not_found", "Match not found"))
                return
            end
            local plugin = Registry.get(match.gameID or lobby.gameID)
            if not plugin or not plugin.supportsSpectators then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "unsupported", "Spectating unavailable"))
                return
            end
            if session.activeMatchID then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "busy", "Leave your active match first"))
                return
            end
            if payload.leave then
                plugin.onAction(match, session, "spectate_leave", {})
                session.status = "AVAILABLE"
                session.spectatingMatchID = nil
                ops.broadcastMatch(match, plugin, "spectator_update", session.username .. " stopped spectating")
                if lobby then ops.broadcastLobby(lobby) end
                return
            end
            Lobby.join(lobbies, lobby.id, session)
            plugin.onAction(match, session, "spectate_join", {})
            session.status = "SPECTATING"
            session.spectatingMatchID = match.id
            local snap = plugin.getPublicSnapshot(match)
            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("spectator_update", snap, {
                requestID = msg.requestID,
                gameID = match.gameID or lobby.gameID,
                lobbyID = lobby.id,
                matchID = match.id,
                success = true,
            }))
            ops.broadcastMatch(match, plugin, "spectator_update", session.username .. " joined as spectator")
            ops.broadcastLobby(lobby)
            return
        end

        -- Game match actions (moves, resign, draw, rematch, generic plugin actions)
        if mtype == "move_request" or mtype == "resign_request" or mtype == "draw_offer"
            or mtype == "draw_response" or mtype == "rematch_request" or mtype == "action_request" then
            local matchID = msg.matchID or session.activeMatchID
            local lobby, match = ops.findMatchInLobbies(matchID)
            if not lobby or not match then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "not_found", "Active match not found"))
                return
            end
            local plugin = Registry.get(match.gameID or lobby.gameID)
            if not plugin then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "plugin_missing", "Game plugin unavailable"))
                return
            end

            local actionType = payload.actionType
            if mtype == "move_request" then actionType = "move"
            elseif mtype == "resign_request" then actionType = "resign"
            elseif mtype == "draw_offer" then actionType = "draw_offer"
            elseif mtype == "draw_response" then actionType = "draw_response"
            elseif mtype == "rematch_request" then actionType = "rematch" end

            local outcome = plugin.onAction(match, session, actionType, payload)
            local resultType = (mtype == "move_request") and "move_result" or "action_result"

            if not outcome.ok then
                ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope(resultType, {
                    message = outcome.error,
                    code = outcome.code,
                }, { requestID = msg.requestID, lobbyID = lobby.id, matchID = match.id, success = false }))
                return
            end

            ops.sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope(resultType, {
                message = outcome.message or "OK",
            }, { requestID = msg.requestID, lobbyID = lobby.id, matchID = match.id, success = true }))

            if outcome.rematch then
                local newM = outcome.rematch
                lobby.matches[newM.id] = newM
                local ws = Sessions.get(sessions, newM.white.sessionID)
                local bs = Sessions.get(sessions, newM.black.sessionID)
                if ws then ws.activeMatchID = newM.id; ws.status = "IN GAME" end
                if bs then bs.activeMatchID = newM.id; bs.status = "IN GAME" end
                ops.pushLog("Rematch " .. newM.id .. ": " .. newM.white.username .. " vs " .. newM.black.username)
                ops.broadcastMatch(newM, plugin, "match_start", outcome.message)
                ops.broadcastLobby(lobby)
                return
            end

            if outcome.ended then
                local snap = plugin.getPublicSnapshot(match)
                ServerPersistence.recordCompletedMatch(playerStats, match, snap)
                local ws = match.white and Sessions.get(sessions, match.white.sessionID) or nil
                local bs = match.black and Sessions.get(sessions, match.black.sessionID) or nil
                if ws and ws.connected then ws.status = "AVAILABLE" end
                if bs and bs.connected then bs.status = "AVAILABLE" end
                ops.pushLog("Ended " .. match.id .. ": " .. tostring(match.result))
            end

            if outcome.stateChanged then
                ops.broadcastMatch(match, plugin, outcome.eventType or "position_update", outcome.message)
                ops.broadcastLobby(lobby)
            end
            return
        end
    end

    -- Timers: announce every 8s, sweep heartbeats/challenges/workers every 2s, OTA check every 60s.
    local announceTimer = os.startTimer(config.network.serverAnnounceInterval)
    local sweepTimer = os.startTimer(2)
    local updateInterval = (config.updater and config.updater.checkIntervalSec) or 60
    local updateTimer = (config.updater and config.updater.enabledOnBoot and http and http.request)
        and os.startTimer(updateInterval)
        or nil
    local pendingManifestUrl = nil
    local function resolveMusicHealthUrl()
        if not config.music or config.music.keepAliveEnabled == false then return "" end
        local explicit = type(config.music.healthUrl) == "string" and config.music.healthUrl:gsub("^%s+", ""):gsub("%s+$", "") or ""
        if explicit ~= "" then return explicit end
        local sUrl = type(config.music.defaultStreamApi) == "string" and config.music.defaultStreamApi:gsub("^%s+", ""):gsub("%s+$", "") or ""
        if sUrl == "" then return "" end
        local origin = sUrl:match("^(https?://[^/]+)")
        if origin then return origin .. "/health" end
        return ""
    end
    local musicHealthUrl = resolveMusicHealthUrl()
    local musicKeepAliveInterval = math.max(60, (config.music and tonumber(config.music.keepAliveIntervalSec)) or 600)
    local musicKeepAliveTimer = (musicHealthUrl ~= "" and http and http.request) and os.startTimer(5) or nil
    local pendingHealthUrl = nil
    announceServer()
    renderConsole()

    while true do
        local event, a, b, c, d = os.pullEvent()

        if event == "rednet_message" then
            local senderID, message, protocol = a, b, c
            if protocol == config.network.hubProtocol
                or protocol == config.network.legacyProtocol
                or protocol == config.network.legacyPebbleHubProtocol
                or protocol == config.network.legacyPebbleProtocol then
                if senderID and type(protocol) == "string" then
                    clientProtocols[senderID] = protocol
                end
                if type(message) == "table" and message.type == "server_announcement" and senderID ~= myID then
                    -- Simultaneous-boot tie-breaker: lower computer ID remains the sole Hub.
                    if myID > senderID then
                        pushLog("Duplicate Hub #" .. tostring(senderID) .. " won - stopping")
                        Storage.log("WARN", "Yielding to lower-ID Home Server #" .. tostring(senderID))
                        break
                    end
                end
                local ok, err = pcall(handleMessage, senderID, message)
                if not ok then
                    Storage.log("ERROR", "Message handler error: " .. tostring(err))
                    pushLog("Err: " .. tostring(err):sub(1, 28))
                end
                renderConsole()
            end

        elseif event == "modem_message" then
            local side, channel, _, message = a, b, c, d
            if side == Transport.getWiredSide() and channel == config.network.clusterChannel then
                local handledStorage = (StorageSync and storageState) and StorageSync.handleMessage(storageState, message, pushLog) or false
                if not handledStorage then
                    Cluster.handleMessage(cluster, message, function(workerMsg)
                        if workerMsg.type == "lobby_broadcast" then
                            local l = Lobby.get(lobbies, workerMsg.lobbyID)
                            if l then broadcastLobby(l) end
                        end
                    end)
                end
                renderConsole()
            end

        elseif event == "timer" then
            local now = Storage.nowEpoch()
            if a == announceTimer then
                announceServer()
                announceTimer = os.startTimer(config.network.serverAnnounceInterval)
            elseif musicKeepAliveTimer and a == musicKeepAliveTimer then
                musicHealthUrl = resolveMusicHealthUrl()
                if musicHealthUrl ~= "" and http and http.request and not pendingHealthUrl then
                    if pcall(http.request, musicHealthUrl) then
                        pendingHealthUrl = musicHealthUrl
                    end
                end
                if musicHealthUrl ~= "" then
                    musicKeepAliveTimer = os.startTimer(musicKeepAliveInterval)
                else
                    musicKeepAliveTimer = nil
                end
            elseif a == sweepTimer then
                local dropped = Sessions.sweep(
                    sessions,
                    now,
                    config.network.connectionTimeout * 1000,
                    config.network.reconnectTimeout * 1000
                )
                for i = 1, #dropped do
                    local ds = dropped[i]
                    Challenges.cancelFor(challenges, ds.sessionID, sessions, Sessions)
                    Poker.leaveOrCashout(pokerState, ds.username, "Timeout cashout", sessions, ops)
                    if Werewolf and wolfState then Werewolf.leavePlayer(wolfState, ds.username, sessions, ops) end
                    if Caveopoly and opolyState then Caveopoly.leavePlayer(opolyState, ds.username, sessions, ops) end
                    if ds.activeMatchID then
                        local l, m = findMatchInLobbies(ds.activeMatchID)
                        if l and m then
                            local plugin = Registry.get(m.gameID or l.gameID)
                            if plugin and plugin.onDisconnect then
                                plugin.onDisconnect(m, ds.sessionID, now)
                                broadcastMatch(m, plugin, "position_update", ds.username .. " connection lost")
                            end
                        end
                    end
                    if ds.lobbyID then
                        local l = Lobby.get(lobbies, ds.lobbyID)
                        if l then broadcastLobby(l) end
                    end
                end

                local expired = Challenges.sweepExpired(challenges, now, sessions, Sessions)
                for i = 1, #expired do
                    local ch = expired[i]
                    local env = Protocol.makeEnvelope("challenge_update", {
                        id = ch.id, challenger = ch.challengerUsername, target = ch.targetUsername, status = "expired",
                    }, { lobbyID = ch.lobbyID, gameID = ch.gameID })
                    local c1 = Sessions.get(sessions, ch.challengerSessionID)
                    local c2 = Sessions.get(sessions, ch.targetSessionID)
                    if c1 then sendToSession(c1, env) end
                    if c2 then sendToSession(c2, env) end
                    local l = Lobby.get(lobbies, ch.lobbyID)
                    if l then broadcastLobby(l) end
                end

                -- Tick active matches for reconnect abandonment timeouts.
                for i = 1, #lobbies.order do
                    local l = lobbies.byId[lobbies.order[i]]
                    if l then
                        for _, m in pairs(l.matches) do
                            local plugin = Registry.get(m.gameID or l.gameID)
                            if plugin and plugin.onTick then
                                local tickRes = plugin.onTick(m, now, config.network.reconnectTimeout * 1000)
                                if tickRes and tickRes.changed then
                                    if tickRes.ended then
                                        ServerPersistence.recordCompletedMatch(playerStats, m, plugin.getPublicSnapshot(m))
                                    end
                                    broadcastMatch(m, plugin, "position_update", tickRes.message)
                                    broadcastLobby(l)
                                end
                            end
                        end
                    end
                end

                if Werewolf and wolfState then Werewolf.tick(wolfState, now, sessions, ops) end
                if Caveopoly and opolyState then Caveopoly.tick(opolyState, now, sessions, ops) end

                -- Sweep wired cluster workers and fail over dead ones back to Hub.
                local failed = Cluster.sweep(cluster, lobbies, now)
                for i = 1, #failed do
                    pushLog("Failover to Hub: " .. failed[i])
                    local l = Lobby.get(lobbies, failed[i])
                    if l then broadcastLobby(l) end
                end
                if StorageSync and storageState then
                    StorageSync.sweep(storageState, now)
                end

                renderConsole()
                sweepTimer = os.startTimer(2)
            elseif updateTimer and a == updateTimer then
                if not pendingManifestUrl and http and http.request then
                    local url = config.updater.manifestUrl
                    local sep = url:find("?", 1, true) and "&" or "?"
                    local stamp = string.format("%.0f", math.floor(Storage.nowEpoch()))
                    local reqUrl = url .. sep .. "t=" .. stamp
                    local noCacheHeaders = {
                        ["Cache-Control"] = "no-cache, no-store",
                        ["Pragma"] = "no-cache",
                    }
                    local ok = pcall(http.request, reqUrl, nil, noCacheHeaders)
                    if not ok then ok = pcall(http.request, reqUrl) end
                    if ok then
                        pendingManifestUrl = reqUrl
                    end
                end
                updateTimer = os.startTimer(updateInterval)
            end

        elseif event == "http_success" and pendingHealthUrl and a == pendingHealthUrl then
            pendingHealthUrl = nil
            if b and type(b.close) == "function" then pcall(b.close) end

        elseif event == "http_failure" and pendingHealthUrl and a == pendingHealthUrl then
            pendingHealthUrl = nil

        elseif event == "http_success" and pendingManifestUrl and a == pendingManifestUrl then
            pendingManifestUrl = nil
            local raw = nil
            pcall(function()
                raw = b.readAll()
                b.close()
            end)
            if raw then
                local uOk, Updater = pcall(require, "cave.os.updater")
                if uOk and Updater and Updater.parseManifest then
                    local info = Updater.parseManifest(raw, "hub")
                    if info and type(info.changed) == "table" and #info.changed > 0 then
                        pushLog("Auto-updating to v" .. info.version .. "...")
                        renderConsole()
                        flushPersistentData()
                        local aOk, countOrErr = Updater.applyUpdate(info)
                        if aOk then
                            pushLog("Updated " .. tostring(countOrErr) .. " files, rebooting")
                            renderConsole()
                            os.sleep(0.8)
                            if os.reboot then os.reboot() end
                        else
                            pushLog("Auto-update skipped: " .. tostring(countOrErr))
                            renderConsole()
                        end
                    end
                end
            end

        elseif event == "http_failure" and pendingManifestUrl and a == pendingManifestUrl then
            pendingManifestUrl = nil

        elseif event == "char" then
            local function promptConsole(label, masked)
                local _, chH = term.getSize()
                term.setCursorPos(1, chH)
                term.setBackgroundColor(colors.gray)
                term.setTextColor(colors.yellow)
                term.clearLine()
                term.write(" " .. label .. ": ")
                term.setTextColor(colors.white)
                term.setCursorBlink(true)
                local val = masked and read("*") or read()
                term.setCursorBlink(false)
                if not val then return "" end
                return val:gsub("^%s+", ""):gsub("%s+$", "")
            end

            local ch = tostring(a):lower()
            if ch == "1" then
                consoleView = "lobbies"; activeAdminChatID = nil; statusBanner = ""
            elseif ch == "2" then
                consoleView = "players"; activeAdminChatID = nil; statusBanner = ""
            elseif ch == "3" then
                consoleView = "chats"; activeAdminChatID = nil; chatMsgScroll = 0; statusBanner = ""
            elseif ch == "4" or ch == "g" then
                consoleView = (consoleView == "gps" and ch == "g") and "lobbies" or "gps"; activeAdminChatID = nil; statusBanner = ""
            elseif ch == "5" then
                consoleView = "exp"; activeAdminChatID = nil; statusBanner = ""
            elseif ch == "q" then
                if consoleView == "chats" and activeAdminChatID then
                    activeAdminChatID = nil
                else
                    pushLog("Shutting down Home Server Hub")
                    break
                end
            elseif ch == "s" and not (consoleView == "chats" or consoleView == "players") then
                local bText = promptConsole("Broadcast", false)
                if bText ~= "" then
                    local _, bMsg = performAdminAction(adminState.ownerUsername, true, "broadcast", { text = bText })
                    statusBanner = bMsg
                end
            elseif ch == "l" and consoleView == "lobbies" then
                local _, lMsg = performAdminAction("Hub", true, "add_lobby", {})
                statusBanner = lMsg
            elseif ch == "b" and consoleView == "lobbies" then
                if StorageSync and storageState and wiredOk and StorageSync.countNodes(storageState) > 0 then
                    flushPersistentData()
                    local pushed, totalF = StorageSync.pushAll(storageState)
                    statusBanner = "Synced " .. tostring(pushed) .. " write(s) (" .. tostring(totalF) .. " files)"
                    pushLog("Manual backup sync -> Vault")
                else
                    statusBanner = "No wired Storage Vault connected"
                end
            elseif ch == "r" and consoleView == "lobbies" then
                if StorageSync and storageState and wiredOk then
                    local conf = promptConsole("Restore Vault? (YES)", false)
                    if conf:upper() == "YES" then
                        local rOk, rMsg, rVault = StorageSync.pullSnapshot(storageState, 2.5)
                        if rOk then
                            pushLog("Restored " .. tostring(rMsg) .. " files from Vault #" .. tostring(rVault or "?"))
                            statusBanner = "Restored " .. tostring(rMsg) .. " files! Rebooting..."
                            renderConsole()
                            os.sleep(1.0)
                            if os.reboot then os.reboot() end
                        else
                            statusBanner = "Restore failed: " .. tostring(rMsg)
                        end
                    else
                        statusBanner = "Restore cancelled"
                    end
                else
                    statusBanner = "Attach Wired Modem + Storage Vault"
                end
            elseif ch == "t" and consoleView == "lobbies" then
                local _, mMsg = performAdminAction("Hub", true, "set_maintenance", { enabled = not adminState.maintenance })
                statusBanner = mMsg
            elseif ch == "u" then
                flushPersistentData()
                local uOk, Updater = pcall(require, "cave.os.updater")
                if uOk and Updater then
                    Updater.autoCheckAndUpdate("hub", true)
                else
                    pushLog("Updater module missing")
                end
            elseif ch == "w" then
                if consoleView == "players" then
                    playerCursor = math.max(1, playerCursor - 1)
                elseif consoleView == "chats" and activeAdminChatID then
                    chatMsgScroll = chatMsgScroll + 1
                elseif consoleView == "chats" then
                    chatCursor = math.max(1, chatCursor - 1)
                end
            elseif ch == "s" then
                if consoleView == "players" then
                    local pList = buildAdminPlayers()
                    playerCursor = math.min(math.max(1, #pList), playerCursor + 1)
                elseif consoleView == "chats" and activeAdminChatID then
                    chatMsgScroll = math.max(0, chatMsgScroll - 1)
                elseif consoleView == "chats" then
                    local tList = buildAllThreadsForAdmin()
                    chatCursor = math.min(math.max(1, #tList), chatCursor + 1)
                end
            elseif consoleView == "players" then
                local pList = buildAdminPlayers()
                local target = pList[playerCursor]
                if target then
                    if ch == "k" then
                        local _, msgOut = performAdminAction("Hub", true, "kick", { username = target.username })
                        statusBanner = msgOut
                    elseif ch == "m" then
                        local act = target.muted and "unmute" or "mute"
                        local _, msgOut = performAdminAction("Hub", true, act, { username = target.username })
                        statusBanner = msgOut
                    elseif ch == "b" then
                        local act = target.banned and "unban" or "ban"
                        local _, msgOut = performAdminAction("Hub", true, act, { username = target.username })
                        statusBanner = msgOut
                    elseif ch == "d" then
                        local conf = promptConsole("Del " .. target.username .. " (YES)", false)
                        if conf:upper() == "YES" then
                            local _, msgOut = performAdminAction("Hub", true, "delete_account", { username = target.username })
                            statusBanner = msgOut
                        else
                            statusBanner = "Delete cancelled"
                        end
                    elseif ch == "a" then
                        statusBanner = "Pick Admins on the Owner phone"
                    elseif ch == "p" then
                        local _, msgOut = performAdminAction("Hub", true, "reset_password", { username = target.username })
                        statusBanner = msgOut
                    elseif ch == "o" then
                        local newOwn = promptConsole("New Owner", false)
                        if newOwn ~= "" then
                            local _, msgOut = performAdminAction("Hub", true, "set_owner", { username = newOwn })
                            statusBanner = msgOut
                        end
                    end
                elseif ch == "o" then
                    local newOwn = promptConsole("New Owner", false)
                    if newOwn ~= "" then
                        local _, msgOut = performAdminAction("Hub", true, "set_owner", { username = newOwn })
                        statusBanner = msgOut
                    end
                end
            elseif consoleView == "exp" then
                if ch == "x" then
                    local pw1 = promptConsole("New Exp Pw", true)
                    if #pw1 >= 4 then
                        local pw2 = promptConsole("Confirm Pw", true)
                        if pw1 == pw2 then
                            local tok = Auth.deriveClientToken("cave_exp", pw1)
                            local _, msgOut = performAdminAction("Hub", true, "exp_set_password", { passwordToken = tok })
                            statusBanner = msgOut
                        else
                            statusBanner = "Passwords did not match"
                        end
                    elseif pw1 ~= "" then
                        statusBanner = "Password must be 4+ chars"
                    end
                elseif ch == "i" then
                    local pw1 = promptConsole("New Setup Pw", true)
                    if #pw1 >= 4 then
                        local pw2 = promptConsole("Confirm Pw", true)
                        if pw1 == pw2 then
                            local tok = Auth.deriveClientToken("cave_setup", pw1)
                            local _, msgOut = performAdminAction("Hub", true, "setup_set_password", { passwordToken = tok })
                            statusBanner = msgOut
                        else
                            statusBanner = "Passwords did not match"
                        end
                    elseif pw1 ~= "" then
                        statusBanner = "Password must be 4+ chars"
                    end
                elseif ch == "e" then
                    if not adminState.expPasswordHash then
                        statusBanner = "Press X to set Experimental Password first"
                    else
                        local pw = promptConsole("Exp Password", true)
                        if pw ~= "" then
                            local tok = Auth.deriveClientToken("cave_exp", pw)
                            local _, msgOut = performAdminAction("Hub", true, "exp_toggle", { passwordToken = tok })
                            statusBanner = msgOut
                        end
                    end
                elseif ch == "c" then
                    local who = promptConsole("Player", false)
                    if who ~= "" then
                        local amt = promptConsole("Set Coins", false)
                        local _, msgOut = performAdminAction("Hub", true, "coins_set", { username = who, amount = tonumber(amt) })
                        statusBanner = msgOut
                    end
                end
            end
            renderConsole()

        elseif event == "key" then
            if a == keys.up then
                if consoleView == "players" then playerCursor = math.max(1, playerCursor - 1)
                elseif consoleView == "chats" and activeAdminChatID then chatMsgScroll = chatMsgScroll + 1
                elseif consoleView == "chats" then chatCursor = math.max(1, chatCursor - 1) end
                renderConsole()
            elseif a == keys.down then
                if consoleView == "players" then
                    playerCursor = math.min(math.max(1, #buildAdminPlayers()), playerCursor + 1)
                elseif consoleView == "chats" and activeAdminChatID then
                    chatMsgScroll = math.max(0, chatMsgScroll - 1)
                elseif consoleView == "chats" then
                    chatCursor = math.min(math.max(1, #buildAllThreadsForAdmin()), chatCursor + 1)
                end
                renderConsole()
            elseif a == keys.enter and consoleView == "chats" and not activeAdminChatID then
                local tList = buildAllThreadsForAdmin()
                if tList[chatCursor] then
                    activeAdminChatID = tList[chatCursor].id
                    chatMsgScroll = 0
                end
                renderConsole()
            elseif a == keys.escape and consoleView == "chats" and activeAdminChatID then
                activeAdminChatID = nil
                renderConsole()
            end

        elseif event == "terminate" then
            pushLog("Terminated by operator")
            break
        end
    end

    if Shops and Shops.refundAll then Shops.refundAll(shopsState, ops) end
    Poker.refundAll(pokerState, ops)
    ServerPersistence.saveHubState(lobbies)
    Storage.onAfterWrite = nil
    Transport.closeAll()
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    print("Cave Home Server stopped.")
end

return Hub

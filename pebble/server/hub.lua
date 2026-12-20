-- pebble/server/hub.lua
-- Authoritative Pebble Home Server Hub.
-- Hosts 3+ concurrent game lobbies over an Ender Modem (Rednet) and optionally
-- distributes lobby execution to wired Worker Computers with automatic failover.

local config = require("pebble.shared.config")
local Storage = require("pebble.shared.storage")
local Auth = require("pebble.shared.auth")
local Transport = require("pebble.shared.transport")
local Protocol = require("pebble.shared.protocol")
local Registry = require("pebble.server.games.plugin_registry")
local Sessions = require("pebble.server.sessions")
local Challenges = require("pebble.server.challenges")
local Lobby = require("pebble.server.lobby")
local Cluster = require("pebble.server.cluster")
local ServerPersistence = require("pebble.server.persistence")
local Console = require("pebble.server.console")
local Wordle = require("pebble.shared.wordle")

local Hub = {}

function Hub.run()
    math.randomseed(Storage.nowEpoch() % 2147483647)
    local myID = os.getComputerID and os.getComputerID() or 0

    if config.updater and config.updater.enabledOnBoot then
        local uOk, Updater = pcall(require, "pebble.os.updater")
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
                    and (c == config.network.hubProtocol or c == config.network.legacyProtocol)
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

    Registry.loadDefaults()

    local sessions = Sessions.new()
    local challenges = Challenges.new()
    local lobbies = Lobby.newManager()
    local cluster = Cluster.new()
    local playerStats = ServerPersistence.loadPlayers()
    local accounts = Storage.loadTable(config.paths.serverAccounts, {})
    local loginFailures = {} -- "cid:lowerName" -> { count, lockedUntil }
    local chatHistory = Storage.loadTable(config.paths.serverChat, {})
    local mailboxes = Storage.loadTable(config.paths.serverMail, {})
    local groups = Storage.loadTable(config.paths.serverGroups, {})
    local dms = Storage.loadTable(config.paths.serverDms, {})
    local locations = Storage.loadTable(config.paths.serverLocations, {})
    local wordleData = Storage.loadTable(config.paths.serverWordle, { players = {}, dailyBoards = {} })
    if type(wordleData.players) ~= "table" then wordleData.players = {} end
    if type(wordleData.dailyBoards) ~= "table" then wordleData.dailyBoards = {} end
    local lastChatAt = {}
    local lastGpsSaveAt = {}
    local consoleView = "lobbies"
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
    pushLog("Lobbies open: " .. tostring(#lobbies.order))

    local monitor = nil
    if peripheral and peripheral.find then
        local ok, m = pcall(peripheral.find, "monitor")
        if ok and m then
            monitor = m
            pcall(monitor.setTextScale, 0.5)
        end
    end

    local function sendToSession(session, msg)
        if session and session.connected then
            Transport.send(session.computerID, msg)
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
                Transport.send(s.computerID, env)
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
            if ws and ws.connected then Transport.send(ws.computerID, playerEnv) end
        end
        if match.black then
            local bs = Sessions.get(sessions, match.black.sessionID)
            if bs and bs.connected then Transport.send(bs.computerID, playerEnv) end
        end
        if match.spectators then
            local specEnv = Protocol.makeEnvelope("spectator_update", snap, {
                gameID = match.gameID,
                lobbyID = match.lobbyID,
                matchID = match.id,
            })
            for spSid in pairs(match.spectators) do
                local ss = Sessions.get(sessions, spSid)
                if ss and ss.connected then Transport.send(ss.computerID, specEnv) end
            end
        end
    end

    local function announceServer()
        if not Transport.hasWireless() then return end
        local env = Protocol.makeEnvelope("server_announcement", {
            version = config.version,
            name = config.network.serverDisplayName,
            hostname = config.network.serverHostname,
            online = Sessions.countOnline(sessions),
            lobbies = #lobbies.order,
            games = Registry.list(),
            workers = Cluster.countWorkers(cluster),
        })
        Transport.broadcast(env)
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
        out[#out + 1] = {
            id = "global",
            kind = "global",
            name = "Everyone",
            memberCount = Sessions.countOnline(sessions),
            lastText = lastGlobal and (tostring(lastGlobal.sender) .. ": " .. tostring(lastGlobal.text)) or "Shared group chat",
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
                    lastText = lastM and (tostring(lastM.sender) .. ": " .. tostring(lastM.text)) or "No messages yet",
                    lastAt = lastM and (lastM.at or 0) or (g.createdAt or 0),
                }
            end
        end
        -- Direct message threads involving this user & all registered accounts
        local seenDmPeers = {}
        for key, conv in pairs(dms) do
            local a, b = key:match("^([a-z0-9_]+):([a-z0-9_]+)$")
            if a and b and (lower == a or lower == b) and type(conv) == "table" then
                local peerKey = (lower == a) and b or a
                seenDmPeers[peerKey] = true
                local peerName = (conv.users and conv.users[peerKey]) or peerKey
                local msgs = conv.messages or {}
                local lastM = msgs[#msgs]
                out[#out + 1] = {
                    id = "dm:" .. key,
                    kind = "dm",
                    name = peerName,
                    peer = peerName,
                    memberCount = 2,
                    lastText = lastM and tostring(lastM.text) or "Start chatting",
                    lastAt = lastM and (lastM.at or 0) or 0,
                }
            end
        end
        for lAcc, acct in pairs(accounts) do
            if lAcc ~= lower and type(acct) == "table" and acct.username and not seenDmPeers[lAcc] then
                local peerName = acct.username
                local a, b = (lower < lAcc) and {lower, lAcc} or {lAcc, lower}
                local key = a .. ":" .. b
                out[#out + 1] = {
                    id = "dm:" .. key,
                    kind = "dm",
                    name = peerName,
                    peer = peerName,
                    memberCount = 2,
                    lastText = "Tap to chat",
                    lastAt = 0,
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

    local function renderConsole()
        local state = {
            computerID = os.getComputerID and os.getComputerID() or 0,
            wirelessSide = wirelessOk and wirelessInfo or nil,
            wiredSide = wiredOk and wiredInfo or nil,
            workers = Cluster.listWorkers(cluster),
            onlineCount = Sessions.countOnline(sessions),
            lobbies = Lobby.listSummaries(lobbies, Registry, sessions, Sessions),
            gpsList = buildGpsList(),
            view = consoleView,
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
        Transport.send(senderID, msg)
    end

    local function sendLobbyList(senderID, requestID)
        local env = Protocol.makeEnvelope("lobby_list", {
            serverName = config.network.serverDisplayName,
            online = Sessions.countOnline(sessions),
            games = Registry.list(),
            lobbies = Lobby.listSummaries(lobbies, Registry, sessions, Sessions),
            workers = Cluster.countWorkers(cluster),
        }, { requestID = requestID, success = true })
        Transport.send(senderID, env)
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
                Transport.send(s.computerID, env)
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

    local function handleMessage(senderID, msg)
        local valid, err = Protocol.validate(msg)
        if not valid then
            Transport.send(senderID, Protocol.makeError(msg and msg.requestID, "bad_message", err))
            return
        end

        local payload = msg.payload or {}
        local mtype = msg.type

        if mtype == "join_request" then
            local validName, nameErr = Storage.isValidUsername(payload.username)
            if not validName then
                Transport.send(senderID, Protocol.makeEnvelope("join_result", {
                    message = nameErr,
                }, { requestID = msg.requestID, success = false }))
                return
            end

            local lowerUser = payload.username:lower()
            local authToken = payload.authToken
            if type(authToken) ~= "string" or #authToken < 16 then
                Transport.send(senderID, Protocol.makeEnvelope("join_result", {
                    message = "Password required (update PebbleOS)",
                    code = "auth_required",
                }, { requestID = msg.requestID, success = false }))
                return
            end

            local nowMs = Storage.nowEpoch()
            local failKey = tostring(senderID) .. ":" .. lowerUser
            local failInfo = loginFailures[failKey]
            if failInfo and failInfo.lockedUntil and nowMs < failInfo.lockedUntil then
                local waitSec = math.ceil((failInfo.lockedUntil - nowMs) / 1000)
                Transport.send(senderID, Protocol.makeEnvelope("join_result", {
                    message = "Too many tries. Wait " .. tostring(waitSec) .. "s",
                    code = "rate_limited",
                }, { requestID = msg.requestID, success = false }))
                return
            end

            local acct = accounts[lowerUser]
            if not acct then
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
                pushLog("Registered account: " .. payload.username)
            else
                local okPw = Auth.verifyServer(authToken, acct.salt, acct.hash)
                if not okPw then
                    local count = (failInfo and failInfo.count or 0) + 1
                    local maxFails = (config.profiles and config.profiles.maxFailedLogins) or 5
                    local lockMs = ((config.profiles and config.profiles.lockoutSeconds) or 15) * 1000
                    if count >= maxFails then
                        loginFailures[failKey] = { count = 0, lockedUntil = nowMs + lockMs }
                        pushLog("Login locked: " .. payload.username .. " (#" .. senderID .. ")")
                    else
                        loginFailures[failKey] = { count = count, lockedUntil = nil }
                    end
                    Transport.send(senderID, Protocol.makeEnvelope("join_result", {
                        message = "Wrong password for this username",
                        code = "bad_password",
                    }, { requestID = msg.requestID, success = false }))
                    return
                end
                loginFailures[failKey] = nil
            end

            local session, regErr, reconnected = Sessions.register(sessions, senderID, payload.username, msg.sessionID)
            if not session then
                Transport.send(senderID, Protocol.makeEnvelope("join_result", {
                    message = regErr,
                }, { requestID = msg.requestID, success = false }))
                return
            end
            recordPhonePresence(session.username, senderID, nowMs)

            local resumeSnap = nil
            local resumeLobby = nil
            if reconnected and session.activeMatchID then
                local l, m = findMatchInLobbies(session.activeMatchID)
                if l and m and m.status ~= "checkmate" and m.status ~= "stalemate" and m.status ~= "draw" and m.status ~= "resigned" and m.status ~= "abandoned" then
                    local plugin = Registry.get(m.gameID or l.gameID)
                    if plugin and plugin.onReconnect then
                        plugin.onReconnect(m, session.sessionID, senderID, Storage.nowEpoch())
                    end
                    if plugin then
                        session.status = "IN GAME"
                        resumeSnap = plugin.getPublicSnapshot(m)
                        resumeLobby = l.id
                        broadcastMatch(m, plugin, "position_update", session.username .. " reconnected")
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
                        broadcastLobby(prevLobby)
                    end
                end
            end

            pushLog((reconnected and "Reconnected: " or "Joined: ") .. session.username .. " (#" .. senderID .. ")")
            Transport.send(senderID, Protocol.makeEnvelope("join_result", {
                sessionID = session.sessionID,
                username = session.username,
                reconnected = reconnected and true or false,
                serverName = config.network.serverDisplayName,
                games = Registry.list(),
                lobbies = Lobby.listSummaries(lobbies, Registry, sessions, Sessions),
                profile = ServerPersistence.getProfile(playerStats, session.username),
                resumeMatch = resumeSnap,
                resumeLobbyID = resumeLobby,
            }, { requestID = msg.requestID, sessionID = session.sessionID, success = true }))
            return
        end

        if mtype == "lobby_list_request" then
            sendLobbyList(senderID, msg.requestID)
            return
        end

        if mtype == "gps_update" then
            local authSession = msg.sessionID and Sessions.authenticate(sessions, senderID, msg.sessionID) or nil
            local targetUsername = authSession and authSession.username or payload.username
            if not authSession then
                local validU = Storage.isValidUsername(targetUsername)
                local tok = payload.authToken
                if not validU or type(tok) ~= "string" or #tok < 16 then return end
                local lowerCheck = targetUsername:lower()
                local acct = accounts[lowerCheck]
                local nowReg = Storage.nowEpoch()
                if not acct then
                    local hash, salt = Auth.hashForServer(tok)
                    accounts[lowerCheck] = {
                        username = targetUsername,
                        salt = salt,
                        hash = hash,
                        createdAt = nowReg,
                        updatedAt = nowReg,
                    }
                    Storage.saveTable(config.paths.serverAccounts, accounts)
                    pushLog("Registered account: " .. targetUsername)
                elseif not Auth.verifyServer(tok, acct.salt, acct.hash) then
                    return
                end
            else
                Sessions.touch(authSession)
            end

            local x = tonumber(payload.x)
            local y = tonumber(payload.y)
            local z = tonumber(payload.z)
            if not x or not y or not z then return end
            if math.abs(x) > 30000000 or math.abs(y) > 30000000 or math.abs(z) > 30000000 then return end
            x = math.floor(x * 10 + 0.5) / 10
            y = math.floor(y * 10 + 0.5) / 10
            z = math.floor(z * 10 + 0.5) / 10
            local lower = targetUsername:lower()
            local now = Storage.nowEpoch()
            recordPhonePresence(targetUsername, senderID, now)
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
                local acct = accounts[lowerCheck]
                if not acct then
                    local hash, salt = Auth.hashForServer(tok)
                    accounts[lowerCheck] = {
                        username = targetUsername,
                        salt = salt,
                        hash = hash,
                        createdAt = now,
                        updatedAt = now,
                    }
                    Storage.saveTable(config.paths.serverAccounts, accounts)
                    pushLog("Registered account: " .. targetUsername)
                elseif not Auth.verifyServer(tok, acct.salt, acct.hash) then
                    return
                end
            else
                Sessions.touch(authSession, now)
            end
            recordPhonePresence(targetUsername, senderID, now)
            return
        end

        -- All remaining messages require a valid sender-bound session.
        local session = Sessions.authenticate(sessions, senderID, msg.sessionID)
        if not session then
            Transport.send(senderID, Protocol.makeError(msg.requestID, "auth_required", "Valid session required"))
            return
        end
        Sessions.touch(session)

        -- Duplicate request protection
        if mtype ~= "heartbeat" and msg.requestID then
            local isDup, cached = Sessions.checkDuplicate(session, msg.requestID)
            if isDup then
                Transport.send(senderID, cached)
                return
            end
        end

        -- Enforce spectator read-only permissions server-side.
        if session.status == "SPECTATING" and not Protocol.SPECTATOR_ALLOWED[mtype] then
            if mtype == "move_request" or mtype == "resign_request" or mtype == "draw_offer" or mtype == "draw_response" or mtype == "action_request" then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "forbidden", "Spectators have read-only access"))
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
            sendReply(senderID, session, msg.requestID, env)
            return
        end

        if mtype == "password_change_request" then
            local oldToken = payload.oldToken
            local newToken = payload.newToken
            if type(oldToken) ~= "string" or type(newToken) ~= "string" or #newToken < 16 then
                sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("password_change_result", {
                    message = "Invalid password data",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local lowerUser = session.username:lower()
            local acct = accounts[lowerUser]
            if not acct or not Auth.verifyServer(oldToken, acct.salt, acct.hash) then
                sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("password_change_result", {
                    message = "Current password incorrect",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local newHash, newSalt = Auth.hashForServer(newToken)
            acct.salt = newSalt
            acct.hash = newHash
            acct.updatedAt = Storage.nowEpoch()
            Storage.saveTable(config.paths.serverAccounts, accounts)
            pushLog("Password updated: " .. session.username)
            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("password_change_result", {
                message = "Password updated",
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "chat_history_request" then
            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("chat_history", {
                messages = chatHistory,
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "chat_send" then
            local text = type(payload.text) == "string" and payload.text:gsub("^%s+", ""):gsub("%s+$", "") or ""
            if text == "" then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "empty_message", "Message is empty"))
                return
            end
            local now = Storage.nowEpoch()
            if lastChatAt[session.sessionID] and (now - lastChatAt[session.sessionID]) < 500 then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "rate_limit", "Slow down a moment"))
                return
            end
            lastChatAt[session.sessionID] = now
            local entry = {
                id = Storage.randomId("msg"),
                sender = session.username,
                text = text:sub(1, 120),
                at = now,
            }
            chatHistory[#chatHistory + 1] = entry
            if #chatHistory > 40 then table.remove(chatHistory, 1) end
            Storage.saveTable(config.paths.serverChat, chatHistory)
            local broadcastEnv = Protocol.makeEnvelope("chat_message", entry, { success = true })
            for _, s in pairs(sessions.byId) do
                if s.connected then sendToSession(s, broadcastEnv) end
            end
            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("action_result", {
                message = "Sent",
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "mail_list_request" then
            local key = session.username:lower()
            local inbox = mailboxes[key] or {}
            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("mail_list", {
                messages = inbox,
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "mail_send" then
            local recipient = type(payload.to) == "string" and payload.to:gsub("^%s+", ""):gsub("%s+$", "") or ""
            local body = type(payload.body) == "string" and payload.body:gsub("^%s+", ""):gsub("%s+$", "") or ""
            local validName = Storage.isValidUsername(recipient)
            if not validName then
                sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("mail_result", {
                    message = "Invalid username",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            if body == "" then
                sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("mail_result", {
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
            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("mail_result", {
                message = "Sent to " .. recipient,
            }, { requestID = msg.requestID, success = true }))
            local onlineTarget = Sessions.findByUsername(sessions, recipient)
            if onlineTarget and onlineTarget.connected and onlineTarget.sessionID ~= session.sessionID then
                sendToSession(onlineTarget, Protocol.makeEnvelope("mail_result", {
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
            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("mail_result", {
                message = deleted and "Deleted" or "Not found",
            }, { requestID = msg.requestID, success = deleted }))
            return
        end

        if mtype == "msg_threads_request" then
            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_threads", {
                threads = buildThreadsFor(session),
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "msg_history_request" then
            local tid = type(payload.threadID) == "string" and payload.threadID or "global"
            local lower = session.username:lower()
            if not canAccessThread(tid, lower) then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "forbidden", "No access to chat"))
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
                    info.name = (dms[key] and dms[key].users and dms[key].users[peerKey]) or peerKey
                end
            end
            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_history", {
                thread = info,
                messages = getThreadMessages(tid),
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "msg_send" then
            local tid = type(payload.threadID) == "string" and payload.threadID or "global"
            local text = type(payload.text) == "string" and payload.text:gsub("^%s+", ""):gsub("%s+$", "") or ""
            if text == "" then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "empty_message", "Message is empty"))
                return
            end
            local now = Storage.nowEpoch()
            if lastChatAt[session.sessionID] and (now - lastChatAt[session.sessionID]) < 400 then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "rate_limit", "Slow down a moment"))
                return
            end
            local lower = session.username:lower()

            -- Allow starting a new DM directly by sending to "dm:<target>" or passing payload.peer
            if payload.peer and type(payload.peer) == "string" then
                local peer = payload.peer:gsub("^%s+", ""):gsub("%s+$", "")
                if not Storage.isValidUsername(peer) then
                    sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "bad_user", "Invalid username"))
                    return
                end
                if peer:lower() == lower then
                    sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "self_dm", "Pick another player"))
                    return
                end
                tid = dmThreadId(session.username, peer)
                local key = tid:sub(4)
                if not dms[key] then
                    dms[key] = { users = { [lower] = session.username, [peer:lower()] = peer }, messages = {} }
                end
            end

            if not canAccessThread(tid, lower) then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "forbidden", "Not a member of this chat"))
                return
            end

            lastChatAt[session.sessionID] = now
            local entry = {
                id = Storage.randomId("m"),
                threadID = tid,
                sender = session.username,
                text = text:sub(1, 160),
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
                    sendToSession(ms, pushEnv)
                    sentComputers[ms.computerID] = true
                end
                local pp = phonePresence[userLower]
                if pp and pp.computerID and (now - (pp.lastSeen or 0)) <= 90000 and not sentComputers[pp.computerID] then
                    Transport.send(pp.computerID, pushEnv)
                    sentComputers[pp.computerID] = true
                end
            end

            if tid == "global" then
                chatHistory[#chatHistory + 1] = entry
                if #chatHistory > 60 then table.remove(chatHistory, 1) end
                Storage.saveTable(config.paths.serverChat, chatHistory)
                local legacyEnv = Protocol.makeEnvelope("chat_message", entry, { success = true })
                for _, s in pairs(sessions.byId) do
                    if s.connected then
                        sendToSession(s, pushEnv)
                        sendToSession(s, legacyEnv)
                        if s.computerID then sentComputers[s.computerID] = true end
                    end
                end
                for _, pp in pairs(phonePresence) do
                    if pp.computerID and (now - (pp.lastSeen or 0)) <= 90000 and not sentComputers[pp.computerID] then
                        Transport.send(pp.computerID, pushEnv)
                        sentComputers[pp.computerID] = true
                    end
                end
            elseif groups[tid] then
                local g = groups[tid]
                if not g.messages then g.messages = {} end
                g.messages[#g.messages + 1] = entry
                if #g.messages > 60 then table.remove(g.messages, 1) end
                Storage.saveTable(config.paths.serverGroups, groups)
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
                Storage.saveTable(config.paths.serverDms, dms)
                deliverNotifyToUser(a)
                if b ~= a then deliverNotifyToUser(b) end
            end

            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("action_result", {
                message = "Sent",
                threadID = tid,
            }, { requestID = msg.requestID, success = true }))
            return
        end

        if mtype == "msg_create_group" then
            local name = type(payload.name) == "string" and payload.name:gsub("^%s+", ""):gsub("%s+$", "") or ""
            if #name < 1 then
                sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_group_result", {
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
            groups[gid] = {
                id = gid,
                name = name,
                members = members,
                messages = {},
                createdBy = session.username,
                createdAt = Storage.nowEpoch(),
            }
            Storage.saveTable(config.paths.serverGroups, groups)
            pushLog("Group created: " .. name .. " (" .. session.username .. ")")
            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_group_result", {
                message = "Created " .. name,
                threadID = gid,
                threads = buildThreadsFor(session),
            }, { requestID = msg.requestID, success = true }))
            -- Notify added online members
            for mk in pairs(members) do
                if mk ~= session.username:lower() then
                    local ms = Sessions.findByUsername(sessions, mk)
                    if ms and ms.connected then
                        sendToSession(ms, Protocol.makeEnvelope("msg_threads", { threads = buildThreadsFor(ms) }, { success = true }))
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
                sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_group_result", {
                    message = "Group not found",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            local newUser = type(payload.username) == "string" and payload.username:gsub("^%s+", ""):gsub("%s+$", "") or ""
            if not Storage.isValidUsername(newUser) then
                sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_group_result", {
                    message = "Invalid username",
                }, { requestID = msg.requestID, success = false }))
                return
            end
            g.members[newUser:lower()] = newUser
            Storage.saveTable(config.paths.serverGroups, groups)
            local ms = Sessions.findByUsername(sessions, newUser)
            if ms and ms.connected then
                sendToSession(ms, Protocol.makeEnvelope("msg_threads", { threads = buildThreadsFor(ms) }, { success = true }))
            end
            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_group_result", {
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
                sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_group_result", {
                    message = "Left group",
                    threads = buildThreadsFor(session),
                }, { requestID = msg.requestID, success = true }))
            else
                sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("msg_group_result", {
                    message = "Group not found",
                }, { requestID = msg.requestID, success = false }))
            end
            return
        end

        -- (gps_update is handled above for both session & authenticated background tracking)

        if mtype == "gps_list_request" then
            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("gps_list", {
                locations = buildGpsList(),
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
                    }
                end
            end
            table.sort(online, function(a, b) return a.username:lower() < b.username:lower() end)

            local leaders = {}
            for _, stats in pairs(playerStats) do
                if type(stats) == "table" and stats.username then
                    leaders[#leaders + 1] = {
                        username = stats.username,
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

            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("directory_snapshot", {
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
            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("wordle_state", buildWordlePayload(session.username, mode), {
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
                sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("wordle_state", buildWordlePayload(session.username, mode), {
                    requestID = msg.requestID,
                    success = true,
                }))
                return
            end
            local okWord, cleanOrErr = Wordle.isValidGuess(payload.guess)
            if not okWord then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "invalid_word", cleanOrErr))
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
                    pushLog(session.username .. " solved Daily Wordle in " .. tostring(#cur.guesses) .. "/6")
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
            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("wordle_state", buildWordlePayload(session.username, mode), {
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
            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("wordle_state", buildWordlePayload(session.username, "infinite"), {
                requestID = msg.requestID,
                success = true,
            }))
            return
        end

        if mtype == "lobby_create_request" then
            if not config.server.allowPlayerCreatedLobbies then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "disabled", "Lobby creation is disabled"))
                return
            end
            local gameID = payload.gameID or "any"
            if gameID ~= "any" and not Registry.get(gameID) then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "unknown_game", "Game not installed on server"))
                return
            end
            local newLobby, lErr = Lobby.create(lobbies, { gameID = "any" })
            if not newLobby then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "lobby_error", lErr))
                return
            end
            Cluster.assignLobby(cluster, newLobby)
            ServerPersistence.saveHubState(lobbies)
            pushLog("Created " .. newLobby.name .. " (" .. gameID .. ")")
            sendLobbyList(senderID, msg.requestID)
            broadcastLobbyList()
            return
        end

        if mtype == "lobby_join_request" then
            local ok, lobbyOrErr = Lobby.join(lobbies, msg.lobbyID or payload.lobbyID, session)
            if not ok then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "lobby_error", lobbyOrErr))
                return
            end
            local snap = Lobby.buildSnapshot(lobbyOrErr, Registry, sessions, Sessions, challenges, Challenges)
            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("lobby_snapshot", snap, {
                requestID = msg.requestID,
                gameID = lobbyOrErr.gameID,
                lobbyID = lobbyOrErr.id,
                success = true,
            }))
            broadcastLobby(lobbyOrErr)
            broadcastLobbyList()
            return
        end

        if mtype == "lobby_leave_request" then
            local lid = msg.lobbyID or payload.lobbyID or session.lobbyID
            Challenges.cancelFor(challenges, session.sessionID, sessions, Sessions)
            if session.spectatingMatchID then
                local sl, sm = findMatchInLobbies(session.spectatingMatchID)
                if sl and sm then
                    local spPlugin = Registry.get(sm.gameID or sl.gameID)
                    if spPlugin then
                        spPlugin.onAction(sm, session, "spectate_leave", {})
                        broadcastMatch(sm, spPlugin, "spectator_update", session.username .. " stopped spectating")
                    end
                end
                session.spectatingMatchID = nil
            end
            if lid then
                local lobby = Lobby.get(lobbies, lid)
                if lobby then
                    Lobby.leave(lobbies, lid, session)
                    broadcastLobby(lobby)
                end
            end
            if session.status == "SPECTATING" or session.status == "CHALLENGED" then
                session.status = "AVAILABLE"
            end
            sendLobbyList(senderID, msg.requestID)
            broadcastLobbyList()
            return
        end

        if mtype == "leave_request" or mtype == "disconnect_notice" then
            Challenges.cancelFor(challenges, session.sessionID, sessions, Sessions)
            if session.activeMatchID then
                local l, m = findMatchInLobbies(session.activeMatchID)
                if l and m then
                    local plugin = Registry.get(m.gameID or l.gameID)
                    if plugin and plugin.onDisconnect then
                        plugin.onDisconnect(m, session.sessionID, Storage.nowEpoch())
                        broadcastMatch(m, plugin, "position_update", session.username .. " disconnected")
                    end
                end
            end
            if session.spectatingMatchID then
                local l, m = findMatchInLobbies(session.spectatingMatchID)
                if l and m then
                    local plugin = Registry.get(m.gameID or l.gameID)
                    if plugin then
                        plugin.onAction(m, session, "spectate_leave", {})
                        broadcastMatch(m, plugin, "spectator_update", session.username .. " left")
                    end
                end
                session.spectatingMatchID = nil
            end
            local prevLobby = session.lobbyID and Lobby.get(lobbies, session.lobbyID) or nil
            if prevLobby then Lobby.leave(lobbies, prevLobby.id, session) end
            Sessions.markDisconnected(session, Storage.nowEpoch())
            if prevLobby then
                broadcastLobby(prevLobby)
                broadcastLobbyList()
            end
            pushLog("Left: " .. session.username)
            return
        end

        if mtype == "challenge_request" then
            local lobby = Lobby.get(lobbies, msg.lobbyID or session.lobbyID)
            if not lobby then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "no_lobby", "Join a lobby first"))
                return
            end
            local target = Sessions.findByUsername(sessions, payload.target)
            if not target then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "not_found", "Player not found"))
                return
            end
            if target.lobbyID ~= lobby.id then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "wrong_lobby", "Player is in another lobby"))
                return
            end
            local requestedGame = payload.gameID or msg.gameID or ((lobby.gameID ~= "any") and lobby.gameID or "chess")
            if not Registry.get(requestedGame) then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "unknown_game", "Game not installed on server"))
                return
            end
            local ch, chErr = Challenges.create(challenges, lobby.id, requestedGame, session, target)
            if not ch then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "challenge_error", chErr))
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
            sendReply(senderID, session, msg.requestID, update)
            sendToSession(target, Protocol.makeEnvelope("challenge_received", {
                id = ch.id,
                challenger = ch.challengerUsername,
                gameID = ch.gameID,
                lobbyID = lobby.id,
                expiresAt = ch.expiresAt,
            }, { lobbyID = lobby.id, gameID = ch.gameID }))
            broadcastLobby(lobby)
            return
        end

        if mtype == "challenge_response" then
            local ch, cErr = Challenges.respond(challenges, payload.challengeID, session.sessionID, payload.accepted == true, sessions, Sessions)
            if not ch then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "challenge_error", cErr))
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
            sendReply(senderID, session, msg.requestID, updateEnv)
            if challenger then sendToSession(challenger, updateEnv) end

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

                    pushLog("Match " .. match.id .. ": " .. whiteP.username .. " vs " .. blackP.username)
                    broadcastMatch(match, plugin, "match_start", "Match started")
                    broadcastLobby(lobby)
                end
            elseif lobby then
                broadcastLobby(lobby)
            end
            return
        end

        if mtype == "spectate_request" then
            local lobby, match = findMatchInLobbies(msg.matchID or payload.matchID)
            if not lobby or not match then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "not_found", "Match not found"))
                return
            end
            local plugin = Registry.get(match.gameID or lobby.gameID)
            if not plugin or not plugin.supportsSpectators then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "unsupported", "Spectating unavailable"))
                return
            end
            if session.activeMatchID then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "busy", "Leave your active match first"))
                return
            end
            if payload.leave then
                plugin.onAction(match, session, "spectate_leave", {})
                session.status = "AVAILABLE"
                session.spectatingMatchID = nil
                broadcastMatch(match, plugin, "spectator_update", session.username .. " stopped spectating")
                if lobby then broadcastLobby(lobby) end
                return
            end
            Lobby.join(lobbies, lobby.id, session)
            plugin.onAction(match, session, "spectate_join", {})
            session.status = "SPECTATING"
            session.spectatingMatchID = match.id
            local snap = plugin.getPublicSnapshot(match)
            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope("spectator_update", snap, {
                requestID = msg.requestID,
                gameID = match.gameID or lobby.gameID,
                lobbyID = lobby.id,
                matchID = match.id,
                success = true,
            }))
            broadcastMatch(match, plugin, "spectator_update", session.username .. " joined as spectator")
            broadcastLobby(lobby)
            return
        end

        -- Game match actions (moves, resign, draw, rematch, generic plugin actions)
        if mtype == "move_request" or mtype == "resign_request" or mtype == "draw_offer"
            or mtype == "draw_response" or mtype == "rematch_request" or mtype == "action_request" then
            local matchID = msg.matchID or session.activeMatchID
            local lobby, match = findMatchInLobbies(matchID)
            if not lobby or not match then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "not_found", "Active match not found"))
                return
            end
            local plugin = Registry.get(match.gameID or lobby.gameID)
            if not plugin then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "plugin_missing", "Game plugin unavailable"))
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
                sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope(resultType, {
                    message = outcome.error,
                    code = outcome.code,
                }, { requestID = msg.requestID, lobbyID = lobby.id, matchID = match.id, success = false }))
                return
            end

            sendReply(senderID, session, msg.requestID, Protocol.makeEnvelope(resultType, {
                message = outcome.message or "OK",
            }, { requestID = msg.requestID, lobbyID = lobby.id, matchID = match.id, success = true }))

            if outcome.rematch then
                local newM = outcome.rematch
                lobby.matches[newM.id] = newM
                local ws = Sessions.get(sessions, newM.white.sessionID)
                local bs = Sessions.get(sessions, newM.black.sessionID)
                if ws then ws.activeMatchID = newM.id; ws.status = "IN GAME" end
                if bs then bs.activeMatchID = newM.id; bs.status = "IN GAME" end
                pushLog("Rematch " .. newM.id .. ": " .. newM.white.username .. " vs " .. newM.black.username)
                broadcastMatch(newM, plugin, "match_start", outcome.message)
                broadcastLobby(lobby)
                return
            end

            if outcome.ended then
                local snap = plugin.getPublicSnapshot(match)
                ServerPersistence.recordCompletedMatch(playerStats, match, snap)
                local ws = match.white and Sessions.get(sessions, match.white.sessionID) or nil
                local bs = match.black and Sessions.get(sessions, match.black.sessionID) or nil
                if ws and ws.connected then ws.status = "AVAILABLE" end
                if bs and bs.connected then bs.status = "AVAILABLE" end
                pushLog("Ended " .. match.id .. ": " .. tostring(match.result))
            end

            if outcome.stateChanged then
                broadcastMatch(match, plugin, outcome.eventType or "position_update", outcome.message)
                broadcastLobby(lobby)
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
    announceServer()
    renderConsole()

    while true do
        local event, a, b, c, d = os.pullEvent()

        if event == "rednet_message" then
            local senderID, message, protocol = a, b, c
            if protocol == config.network.hubProtocol or protocol == config.network.legacyProtocol then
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
                end
                renderConsole()
            end

        elseif event == "modem_message" then
            local side, channel, _, message = a, b, c, d
            if side == Transport.getWiredSide() and channel == config.network.clusterChannel then
                Cluster.handleMessage(cluster, message, function(workerMsg)
                    if workerMsg.type == "lobby_broadcast" then
                        local l = Lobby.get(lobbies, workerMsg.lobbyID)
                        if l then broadcastLobby(l) end
                    end
                end)
                renderConsole()
            end

        elseif event == "timer" then
            local now = Storage.nowEpoch()
            if a == announceTimer then
                announceServer()
                announceTimer = os.startTimer(config.network.serverAnnounceInterval)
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

                -- Sweep wired cluster workers and fail over dead ones back to Hub.
                local failed = Cluster.sweep(cluster, lobbies, now)
                for i = 1, #failed do
                    pushLog("Failover to Hub: " .. failed[i])
                    local l = Lobby.get(lobbies, failed[i])
                    if l then broadcastLobby(l) end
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

        elseif event == "http_success" and pendingManifestUrl and a == pendingManifestUrl then
            pendingManifestUrl = nil
            local raw = nil
            pcall(function()
                raw = b.readAll()
                b.close()
            end)
            if raw then
                local uOk, Updater = pcall(require, "pebble.os.updater")
                if uOk and Updater and Updater.parseManifest then
                    local info = Updater.parseManifest(raw, "hub")
                    if info and type(info.changed) == "table" and #info.changed > 0 then
                        pushLog("Auto-updating to v" .. info.version .. "...")
                        renderConsole()
                        ServerPersistence.saveHubState(lobbies)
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
            local ch = tostring(a):lower()
            if ch == "q" then
                pushLog("Shutting down Home Server Hub")
                break
            elseif ch == "l" then
                local nl, lErr = Lobby.create(lobbies, { gameID = "any" })
                if nl then
                    Cluster.assignLobby(cluster, nl)
                    ServerPersistence.saveHubState(lobbies)
                    broadcastLobbyList()
                    pushLog("Added " .. nl.name)
                else
                    pushLog(tostring(lErr))
                end
                renderConsole()
            elseif ch == "g" then
                consoleView = (consoleView == "gps") and "lobbies" or "gps"
                renderConsole()
            elseif ch == "u" then
                ServerPersistence.saveHubState(lobbies)
                local uOk, Updater = pcall(require, "pebble.os.updater")
                if uOk and Updater then
                    Updater.autoCheckAndUpdate("hub", true)
                else
                    pushLog("Updater module missing")
                end
                renderConsole()
            elseif ch == "r" then
                renderConsole()
            end

        elseif event == "terminate" then
            pushLog("Terminated by operator")
            break
        end
    end

    ServerPersistence.saveHubState(lobbies)
    Transport.closeAll()
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    print("Pebble Home Server stopped.")
end

return Hub

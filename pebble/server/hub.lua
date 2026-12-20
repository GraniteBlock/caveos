-- pebble/server/hub.lua
-- Authoritative Pebble Home Server Hub.
-- Hosts 3+ concurrent game lobbies over an Ender Modem (Rednet) and optionally
-- distributes lobby execution to wired Worker Computers with automatic failover.

local config = require("pebble.shared.config")
local Storage = require("pebble.shared.storage")
local Transport = require("pebble.shared.transport")
local Protocol = require("pebble.shared.protocol")
local Registry = require("pebble.server.games.plugin_registry")
local Sessions = require("pebble.server.sessions")
local Challenges = require("pebble.server.challenges")
local Lobby = require("pebble.server.lobby")
local Cluster = require("pebble.server.cluster")
local ServerPersistence = require("pebble.server.persistence")
local Console = require("pebble.server.console")

local Hub = {}

function Hub.run()
    math.randomseed(Storage.nowEpoch() % 2147483647)

    local wirelessOk, wirelessInfo = Transport.openWireless()
    local wiredOk, wiredInfo = Transport.openWired()
    if wirelessOk then
        Transport.hostServer(config.network.serverHostname)
    end

    Registry.loadDefaults()

    local sessions = Sessions.new()
    local challenges = Challenges.new()
    local lobbies = Lobby.newManager()
    local cluster = Cluster.new()
    local playerStats = ServerPersistence.loadPlayers()
    local logs = {}

    local function pushLog(msg)
        logs[#logs + 1] = tostring(msg)
        if #logs > 8 then table.remove(logs, 1) end
        Storage.log("INFO", msg)
    end

    -- Restore configured lobbies, then guarantee at least 3 default lobbies.
    local savedState = ServerPersistence.loadHubState()
    if savedState and type(savedState.lobbies) == "table" then
        for i = 1, #savedState.lobbies do
            local entry = savedState.lobbies[i]
            if entry.gameID and Registry.get(entry.gameID) then
                Lobby.create(lobbies, { id = entry.id, name = entry.name, gameID = entry.gameID })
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

    local function renderConsole()
        local state = {
            computerID = os.getComputerID and os.getComputerID() or 0,
            wirelessSide = wirelessOk and wirelessInfo or nil,
            wiredSide = wiredOk and wiredInfo or nil,
            workers = Cluster.listWorkers(cluster),
            onlineCount = Sessions.countOnline(sessions),
            lobbies = Lobby.listSummaries(lobbies, Registry, sessions, Sessions),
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
            local session, regErr, reconnected = Sessions.register(sessions, senderID, payload.username, msg.sessionID)
            if not session then
                Transport.send(senderID, Protocol.makeEnvelope("join_result", {
                    message = regErr,
                }, { requestID = msg.requestID, success = false }))
                return
            end

            local resumeSnap = nil
            local resumeLobby = nil
            if reconnected and session.activeMatchID then
                local l, m = findMatchInLobbies(session.activeMatchID)
                if l and m then
                    local plugin = Registry.get(l.gameID)
                    if plugin and plugin.onReconnect then
                        plugin.onReconnect(m, session.sessionID, senderID, Storage.nowEpoch())
                    end
                    if plugin then
                        resumeSnap = plugin.getPublicSnapshot(m)
                        resumeLobby = l.id
                        broadcastMatch(m, plugin, "position_update", session.username .. " reconnected")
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

        if mtype == "lobby_create_request" then
            if not config.server.allowPlayerCreatedLobbies then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "disabled", "Lobby creation is disabled"))
                return
            end
            local gameID = payload.gameID or config.server.defaultGameId
            if not Registry.get(gameID) then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "unknown_game", "Game not installed on server"))
                return
            end
            local newLobby, lErr = Lobby.create(lobbies, {
                gameID = gameID,
                name = type(payload.name) == "string" and payload.name:sub(1, 16) or nil,
            })
            if not newLobby then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "lobby_error", lErr))
                return
            end
            Cluster.assignLobby(cluster, newLobby)
            ServerPersistence.saveHubState(lobbies)
            pushLog("Created " .. newLobby.name .. " (" .. gameID .. ")")
            sendLobbyList(senderID, msg.requestID)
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
            return
        end

        if mtype == "lobby_leave_request" then
            local lid = msg.lobbyID or session.lobbyID
            if lid then
                Challenges.cancelFor(challenges, session.sessionID, sessions, Sessions)
                local lobby = Lobby.get(lobbies, lid)
                if lobby then
                    Lobby.leave(lobbies, lid, session)
                    broadcastLobby(lobby)
                end
            end
            if session.status == "SPECTATING" then
                session.status = "AVAILABLE"
                session.spectatingMatchID = nil
            end
            sendLobbyList(senderID, msg.requestID)
            return
        end

        if mtype == "leave_request" or mtype == "disconnect_notice" then
            Challenges.cancelFor(challenges, session.sessionID, sessions, Sessions)
            if session.activeMatchID then
                local l, m = findMatchInLobbies(session.activeMatchID)
                if l and m then
                    local plugin = Registry.get(l.gameID)
                    if plugin and plugin.onDisconnect then
                        plugin.onDisconnect(m, session.sessionID, Storage.nowEpoch())
                        broadcastMatch(m, plugin, "position_update", session.username .. " disconnected")
                    end
                end
            end
            if session.spectatingMatchID then
                local l, m = findMatchInLobbies(session.spectatingMatchID)
                if l and m then
                    local plugin = Registry.get(l.gameID)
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
            if prevLobby then broadcastLobby(prevLobby) end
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
            local ch, chErr = Challenges.create(challenges, lobby.id, lobby.gameID, session, target)
            if not ch then
                sendReply(senderID, session, msg.requestID, Protocol.makeError(msg.requestID, "challenge_error", chErr))
                return
            end
            local update = Protocol.makeEnvelope("challenge_update", {
                id = ch.id,
                challenger = ch.challengerUsername,
                target = ch.targetUsername,
                status = ch.status,
                expiresAt = ch.expiresAt,
            }, { requestID = msg.requestID, lobbyID = lobby.id, gameID = lobby.gameID, success = true })
            sendReply(senderID, session, msg.requestID, update)
            sendToSession(target, Protocol.makeEnvelope("challenge_received", {
                id = ch.id,
                challenger = ch.challengerUsername,
                gameID = lobby.gameID,
                lobbyID = lobby.id,
                expiresAt = ch.expiresAt,
            }, { lobbyID = lobby.id, gameID = lobby.gameID }))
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
                status = ch.status,
                message = cErr,
            }, { requestID = msg.requestID, lobbyID = ch.lobbyID, gameID = ch.gameID, success = cErr == nil })
            sendReply(senderID, session, msg.requestID, updateEnv)
            if challenger then sendToSession(challenger, updateEnv) end

            if ch.status == "accepted" and lobby and challenger and target then
                local plugin = Registry.get(lobby.gameID)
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
            local plugin = Registry.get(lobby.gameID)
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
                gameID = lobby.gameID,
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
            local plugin = Registry.get(lobby.gameID)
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

    -- Timers: announce every 8s, sweep heartbeats/challenges/workers every 2s.
    local announceTimer = os.startTimer(config.network.serverAnnounceInterval)
    local sweepTimer = os.startTimer(2)
    announceServer()
    renderConsole()

    while true do
        local event, a, b, c, d = os.pullEvent()

        if event == "rednet_message" then
            local senderID, message, protocol = a, b, c
            if protocol == config.network.hubProtocol or protocol == config.network.legacyProtocol then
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
                            local plugin = Registry.get(l.gameID)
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
                    local plugin = l and Registry.get(l.gameID)
                    if l and plugin and plugin.onTick then
                        for _, m in pairs(l.matches) do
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

                -- Sweep wired cluster workers and fail over dead ones back to Hub.
                local failed = Cluster.sweep(cluster, lobbies, now)
                for i = 1, #failed do
                    pushLog("Failover to Hub: " .. failed[i])
                    local l = Lobby.get(lobbies, failed[i])
                    if l then broadcastLobby(l) end
                end

                renderConsole()
                sweepTimer = os.startTimer(2)
            end

        elseif event == "key" then
            if a == keys.q then
                pushLog("Shutting down Home Server Hub")
                break
            elseif a == keys.l then
                local nl, lErr = Lobby.create(lobbies, { gameID = config.server.defaultGameId })
                if nl then
                    Cluster.assignLobby(cluster, nl)
                    ServerPersistence.saveHubState(lobbies)
                    pushLog("Added " .. nl.name)
                else
                    pushLog(tostring(lErr))
                end
                renderConsole()
            elseif a == keys.r then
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

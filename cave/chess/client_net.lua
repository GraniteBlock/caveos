-- cave/chess/client_net.lua
-- Rednet client strictly for connecting Pocket Computers (or Monitors) to a Cave Home Server.
-- No local multiplayer fallback: all matches run through Cave Servers.

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")
local Transport = require("cave.shared.transport")
local Protocol = require("cave.shared.protocol")

local ClientNet = {}

function ClientNet.new()
    return {
        serverID = nil,
        serverName = nil,
        sessionID = nil,
        username = nil,
        connected = false,
        lobbyID = nil,
        games = {},
        lobbies = {},
        lastSnapshot = nil,
        lastMatch = nil,
        pendingChallenge = nil,
        profile = nil,
        statusMessage = "",
    }
end

function ClientNet.ensureModem()
    if Transport.hasWireless() then return true, Transport.getWirelessSide() end
    return Transport.openWireless()
end

-- Discovers Home Server via rednet.lookup first, falling back to listening for server_announcement.
function ClientNet.discover(timeoutSec)
    local ok, err = ClientNet.ensureModem()
    if not ok then return nil, err end

    local found = Transport.lookupServer(config.network.serverHostname)
    if found then return found end

    local deadline = os.startTimer(timeoutSec or 4)
    while true do
        local ev, a, b, c = os.pullEvent()
        if ev == "rednet_message" then
            local senderID, msg, proto = a, b, c
            if (proto == config.network.hubProtocol
                or proto == config.network.legacyProtocol
                or proto == config.network.legacyPebbleHubProtocol
                or proto == config.network.legacyPebbleProtocol)
                and type(msg) == "table" and msg.type == "server_announcement" then
                return senderID, msg.payload and msg.payload.name
            end
        elseif ev == "timer" and a == deadline then
            return nil, "No Cave Server found"
        end
    end
end

function ClientNet.send(net, msgType, payload, opts)
    if not net.serverID then return false, "Not connected to server" end
    opts = opts or {}
    opts.sessionID = opts.sessionID or net.sessionID
    opts.lobbyID = opts.lobbyID or net.lobbyID
    local env = Protocol.makeEnvelope(msgType, payload, opts)
    local ok, err = Transport.send(net.serverID, env)
    if not ok then return false, err end
    return true, env.requestID
end

function ClientNet.connectAndJoin(net, username, timeoutSec, authToken)
    local serverID, discErr = ClientNet.discover(timeoutSec or 4)
    if not serverID then
        net.connected = false
        return false, discErr
    end
    net.serverID = serverID

    local ok, reqID = ClientNet.send(net, "join_request", {
        username = username,
        authToken = authToken,
    }, {
        sessionID = net.sessionID,
    })
    if not ok then return false, reqID end

    local timer = os.startTimer(5)
    while true do
        local ev, a, b, c = os.pullEvent()
        if ev == "rednet_message" then
            local senderID, msg, proto = a, b, c
            if senderID == serverID
                and (proto == config.network.hubProtocol
                    or proto == config.network.legacyProtocol
                    or proto == config.network.legacyPebbleHubProtocol
                    or proto == config.network.legacyPebbleProtocol)
                and type(msg) == "table" and msg.type == "join_result" and msg.requestID == reqID then
                if msg.success then
                    local p = msg.payload or {}
                    net.sessionID = p.sessionID
                    net.username = p.username
                    net.serverName = p.serverName or config.network.serverDisplayName
                    net.games = p.games or {}
                    net.lobbies = p.lobbies or {}
                    net.profile = p.profile
                    net.connected = true
                    if p.resumeMatch then
                        net.lastMatch = p.resumeMatch
                        net.lobbyID = p.resumeLobbyID
                    end
                    local okG, GpsClient = pcall(require, "cave.os.gps_client")
                    if okG and GpsClient then
                        local fx = GpsClient.getLastFix() or GpsClient.locate(0.6)
                        if fx then
                            ClientNet.send(net, "gps_update", { sharing = true, x = fx.x, y = fx.y, z = fx.z })
                        end
                    end
                    return true, p
                else
                    local p = msg.payload or {}
                    return false, p.message or "Join rejected", p.code
                end
            end
        elseif ev == "timer" and a == timer then
            return false, "Server did not respond"
        end
    end
end

function ClientNet.handleIncoming(net, senderID, msg)
    if senderID ~= net.serverID then return nil end
    if type(msg) ~= "table" then return nil end

    local t = msg.type
    local p = msg.payload or {}

    if t == "lobby_list" then
        net.lobbies = p.lobbies or {}
        if p.games then net.games = p.games end
        return "lobby_list", p
    elseif t == "lobby_snapshot" then
        net.lobbyID = p.lobbyID or net.lobbyID
        net.lastSnapshot = p
        if type(p.challenges) == "table" and net.username then
            local foundCh = nil
            local myLower = tostring(net.username):lower()
            for i = 1, #p.challenges do
                local ch = p.challenges[i]
                if ch and tostring(ch.target or ""):lower() == myLower and ch.status == "pending" then
                    foundCh = ch
                    break
                end
            end
            net.pendingChallenge = foundCh
        end
        return "lobby_snapshot", p
    elseif t == "challenge_received" then
        net.pendingChallenge = p
        local gTag = p.gameID and (" (" .. tostring(p.gameID) .. ")") or ""
        net.statusMessage = tostring(p.challenger) .. " challenged you" .. gTag
        return "challenge_received", p
    elseif t == "challenge_update" then
        if net.pendingChallenge and net.pendingChallenge.id == p.id and p.status ~= "pending" then
            net.pendingChallenge = nil
        end
        if p.status == "declined" then net.statusMessage = "Challenge declined"
        elseif p.status == "expired" then net.statusMessage = "Challenge expired"
        elseif p.message then net.statusMessage = p.message end
        return "challenge_update", p
    elseif t == "match_start" then
        net.pendingChallenge = nil
        net.lastMatch = p
        net.statusMessage = "Match started"
        return "match_start", p
    elseif t == "position_update" or t == "spectator_update" or t == "rematch_update" then
        net.lastMatch = p
        if p.eventMessage then net.statusMessage = p.eventMessage end
        return t, p
    elseif t == "move_result" or t == "action_result" then
        if p.message then net.statusMessage = p.message end
        return t, msg
    elseif t == "msg_received" then
        local okN, Notify = pcall(require, "cave.os.notify")
        if okN and Notify then Notify.pushFromEnvelope(msg, net.username) end
        return "msg_received", p
    elseif t == "profile_snapshot" then
        net.profile = p
        return "profile_snapshot", p
    elseif t == "error" then
        net.statusMessage = p.message or "Error"
        return "error", p
    end
    return nil
end

function ClientNet.disconnect(net)
    if net.connected and net.serverID and net.sessionID then
        ClientNet.send(net, "disconnect_notice", {})
    end
    net.connected = false
    Storage.log("INFO", "Disconnected from Cave Server")
end

return ClientNet

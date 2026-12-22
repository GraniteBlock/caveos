-- cave/os/gps_client.lua
-- Safe CC:Tweaked GPS helper for CaveOS phones.
-- Calls gps.locate() against 4 chunk-loaded GPS host towers in the same dimension.
-- Fails cleanly (returns nil) when towers are not built yet.

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")
local Transport = require("cave.shared.transport")
local Protocol = require("cave.shared.protocol")

local GpsClient = {}

local lastFix = nil
local cachedHubID = nil
local lastLookupAt = 0
local lastPushedFix = nil
local lastPushAt = 0

local function resolveHubID()
    local now = os.epoch and os.epoch("utc") or 0
    if not cachedHubID or (now - lastLookupAt) >= 60000 then
        local found = Transport.lookupServer(config.network.serverHostname)
        if found then
            cachedHubID = found
        elseif not cachedHubID and config.paths and config.paths.lastHub then
            local ok, data = pcall(Storage.loadTable, config.paths.lastHub, nil)
            if ok and type(data) == "table" and type(data.serverID) == "number" then
                cachedHubID = data.serverID
            end
        end
        lastLookupAt = now
    end
    return cachedHubID, now
end

function GpsClient.getLastFix()
    return lastFix
end

function GpsClient.locate(timeoutSec)
    if not gps or not gps.locate then return nil end
    if not Transport.hasWireless() then
        local ok = Transport.openWireless()
        if not ok then return nil end
    end
    local ok, x, y, z = pcall(gps.locate, timeoutSec or 1.2)
    if ok and type(x) == "number" and type(y) == "number" and type(z) == "number" then
        lastFix = {
            x = math.floor(x * 10 + 0.5) / 10,
            y = math.floor(y * 10 + 0.5) / 10,
            z = math.floor(z * 10 + 0.5) / 10,
            at = os.epoch and os.epoch("utc") or 0,
        }
        return lastFix
    end
    return nil
end

function GpsClient.sendToNet(net, settings, ClientNet, forceLocate)
    if not net or not net.connected then return nil end
    local fix = forceLocate and GpsClient.locate(1.2) or (lastFix or GpsClient.locate(1.0))
    if fix then
        ClientNet.send(net, "gps_update", {
            sharing = true,
            x = fix.x,
            y = fix.y,
            z = fix.z,
        })
        lastPushedFix = { x = fix.x, y = fix.y, z = fix.z }
        lastPushAt = os.epoch and os.epoch("utc") or 0
    end
    return fix
end

GpsClient.CHECK_INTERVAL = 2
GpsClient.FAIL_BACKOFF = 10
GpsClient.MIN_MOVE_BLOCKS = 3
GpsClient.KEEP_ALIVE_MS = 60000

-- Returns true if the fix moved >= minMove blocks (Euclidean 3D) or keepAliveMs elapsed.
function GpsClient.shouldSendFix(prevFix, curFix, lastSentAt, nowMs, minMove, keepAliveMs)
    if not curFix then return false end
    if not prevFix then return true end
    local dx = (tonumber(curFix.x) or 0) - (tonumber(prevFix.x) or 0)
    local dy = (tonumber(curFix.y) or 0) - (tonumber(prevFix.y) or 0)
    local dz = (tonumber(curFix.z) or 0) - (tonumber(prevFix.z) or 0)
    local threshold = minMove or GpsClient.MIN_MOVE_BLOCKS
    if (dx * dx + dy * dy + dz * dz) >= (threshold * threshold) then
        return true
    end
    local keep = keepAliveMs or GpsClient.KEEP_ALIVE_MS
    if ((nowMs or 0) - (lastSentAt or 0)) >= keep then
        return true
    end
    return false
end

-- Always-on background reporter used on the Home Screen and between apps.
-- Returns: fix (or nil), sent (boolean), moved (boolean)
function GpsClient.pushBackgroundFix(settings, timeoutSec)
    if not settings or not settings.username or settings.username == "" then return nil, false, false end
    if not settings.authToken or #settings.authToken < 16 then return nil, false, false end
    if not Transport.hasWireless() then
        local ok = Transport.openWireless()
        if not ok then return nil, false, false end
    end

    local hubID, now = resolveHubID()
    local fix = GpsClient.locate(timeoutSec or 1.0)
    if not fix or not hubID then return fix, false, false end

    if GpsClient.shouldSendFix(lastPushedFix, fix, lastPushAt, now, GpsClient.MIN_MOVE_BLOCKS, GpsClient.KEEP_ALIVE_MS) then
        local env = Protocol.makeEnvelope("gps_update", {
            username = settings.username,
            authToken = settings.authToken,
            sharing = true,
            x = fix.x,
            y = fix.y,
            z = fix.z,
        })
        Transport.send(hubID, env)
        lastPushedFix = { x = fix.x, y = fix.y, z = fix.z }
        lastPushAt = now
        return fix, true, true
    end
    return fix, false, false
end

function GpsClient.pingPresence(settings)
    if not settings or not settings.username or settings.username == "" then return false end
    if not settings.authToken or #settings.authToken < 16 then return false end
    if not Transport.hasWireless() then
        local ok = Transport.openWireless()
        if not ok then return false end
    end
    local hubID = resolveHubID()
    if not hubID then
        Transport.broadcast(Protocol.makeEnvelope("discover_request", { version = config.version }))
        return false
    end
    local env = Protocol.makeEnvelope("notify_ping", {
        username = settings.username,
        authToken = settings.authToken,
    })
    Transport.send(hubID, env)
    return true
end

return GpsClient

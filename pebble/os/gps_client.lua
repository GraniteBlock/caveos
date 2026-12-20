-- pebble/os/gps_client.lua
-- Safe CC:Tweaked GPS helper for PebbleOS phones.
-- Calls gps.locate() against 4 chunk-loaded GPS host towers in the same dimension.
-- Fails cleanly (returns nil) when towers are not built yet.

local Transport = require("pebble.shared.transport")

local GpsClient = {}

local lastFix = nil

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
    if settings and settings.gpsShare == false then
        ClientNet.send(net, "gps_update", { sharing = false })
        return nil
    end
    local fix = forceLocate and GpsClient.locate(1.2) or (lastFix or GpsClient.locate(1.0))
    if fix then
        ClientNet.send(net, "gps_update", {
            sharing = true,
            x = fix.x,
            y = fix.y,
            z = fix.z,
        })
    end
    return fix
end

return GpsClient

-- pebble/shared/transport.lua
-- Clean peripheral discovery and isolation between:
--   1. Wireless / Ender Modem (public player traffic via Rednet)
--   2. Wired Modem (private Home Server cluster bus via direct channel)

local config = require("pebble.shared.config")

local Transport = {}

Transport.PROTOCOL = config.network.hubProtocol
Transport.HOSTNAME = config.network.serverHostname
Transport.CLUSTER_CHANNEL = config.network.clusterChannel

local wirelessSide = nil
local wiredSide = nil
local wiredModem = nil
local hosted = false

function Transport.findWirelessModem()
    if not peripheral or not peripheral.getNames then return nil, nil end
    local fallbackSide, fallbackModem = nil, nil
    for _, name in ipairs(peripheral.getNames()) do
        if peripheral.getType(name) == "modem" then
            local m = peripheral.wrap(name)
            if m and m.isWireless and m.isWireless() then
                -- Prefer Ender/interdimensional modem if present
                if name == "back" or name == "top" then
                    return name, m
                end
                if not fallbackSide then
                    fallbackSide, fallbackModem = name, m
                end
            end
        end
    end
    return fallbackSide, fallbackModem
end

function Transport.findWiredModem()
    if not peripheral or not peripheral.getNames then return nil, nil end
    for _, name in ipairs(peripheral.getNames()) do
        if peripheral.getType(name) == "modem" then
            local m = peripheral.wrap(name)
            if m and m.isWireless and not m.isWireless() then
                return name, m
            end
        end
    end
    return nil, nil
end

function Transport.openWireless()
    local side, m = Transport.findWirelessModem()
    if not side then
        return false, "No Ender/wireless modem attached"
    end
    if rednet and rednet.open then
        local ok, err = pcall(rednet.open, side)
        if not ok then
            return false, "Failed to open modem: " .. tostring(err)
        end
    end
    wirelessSide = side
    return true, side, m
end

function Transport.openWired()
    local side, m = Transport.findWiredModem()
    if not side or not m then
        return false, "No wired modem attached"
    end
    local ok, err = pcall(function()
        m.open(Transport.CLUSTER_CHANNEL)
    end)
    if not ok then
        return false, "Failed to open wired channel: " .. tostring(err)
    end
    wiredSide = side
    wiredModem = m
    return true, side, m
end

function Transport.hasWireless()
    return wirelessSide ~= nil and rednet and rednet.isOpen and rednet.isOpen(wirelessSide)
end

function Transport.hasWired()
    return wiredModem ~= nil and wiredSide ~= nil
end

function Transport.getWirelessSide()
    return wirelessSide
end

function Transport.getWiredSide()
    return wiredSide
end

function Transport.hostServer(hostname)
    if not Transport.hasWireless() then
        local ok, err = Transport.openWireless()
        if not ok then return false, err end
    end
    local name = hostname or Transport.HOSTNAME
    local ok, err = pcall(rednet.host, Transport.PROTOCOL, name)
    if not ok then
        return false, tostring(err)
    end
    hosted = true
    return true
end

function Transport.unhostServer(hostname)
    if hosted and rednet and rednet.unhost then
        pcall(rednet.unhost, Transport.PROTOCOL, hostname or Transport.HOSTNAME)
        hosted = false
    end
end

-- Returns every computer ID currently hosting this server hostname.
function Transport.lookupAllServers(hostname)
    if not Transport.hasWireless() then return {} end
    local ok, ids = pcall(function()
        return { rednet.lookup(Transport.PROTOCOL, hostname or Transport.HOSTNAME) }
    end)
    if not ok or type(ids) ~= "table" then return {} end
    local out = {}
    for i = 1, #ids do
        if type(ids[i]) == "number" then
            out[#out + 1] = ids[i]
        end
    end
    table.sort(out)
    return out
end

-- Uses proper rednet.lookup against rednet.host, picking the lowest computer ID consistently.
function Transport.lookupServer(hostname)
    local all = Transport.lookupAllServers(hostname)
    if #all > 0 then
        return all[1]
    end
    return nil
end

function Transport.send(targetID, message, protocol)
    if not Transport.hasWireless() then
        return false, "Wireless modem not open"
    end
    if type(targetID) ~= "number" or type(message) ~= "table" then
        return false, "Invalid send arguments"
    end
    local ok, err = pcall(rednet.send, targetID, message, protocol or Transport.PROTOCOL)
    if not ok then return false, tostring(err) end
    return true
end

function Transport.broadcast(message, protocol)
    if not Transport.hasWireless() then
        return false, "Wireless modem not open"
    end
    local ok, err = pcall(rednet.broadcast, message, protocol or Transport.PROTOCOL)
    if not ok then return false, tostring(err) end
    return true
end

function Transport.sendCluster(message)
    if not Transport.hasWired() then
        return false, "Wired modem not open"
    end
    local ok, err = pcall(wiredModem.transmit, Transport.CLUSTER_CHANNEL, Transport.CLUSTER_CHANNEL, message)
    if not ok then return false, tostring(err) end
    return true
end

function Transport.closeAll()
    Transport.unhostServer()
    if wiredModem then
        pcall(wiredModem.close, Transport.CLUSTER_CHANNEL)
        wiredModem = nil
        wiredSide = nil
    end
    if wirelessSide and rednet and rednet.close then
        pcall(rednet.close, wirelessSide)
        wirelessSide = nil
    end
end

return Transport

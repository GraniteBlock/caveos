-- cave/shared/transport.lua
-- Clean peripheral discovery and isolation between:
--   1. Wireless / Ender Modem (public player traffic via Rednet)
--   2. Wired Modem (private Home Server cluster bus via direct channel)

local config = require("cave.shared.config")

local Transport = {}

Transport.PROTOCOL = config.network.hubProtocol
Transport.HOSTNAME = config.network.serverHostname
Transport.CLUSTER_CHANNEL = config.network.clusterChannel

local wirelessSide = nil
local wiredSide = nil
local wiredModem = nil
local hosted = false

local function isModemSide(name)
    if not peripheral or not name then return false end
    if peripheral.hasType then
        local ok, res = pcall(peripheral.hasType, name, "modem")
        if ok and res then return true end
    end
    if peripheral.getType then
        local ok, ty = pcall(peripheral.getType, name)
        if ok and ty == "modem" then return true end
    end
    return false
end

local function isWirelessModemObj(m)
    if type(m) ~= "table" then return false end
    if type(m.isWireless) == "function" then
        local ok, res = pcall(m.isWireless)
        return ok and res == true
    end
    return m.isWireless == true
end

function Transport.findWirelessModem()
    if not peripheral then return nil, nil end
    local fallbackSide, fallbackModem = nil, nil
    local checked = {}

    local function checkSide(name)
        if not name or checked[name] then return nil, nil end
        checked[name] = true
        if isModemSide(name) then
            local okW, m = pcall(peripheral.wrap, name)
            if okW and isWirelessModemObj(m) then
                -- Prefer Pocket/Ender slot if present
                if name == "back" or name == "top" then
                    return name, m
                end
                if not fallbackSide then
                    fallbackSide, fallbackModem = name, m
                end
            end
        end
        return nil, nil
    end

    if peripheral.getNames then
        for _, name in ipairs(peripheral.getNames()) do
            local s, m = checkSide(name)
            if s then return s, m end
        end
    end

    local standardSides = { "back", "top", "left", "right", "bottom", "front" }
    for _, name in ipairs(standardSides) do
        local s, m = checkSide(name)
        if s then return s, m end
    end

    if not fallbackSide and peripheral.find then
        pcall(peripheral.find, "modem", function(name, obj)
            local sideName = name
            if (not sideName or type(sideName) ~= "string") and peripheral.getName and obj then
                local okN, n = pcall(peripheral.getName, obj)
                if okN then sideName = n end
            end
            if sideName and obj and isWirelessModemObj(obj) then
                if not fallbackSide or sideName == "back" or sideName == "top" then
                    fallbackSide, fallbackModem = sideName, obj
                end
            end
            return false
        end)
    end

    return fallbackSide, fallbackModem
end

function Transport.findWiredModem()
    if not peripheral then return nil, nil end
    local names = peripheral.getNames and peripheral.getNames() or { "back", "top", "left", "right", "bottom", "front" }
    for _, name in ipairs(names) do
        if isModemSide(name) then
            local okW, m = pcall(peripheral.wrap, name)
            if okW and m and m.isWireless and not isWirelessModemObj(m) then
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
    if rednet and rednet.open and (not rednet.isOpen or not rednet.isOpen(side)) then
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

function Transport.ensureModem()
    local okW, sideW = Transport.openWireless()
    local okD, sideD = Transport.openWired()
    if rednet and rednet.open and peripheral and peripheral.getNames then
        for _, side in ipairs(peripheral.getNames()) do
            if peripheral.getType(side) == "modem" and (not rednet.isOpen or not rednet.isOpen(side)) then
                pcall(rednet.open, side)
            end
        end
    end
    if okW then return true, sideW end
    if okD then return true, sideD end
    return false, "No modem attached"
end

function Transport.hasWireless()
    if not rednet or not rednet.isOpen then return false end
    if wirelessSide and rednet.isOpen(wirelessSide) then
        return true
    end
    local side = Transport.findWirelessModem()
    if side and rednet.isOpen(side) then
        wirelessSide = side
        return true
    end
    return false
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
    -- Also host legacy PebbleOS protocol/hostname so un-updated phones stay connected.
    if config.network.legacyPebbleHubProtocol and config.network.legacyPebbleHostname then
        pcall(rednet.host, config.network.legacyPebbleHubProtocol, config.network.legacyPebbleHostname)
    end
    hosted = true
    return true
end

function Transport.unhostServer(hostname)
    if hosted and rednet and rednet.unhost then
        pcall(rednet.unhost, Transport.PROTOCOL, hostname or Transport.HOSTNAME)
        if config.network.legacyPebbleHubProtocol and config.network.legacyPebbleHostname then
            pcall(rednet.unhost, config.network.legacyPebbleHubProtocol, config.network.legacyPebbleHostname)
        end
        hosted = false
    end
end

-- Returns every computer ID currently hosting this server hostname.
function Transport.lookupAllServers(hostname)
    if not Transport.hasWireless() then
        local okOpen = Transport.openWireless()
        if not okOpen then return {} end
    end
    local seen = {}
    local out = {}
    local function collect(proto, host)
        if not proto or not host then return end
        local ok, ids = pcall(function()
            return { rednet.lookup(proto, host) }
        end)
        if ok and type(ids) == "table" then
            for i = 1, #ids do
                local id = ids[i]
                if type(id) == "number" and not seen[id] then
                    seen[id] = true
                    out[#out + 1] = id
                end
            end
        end
    end
    local targetHost = hostname or Transport.HOSTNAME
    collect(Transport.PROTOCOL, targetHost)
    if #out == 0 and config.network.legacyProtocol then
        collect(config.network.legacyProtocol, targetHost)
    end
    if #out == 0 and config.network.legacyPebbleHubProtocol and config.network.legacyPebbleHostname then
        collect(config.network.legacyPebbleHubProtocol, config.network.legacyPebbleHostname)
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
        local okOpen = Transport.openWireless()
        if not okOpen then return false, "Wireless modem not open" end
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
        local okOpen = Transport.openWireless()
        if not okOpen then return false, "Wireless modem not open" end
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

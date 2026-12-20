-- pebble/server/games/plugin_registry.lua
-- Expandable game plugin registry for the Pebble Home Server Hub and Wired Workers.
-- Drop new game plugins into /pebble/server/games/<game_id>.lua to add games without
-- editing the Hub, Lobby Manager, or Cluster Coordinator.

local config = require("pebble.shared.config")
local Storage = require("pebble.shared.storage")

local Registry = {}

local plugins = {}
local order = {}

local REQUIRED_METHODS = {
    "createRoom",
    "onAction",
    "getPublicSnapshot",
    "getLobbySummary",
}

function Registry.register(plugin)
    if type(plugin) ~= "table" or type(plugin.id) ~= "string" then
        return false, "Plugin must expose a string id"
    end
    for i = 1, #REQUIRED_METHODS do
        local m = REQUIRED_METHODS[i]
        if type(plugin[m]) ~= "function" then
            return false, "Plugin '" .. plugin.id .. "' missing method: " .. m
        end
    end
    if not plugins[plugin.id] then
        order[#order + 1] = plugin.id
    end
    plugins[plugin.id] = plugin
    return true
end

function Registry.loadDefaults()
    for _, modName in ipairs({ "chess", "connect4", "tictactoe", "battleship", "checkers" }) do
        local ok, plugin = pcall(require, "pebble.server.games." .. modName)
        if ok and plugin then
            local regOk, err = Registry.register(plugin)
            if not regOk then
                Storage.log("ERROR", "Failed to register " .. modName .. " plugin: " .. tostring(err))
            end
        else
            Storage.log("ERROR", "Failed to load " .. modName .. " plugin: " .. tostring(plugin))
        end
    end

    -- Auto-discover any extra plugins added to /pebble/server/games/
    if config.server.autoLoadPlugins and fs and fs.exists(config.paths.serverPluginsDir) then
        local listOk, files = pcall(fs.list, config.paths.serverPluginsDir)
        if listOk and type(files) == "table" then
            table.sort(files)
            for _, file in ipairs(files) do
                if file:match("%.lua$")
                    and file ~= "plugin_registry.lua"
                    and file ~= "chess.lua"
                    and file ~= "connect4.lua"
                    and file ~= "tictactoe.lua"
                    and file:sub(1, 1) ~= "_" then
                    local modName = file:sub(1, -5)
                    local ok, mod = pcall(require, "pebble.server.games." .. modName)
                    if ok and type(mod) == "table" and mod.id then
                        local regOk, regErr = Registry.register(mod)
                        if not regOk then
                            Storage.log("WARN", "Skipped plugin " .. file .. ": " .. tostring(regErr))
                        else
                            Storage.log("INFO", "Loaded game plugin: " .. mod.id)
                        end
                    else
                        Storage.log("WARN", "Error loading plugin " .. file .. ": " .. tostring(mod))
                    end
                end
            end
        end
    end
end

function Registry.get(gameID)
    return plugins[gameID]
end

function Registry.list()
    local out = {}
    for i = 1, #order do
        local p = plugins[order[i]]
        if p then
            out[#out + 1] = {
                id = p.id,
                name = p.name or p.id,
                version = p.version or "1.0.0",
                minPlayers = p.minPlayers or 2,
                maxPlayers = p.maxPlayers or 2,
                supportsSpectators = p.supportsSpectators ~= false,
                description = p.description or "",
            }
        end
    end
    return out
end

function Registry.getIds()
    local out = {}
    for i = 1, #order do
        out[#out + 1] = order[i]
    end
    return out
end

return Registry

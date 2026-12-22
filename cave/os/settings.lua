-- cave/os/settings.lua
-- Persistent CaveOS user settings (username, theme, piece style, registry URL).

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")

local Settings = {}

function Settings.defaults()
    return {
        username = "",
        authToken = "",
        themeName = "Classic",
        pieceStyle = config.display.pieceStyle, -- "letters" | "unicode"
        showCoordinates = config.display.showCoordinates,
        showMoveHistory = config.display.showMoveHistory,
        boardOrientation = config.display.boardOrientation,
        paletteRemapping = config.display.paletteRemapping,
        compactMode = false,
        registryUrl = config.appStore.defaultRegistryUrl,
        lastServerName = config.network.serverHostname,
        autoUpdate = config.updater.enabledOnBoot,
        gpsShare = true,
        cachedRole = "player",
        cachedRoleUser = "",
        cachedShopkeep = false,
        firstRunDone = false,
    }
end

function Settings.load()
    local d = Settings.defaults()
    local loaded = Storage.loadTable(config.paths.settings, nil)
    if type(loaded) ~= "table" then return d end
    for k, v in pairs(d) do
        if loaded[k] ~= nil and type(loaded[k]) == type(v) then
            d[k] = loaded[k]
        end
    end
    if d.pieceStyle ~= "letters" and d.pieceStyle ~= "unicode" then
        d.pieceStyle = "letters"
    end
    d.gpsShare = true
    return d
end

function Settings.save(s)
    return Storage.saveTable(config.paths.settings, s)
end

return Settings

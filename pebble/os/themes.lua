-- pebble/os/themes.lua
-- Built-in themes (Classic, Ocean, Forest) with optional CraftOS RGB palette remapping,
-- plus validated JSON/table persistence and corruption fallback.

local config = require("pebble.shared.config")
local Storage = require("pebble.shared.storage")
local Palette = require("pebble.shared.palette")

local Themes = {}

Themes.BUILTINS = {
    Classic = {
        name = "Classic",
        board = {
            light = colors.lightGray,
            dark = colors.brown,
            selected = colors.cyan,
            legal = colors.lime,
            capture = colors.orange,
            lastMove = colors.yellow,
            check = colors.red,
        },
        pieces = {
            white = colors.white,
            black = colors.black,
        },
        interface = {
            background = colors.black,
            panel = colors.gray,
            text = colors.white,
            muted = colors.lightGray,
            accent = colors.lime,
            warning = colors.orange,
            error = colors.red,
        },
        palette = {
            [colors.black] = 0x121417,
            [colors.gray] = 0x262B33,
            [colors.lightGray] = 0xE6D3B3,
            [colors.brown] = 0x8F6340,
            [colors.white] = 0xF8FAFC,
            [colors.cyan] = 0x3B82F6,
            [colors.lime] = 0x4E9F6E,
            [colors.orange] = 0xD97724,
            [colors.yellow] = 0xC9B44A,
            [colors.red] = 0xC94040,
        },
    },

    Ocean = {
        name = "Ocean",
        board = {
            light = colors.lightBlue,
            dark = colors.blue,
            selected = colors.cyan,
            legal = colors.lime,
            capture = colors.orange,
            lastMove = colors.yellow,
            check = colors.red,
        },
        pieces = {
            white = colors.white,
            black = colors.black,
        },
        interface = {
            background = colors.black,
            panel = colors.gray,
            text = colors.white,
            muted = colors.lightGray,
            accent = colors.cyan,
            warning = colors.orange,
            error = colors.red,
        },
        palette = {
            [colors.black] = 0x0B1218,
            [colors.gray] = 0x1A2633,
            [colors.lightBlue] = 0xB8D8E8,
            [colors.blue] = 0x3D6D91,
            [colors.cyan] = 0x2DA9C8,
            [colors.lime] = 0x3FB384,
            [colors.orange] = 0xE07A38,
            [colors.yellow] = 0xD1BE55,
            [colors.red] = 0xD1495B,
            [colors.white] = 0xF2F7FA,
        },
    },

    Forest = {
        name = "Forest",
        board = {
            light = colors.lightGray,
            dark = colors.green,
            selected = colors.cyan,
            legal = colors.lime,
            capture = colors.orange,
            lastMove = colors.yellow,
            check = colors.red,
        },
        pieces = {
            white = colors.white,
            black = colors.black,
        },
        interface = {
            background = colors.black,
            panel = colors.gray,
            text = colors.white,
            muted = colors.lightGray,
            accent = colors.lime,
            warning = colors.orange,
            error = colors.red,
        },
        palette = {
            [colors.black] = 0x0D120F,
            [colors.gray] = 0x1D2822,
            [colors.lightGray] = 0xDCE3CE,
            [colors.green] = 0x4E7A56,
            [colors.lime] = 0x76B865,
            [colors.cyan] = 0x439B8F,
            [colors.orange] = 0xD9822B,
            [colors.yellow] = 0xC8BF4E,
            [colors.red] = 0xC94747,
            [colors.white] = 0xF5F7F2,
        },
    },
}

Themes.COLOR_CHOICES = {
    { name = "White", value = colors.white },
    { name = "LightGray", value = colors.lightGray },
    { name = "Gray", value = colors.gray },
    { name = "Black", value = colors.black },
    { name = "Brown", value = colors.brown },
    { name = "Red", value = colors.red },
    { name = "Orange", value = colors.orange },
    { name = "Yellow", value = colors.yellow },
    { name = "Lime", value = colors.lime },
    { name = "Green", value = colors.green },
    { name = "Cyan", value = colors.cyan },
    { name = "LightBlue", value = colors.lightBlue },
    { name = "Blue", value = colors.blue },
    { name = "Purple", value = colors.purple },
    { name = "Magenta", value = colors.magenta },
    { name = "Pink", value = colors.pink },
}

local function isValidColor(c)
    return type(c) == "number" and c >= 1 and c <= 32768
end

function Themes.sanitize(candidate, fallbackName)
    local base = Storage.deepCopy(Themes.BUILTINS[fallbackName or "Classic"] or Themes.BUILTINS.Classic)
    if type(candidate) ~= "table" then return base end
    base.name = type(candidate.name) == "string" and candidate.name ~= "" and candidate.name:sub(1, 20) or base.name

    for _, section in ipairs({ "board", "pieces", "interface" }) do
        if type(candidate[section]) == "table" then
            for k, defaultCol in pairs(base[section]) do
                if isValidColor(candidate[section][k]) then
                    base[section][k] = candidate[section][k]
                else
                    base[section][k] = defaultCol
                end
            end
        end
    end

    if type(candidate.palette) == "table" then
        base.palette = {}
        for col, rgb in pairs(candidate.palette) do
            if isValidColor(col) and type(rgb) == "number" then
                base.palette[col] = rgb
            end
        end
    end
    return base
end

function Themes.themeFilename(name)
    local slug = tostring(name or "custom"):lower():gsub("[^a-z0-9_]", "_")
    if slug == "" then slug = "custom" end
    return config.paths.themesDir .. "/" .. slug .. ".json"
end

function Themes.save(theme)
    local clean = Themes.sanitize(theme)
    return Storage.saveJSON(Themes.themeFilename(clean.name), clean)
end

function Themes.list()
    local names = { "Classic", "Ocean", "Forest" }
    local seen = { Classic = true, Ocean = true, Forest = true }
    if fs and fs.exists(config.paths.themesDir) then
        local ok, files = pcall(fs.list, config.paths.themesDir)
        if ok and type(files) == "table" then
            table.sort(files)
            for _, f in ipairs(files) do
                if f:match("%.json$") then
                    local data = Storage.loadJSON(config.paths.themesDir .. "/" .. f)
                    if data and type(data.name) == "string" and not seen[data.name] then
                        seen[data.name] = true
                        names[#names + 1] = data.name
                    end
                end
            end
        end
    end
    return names
end

function Themes.load(name)
    if Themes.BUILTINS[name] then
        -- Allow user override if saved on disk
        local custom = Storage.loadJSON(Themes.themeFilename(name))
        if custom then return Themes.sanitize(custom, name) end
        return Storage.deepCopy(Themes.BUILTINS[name])
    end
    local loaded = Storage.loadJSON(Themes.themeFilename(name))
    if loaded then
        return Themes.sanitize(loaded, "Classic")
    end
    return Storage.deepCopy(Themes.BUILTINS.Classic)
end

function Themes.apply(target, theme, enablePalette)
    Palette.apply(target, theme and theme.palette or nil, enablePalette ~= false)
end

function Themes.restore(target)
    Palette.restore(target)
end

return Themes

-- pebble/shared/palette.lua
-- Safe CraftOS palette remapping manager.
-- Saves original terminal/monitor RGB values and always restores them on exit.

local Palette = {}

local saved = {}

local function keyFor(target)
    return target
end

local function isColorTarget(target)
    return target and target.isColor and target.isColor() and target.setPaletteColor and target.getPaletteColor
end

function Palette.capture(target)
    if not isColorTarget(target) then return false end
    local k = keyFor(target)
    if saved[k] then return true end
    local snap = {}
    for i = 0, 15 do
        local col = 2 ^ i
        local ok, r, g, b = pcall(target.getPaletteColor, col)
        if ok and r ~= nil then
            snap[col] = { r, g, b }
        end
    end
    saved[k] = snap
    return true
end

function Palette.apply(target, paletteMap, enabled)
    if not isColorTarget(target) then return false end
    Palette.capture(target)
    if not enabled or type(paletteMap) ~= "table" then
        return Palette.restore(target)
    end
    for col, rgb in pairs(paletteMap) do
        if type(col) == "number" then
            if type(rgb) == "number" then
                pcall(target.setPaletteColor, col, rgb)
            elseif type(rgb) == "table" and #rgb >= 3 then
                pcall(target.setPaletteColor, col, rgb[1], rgb[2], rgb[3])
            end
        end
    end
    return true
end

function Palette.restore(target)
    if not isColorTarget(target) then return false end
    local k = keyFor(target)
    local snap = saved[k]
    if not snap then return false end
    for col, rgb in pairs(snap) do
        pcall(target.setPaletteColor, col, rgb[1], rgb[2], rgb[3])
    end
    return true
end

function Palette.restoreAll()
    for target in pairs(saved) do
        Palette.restore(target)
    end
end

-- Helper to convert #RRGGBB hex string to CC:Tweaked 0xRRGGBB integer
function Palette.hex(str)
    if type(str) == "number" then return str end
    if type(str) ~= "string" then return 0x000000 end
    local clean = str:gsub("^#", "")
    return tonumber(clean, 16) or 0x000000
end

return Palette

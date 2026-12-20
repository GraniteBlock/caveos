-- pebble/server/console.lua
-- Clean, minimal operator console for the Home Server Hub (and optional attached monitor).

local config = require("pebble.shared.config")

local Console = {}

local function writeLine(target, y, text, fg, bg)
    local w = target.getSize()
    if bg then target.setBackgroundColor(bg) end
    if fg then target.setTextColor(fg) end
    target.setCursorPos(1, y)
    local s = tostring(text or "")
    if #s > w then
        s = s:sub(1, w)
    else
        s = s .. string.rep(" ", w - #s)
    end
    target.write(s)
end

function Console.draw(target, state)
    if not target then return end
    local w, h = target.getSize()
    local isCol = target.isColor and target.isColor()

    local bg = isCol and colors.black or colors.black
    local barBg = isCol and colors.gray or colors.white
    local barFg = isCol and colors.white or colors.black
    local fg = colors.white
    local dim = isCol and colors.lightGray or colors.white
    local okCol = isCol and colors.lime or colors.white
    local warnCol = isCol and colors.orange or colors.white

    target.setBackgroundColor(bg)
    target.clear()

    writeLine(target, 1, " " .. config.network.serverDisplayName .. " (ID #" .. tostring(state.computerID) .. ")", barFg, barBg)

    local y = 3
    if y <= h then
        local modemText = state.wirelessSide and ("Ender: " .. state.wirelessSide .. " (hosting)") or "Ender: MISSING"
        writeLine(target, y, " " .. modemText, state.wirelessSide and okCol or warnCol, bg)
        y = y + 1
    end
    if y <= h then
        local wiredText
        if state.wiredSide then
            wiredText = "Wired: " .. state.wiredSide .. "  Workers: " .. tostring(#state.workers)
        else
            wiredText = "Wired: none (single-computer mode)"
        end
        writeLine(target, y, " " .. wiredText, state.wiredSide and okCol or dim, bg)
        y = y + 1
    end
    if y <= h then
        writeLine(target, y, string.format(" Online: %d  Lobbies: %d  GPS: %d",
            state.onlineCount or 0,
            #(state.lobbies or {}),
            #(state.gpsList or {})
        ), fg, bg)
        y = y + 1
    end

    y = y + 1
    if state.view == "gps" then
        if y <= h then
            writeLine(target, y, " Tracked Players (GPS):", okCol, bg)
            y = y + 1
        end
        local list = state.gpsList or {}
        if #list == 0 and y < h then
            writeLine(target, y, "  No GPS fixes yet (need 4 towers)", dim, bg)
            y = y + 1
        else
            for i = 1, #list do
                if y >= h - 1 then break end
                local loc = list[i]
                local tag = loc.online and "ON " or "OFF"
                local line = string.format("  %-12s %s %d,%d,%d",
                    tostring(loc.username):sub(1, 12), tag,
                    math.floor(loc.x + 0.5), math.floor(loc.y + 0.5), math.floor(loc.z + 0.5))
                writeLine(target, y, line, loc.online and fg or dim, bg)
                y = y + 1
            end
        end
    else
        if y <= h then
            writeLine(target, y, " Active Lobbies:", dim, bg)
            y = y + 1
        end
        for i = 1, #(state.lobbies or {}) do
            if y >= h - 4 then break end
            local l = state.lobbies[i]
            local names = (type(l.playerNames) == "table" and #l.playerNames > 0)
                and table.concat(l.playerNames, ", ")
                or "empty"
            local wTag = (l.worker and l.worker ~= "hub") and ("[" .. tostring(l.worker) .. "] ") or ""
            local line = string.format("  %-8s %dp %dm %s%s",
                l.name:sub(1, 8), l.players or 0, l.activeMatches or 0, wTag, names)
            writeLine(target, y, line, fg, bg)
            y = y + 1
        end

        if #(state.logs or {}) > 0 and y < h - 1 then
            y = math.max(y + 1, h - 4)
            writeLine(target, y, " Recent:", dim, bg)
            y = y + 1
            local startIdx = math.max(1, #state.logs - (h - y - 1))
            for i = startIdx, #state.logs do
                if y >= h then break end
                writeLine(target, y, "  " .. state.logs[i], dim, bg)
                y = y + 1
            end
        end
    end

    writeLine(target, h, " [Q]Quit [L]Lobby [G]GPS [U]Upd", dim, barBg)
end

return Console

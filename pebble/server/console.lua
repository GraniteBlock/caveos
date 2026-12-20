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
        writeLine(target, y, string.format(" Online: %d   Lobbies: %d   Games: %s",
            state.onlineCount or 0,
            #(state.lobbies or {}),
            table.concat(state.plugins or {}, ", ")
        ), fg, bg)
        y = y + 1
    end

    y = y + 1
    if y <= h then
        writeLine(target, y, " Active Lobbies:", dim, bg)
        y = y + 1
    end
    for i = 1, #(state.lobbies or {}) do
        if y >= h - 4 then break end
        local l = state.lobbies[i]
        local line = string.format("  %-9s %-7s %dp %dm  [%s]",
            l.name:sub(1, 9), l.gameID:sub(1, 7), l.players or 0, l.activeMatches or 0, l.worker or "hub")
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

    writeLine(target, h, " [Q] Quit   [L] Add Lobby   [R] Refresh", dim, barBg)
end

return Console

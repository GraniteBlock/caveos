-- pebble/os/os.lua
-- PebbleOS Smartphone UI for CC:Tweaked Advanced Pocket Computers (26x20).
-- Visual 3x2 colored app icon grid, swipeable pages, persistent dock bar,
-- top status bar with clock/signal/GPS dot, lock/password setup, OTA updates,
-- and xpcall app isolation with safe palette restoration.

local config = require("pebble.shared.config")
local Storage = require("pebble.shared.storage")
local Transport = require("pebble.shared.transport")
local Palette = require("pebble.shared.palette")
local Settings = require("pebble.os.settings")
local Themes = require("pebble.os.themes")
local SettingsUI = require("pebble.os.settings_ui")
local ThemeEditor = require("pebble.os.theme_editor")
local AppStore = require("pebble.os.app_store")
local FilesApp = require("pebble.os.files_app")
local Updater = require("pebble.os.updater")
local GpsClient = require("pebble.os.gps_client")

local PebbleOS = {}

local function writePad(y, text, fg, bg)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.setTextColor(fg)
    term.setBackgroundColor(bg)
    local s = tostring(text or "")
    if #s > w then s = s:sub(1, w) else s = s .. string.rep(" ", w - #s) end
    term.write(s)
end

local function formatClock()
    if textutils and textutils.formatTime and os.time then
        local ok, s = pcall(textutils.formatTime, os.time(), true)
        if ok then return s end
    end
    return "--:--"
end

local function runSandboxed(name, fn, theme)
    local ok, err = xpcall(fn, function(e)
        return tostring(e)
    end)
    term.setCursorBlink(false)
    if not ok then
        Storage.log("ERROR", "App crashed [" .. tostring(name) .. "]: " .. tostring(err))
        local w, h = term.getSize()
        term.setBackgroundColor(theme.interface.background)
        term.clear()
        writePad(1, " App Error", theme.interface.text, theme.interface.error)
        writePad(3, " " .. tostring(name) .. " stopped.", theme.interface.text, theme.interface.background)
        local msg = tostring(err)
        local row = 5
        local pos = 1
        local maxCols = math.max(10, w - 2)
        while pos <= #msg and row < h do
            writePad(row, " " .. msg:sub(pos, pos + maxCols - 1), theme.interface.muted, theme.interface.background)
            pos = pos + maxCols
            row = row + 1
        end
        writePad(h, " Press any key...", theme.interface.text, theme.interface.panel)
        os.pullEvent("key")
    end
end

-- Exact 3x2 icon tile layout for 26x20 Pocket Computer:
-- 3 columns at x = 3, 11, 19 (each tile 6 wide x 3 tall + 1 label row below)
-- 2 rows at y = 4, 10
local TILE_XS = { 3, 11, 19 }
local TILE_YS = { 4, 10 }
local TILE_W = 6
local TILE_H = 3
local PER_PAGE = 6

local function buildIconList()
    local items = {
        { id = "messages", label = "Msgs", hint = "Groups & DMs", bg = colors.green, fg = colors.white, g1 = " .--. ", g2 = " |==| ", g3 = " '--' " },
        { id = "gps", label = "GPS", hint = "Radar & players", bg = colors.cyan, fg = colors.white, g1 = "  /\  ", g2 = " -++- ", g3 = "  \/  " },
        { id = "chess", label = "Chess", hint = "Online 8x8", bg = colors.brown, fg = colors.white, g1 = "  _+  ", g2 = "  ##  ", g3 = " /__\ " },
        { id = "connect4", label = "C4", hint = "Connect 4", bg = colors.blue, fg = colors.yellow, g1 = " o..o ", g2 = " .oo. ", g3 = " o..o " },
        { id = "tictactoe", label = "TTT", hint = "Tic-Tac-Toe", bg = colors.purple, fg = colors.white, g1 = " X|O  ", g2 = " -+-  ", g3 = " O|X  " },
        { id = "directory", label = "People", hint = "Online & ranks", bg = colors.orange, fg = colors.black, g1 = " [1]  ", g2 = " [2]  ", g3 = " [3]  " },
        { id = "store", label = "Store", hint = "Get more apps", bg = colors.lime, fg = colors.black, g1 = " .--. ", g2 = " |++| ", g3 = " '--' " },
        { id = "status", label = "Hub", hint = "Status & update", bg = colors.lightBlue, fg = colors.black, g1 = " ==== ", g2 = " =  = ", g3 = " ==== " },
        { id = "themes", label = "Themes", hint = "Colors & style", bg = colors.magenta, fg = colors.white, g1 = " #### ", g2 = " #  # ", g3 = " #### " },
        { id = "files", label = "Files", hint = "Browse storage", bg = colors.gray, fg = colors.white, g1 = " ___  ", g2 = "|   | ", g3 = "|___| " },
        { id = "settings", label = "Set", hint = "Prefs & pass", bg = colors.lightGray, fg = colors.black, g1 = "  /\  ", g2 = " <**> ", g3 = "  \/  " },
        { id = "shell", label = "Shell", hint = "CraftOS CLI", bg = colors.black, fg = colors.lime, g1 = "      ", g2 = " >_   ", g3 = "      " },
    }
    local installed = AppStore.loadInstalled()
    local extraIds = {}
    for id in pairs(installed) do extraIds[#extraIds + 1] = id end
    table.sort(extraIds)
    for _, id in ipairs(extraIds) do
        local a = installed[id]
        local letter = tostring(a.name or "A"):sub(1, 2):upper()
        items[#items + 1] = {
            id = "app:" .. id,
            label = tostring(a.name):sub(1, 6),
            hint = "v" .. tostring(a.version),
            entry = a.entry,
            bg = colors.teal or colors.cyan,
            fg = colors.white,
            g1 = "      ",
            g2 = string.format("  %-2s  ", letter),
            g3 = "      ",
        }
    end
    return items
end

local function centerText(s, width)
    s = tostring(s or "")
    if #s >= width then return s:sub(1, width) end
    local left = math.floor((width - #s) / 2)
    return string.rep(" ", left) .. s .. string.rep(" ", width - #s - left)
end

local function drawHomeScreen(theme, settings, icons, page, selIdx, totalPages, hasGps)
    local w, h = term.getSize()
    term.setBackgroundColor(theme.interface.background)
    term.clear()

    -- Top phone status bar (row 1)
    term.setCursorPos(1, 1)
    term.setBackgroundColor(theme.interface.panel)
    term.setTextColor(theme.interface.text)
    local clk = formatClock()
    term.write(" " .. clk .. " ")
    term.setTextColor(Transport.hasWireless() and colors.lime or colors.red)
    term.write(Transport.hasWireless() and "SIG" or "OFF")
    term.setTextColor(theme.interface.muted)
    term.write(" ")
    term.setTextColor(hasGps and colors.cyan or colors.lightGray)
    term.write(hasGps and "GPS" or "---")
    local nameTag = tostring(settings.username or ""):sub(1, math.max(1, w - 16))
    local pad = math.max(1, w - 15 - #nameTag)
    term.setTextColor(theme.interface.text)
    term.write(string.rep(" ", pad) .. nameTag .. " ")

    -- Subtle user welcome line on row 2
    writePad(2, " PebbleOS " .. config.version:sub(1, 3), theme.interface.muted, theme.interface.background)

    -- Draw 3x2 visual icon grid for current page
    local startIdx = (page - 1) * PER_PAGE + 1
    for slot = 0, PER_PAGE - 1 do
        local idx = startIdx + slot
        local app = icons[idx]
        if not app then break end
        local col = slot % 3
        local row = math.floor(slot / 3)
        local x = TILE_XS[col + 1]
        local y = TILE_YS[row + 1]
        local isSel = (idx == selIdx)

        -- Selection outline frame on selected icon
        if isSel then
            term.setBackgroundColor(theme.interface.accent)
            term.setTextColor(theme.interface.accent)
            term.setCursorPos(x - 1, y - 1)
            term.write(string.rep(" ", TILE_W + 2))
            for ty = 0, TILE_H - 1 do
                term.setCursorPos(x - 1, y + ty)
                term.write(" ")
                term.setCursorPos(x + TILE_W, y + ty)
                term.write(" ")
            end
        end

        local glyphs = { app.g1, app.g2, app.g3 }
        for ty = 0, TILE_H - 1 do
            term.setCursorPos(x, y + ty)
            term.setBackgroundColor(app.bg)
            term.setTextColor(app.fg)
            term.write(glyphs[ty + 1] or string.rep(" ", TILE_W))
        end

        -- App label right under icon tile
        term.setCursorPos(x - 1, y + TILE_H)
        term.setBackgroundColor(isSel and theme.interface.accent or theme.interface.background)
        term.setTextColor(isSel and colors.black or theme.interface.text)
        term.write(centerText(app.label, TILE_W + 2))
    end

    -- Page indicator dots (row 16)
    local dots = ""
    for p = 1, totalPages do
        dots = dots .. (p == page and "*" or "o") .. (p < totalPages and " " or "")
    end
    writePad(16, centerText(dots, w), theme.interface.accent, theme.interface.background)

    -- Selected app subtitle (row 18)
    local sel = icons[selIdx]
    if sel then
        writePad(18, centerText(sel.hint, w), theme.interface.muted, theme.interface.background)
    end

    -- Persistent Smartphone Dock Bar (rows 19-20)
    term.setBackgroundColor(theme.interface.panel)
    term.setCursorPos(1, 19)
    term.write(string.rep(" ", w))
    term.setCursorPos(1, 20)
    local dock = {
        { label = " MSGS ", fg = colors.lime },
        { label = " GPS  ", fg = colors.cyan },
        { label = " SET  ", fg = colors.white },
        { label = " <PG> ", fg = theme.interface.accent },
    }
    term.setCursorPos(2, 19)
    for i = 1, #dock do
        term.setBackgroundColor(theme.interface.panel)
        term.setTextColor(dock[i].fg)
        term.write(dock[i].label)
    end
    writePad(20, "  Tap icon or Ent  Q=Off", theme.interface.muted, theme.interface.panel)
end

local function hitTestGrid(bx, by, page, totalIcons)
    local startIdx = (page - 1) * PER_PAGE + 1
    for slot = 0, PER_PAGE - 1 do
        local idx = startIdx + slot
        if idx > totalIcons then break end
        local col = slot % 3
        local row = math.floor(slot / 3)
        local x = TILE_XS[col + 1]
        local y = TILE_YS[row + 1]
        if bx >= x - 1 and bx <= x + TILE_W and by >= y - 1 and by <= y + TILE_H then
            return idx
        end
    end
    return nil
end

function PebbleOS.run()
    local settings = Settings.load()
    local theme = Themes.load(settings.themeName)
    Themes.apply(term, theme, settings.paletteRemapping)

    -- Zero-config first-run setup: ask for username + password once per device.
    if not settings.firstRunDone or settings.username == "" then
        SettingsUI.promptUsername(settings, theme, "Welcome to PebbleOS")
    end
    if not settings.authToken or settings.authToken == "" then
        SettingsUI.promptPassword(settings, theme, "Set Password", "Protects " .. settings.username)
    end

    Transport.openWireless()

    if settings.autoUpdate ~= false then
        pcall(Updater.autoCheckAndUpdate, "pocket", false)
        Themes.apply(term, theme, settings.paletteRemapping)
    end

    local function runModule(title, modName, fn)
        runSandboxed(title, function()
            local mod = require(modName)
            fn(mod)
        end, theme)
        theme = Themes.load(settings.themeName)
        Themes.apply(term, theme, settings.paletteRemapping)
    end

    local function launchApp(app)
        if not app then return false end
        if app.id == "messages" then
            runModule("Messages", "pebble.apps.messages", function(m) m.run(settings, theme) end)
        elseif app.id == "gps" then
            runModule("GPS Radar", "pebble.apps.gps", function(m) m.run(settings, theme) end)
        elseif app.id == "chess" then
            runModule("Pebble Chess", "pebble.chess.screens", function(m) m.run(settings, theme) end)
        elseif app.id == "connect4" then
            runModule("Connect 4", "pebble.games.connect4_ui", function(m) m.run(settings, theme) end)
        elseif app.id == "tictactoe" then
            runModule("Tic-Tac-Toe", "pebble.games.tictactoe_ui", function(m) m.run(settings, theme) end)
        elseif app.id == "directory" then
            runModule("People Online", "pebble.apps.directory", function(m) m.run(settings, theme) end)
        elseif app.id == "status" then
            runModule("Server Status", "pebble.apps.server_status", function(m) m.run(settings, theme) end)
        elseif app.id == "store" then
            runSandboxed("App Store", function() AppStore.runUI(settings, theme) end, theme)
        elseif app.id == "themes" then
            runSandboxed("Theme Editor", function() theme = ThemeEditor.run(settings) or theme end, theme)
        elseif app.id == "settings" then
            runSandboxed("Settings", function() theme = SettingsUI.run(settings, theme) or theme end, theme)
        elseif app.id == "files" then
            runSandboxed("Files", function() FilesApp.run(theme) end, theme)
        elseif app.id == "shell" then
            return true
        elseif app.entry then
            runSandboxed(app.label, function()
                if fs.exists(app.entry) then
                    local ok, err = shell.run(app.entry)
                    if not ok then error(err or "App exited with error") end
                else
                    error("Missing entry: " .. app.entry)
                end
            end, theme)
            Themes.apply(term, theme, settings.paletteRemapping)
        end
        return false
    end

    local icons = buildIconList()
    local page = 1
    local selIdx = 1
    local hasGps = (GpsClient.getLastFix() ~= nil)
    local shouldExit = false

    while not shouldExit do
        icons = buildIconList()
        local totalPages = math.max(1, math.ceil(#icons / PER_PAGE))
        if page > totalPages then page = totalPages end
        if selIdx > #icons then selIdx = #icons end
        if selIdx < 1 then selIdx = 1 end

        local chosenApp = nil

        -- Run UI + silent background GPS check side-by-side so clicks are never swallowed.
        parallel.waitForAny(
            function()
                local clockTimer = os.startTimer(10)
                while true do
                    drawHomeScreen(theme, settings, icons, page, selIdx, totalPages, hasGps)
                    local ev, a, b, c = os.pullEvent()
                    if ev == "timer" and a == clockTimer then
                        clockTimer = os.startTimer(10)
                    elseif ev == "pebble_gps_refreshed" then
                        hasGps = (GpsClient.getLastFix() ~= nil)
                    elseif ev == "key" then
                        local startIdx = (page - 1) * PER_PAGE + 1
                        if a == keys.right or a == keys.d then
                            if selIdx < #icons then
                                selIdx = selIdx + 1
                                page = math.ceil(selIdx / PER_PAGE)
                            else
                                selIdx = 1; page = 1
                            end
                        elseif a == keys.left or a == keys.a then
                            if selIdx > 1 then
                                selIdx = selIdx - 1
                                page = math.ceil(selIdx / PER_PAGE)
                            else
                                selIdx = #icons; page = totalPages
                            end
                        elseif a == keys.down or a == keys.s then
                            local target = selIdx + 3
                            if target <= math.min(#icons, startIdx + PER_PAGE - 1) then
                                selIdx = target
                            end
                        elseif a == keys.up or a == keys.w then
                            local target = selIdx - 3
                            if target >= startIdx then
                                selIdx = target
                            end
                        elseif a == keys.tab then
                            page = (page % totalPages) + 1
                            selIdx = (page - 1) * PER_PAGE + 1
                        elseif a == keys.enter then
                            chosenApp = icons[selIdx]
                            return
                        elseif a == keys.q then
                            shouldExit = true
                            return
                        end
                    elseif ev == "mouse_click" then
                        if c == 19 then
                            -- Dock bar taps
                            if b >= 2 and b <= 7 then
                                chosenApp = icons[1] -- Msgs
                                return
                            elseif b >= 8 and b <= 13 then
                                chosenApp = icons[2] -- GPS
                                return
                            elseif b >= 14 and b <= 19 then
                                chosenApp = icons[11] -- Set
                                return
                            elseif b >= 20 then
                                page = (page % totalPages) + 1
                                selIdx = (page - 1) * PER_PAGE + 1
                            end
                        elseif c == 16 and totalPages > 1 then
                            page = (page % totalPages) + 1
                            selIdx = (page - 1) * PER_PAGE + 1
                        elseif c == 20 and b >= 19 then
                            shouldExit = true
                            return
                        else
                            local hit = hitTestGrid(b, c, page, #icons)
                            if hit then
                                selIdx = hit
                                chosenApp = icons[hit]
                                return
                            end
                        end
                    elseif ev == "terminate" then
                        shouldExit = true
                        return
                    end
                end
            end,
            function()
                -- Quiet background GPS locate loop while sitting on Home Screen.
                while true do
                    if settings.gpsShare ~= false and Transport.hasWireless() then
                        pcall(GpsClient.locate, 1.0)
                        os.queueEvent("pebble_gps_refreshed")
                    end
                    os.sleep(30)
                end
            end
        )

        if chosenApp then
            shouldExit = launchApp(chosenApp)
            hasGps = (GpsClient.getLastFix() ~= nil)
        end
    end

    Palette.restoreAll()
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    print(config.osName .. " closed. Run 'startup' to reopen.")
end

return PebbleOS

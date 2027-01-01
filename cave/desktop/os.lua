-- cave/desktop/os.lua
-- CaveDesktop OS for CC:Tweaked Advanced Computers (51x19) & Touchscreen Monitors.
-- Features desktop icons, folders, Start Menu, taskbar, live CaveCorp sidebar, and touch support.

local config = require("cave.shared.config")
local Themes = require("cave.os.themes")
local Settings = require("cave.os.settings")
local SettingsUI = require("cave.os.settings_ui")
local ThemeEditor = require("cave.os.theme_editor")
local AppStore = require("cave.os.app_store")
local FilesApp = require("cave.os.files_app")
local GpsClient = require("cave.os.gps_client")
local Notify = require("cave.os.notify")
local Updater = require("cave.os.updater")
local Storage = require("cave.shared.storage")
local Transport = require("cave.shared.transport")
local Palette = require("cave.shared.palette")

local CaveDesktop = {}

local FOLDERS = {
    {
        id = "games", label = "Games", bg = colors.blue, fg = colors.yellow, badge = "GM",
        desc = "Online & solo games",
        apps = {
            { id = "chess", label = "Chess", desc = "Online 8x8 Chess", bg = colors.white, fg = colors.black, mod = "cave.chess.screens" },
            { id = "connect4", label = "Connect 4", desc = "Online Connect 4", bg = colors.red, fg = colors.white, mod = "cave.games.connect4_ui" },
            { id = "tictactoe", label = "TicTacToe", desc = "Classic 3x3", bg = colors.lightBlue, fg = colors.black, mod = "cave.games.tictactoe_ui" },
            { id = "wordle", label = "Wordle", desc = "Daily word game", bg = colors.lime, fg = colors.black, mod = "cave.games.wordle_ui" },
            { id = "battleship", label = "Battleship", desc = "Naval battles", bg = colors.blue, fg = colors.white, mod = "cave.games.battleship_ui" },
            { id = "checkers", label = "Checkers", desc = "Classic Checkers", bg = colors.brown, fg = colors.white, mod = "cave.games.checkers_ui" },
            { id = "minesweeper", label = "Mines", desc = "Single-player", bg = colors.gray, fg = colors.red, mod = "cave.games.minesweeper_ui" },
            { id = "solitaire", label = "Solitaire", desc = "Draw-1 cards", bg = colors.white, fg = colors.red, mod = "cave.games.solitaire_ui" },
            { id = "uno", label = "UNO", desc = "2x3 vs Bots", bg = colors.red, fg = colors.yellow, mod = "cave.apps.uno" },
            { id = "werewolf", label = "Werewolf", desc = "Social deduction", bg = colors.red, fg = colors.white, mod = "cave.apps.werewolf" },
            { id = "caveopoly", label = "Caveopoly", desc = "Buy & build board", bg = colors.lime, fg = colors.black, mod = "cave.apps.caveopoly" },
            { id = "tycoon", label = "CaveTycoon", desc = "Tech empire sim", bg = colors.yellow, fg = colors.black, mod = "cave.apps.tycoon" },
        },
    },
    {
        id = "tables", label = "CaveTable", bg = colors.green, fg = colors.yellow, badge = "CT",
        desc = "Tables, cards & dice",
        apps = {
            { id = "casino", label = "CaveTable", desc = "Slots/Dice/Arcade", bg = colors.yellow, fg = colors.black, mod = "cave.apps.casino" },
            { id = "blackjack", label = "Blackjack", desc = "Classic 21", bg = colors.white, fg = colors.red, mod = "cave.apps.blackjack" },
            { id = "poker", label = "Poker", desc = "Texas Hold'em", bg = colors.green, fg = colors.white, mod = "cave.apps.poker" },
            { id = "tables", label = "Link Phone", desc = "Pair CaveTable", bg = colors.orange, fg = colors.black, mod = "cave.apps.tables" },
            { id = "kiosk", label = "Table Host", desc = "Monitor tabletop", bg = colors.lime, fg = colors.black, mod = "cave.casino.kiosk", noArgs = true },
        },
    },
    {
        id = "social", label = "Social", bg = colors.cyan, fg = colors.white, badge = "SC",
        desc = "Chat, GPS & Market",
        apps = {
            { id = "messages", label = "Messages", desc = "Groups & DMs", bg = colors.lime, fg = colors.black, mod = "cave.apps.messages" },
            { id = "gps", label = "GPS Radar", desc = "4-tower radar", bg = colors.lightBlue, fg = colors.black, mod = "cave.apps.gps" },
            { id = "shop", label = "Shops", desc = "Verified stores", bg = colors.yellow, fg = colors.black, mod = "cave.apps.shop", shopkeepOnly = true },
            { id = "market", label = "Market", desc = "WTB/WTS/Jobs", bg = colors.orange, fg = colors.black, mod = "cave.apps.market" },
            { id = "directory", label = "People", desc = "Online & ranks", bg = colors.purple, fg = colors.white, mod = "cave.apps.directory" },
            { id = "sketch", label = "Sketchpad", desc = "12x8 doodles", bg = colors.magenta, fg = colors.white, mod = "cave.apps.sketch" },
            { id = "music", label = "CaveMusic", desc = "Stream & playlists", bg = colors.cyan, fg = colors.black, mod = "cave.apps.music" },
        },
    },
    {
        id = "tools", label = "Tools", bg = colors.gray, fg = colors.lime, badge = "TL",
        desc = "Economy, Hub & Files",
        apps = {
            { id = "coins", label = "CaveCoins", desc = "Wallet & ledger", bg = colors.yellow, fg = colors.black, mod = "cave.apps.coins" },
            { id = "status", label = "Hub Status", desc = "Server & OTA", bg = colors.cyan, fg = colors.black, mod = "cave.apps.server_status" },
            { id = "themes", label = "Themes", desc = "Color editor", bg = colors.magenta, fg = colors.white, kind = "themes" },
            { id = "files", label = "Files", desc = "Browse disk", bg = colors.lightGray, fg = colors.black, kind = "files" },
            { id = "admin", label = "Admin", desc = "Staff console", bg = colors.red, fg = colors.white, mod = "cave.apps.admin", staffOnly = true },
            { id = "shell", label = "Shell", desc = "CraftOS CLI", bg = colors.black, fg = colors.lime, kind = "shell" },
        },
    },
    {
        id = "system", label = "System", bg = colors.orange, fg = colors.black, badge = "SY",
        desc = "Store & Settings",
        apps = {
            { id = "store", label = "App Store", desc = "Browse & toggle", bg = colors.blue, fg = colors.white, kind = "store" },
            { id = "settings", label = "Settings", desc = "Prefs & pass", bg = colors.gray, fg = colors.white, kind = "settings" },
        },
    },
}

local function findLargestMonitor()
    if not peripheral or not peripheral.getNames then return nil, nil end
    local bestSide, bestMon, bestArea = nil, nil, 0
    local names = peripheral.getNames()
    for i = 1, #names do
        local side = names[i]
        local isMon = false
        if peripheral.hasType then
            local ok, res = pcall(peripheral.hasType, side, "monitor")
            if ok and res then isMon = true end
        elseif peripheral.getType then
            local ok, ty = pcall(peripheral.getType, side)
            if ok and ty == "monitor" then isMon = true end
        end
        if isMon then
            local okW, m = pcall(peripheral.wrap, side)
            if okW and m and m.isColor and m.isColor() and m.getSize then
                pcall(m.setTextScale, 1.0)
                local w, h = m.getSize()
                local area = (w or 0) * (h or 0)
                if area > bestArea then
                    bestSide, bestMon, bestArea = side, m, area
                end
            end
        end
    end
    return bestSide, bestMon
end

local function formatClock()
    if os and os.time and textutils and textutils.formatTime then
        return textutils.formatTime(os.time(), true)
    end
    return "00:00"
end

local function fillRect(d, x, y, bw, bh, bg)
    local w, h = d.getSize()
    if bw < 1 or bh < 1 then return end
    local x1 = math.max(1, x)
    local x2 = math.min(w, x + bw - 1)
    if x2 < x1 then return end
    local line = string.rep(" ", x2 - x1 + 1)
    d.setBackgroundColor(bg)
    for row = math.max(1, y), math.min(h, y + bh - 1) do
        d.setCursorPos(x1, row)
        d.write(line)
    end
end

local function writeAt(d, x, y, text, fg, bg)
    local w, h = d.getSize()
    if y < 1 or y > h or x > w then return end
    local s = tostring(text or "")
    local maxLen = w - x + 1
    if maxLen <= 0 then return end
    if #s > maxLen then s = s:sub(1, maxLen) end
    d.setCursorPos(x, y)
    if fg then d.setTextColor(fg) end
    if bg then d.setBackgroundColor(bg) end
    d.write(s)
end

local function centerAt(d, x, y, bw, text, fg, bg)
    if bw < 1 then return end
    local s = tostring(text or "")
    if #s > bw then s = s:sub(1, bw) end
    local padL = math.floor((bw - #s) / 2)
    writeAt(d, x, y, string.rep(" ", padL) .. s .. string.rep(" ", bw - #s - padL), fg, bg)
end

local function drawBox(d, x, y, bw, bh, borderFg, bg)
    if bw < 2 or bh < 2 then return end
    local bar = string.rep("-", bw - 2)
    writeAt(d, x, y, "+" .. bar .. "+", borderFg, bg)
    for row = y + 1, y + bh - 2 do
        writeAt(d, x, row, "|", borderFg, bg)
        writeAt(d, x + bw - 1, row, "|", borderFg, bg)
    end
    writeAt(d, x, y + bh - 1, "+" .. bar .. "+", borderFg, bg)
end

function CaveDesktop.run()
    local nativeTerm = term.current()
    local monSide, monObj = findLargestMonitor()
    local useMonitor = false
    local monScale = 1.0

    local settings = Settings.load()
    local theme = Themes.load(settings.themeName)
    Themes.apply(nativeTerm, theme, settings.paletteRemapping)

    if not settings.firstRunDone or settings.username == "" then
        SettingsUI.promptUsername(settings, theme, "CaveDesktop Setup")
    end
    if not settings.authToken or settings.authToken == "" then
        SettingsUI.promptPassword(settings, theme, "Set Password", "Protects " .. settings.username)
    end

    Transport.openWireless()
    pcall(GpsClient.pingPresence, settings)
    pcall(GpsClient.pushBackgroundFix, settings, 1.0)

    if settings.autoUpdate ~= false then
        pcall(Updater.autoCheckAndUpdate, "desktop", false)
        Themes.apply(nativeTerm, theme, settings.paletteRemapping)
    end

    local myLower = tostring(settings.username or ""):lower()
    local roleMatchesUser = (tostring(settings.cachedRoleUser or ""):lower() == myLower)
    local currentRole = (roleMatchesUser and (settings.cachedRole == "owner" or settings.cachedRole == "admin")) and settings.cachedRole or "player"
    local currentShopkeep = (roleMatchesUser and (settings.cachedShopkeep == true or currentRole == "owner")) and true or false

    local function activeDisp()
        if useMonitor and monObj then return monObj end
        return nativeTerm
    end

    local function runApp(app)
        if not app then return false end
        if app.staffOnly and not (currentRole == "owner" or currentRole == "admin") then return false end
        if app.shopkeepOnly and not currentShopkeep then return false end
        if app.kind == "shell" then return true end
        local d = activeDisp()
        local prev = term.redirect(d)
        local ok, err = xpcall(function()
            Themes.apply(d, theme, settings.paletteRemapping)
            if app.kind == "store" then
                AppStore.runUI(settings, theme)
            elseif app.kind == "settings" then
                theme = SettingsUI.run(settings, theme) or theme
            elseif app.kind == "themes" then
                theme = ThemeEditor.run(settings) or theme
            elseif app.kind == "files" then
                FilesApp.run(theme)
            elseif app.mod then
                local mod = require(app.mod)
                if app.noArgs then mod.run() else mod.run(settings, theme) end
            end
        end, function(e) return tostring(e) end)
        term.redirect(prev)
        Themes.apply(d, theme, settings.paletteRemapping)
        if not ok then
            local w, h = d.getSize()
            fillRect(d, 2, math.floor(h / 2) - 1, math.max(12, w - 2), 4, colors.red)
            centerAt(d, 2, math.floor(h / 2), math.max(12, w - 2), "App Error: " .. tostring(err):sub(1, math.max(1, w - 14)), colors.white, colors.red)
            centerAt(d, 2, math.floor(h / 2) + 1, math.max(12, w - 2), "Tap / Press any key", colors.yellow, colors.red)
            os.pullEvent()
        end
        return false
    end

    local hits = {}
    local function addHit(x1, y1, bw, bh, act, data)
        hits[#hits + 1] = { x1 = x1, y1 = y1, x2 = x1 + bw - 1, y2 = y1 + bh - 1, act = act, data = data }
    end

    local deskBuf = {}
    local folderPage = 1
    local focusIdx = 1
    local function drawDesktop(activeFolder, startOpen, hasGps)
        local d = activeDisp()
        Storage.drawBuffered(d, deskBuf, function()
            hits = {}
            local w, h = d.getSize()
            local barBg = colors.black
            local panelBg = colors.gray

            -- Top Bar (row 1)
            fillRect(d, 1, 1, w, 1, barBg)
            writeAt(d, 2, 1, "CaveDesktop", colors.lime, barBg)
            writeAt(d, 14, 1, "v" .. tostring(config.version), colors.lightGray, barBg)
            local clk = formatClock()
            local rightX = w - #clk - 1
            writeAt(d, rightX, 1, clk, colors.yellow, barBg)
        if monObj and w >= 36 then
            local mLbl = useMonitor and "[PC]" or "[MON]"
            rightX = rightX - #mLbl - 1
            fillRect(d, rightX, 1, #mLbl, 1, colors.blue)
            writeAt(d, rightX, 1, mLbl, colors.white, colors.blue)
            addHit(rightX, 1, #mLbl, 1, "toggle_mon", nil)
        end
        if useMonitor and monObj and w >= 44 then
            local sLbl = "SC:" .. tostring(monScale)
            rightX = rightX - #sLbl - 2
            fillRect(d, rightX, 1, #sLbl + 1, 1, colors.gray)
            writeAt(d, rightX, 1, sLbl, colors.white, colors.gray)
            addHit(rightX, 1, #sLbl + 1, 1, "cycle_scale", nil)
        end

        -- Subtle wallpaper stripe
        fillRect(d, 1, 2, w, math.max(1, h - 2), colors.blue)
        if h >= 10 then
            fillRect(d, 1, h - 2, w, 1, colors.lightBlue)
        end

        -- Desktop Icon Grid (left area)
        local showSidebar = (w >= 46 and h >= 14)
        local gridW = showSidebar and (w - 21) or (w - 2)
        local tileW = (gridW >= 26) and 11 or 9
        local tileH = (h >= 16) and 3 or 2
        local gapX = 2
        local cols = math.max(1, math.floor((gridW + gapX) / (tileW + gapX)))

        local deskEntries = {
            { kind = "app", label = "Messages", badge = "MS", bg = colors.lime, fg = colors.black, app = { id = "messages", label = "Messages", mod = "cave.apps.messages" } },
        }
        for i = 1, #FOLDERS do
            deskEntries[#deskEntries + 1] = { kind = "folder", folder = FOLDERS[i], label = FOLDERS[i].label, badge = FOLDERS[i].badge, bg = FOLDERS[i].bg, fg = FOLDERS[i].fg }
        end

        for i = 1, #deskEntries do
            local e = deskEntries[i]
            local col = (i - 1) % cols
            local row = math.floor((i - 1) / cols)
            local tx = 2 + col * (tileW + gapX)
            local ty = 3 + row * (tileH + 2)
            local isFocus = (not activeFolder and not startOpen and i == focusIdx)
            if ty + tileH <= h - 1 and tx + tileW - 1 <= gridW + 1 then
                fillRect(d, tx, ty, tileW, tileH, e.bg)
                drawBox(d, tx, ty, tileW, tileH, isFocus and colors.lime or ((e.kind == "folder") and colors.yellow or colors.white), e.bg)
                centerAt(d, tx, ty + math.floor((tileH - 1) / 2), tileW, e.badge, e.fg, e.bg)
                centerAt(d, tx, ty + tileH, tileW, e.label, isFocus and colors.black or colors.white, isFocus and colors.yellow or colors.blue)
                if e.kind == "folder" then
                    addHit(tx, ty, tileW, tileH + 1, "open_folder", e.folder)
                else
                    addHit(tx, ty, tileW, tileH + 1, "launch", e.app)
                end
            end
        end
        if h >= 12 and not activeFolder and not startOpen then
            writeAt(d, 2, h - 2, "Tip: Arrows+Enter | M=Mon | Q=Exit", colors.lightGray, colors.lightBlue)
        end

        -- Live CaveCorp Sidebar Widget (wide screens)
        if showSidebar then
            local sx = w - 18
            local sw = 18
            local sh = math.min(h - 4, 14)
            fillRect(d, sx, 3, sw, sh, panelBg)
            drawBox(d, sx, 3, sw, sh, colors.yellow, panelBg)
            fillRect(d, sx + 1, 4, sw - 2, 1, colors.black)
            centerAt(d, sx + 1, 4, sw - 2, "CaveCorp Hub", colors.yellow, colors.black)
            writeAt(d, sx + 2, 6, "User:" .. tostring(settings.username):sub(1, 10), colors.white, panelBg)
            writeAt(d, sx + 2, 7, "Modem: " .. (Transport.hasWireless() and "ONLINE" or "OFF"), Transport.hasWireless() and colors.lime or colors.red, panelBg)
            writeAt(d, sx + 2, 8, "GPS:   " .. (hasGps and "LOCKED" or "---"), hasGps and colors.lightBlue or colors.lightGray, panelBg)
            local unread = Notify.getUnreadCount()
            writeAt(d, sx + 2, 9, "Msgs:  " .. tostring(unread) .. " new", unread > 0 and colors.orange or colors.lightGray, panelBg)
            if sh >= 12 then
                fillRect(d, sx + 2, 11, sw - 4, 1, colors.green)
                centerAt(d, sx + 2, 11, sw - 4, "CAVETABLE", colors.yellow, colors.green)
                addHit(sx + 2, 11, sw - 4, 1, "launch", { id = "casino", label = "CaveTable", mod = "cave.apps.casino" })
            end
            if sh >= 14 then
                fillRect(d, sx + 2, 13, sw - 4, 1, colors.lime)
                centerAt(d, sx + 2, 13, sw - 4, "CAVEOPOLY 32", colors.black, colors.lime)
                addHit(sx + 2, 13, sw - 4, 1, "launch", { id = "caveopoly", label = "Caveopoly", mod = "cave.apps.caveopoly" })
            end
            if sh >= 16 then
                fillRect(d, sx + 2, 15, sw - 4, 1, colors.yellow)
                centerAt(d, sx + 2, 15, sw - 4, "CAVECOINS", colors.black, colors.yellow)
                addHit(sx + 2, 15, sw - 4, 1, "launch", { id = "coins", label = "CaveCoins", mod = "cave.apps.coins" })
            end
        end

        -- Open Folder Window Overlay
        if activeFolder then
            local apps = {}
            for _, a in ipairs(activeFolder.apps or {}) do
                if (not a.staffOnly or currentRole == "owner" or currentRole == "admin")
                    and (not a.shopkeepOnly or currentShopkeep) then
                    apps[#apps + 1] = a
                end
            end
            local winW = math.min(w - 4, 38)
            local fCols = (winW >= 32) and 3 or 2
            local maxWinH = math.max(8, h - 4)
            local maxRows = math.max(1, math.floor((maxWinH - 4) / 2))
            local perPage = fCols * maxRows
            local totalFPages = math.max(1, math.ceil(#apps / perPage))
            if folderPage > totalFPages then folderPage = totalFPages end
            if folderPage < 1 then folderPage = 1 end
            local fRows = math.max(1, math.min(maxRows, math.ceil(#apps / fCols)))
            local winH = math.min(maxWinH, 4 + fRows * 2)
            local wx = math.floor((w - winW) / 2) + 1
            local wy = math.max(2, math.floor((h - winH) / 2))

            -- Clear underlying hits inside modal
            hits = {}
            fillRect(d, wx, wy, winW, winH, colors.black)
            fillRect(d, wx, wy, winW, 1, activeFolder.bg)
            writeAt(d, wx + 1, wy, "# " .. activeFolder.label .. " (" .. #apps .. ")", activeFolder.fg, activeFolder.bg)
            fillRect(d, wx + winW - 3, wy, 3, 1, colors.red)
            centerAt(d, wx + winW - 3, wy, 3, "X", colors.white, colors.red)
            addHit(wx + winW - 3, wy, 3, 1, "close_folder", nil)

            local bw = math.max(8, math.floor((winW - 2 - (fCols - 1)) / fCols))
            local sIdx = (folderPage - 1) * perPage + 1
            local eIdx = math.min(#apps, sIdx + perPage - 1)
            for i = sIdx, eIdx do
                local slot = i - sIdx
                local a = apps[i]
                local r = math.floor(slot / fCols)
                local c = slot % fCols
                local ax = wx + 1 + c * (bw + 1)
                local ay = wy + 2 + r * 2
                if ay < wy + winH - 1 then
                    fillRect(d, ax, ay, bw, 1, a.bg)
                    centerAt(d, ax, ay, bw, a.label, a.fg, a.bg)
                    addHit(ax, ay, bw, 1, "launch", a)
                end
            end
            if totalFPages > 1 then
                local pLbl = "< PG " .. folderPage .. "/" .. totalFPages .. " >"
                centerAt(d, wx, wy + winH - 1, winW, pLbl, colors.yellow, colors.black)
                addHit(wx + 2, wy + winH - 1, math.floor(winW / 2) - 2, 1, "folder_prev", totalFPages)
                addHit(wx + math.floor(winW / 2), wy + winH - 1, math.floor(winW / 2) - 2, 1, "folder_next", totalFPages)
            else
                centerAt(d, wx, wy + winH - 1, winW, "Tap app or X / Esc", colors.lightGray, colors.black)
            end
        end

        -- Start Menu Drawer
        if startOpen then
            local mw = math.min(24, w - 2)
            local menuItems = {
                { l = "Messages", act = "launch", d = { id = "messages", label = "Messages", mod = "cave.apps.messages" } },
                { l = "CaveTable", act = "launch", d = { id = "casino", label = "CaveTable", mod = "cave.apps.casino" } },
                { l = "Link Table", act = "launch", d = { id = "tables", label = "Link Phone", mod = "cave.apps.tables" } },
                { l = "Market & Jobs", act = "launch", d = { id = "market", label = "Market", mod = "cave.apps.market" } },
                { l = "CaveCoins", act = "launch", d = { id = "coins", label = "CaveCoins", mod = "cave.apps.coins" } },
                { l = "App Store", act = "launch", d = { id = "store", label = "App Store", kind = "store" } },
                { l = "Settings", act = "launch", d = { id = "settings", label = "Settings", kind = "settings" } },
                { l = "Check Updates", act = "update", d = nil },
                { l = "CraftOS Shell", act = "exit", d = nil },
                { l = "Reboot", act = "reboot", d = nil },
            }
            local mh = math.min(h - 2, #menuItems + 3)
            local my = h - mh
            fillRect(d, 1, my, mw, mh, colors.gray)
            drawBox(d, 1, my, mw, mh, colors.yellow, colors.gray)
            fillRect(d, 2, my + 1, mw - 2, 1, colors.yellow)
            centerAt(d, 2, my + 1, mw - 2, "CaveCorp OS", colors.black, colors.yellow)
            for i = 1, math.min(#menuItems, mh - 3) do
                local it = menuItems[i]
                writeAt(d, 2, my + 1 + i, " " .. it.l, colors.white, colors.gray)
                addHit(2, my + 1 + i, mw - 2, 1, it.act, it.d)
            end
        end

        -- Bottom Taskbar (row h)
        fillRect(d, 1, h, w, 1, barBg)
        fillRect(d, 1, h, 8, 1, startOpen and colors.yellow or colors.lime)
        centerAt(d, 1, h, 8, "START", colors.black, startOpen and colors.yellow or colors.lime)
        addHit(1, h, 8, 1, "toggle_start", nil)

        local unread = Notify.getUnreadCount()
        local msgsTxt = unread > 0 and ("Msgs[" .. (unread > 9 and "9+" or tostring(unread)) .. "]") or "Msgs"
        local pinned = {
            { l = msgsTxt, bg = unread > 0 and colors.red or colors.gray, fg = unread > 0 and colors.white or colors.lime, app = { id = "messages", label = "Messages", mod = "cave.apps.messages" } },
            { l = "Table", bg = colors.gray, fg = colors.yellow, app = { id = "casino", label = "CaveTable", mod = "cave.apps.casino" } },
            { l = "Files", bg = colors.gray, fg = colors.white, app = { id = "files", label = "Files", kind = "files" } },
        }
        local px = 10
        for i = 1, #pinned do
            local p = pinned[i]
            local pw = #p.l + 2
            if px + pw <= w - 6 then
                fillRect(d, px, h, pw, 1, p.bg)
                centerAt(d, px, h, pw, p.l, p.fg, p.bg)
                addHit(px, h, pw, 1, "launch", p.app)
                px = px + pw + 1
            end
        end
        writeAt(d, w - 5, h, "EXIT", colors.red, barBg)
        addHit(w - 5, h, 4, 1, "exit", nil)
        Notify.drawBanner(d, theme)
        end)
    end

    local function findHit(x, y)
        for i = #hits, 1, -1 do
            local ht = hits[i]
            if x >= ht.x1 and x <= ht.x2 and y >= ht.y1 and y <= ht.y2 then
                return ht.act, ht.data
            end
        end
        return nil, nil
    end

    local activeFolder = nil
    local startOpen = false
    local shouldExit = false
    local hasGps = (GpsClient.getLastFix() ~= nil)
    local timer = os.startTimer(10)

    parallel.waitForAny(
        function()
            local needsDraw = true
            local lastClk = formatClock()
            local lastSig = Transport.hasWireless()
            local lastUnread = Notify.getUnreadCount()
            while not shouldExit do
                local d = activeDisp()
                local dw = d.getSize()
                if needsDraw then
                    drawDesktop(activeFolder, startOpen, hasGps)
                    lastClk = formatClock()
                    lastSig = Transport.hasWireless()
                    lastUnread = Notify.getUnreadCount()
                    needsDraw = false
                end
                local ev, a, b, c = os.pullEvent()
                local act, data = nil, nil

                if ev == "timer" and a == timer then
                    local newGps = (GpsClient.getLastFix() ~= nil)
                    local newClk = formatClock()
                    local newSig = Transport.hasWireless()
                    local newUnread = Notify.getUnreadCount()
                    if newGps ~= hasGps or newClk ~= lastClk or newSig ~= lastSig or newUnread ~= lastUnread then
                        hasGps = newGps
                        needsDraw = true
                    end
                    timer = os.startTimer(10)
                elseif ev == "cave_gps_refreshed" then
                    local newGps = (GpsClient.getLastFix() ~= nil)
                    if newGps ~= hasGps then
                        hasGps = newGps
                        needsDraw = true
                    end
                elseif ev == "cave_role_changed" or ev == "cave_notify" or ev == "cave_notify_expire" or ev == "monitor_resize" then
                    hasGps = (GpsClient.getLastFix() ~= nil)
                    deskBuf = {}
                    needsDraw = true
                elseif ev == "key" then
                    if a == keys.escape or a == keys.backspace then
                        if activeFolder then activeFolder = nil; folderPage = 1; needsDraw = true
                        elseif startOpen then startOpen = false; needsDraw = true end
                    elseif a == keys.right or a == keys.down then
                        if not activeFolder and not startOpen then
                            focusIdx = (focusIdx % (#FOLDERS + 1)) + 1
                            needsDraw = true
                        end
                    elseif a == keys.left or a == keys.up then
                        if not activeFolder and not startOpen then
                            focusIdx = (focusIdx > 1) and (focusIdx - 1) or (#FOLDERS + 1)
                            needsDraw = true
                        end
                    elseif a == keys.enter and not activeFolder and not startOpen then
                        if focusIdx == 1 then
                            act = "launch"; data = { id = "messages", label = "Messages", mod = "cave.apps.messages" }
                        elseif FOLDERS[focusIdx - 1] then
                            act = "open_folder"; data = FOLDERS[focusIdx - 1]
                        end
                    elseif a == keys.m and monObj then
                        useMonitor = not useMonitor
                        if useMonitor then pcall(monObj.setTextScale, monScale) end
                        Storage.invalidateBuf(deskBuf)
                        needsDraw = true
                    elseif a == keys.q then
                        shouldExit = true
                        break
                    end
                elseif ev == "mouse_click" and not useMonitor then
                    local nRes, nInfo = Notify.handleClick(b, c, dw)
                    if nRes == "open" then
                        Notify.setPendingOpenThread(nInfo)
                        act = "launch"
                        data = { id = "messages", label = "Messages", mod = "cave.apps.messages" }
                    elseif nRes == "dismissed" then
                        needsDraw = true
                    else
                        act, data = findHit(b, c)
                    end
                elseif ev == "monitor_touch" and useMonitor and a == monSide then
                    local nRes, nInfo = Notify.handleClick(b, c, dw)
                    if nRes == "open" then
                        Notify.setPendingOpenThread(nInfo)
                        act = "launch"
                        data = { id = "messages", label = "Messages", mod = "cave.apps.messages" }
                    elseif nRes == "dismissed" then
                        needsDraw = true
                    else
                        act, data = findHit(b, c)
                    end
                elseif ev == "monitor_touch" and not useMonitor and a == monSide then
                    useMonitor = true
                    pcall(monObj.setTextScale, monScale)
                    deskBuf = {}
                    needsDraw = true
                elseif ev == "terminate" then
                    shouldExit = true
                    break
                end

                if act == "open_folder" then
                    activeFolder = data; folderPage = 1; startOpen = false; needsDraw = true
                elseif act == "close_folder" then
                    activeFolder = nil; folderPage = 1; needsDraw = true
                elseif act == "folder_prev" then
                    folderPage = (folderPage > 1) and (folderPage - 1) or (data or 1); needsDraw = true
                elseif act == "folder_next" then
                    folderPage = (folderPage % (data or 1)) + 1; needsDraw = true
                elseif act == "toggle_start" then
                    startOpen = not startOpen; activeFolder = nil; needsDraw = true
                elseif act == "toggle_mon" and monObj then
                    useMonitor = not useMonitor
                    if useMonitor then pcall(monObj.setTextScale, monScale) end
                    deskBuf = {}
                    needsDraw = true
                elseif act == "cycle_scale" and monObj then
                    local order = { 0.5, 1.0, 1.5, 2.0 }
                    local ni = 1
                    for i = 1, #order do if order[i] == monScale then ni = (i % #order) + 1; break end end
                    monScale = order[ni]
                    pcall(monObj.setTextScale, monScale)
                    deskBuf = {}
                    needsDraw = true
                elseif act == "update" then
                    startOpen = false
                    local prev = term.redirect(activeDisp())
                    pcall(Updater.autoCheckAndUpdate, "desktop", true)
                    term.redirect(prev)
                    Themes.apply(activeDisp(), theme, settings.paletteRemapping)
                    deskBuf = {}
                    needsDraw = true
                elseif act == "launch" then
                    activeFolder = nil; startOpen = false
                    if runApp(data) then shouldExit = true; break end
                    hasGps = (GpsClient.getLastFix() ~= nil)
                    deskBuf = {}
                    needsDraw = true
                elseif act == "reboot" then
                    os.reboot()
                elseif act == "exit" then
                    shouldExit = true
                    break
                end
            end
        end,
        function()
            local lastPresenceAt = 0
            local lastHadFix = (GpsClient.getLastFix() ~= nil)
            while not shouldExit do
                local delay = GpsClient.FAIL_BACKOFF or 10
                if not Transport.hasWireless() then
                    if Transport.openWireless() then os.queueEvent("cave_gps_refreshed") end
                end
                if Transport.hasWireless() then
                    local now = os.epoch and os.epoch("utc") or 0
                    if lastPresenceAt == 0 or (now - lastPresenceAt) >= 10000 then
                        pcall(GpsClient.pingPresence, settings)
                        lastPresenceAt = now
                    end
                    local okFix, fix = pcall(GpsClient.pushBackgroundFix, settings, 1.0)
                    local hasNow = okFix and (fix ~= nil)
                    if hasNow then
                        delay = GpsClient.CHECK_INTERVAL or 2
                    end
                    if hasNow ~= lastHadFix then
                        lastHadFix = hasNow
                        os.queueEvent("cave_gps_refreshed")
                    end
                end
                os.sleep(delay)
            end
        end,
        function()
            local expireTimer = nil
            while not shouldExit do
                local nev, na, nb, nc = os.pullEvent()
                if nev == "rednet_message" then
                    if (nc == config.network.hubProtocol
                        or nc == config.network.legacyProtocol
                        or nc == config.network.legacyPebbleHubProtocol
                        or nc == config.network.legacyPebbleProtocol)
                        and type(nb) == "table" then
                        if nb.type == "server_announcement" and type(na) == "number" and config.paths and config.paths.lastHub then
                            pcall(Storage.saveTable, config.paths.lastHub, {
                                serverID = na,
                                serverName = nb.payload and nb.payload.name or config.network.serverDisplayName,
                                at = Storage.nowEpoch(),
                            })
                        elseif nb.type == "msg_received" then
                            if Notify.pushFromEnvelope(nb, settings.username) then
                                expireTimer = os.startTimer(5.2)
                            end
                        elseif nb.type == "admin_broadcast" then
                            if Notify.pushBroadcast(nb) then
                                expireTimer = os.startTimer(7.7)
                            end
                        elseif nb.type == "role_update" and type(nb.payload) == "table" then
                            local newRole = tostring(nb.payload.role or "player")
                            if newRole ~= "owner" and newRole ~= "admin" then newRole = "player" end
                            local newSk = (nb.payload.isShopkeep == true or newRole == "owner")
                            local uLower = tostring(settings.username or ""):lower()
                            if newRole ~= currentRole or newSk ~= currentShopkeep or settings.cachedRoleUser ~= uLower then
                                currentRole = newRole
                                currentShopkeep = newSk
                                settings.cachedRole = newRole
                                settings.cachedShopkeep = newSk
                                settings.cachedRoleUser = uLower
                                pcall(Settings.save, settings)
                                os.queueEvent("cave_role_changed")
                            end
                        end
                    end
                elseif nev == "timer" and expireTimer and na == expireTimer then
                    expireTimer = nil
                    if not Notify.getActive() then
                        os.queueEvent("cave_notify_expire")
                    end
                end
            end
        end
    )

    Palette.restoreAll()
    nativeTerm.setBackgroundColor(colors.black)
    nativeTerm.setTextColor(colors.white)
    nativeTerm.clear()
    nativeTerm.setCursorPos(1, 1)
    print("CaveDesktop closed. Run 'startup' to reopen.")
end

return CaveDesktop

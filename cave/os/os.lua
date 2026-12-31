-- cave/os/os.lua
-- CaveOS Smartphone UI for CC:Tweaked Advanced Pocket Computers (26x20).
-- Visual 3x2 colored app icon grid, swipeable pages, persistent dock bar,
-- top status bar with clock/signal/GPS dot, lock/password setup, OTA updates,
-- and xpcall app isolation with safe palette restoration.

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")
local Transport = require("cave.shared.transport")
local Palette = require("cave.shared.palette")
local Settings = require("cave.os.settings")
local Themes = require("cave.os.themes")
local SettingsUI = require("cave.os.settings_ui")
local ThemeEditor = require("cave.os.theme_editor")
local AppStore = require("cave.os.app_store")
local FilesApp = require("cave.os.files_app")
local Updater = require("cave.os.updater")
local GpsClient = require("cave.os.gps_client")
local Notify = require("cave.os.notify")

local CaveOS = {}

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
        Storage.waitAnyKey()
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

local function buildIconList(role, isShopkeep)
    local isStaff = (role == "owner" or role == "admin")
    local canShop = (isShopkeep == true or role == "owner")
    local items = {
        {
            id = "messages",
            label = "Msgs",
            hint = "Groups & DMs",
            bg = colors.green,
            fg = colors.white,
            art = {
                "............",
                "..########..",
                ".##########.",
                ".##########.",
                ".##########.",
                ".##########.",
                "..########..",
                "..##........",
                "............",
            },
        },
        {
            id = "gps",
            label = "GPS",
            hint = "Radar & players",
            bg = colors.cyan,
            fg = colors.white,
            art = {
                "....####....",
                "..########..",
                "..###..###..",
                "..###..###..",
                "..########..",
                "...######...",
                "....####....",
                ".....##.....",
                "............",
            },
        },
        {
            id = "chess",
            label = "Chess",
            hint = "Online 8x8",
            bg = colors.brown,
            fg = colors.white,
            art = {
                ".....##.....",
                "....####....",
                ".....##.....",
                "..########..",
                "..########..",
                "...######...",
                "...######...",
                "..########..",
                "............",
            },
        },
        {
            id = "connect4",
            label = "C4",
            hint = "Connect 4",
            bg = colors.blue,
            fg = colors.yellow,
            art = {
                ".........##.",
                ".........##.",
                "......##....",
                "......##....",
                "...##.......",
                "...##.......",
                ".##.........",
                ".##.........",
                "............",
            },
        },
        {
            id = "tictactoe",
            label = "TTT",
            hint = "Tic-Tac-Toe",
            bg = colors.purple,
            fg = colors.white,
            art = {
                "...##..##...",
                "...##..##...",
                ".##########.",
                "...##..##...",
                "...##..##...",
                ".##########.",
                "...##..##...",
                "...##..##...",
                "............",
            },
        },
        {
            id = "wordle",
            label = "Wordle",
            hint = "Daily & Inf",
            bg = colors.green,
            fg = colors.lime,
            art = {
                ".###.##.###.",
                ".###.##.###.",
                "............",
                ".###.##.###.",
                ".###.##.###.",
                "............",
                ".###.##.###.",
                ".###.##.###.",
                "............",
            },
        },
        {
            id = "battleship",
            label = "Ship",
            hint = "Battleship",
            bg = colors.blue,
            fg = colors.white,
            art = {
                ".....##.....",
                "....####....",
                "...######...",
                "..########..",
                ".##########.",
                "............",
                "...######...",
                "............",
                "............",
            },
        },
        {
            id = "checkers",
            label = "Check",
            hint = "Checkers",
            bg = colors.brown,
            fg = colors.white,
            art = {
                ".##..##..##.",
                "..##..##..##",
                ".##..##..##.",
                "..##..##..##",
                ".##..##..##.",
                "..##..##..##",
                ".##..##..##.",
                "..##..##..##",
                "............",
            },
        },
        {
            id = "minesweeper",
            label = "Mines",
            hint = "Minesweeper",
            bg = colors.gray,
            fg = colors.red,
            art = {
                "...#..#.....",
                "....##......",
                "..######....",
                "....##......",
                "...#..#.....",
                "............",
                ".##########.",
                ".##########.",
                "............",
            },
        },
        {
            id = "werewolf",
            label = "Wolf",
            hint = "Werewolf",
            bg = colors.red,
            fg = colors.white,
            art = {
                ".#........#.",
                ".##..##..##.",
                ".##########.",
                ".#.##..##.#.",
                ".##########.",
                "..###..###..",
                "..########..",
                "...#.##.#...",
                "............",
            },
        },
        {
            id = "caveopoly",
            label = "Opoly",
            hint = "Caveopoly",
            bg = colors.lime,
            fg = colors.black,
            art = {
                "############",
                "#..#..#..#.#",
                "############",
                "#..######..#",
                "#..#$$$$#..#",
                "#..######..#",
                "############",
                "#..#..#..#.#",
                "############",
            },
        },
        {
            id = "tycoon",
            label = "Tycoon",
            hint = "CaveTycoon",
            bg = colors.yellow,
            fg = colors.black,
            art = {
                ".....##.....",
                "...######...",
                "..##.##.##..",
                "..#####.....",
                "...######...",
                ".....#####..",
                "..##.##.##..",
                "...######...",
                ".....##.....",
            },
        },
        {
            id = "directory",
            label = "People",
            hint = "Online & ranks",
            bg = colors.orange,
            fg = colors.white,
            art = {
                "............",
                "....####....",
                "....####....",
                "....####....",
                "............",
                "..########..",
                ".##########.",
                ".##########.",
                "............",
            },
        },
        {
            id = "store",
            label = "Store",
            hint = "Get more apps",
            bg = colors.lime,
            fg = colors.black,
            art = {
                "....####....",
                "...##..##...",
                "..########..",
                "..########..",
                "..###..###..",
                "..#......#..",
                "..########..",
                "..########..",
                "............",
            },
        },
        {
            id = "status",
            label = "Hub",
            hint = "Status & update",
            bg = colors.lightBlue,
            fg = colors.black,
            art = {
                "............",
                ".##########.",
                ".##......##.",
                ".##########.",
                "............",
                ".##########.",
                ".##......##.",
                ".##########.",
                "............",
            },
        },
        {
            id = "coins",
            label = "Coins",
            hint = "EXP: CaveCoins",
            bg = colors.yellow,
            fg = colors.orange,
            art = {
                "............",
                "...######...",
                "..##.##.##..",
                ".##..##..##.",
                ".##.####.##.",
                ".##..##..##.",
                "..##.##.##..",
                "...######...",
                "............",
            },
        },
        {
            id = "themes",
            label = "Themes",
            hint = "Colors & style",
            bg = colors.magenta,
            fg = colors.white,
            art = {
                "............",
                "..###..###..",
                "..###..###..",
                "..###..###..",
                "............",
                "..###..###..",
                "..###..###..",
                "..###..###..",
                "............",
            },
        },
        {
            id = "files",
            label = "Files",
            hint = "Browse storage",
            bg = colors.yellow,
            fg = colors.black,
            art = {
                "............",
                ".#####......",
                ".##########.",
                ".##########.",
                ".##########.",
                ".##########.",
                ".##########.",
                ".##########.",
                "............",
            },
        },
        {
            id = "settings",
            label = "Set",
            hint = "Prefs & pass",
            bg = colors.lightGray,
            fg = colors.black,
            art = {
                ".....##.....",
                "..#.####.#..",
                "...######...",
                ".###....###.",
                ".###....###.",
                "...######...",
                "..#.####.#..",
                ".....##.....",
                "............",
            },
        },
        {
            id = "shell",
            label = "Shell",
            hint = "CraftOS CLI",
            bg = colors.gray,
            fg = colors.lime,
            art = {
                "............",
                "..##........",
                "....##......",
                "......##....",
                "....##......",
                "..##........",
                "......####..",
                "............",
                "............",
            },
        },
    }
    if isStaff then
        items[#items + 1] = {
            id = "admin",
            label = "Admin",
            hint = role == "owner" and "Owner Hub" or "Admin Hub",
            bg = colors.red,
            fg = colors.yellow,
            art = {
                "............",
                ".##..##..##.",
                ".##..##..##.",
                ".##########.",
                ".##########.",
                "..########..",
                "...######...",
                "............",
                "............",
            },
        }
    end
    local BUILTIN_EXTRAS = {
        {
            id = "market",
            module = "cave.apps.market",
            label = "Market",
            hint = "Jobs & Trading",
            bg = colors.lime,
            fg = colors.black,
            art = {
                "............",
                ".##########.",
                "############",
                ".#..#..#..#.",
                ".##########.",
                ".##..##..##.",
                ".##..##..##.",
                ".##########.",
                "............",
            },
        },
        {
            id = "casino",
            module = "cave.apps.casino",
            label = "CTable",
            hint = "Flip, Dice, Slot",
            bg = colors.yellow,
            fg = colors.red,
            art = {
                "............",
                "..########..",
                ".##..##..##.",
                ".##.####.##.",
                ".##..##..##.",
                ".##.####.##.",
                ".##..##..##.",
                "..########..",
                "............",
            },
        },
        {
            id = "blackjack",
            module = "cave.apps.blackjack",
            label = "Cards",
            hint = "Blackjack 21",
            bg = colors.white,
            fg = colors.red,
            art = {
                "..########..",
                "..#......#..",
                "..#.#..#.#..",
                "..#.####.#..",
                "..#.####.#..",
                "..#..##..#..",
                "..#......#..",
                "..########..",
                "............",
            },
        },
        {
            id = "poker",
            module = "cave.apps.poker",
            label = "Poker",
            hint = "Texas Hold'em",
            bg = colors.green,
            fg = colors.white,
            art = {
                ".....##.....",
                "...######...",
                "..########..",
                ".##########.",
                ".##########.",
                "..##.##.##..",
                ".....##.....",
                "....####....",
                "............",
            },
        },
        {
            id = "solitaire",
            label = "Solitr",
            hint = "Draw-1 Klondike",
            bg = colors.white,
            fg = colors.black,
            art = {
                "..########..",
                "..#......#..",
                "..#..##..#..",
                "..#.####.#..",
                "..#.####.#..",
                "..#..##..#..",
                "..#......#..",
                "..########..",
                "............",
            },
        },
        {
            id = "tables",
            module = "cave.apps.tables",
            label = "Tables",
            hint = "CaveTable Phone Link",
            bg = colors.orange,
            fg = colors.black,
            art = {
                "............",
                ".##########.",
                ".#........#.",
                ".#.######.#.",
                ".#.#....#.#.",
                ".#.######.#.",
                ".#........#.",
                ".##########.",
                "............",
            },
        },
        {
            id = "uno",
            module = "cave.apps.uno",
            label = "UNO",
            hint = "Solo 2x3 UNO vs Bots",
            bg = colors.red,
            fg = colors.yellow,
            art = {
                "..########..",
                "..#......#..",
                "..#.####.#..",
                "..#.#..#.#..",
                "..#.#..#.#..",
                "..#.####.#..",
                "..#......#..",
                "..########..",
                "............",
            },
        },
        {
            id = "sketch",
            module = "cave.apps.sketch",
            label = "Sketch",
            hint = "Draw & Doodle",
            bg = colors.magenta,
            fg = colors.white,
            art = {
                "........##..",
                ".......####.",
                "......####..",
                ".....####...",
                "....####....",
                "...####.....",
                "..###.......",
                "..##........",
                "............",
            },
        },
        {
            id = "music",
            module = "cave.apps.music",
            label = "Music",
            hint = "CaveMusic Player",
            bg = colors.cyan,
            fg = colors.black,
            art = {
                ".....######.",
                ".....######.",
                ".....##..##.",
                ".....##..##.",
                ".....##..##.",
                "..#####..##.",
                "..#####.###.",
                "...###..###.",
                "............",
            },
        },
    }
    if canShop then
        BUILTIN_EXTRAS[#BUILTIN_EXTRAS + 1] = {
            id = "shop",
            module = "cave.apps.shop",
            label = "Shops",
            hint = "Verified Storefronts",
            bg = colors.yellow,
            fg = colors.black,
            art = {
                "..########..",
                ".##########.",
                ".#..#..#..#.",
                ".#........#.",
                "..########..",
                "..#..##..#..",
                "..#..##..#..",
                "..########..",
                "............",
            },
        }
    end
    for i = 1, #BUILTIN_EXTRAS do
        items[#items + 1] = BUILTIN_EXTRAS[i]
    end
    local hasAttachedMonitor = false
    if peripheral and peripheral.find then
        local okMon, mon = pcall(peripheral.find, "monitor")
        if okMon and mon then hasAttachedMonitor = true end
    end
    if hasAttachedMonitor then
        items[#items + 1] = {
            id = "kiosk",
            module = "cave.casino.kiosk",
            label = "Tables+",
            hint = "Monitor Tabletop",
            bg = colors.green,
            fg = colors.yellow,
            art = {
                ".##########.",
                ".#........#.",
                ".#..####..#.",
                ".#..####..#.",
                ".#..####..#.",
                ".#........#.",
                ".##########.",
                "....####....",
                "..########..",
            },
        }
    end
    local installed = AppStore.loadInstalled()
    local extraIds = {}
    for id in pairs(installed) do
        if type(installed[id]) == "table" and not installed[id].builtin then
            extraIds[#extraIds + 1] = id
        end
    end
    table.sort(extraIds)
    for _, id in ipairs(extraIds) do
        local a = installed[id]
        items[#items + 1] = {
            id = "app:" .. id,
            label = tostring(a.name):sub(1, 6),
            hint = "v" .. tostring(a.version),
            entry = a.entry,
            bg = colors.teal or colors.cyan,
            fg = colors.white,
            art = {
                "....####....",
                "...######...",
                "..########..",
                "..###..###..",
                "..###..###..",
                "..########..",
                "...######...",
                "....####....",
                "............",
            },
        }
    end
    local visible = {}
    for i = 1, #items do
        if AppStore.isAppEnabled(items[i].id) then
            visible[#visible + 1] = items[i]
        end
    end
    return visible
end

local FOLDER_ART = {
    ".#####......",
    "############",
    "#..........#",
    "#.###..###.#",
    "#.###..###.#",
    "#..........#",
    "#.###..###.#",
    "#.###..###.#",
    "############",
}

local function buildHomeEntries(allIcons)
    local byId = {}
    local used = {}
    for i = 1, #allIcons do byId[allIcons[i].id] = allIcons[i] end

    local function collect(ids)
        local list = {}
        for i = 1, #ids do
            local a = byId[ids[i]]
            if a and not used[a.id] then
                used[a.id] = true
                list[#list + 1] = a
            end
        end
        return list
    end

    local entries = {}
    if byId["messages"] then
        used["messages"] = true
        entries[#entries + 1] = byId["messages"]
    end

    local games = collect({ "chess", "werewolf", "caveopoly", "tycoon", "uno", "connect4", "tictactoe", "wordle", "battleship", "checkers", "minesweeper", "solitaire" })
    if #games > 0 then
        entries[#entries + 1] = {
            id = "folder:games", isFolder = true, label = "Games", hint = "Games (" .. #games .. " apps)",
            bg = colors.blue, fg = colors.yellow, art = FOLDER_ART, apps = games,
        }
    end

    local tables = collect({ "casino", "blackjack", "poker", "tables", "kiosk" })
    if #tables > 0 then
        entries[#entries + 1] = {
            id = "folder:tables", isFolder = true, label = "Tables", hint = "CaveTable (" .. #tables .. " apps)",
            bg = colors.green, fg = colors.yellow, art = FOLDER_ART, apps = tables,
        }
    end

    local social = collect({ "gps", "shop", "market", "directory", "sketch", "music" })
    if #social > 0 then
        entries[#entries + 1] = {
            id = "folder:social", isFolder = true, label = "Social", hint = "Social & Media (" .. #social .. ")",
            bg = colors.cyan, fg = colors.white, art = FOLDER_ART, apps = social,
        }
    end

    local tools = collect({ "coins", "status", "themes", "files", "shell", "admin" })
    if #tools > 0 then
        entries[#entries + 1] = {
            id = "folder:tools", isFolder = true, label = "Tools", hint = "Tools & Economy (" .. #tools .. ")",
            bg = colors.gray, fg = colors.lime, art = FOLDER_ART, apps = tools,
        }
    end

    local sys = collect({ "store", "settings" })
    for i = 1, #allIcons do
        local a = allIcons[i]
        if not used[a.id] then
            used[a.id] = true
            sys[#sys + 1] = a
        end
    end
    if #sys > 0 then
        entries[#entries + 1] = {
            id = "folder:system", isFolder = true, label = "System", hint = "System & Store (" .. #sys .. ")",
            bg = colors.orange, fg = colors.black, art = FOLDER_ART, apps = sys,
        }
    end
    return entries
end

-- Renders 12x9 pixel art cleanly into a 6x3 CC:Tweaked tile using teletext chars (128..159).
local function drawPixelTile(x, y, fg, bg, art)
    for ty = 0, TILE_H - 1 do
        local py0 = ty * 3 + 1
        local r1 = (art and art[py0]) or "............"
        local r2 = (art and art[py0 + 1]) or "............"
        local r3 = (art and art[py0 + 2]) or "............"
        for tx = 0, TILE_W - 1 do
            local px0 = tx * 2 + 1
            local mask = 0
            if r1:sub(px0, px0) == "#" then mask = mask + 1 end
            if r1:sub(px0 + 1, px0 + 1) == "#" then mask = mask + 2 end
            if r2:sub(px0, px0) == "#" then mask = mask + 4 end
            if r2:sub(px0 + 1, px0 + 1) == "#" then mask = mask + 8 end
            if r3:sub(px0, px0) == "#" then mask = mask + 16 end
            if r3:sub(px0 + 1, px0 + 1) == "#" then mask = mask + 32 end

            term.setCursorPos(x + tx, y + ty)
            if mask >= 32 then
                term.setTextColor(bg)
                term.setBackgroundColor(fg)
                term.write(string.char(128 + (63 - mask)))
            else
                term.setTextColor(fg)
                term.setBackgroundColor(bg)
                term.write(string.char(128 + mask))
            end
        end
    end
end

local function centerText(s, width)
    s = tostring(s or "")
    if #s >= width then return s:sub(1, width) end
    local left = math.floor((width - #s) / 2)
    return string.rep(" ", left) .. s .. string.rep(" ", width - #s - left)
end

local homeBuf = {}

local function drawStatusBar(theme, settings, hasGps)
    local w = term.getSize()
    local unread = Notify.getUnreadCount()
    local clk = formatClock()
    local hasSig = Transport.hasWireless()
    term.setCursorPos(1, 1)
    term.setBackgroundColor(theme.interface.panel)
    term.setTextColor(theme.interface.text)
    term.write(" " .. clk .. " ")
    term.setTextColor(hasSig and colors.lime or colors.red)
    term.write(hasSig and "SIG" or "OFF")
    term.setTextColor(theme.interface.muted)
    term.write(" ")
    term.setTextColor(hasGps and colors.lightBlue or colors.lightGray)
    term.write(hasGps and "GPS" or "---")

    local badgeTxt = ""
    if unread > 0 then
        badgeTxt = unread > 9 and " [!]" or (" [" .. unread .. "]")
        term.setBackgroundColor(colors.red)
        term.setTextColor(colors.white)
        term.write(badgeTxt)
        term.setBackgroundColor(theme.interface.panel)
    end
    local usedLeft = 1 + #clk + 1 + 3 + 1 + 3 + #badgeTxt
    local nameTag = tostring(settings.username or ""):sub(1, math.max(0, w - usedLeft - 2))
    local pad = math.max(1, w - usedLeft - #nameTag)
    term.setTextColor(theme.interface.text)
    term.write(string.rep(" ", pad) .. nameTag .. " ")
    return clk, hasSig, unread
end

local function drawHomeScreen(theme, settings, icons, page, selIdx, totalPages, hasGps)
    return Storage.drawBuffered(term, homeBuf, function()
        local w, h = term.getSize()
        local unread = Notify.getUnreadCount()

        -- Top phone status bar (row 1)
        local clk, hasSig = drawStatusBar(theme, settings, hasGps)

        -- Clean split CaveCorp brand + version line on row 2
        local brandLeft = " CaveCorp"
        local verRight = "v" .. tostring(config.version) .. " "
        local midPad = math.max(1, w - #brandLeft - #verRight)
        term.setCursorPos(1, 2)
        term.setBackgroundColor(theme.interface.background)
        term.setTextColor(colors.yellow)
        term.write(brandLeft)
        term.setTextColor(theme.interface.muted)
        term.write(string.rep(" ", midPad) .. verRight)

        -- Clear body rows cleanly inside offscreen buffer
        for ry = 3, h - 2 do
            writePad(ry, "", theme.interface.text, theme.interface.background)
        end

        -- Draw 3x2 visual pixel-art icon grid for current page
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

            drawPixelTile(x, y, app.fg, app.bg, app.art)

            -- Crisp accent brackets when selected
            if isSel then
                term.setBackgroundColor(theme.interface.background)
                term.setTextColor(theme.interface.accent)
                term.setCursorPos(x - 1, y + 1)
                term.write(">")
                term.setCursorPos(x + TILE_W, y + 1)
                term.write("<")
            end

            -- Red notification badge on Messages tile or any folder containing Messages
            local showBadge = (app.id == "messages" and unread > 0)
            if (not showBadge) and app.isFolder and unread > 0 and type(app.apps) == "table" then
                for fi = 1, #app.apps do
                    if app.apps[fi].id == "messages" then showBadge = true; break end
                end
            end
            if showBadge then
                local bStr = unread > 9 and "9+" or tostring(unread)
                term.setCursorPos(x + TILE_W - #bStr, y)
                term.setBackgroundColor(colors.red)
                term.setTextColor(colors.white)
                term.write(bStr)
            end

            -- App label pill right under icon tile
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

        -- Clean contextual subtitle / rotating quick tip (row 18)
        local tips = {
            "Scroll or Tab flips pages",
            "Caveopoly mirrors on Tables",
            "Tap toast to open chat",
        }
        local sel = icons[selIdx]
        local subLine = (sel and sel.hint) or ""
        if not hasSig then
            subLine = "No modem - offline mode"
        elseif (math.floor(Storage.nowEpoch() / 12000) % 3) == 0 and totalPages > 1 then
            subLine = tips[(math.floor(Storage.nowEpoch() / 12000) % #tips) + 1]
        end
        writePad(18, centerText(subLine, w), (not hasSig) and colors.orange or theme.interface.muted, theme.interface.background)

        -- Persistent Smartphone Dock Bar (rows 19-20)
        term.setBackgroundColor(theme.interface.panel)
        term.setCursorPos(1, 19)
        term.write(string.rep(" ", w))
        local msgsLabel = " MSGS "
        local msgsFg = colors.lime
        local msgsBg = theme.interface.panel
        if unread > 0 then
            msgsLabel = unread > 9 and "MSG[+]" or ("MSG[" .. unread .. "]")
            msgsFg = colors.white
            msgsBg = colors.red
        end
        local dock = {
            { label = msgsLabel, fg = msgsFg, bg = msgsBg },
            { label = " GPS  ", fg = colors.lightBlue },
            { label = " SET  ", fg = colors.white },
            { label = (totalPages > 1) and " <PG> " or " TBL  ", fg = (totalPages > 1) and theme.interface.accent or colors.yellow },
        }
        term.setCursorPos(2, 19)
        for i = 1, #dock do
            term.setBackgroundColor(dock[i].bg or theme.interface.panel)
            term.setTextColor(dock[i].fg)
            term.write(dock[i].label)
        end
        writePad(20, "  1-6/Tap/Ent      Q=Off", theme.interface.muted, theme.interface.panel)
        Notify.drawBanner(term, theme)
        return clk, hasSig, unread
    end)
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

local CAVECORP_BOOT_LOGO = {
    "......YYYYYYYY......",
    "....YYYYYYYYYYYY....",
    "..YYYY........YYYY..",
    "YYYY............YYYY",
    "YYYY.....EE.....YYYY",
    "YYYY....EEEE........",
    "YYYY...EEEEEE.......",
    "YYYY..EEEEEEEE......",
    "YYYY...EEEEEE.......",
    "YYYY....DDDD........",
    "YYYY.....DD.....YYYY",
    "YYYY............YYYY",
    "..YYYY........YYYY..",
    "....YYYYYYYYYYYY....",
    "......YYYYYYYY......",
}

local function bootLogoBlit(ch)
    if ch == "Y" then return "4" end
    if ch == "E" then return "5" end
    if ch == "D" then return "d" end
    return "f"
end

local function bootLogoColor(ch)
    if ch == "Y" then return colors.yellow end
    if ch == "E" then return colors.lime end
    if ch == "D" then return colors.green end
    return colors.black
end

local function drawCaveCorpBootSplash(progress, statusText, fullDraw)
    local w, h = term.getSize()
    local logoW = 10
    local logoH = 5
    local startX = math.max(1, math.floor((w - logoW) / 2) + 1)
    local startY = math.max(2, math.floor((h - 12) / 2))
    local brandY = startY + logoH + 1
    local subY = brandY + 1

    if fullDraw ~= false then
        term.setBackgroundColor(colors.black)
        term.clear()

        for ty = 0, logoH - 1 do
            local py = ty * 3 + 1
            local r1 = CAVECORP_BOOT_LOGO[py] or ""
            local r2 = CAVECORP_BOOT_LOGO[py + 1] or ""
            local r3 = CAVECORP_BOOT_LOGO[py + 2] or ""
            local chars, fgs, bgs = {}, {}, {}
            for tx = 0, logoW - 1 do
                local px = tx * 2 + 1
                local p = {
                    r1:sub(px, px), r1:sub(px + 1, px + 1),
                    r2:sub(px, px), r2:sub(px + 1, px + 1),
                    r3:sub(px, px), r3:sub(px + 1, px + 1),
                }
                local fgCh = "."
                for i = 1, 6 do
                    if p[i] ~= "." then fgCh = p[i]; break end
                end
                local mask = 0
                local bits = { 1, 2, 4, 8, 16, 32 }
                for i = 1, 6 do
                    if p[i] == fgCh then mask = mask + bits[i] end
                end
                local cChar, cFg, cBg
                if mask >= 32 then
                    cChar = string.char(128 + (63 - mask))
                    cFg = "."
                    cBg = fgCh
                else
                    cChar = string.char(128 + mask)
                    cFg = fgCh
                    cBg = "."
                end
                if term.blit then
                    chars[tx + 1] = cChar
                    fgs[tx + 1] = bootLogoBlit(cFg)
                    bgs[tx + 1] = bootLogoBlit(cBg)
                else
                    term.setCursorPos(startX + tx, startY + ty)
                    term.setTextColor(bootLogoColor(cFg))
                    term.setBackgroundColor(bootLogoColor(cBg))
                    term.write(cChar)
                end
            end
            if term.blit then
                term.setCursorPos(startX, startY + ty)
                term.blit(table.concat(chars), table.concat(fgs), table.concat(bgs))
            end
        end

        local leftTxt = "C A V E "
        local rightTxt = " C O R P"
        local brandX = math.max(1, math.floor((w - (#leftTxt + #rightTxt)) / 2) + 1)
        if brandY <= h then
            term.setCursorPos(brandX, brandY)
            term.setBackgroundColor(colors.black)
            term.setTextColor(colors.white)
            term.write(leftTxt)
            term.setTextColor(colors.yellow)
            term.write(rightTxt)
        end

        local subTxt = "CaveOS v" .. tostring(config.version)
        if subY <= h then
            term.setCursorPos(math.max(1, math.floor((w - #subTxt) / 2) + 1), subY)
            term.setBackgroundColor(colors.black)
            term.setTextColor(colors.lightGray)
            term.write(subTxt)
        end
    end

    local barW = math.min(18, math.max(10, w - 8))
    local barX = math.max(1, math.floor((w - barW) / 2) + 1)
    local barY = subY + 2
    if barY < h - 1 then
        local filled = math.max(0, math.min(barW, math.floor(barW * (progress or 0) + 0.5)))
        term.setCursorPos(barX, barY)
        if filled > 0 then
            term.setBackgroundColor(colors.lime)
            term.write(string.rep(" ", filled))
        end
        if barW - filled > 0 then
            term.setBackgroundColor(colors.gray)
            term.write(string.rep(" ", barW - filled))
        end
    end

    if h >= 2 then
        term.setCursorPos(1, h)
        term.setBackgroundColor(colors.black)
        term.write(string.rep(" ", w))
        if statusText and statusText ~= "" then
            local st = statusText:sub(1, w - 2)
            term.setCursorPos(math.max(1, math.floor((w - #st) / 2) + 1), h)
            term.setTextColor(colors.lightGray)
            term.write(st)
        end
    end
end

function CaveOS.run()
    local settings = Settings.load()
    local myLower = tostring(settings.username or ""):lower()
    local roleMatchesUser = (tostring(settings.cachedRoleUser or ""):lower() == myLower)
    local currentRole = (roleMatchesUser and (settings.cachedRole == "owner" or settings.cachedRole == "admin")) and settings.cachedRole or "player"
    local currentShopkeep = (roleMatchesUser and (settings.cachedShopkeep == true or currentRole == "owner")) and true or false
    local theme = Themes.load(settings.themeName)
    Themes.apply(term, theme, settings.paletteRemapping)
    drawCaveCorpBootSplash(0.55, "Starting CaveOS...", true)
    local splashActive = true

    -- Zero-config first-run setup: ask for username + password once per device.
    if not settings.firstRunDone or settings.username == "" then
        splashActive = false
        SettingsUI.promptUsername(settings, theme, "Welcome to CaveOS")
    end
    if not settings.authToken or settings.authToken == "" then
        splashActive = false
        SettingsUI.promptPassword(settings, theme, "Set Password", "Protects " .. settings.username)
    end
    myLower = tostring(settings.username or ""):lower()
    roleMatchesUser = (tostring(settings.cachedRoleUser or ""):lower() == myLower)
    currentRole = (roleMatchesUser and (settings.cachedRole == "owner" or settings.cachedRole == "admin")) and settings.cachedRole or "player"
    currentShopkeep = (roleMatchesUser and (settings.cachedShopkeep == true or currentRole == "owner")) and true or false

    drawCaveCorpBootSplash(0.72, "Connecting...", not splashActive)
    splashActive = true
    Transport.openWireless()
    -- Boot GPS & message notification presence immediately on phone startup.
    pcall(GpsClient.pingPresence, settings)
    pcall(GpsClient.pushBackgroundFix, settings, 1.0)

    if settings.autoUpdate ~= false then
        drawCaveCorpBootSplash(0.88, "Checking updates...", false)
        pcall(Updater.autoCheckAndUpdate, "pocket", false)
        Themes.apply(term, theme, settings.paletteRemapping)
    end
    drawCaveCorpBootSplash(1.0, "Ready", false)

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
            runModule("Messages", "cave.apps.messages", function(m) m.run(settings, theme) end)
        elseif app.id == "gps" then
            runModule("GPS Radar", "cave.apps.gps", function(m) m.run(settings, theme) end)
        elseif app.id == "chess" then
            runModule("Cave Chess", "cave.chess.screens", function(m) m.run(settings, theme) end)
        elseif app.id == "connect4" then
            runModule("Connect 4", "cave.games.connect4_ui", function(m) m.run(settings, theme) end)
        elseif app.id == "tictactoe" then
            runModule("Tic-Tac-Toe", "cave.games.tictactoe_ui", function(m) m.run(settings, theme) end)
        elseif app.id == "wordle" then
            runModule("Wordle", "cave.games.wordle_ui", function(m) m.run(settings, theme) end)
        elseif app.id == "battleship" then
            runModule("Battleship", "cave.games.battleship_ui", function(m) m.run(settings, theme) end)
        elseif app.id == "checkers" then
            runModule("Checkers", "cave.games.checkers_ui", function(m) m.run(settings, theme) end)
        elseif app.id == "minesweeper" then
            runModule("Minesweeper", "cave.games.minesweeper_ui", function(m) m.run(settings, theme) end)
        elseif app.id == "solitaire" then
            runModule("Solitaire", "cave.games.solitaire_ui", function(m) m.run(settings, theme) end)
        elseif app.id == "uno" then
            runModule("CaveCorp UNO", "cave.apps.uno", function(m) m.run(settings, theme) end)
        elseif app.id == "werewolf" then
            runModule("Werewolf", "cave.apps.werewolf", function(m) m.run(settings, theme) end)
        elseif app.id == "caveopoly" then
            runModule("Caveopoly", "cave.apps.caveopoly", function(m) m.run(settings, theme) end)
        elseif app.id == "tycoon" then
            runModule("CaveTycoon", "cave.apps.tycoon", function(m) m.run(settings, theme) end)
        elseif app.id == "shop" then
            if currentShopkeep then
                runModule("CaveCorp Shops", "cave.apps.shop", function(m) m.run(settings, theme) end)
            end
        elseif app.id == "poker" then
            runModule("Texas Hold'em", "cave.apps.poker", function(m) m.run(settings, theme) end)
        elseif app.id == "tables" then
            runModule("Nearby Tables", "cave.apps.tables", function(m) m.run(settings, theme) end)
        elseif app.id == "kiosk" then
            runModule("CaveTable Tabletop", "cave.casino.kiosk", function(m) m.run() end)
        elseif app.id == "music" then
            runModule("CaveMusic", "cave.apps.music", function(m) m.run(settings, theme) end)
        elseif app.id == "directory" then
            runModule("People Online", "cave.apps.directory", function(m) m.run(settings, theme) end)
        elseif app.id == "status" then
            runModule("Server Status", "cave.apps.server_status", function(m) m.run(settings, theme) end)
        elseif app.id == "admin" then
            if currentRole == "owner" or currentRole == "admin" then
                runModule("CaveCorp Admin", "cave.apps.admin", function(m) m.run(settings, theme) end)
            end
        elseif app.id == "coins" then
            runModule("CaveCoins", "cave.apps.coins", function(m) m.run(settings, theme) end)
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
        elseif app.module then
            runModule(app.label, app.module, function(m) m.run(settings, theme) end)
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

    local function drawFolderScreen(folder, fApps, fPage, fSelIdx, fTotalPages)
        Storage.drawBuffered(term, homeBuf, function()
            local w, h = term.getSize()
            term.setBackgroundColor(theme.interface.background)
            term.clear()
            term.setCursorPos(1, 1)
            term.setBackgroundColor(folder.bg or theme.interface.panel)
            term.setTextColor(folder.fg or colors.white)
            local hdr = " < " .. tostring(folder.label or "Folder") .. " "
            term.write(hdr .. string.rep(" ", math.max(0, w - #hdr - 4)))
            term.setBackgroundColor(colors.red)
            term.setTextColor(colors.white)
            term.write("  X ")

            local countLeft = " " .. tostring(#fApps) .. " apps"
            local escRight = "Esc/Back "
            local subPad = math.max(1, w - #countLeft - #escRight)
            writePad(2, countLeft .. string.rep(" ", subPad) .. escRight, theme.interface.muted, theme.interface.background)

            local startIdx = (fPage - 1) * PER_PAGE + 1
            for slot = 0, PER_PAGE - 1 do
                local idx = startIdx + slot
                local app = fApps[idx]
                if not app then break end
                local col = slot % 3
                local row = math.floor(slot / 3)
                local x = TILE_XS[col + 1]
                local y = TILE_YS[row + 1]
                local isSel = (idx == fSelIdx)
                drawPixelTile(x, y, app.fg, app.bg, app.art)
                if isSel then
                    term.setBackgroundColor(theme.interface.background)
                    term.setTextColor(theme.interface.accent)
                    term.setCursorPos(x - 1, y + 1); term.write(">")
                    term.setCursorPos(x + TILE_W, y + 1); term.write("<")
                end
                term.setCursorPos(x - 1, y + TILE_H)
                term.setBackgroundColor(isSel and theme.interface.accent or theme.interface.background)
                term.setTextColor(isSel and colors.black or theme.interface.text)
                term.write(centerText(app.label, TILE_W + 2))
            end

            local dots = ""
            for p = 1, fTotalPages do
                dots = dots .. (p == fPage and "*" or "o") .. (p < fTotalPages and " " or "")
            end
            writePad(16, centerText(dots, w), theme.interface.accent, theme.interface.background)
            local sel = fApps[fSelIdx]
            if sel then
                writePad(18, centerText(sel.hint, w), theme.interface.muted, theme.interface.background)
            end
            local pgTag = (fTotalPages > 1) and ("<PG " .. fPage .. "/" .. fTotalPages .. ">") or "    "
            local backLeft = " [< BACK]"
            local dockPad = math.max(1, w - #backLeft - #pgTag - 1)
            writePad(19, backLeft .. string.rep(" ", dockPad) .. pgTag .. " ", theme.interface.accent, theme.interface.panel)
            writePad(20, "  1-6/Tap/Ent     B=Back", theme.interface.muted, theme.interface.panel)
            Notify.drawBanner(term, theme)
        end)
    end

    local shouldExit = false

    local function openFolder(folder)
        local fApps = folder.apps or {}
        if #fApps == 0 then return nil end
        local fPage, fSelIdx = 1, 1
        local fTotalPages = math.max(1, math.ceil(#fApps / PER_PAGE))
        local needsDraw = true
        while not shouldExit do
            if needsDraw then
                drawFolderScreen(folder, fApps, fPage, fSelIdx, fTotalPages)
                needsDraw = false
            end
            local ev, a, b, c = os.pullEvent()
            if ev == "cave_notify" or ev == "cave_notify_expire" then
                needsDraw = true
            elseif ev == "cave_role_changed" then
                return nil
            elseif ev == "mouse_scroll" then
                if fTotalPages > 1 then
                    if a > 0 then
                        fPage = (fPage % fTotalPages) + 1
                    else
                        fPage = (fPage > 1) and (fPage - 1) or fTotalPages
                    end
                    fSelIdx = (fPage - 1) * PER_PAGE + 1
                    needsDraw = true
                end
            elseif ev == "char" then
                local ch = tostring(a):lower()
                local num = tonumber(ch)
                local startIdx = (fPage - 1) * PER_PAGE + 1
                if num and num >= 1 and num <= PER_PAGE then
                    local target = startIdx + num - 1
                    if fApps[target] then return fApps[target] end
                elseif ch == "d" then
                    fSelIdx = (fSelIdx < #fApps) and (fSelIdx + 1) or 1
                    fPage = math.ceil(fSelIdx / PER_PAGE)
                    needsDraw = true
                elseif ch == "a" then
                    fSelIdx = (fSelIdx > 1) and (fSelIdx - 1) or #fApps
                    fPage = math.ceil(fSelIdx / PER_PAGE)
                    needsDraw = true
                elseif ch == "s" then
                    local t = fSelIdx + 3
                    if t <= math.min(#fApps, startIdx + PER_PAGE - 1) then
                        fSelIdx = t
                        needsDraw = true
                    end
                elseif ch == "w" then
                    local t = fSelIdx - 3
                    if t >= startIdx then
                        fSelIdx = t
                        needsDraw = true
                    end
                elseif ch == "b" or ch == "q" then
                    return nil
                end
            elseif ev == "key" then
                local startIdx = (fPage - 1) * PER_PAGE + 1
                if a == keys.right then
                    fSelIdx = (fSelIdx < #fApps) and (fSelIdx + 1) or 1
                    fPage = math.ceil(fSelIdx / PER_PAGE)
                    needsDraw = true
                elseif a == keys.left then
                    fSelIdx = (fSelIdx > 1) and (fSelIdx - 1) or #fApps
                    fPage = math.ceil(fSelIdx / PER_PAGE)
                    needsDraw = true
                elseif a == keys.down then
                    local t = fSelIdx + 3
                    if t <= math.min(#fApps, startIdx + PER_PAGE - 1) then
                        fSelIdx = t
                        needsDraw = true
                    end
                elseif a == keys.up then
                    local t = fSelIdx - 3
                    if t >= startIdx then
                        fSelIdx = t
                        needsDraw = true
                    end
                elseif a == keys.tab then
                    if fTotalPages > 1 then
                        fPage = (fPage % fTotalPages) + 1
                        fSelIdx = (fPage - 1) * PER_PAGE + 1
                        needsDraw = true
                    end
                elseif a == keys.enter then
                    return fApps[fSelIdx]
                elseif a == keys.backspace or a == keys.escape then
                    return nil
                end
            elseif ev == "mouse_click" then
                local sw = term.getSize()
                local nAct, nInfo = Notify.handleClick(b, c, sw)
                if nAct == "open" and nInfo then
                    Notify.setPendingOpenThread(nInfo)
                    return { id = "messages", label = "Msgs" }
                elseif nAct == "dismissed" then
                    needsDraw = true
                elseif c == 1 then
                    return nil
                elseif (c == 19 or c == 20) and b <= 11 then
                    return nil
                elseif (c == 19 and b >= 16 and fTotalPages > 1) or (c == 16 and fTotalPages > 1) then
                    fPage = (fPage % fTotalPages) + 1
                    fSelIdx = (fPage - 1) * PER_PAGE + 1
                    needsDraw = true
                else
                    local hit = hitTestGrid(b, c, fPage, #fApps)
                    if hit then
                        return fApps[hit]
                    end
                end
            elseif ev == "terminate" then
                shouldExit = true
                return nil
            end
        end
        return nil
    end

    local allIcons = buildIconList(currentRole, currentShopkeep)
    local icons = buildHomeEntries(allIcons)
    local page = 1
    local selIdx = 1
    local hasGps = (GpsClient.getLastFix() ~= nil)

    local function findRawIcon(id)
        for idx = 1, #allIcons do
            if allIcons[idx].id == id then return allIcons[idx] end
        end
        return nil
    end

    local function osMainLoop()
        while not shouldExit do
            allIcons = buildIconList(currentRole, currentShopkeep)
            icons = buildHomeEntries(allIcons)
            local totalPages = math.max(1, math.ceil(#icons / PER_PAGE))
            if page > totalPages then page = totalPages end
            if selIdx > #icons then selIdx = #icons end
            if selIdx < 1 then selIdx = 1 end

            local chosenApp = nil
            local clockTimer = os.startTimer(10)
            local needsDraw = true
            local lastClk, lastSig, lastUnread = nil, nil, nil
            while true do
                if needsDraw then
                    lastClk, lastSig, lastUnread = drawHomeScreen(theme, settings, icons, page, selIdx, totalPages, hasGps)
                    needsDraw = false
                end
                local ev, a, b, c = os.pullEvent()
                if ev == "timer" and a == clockTimer then
                    clockTimer = os.startTimer(10)
                    local curClk = formatClock()
                    local curSig = Transport.hasWireless()
                    local curUnread = Notify.getUnreadCount()
                    if curUnread ~= lastUnread then
                        needsDraw = true
                    elseif curClk ~= lastClk or curSig ~= lastSig then
                        if not Notify.getActive() then
                            lastClk, lastSig, lastUnread = drawStatusBar(theme, settings, hasGps)
                        else
                            lastClk, lastSig, lastUnread = curClk, curSig, curUnread
                        end
                    end
                elseif ev == "cave_gps_refreshed" then
                    local newGps = (GpsClient.getLastFix() ~= nil)
                    if newGps ~= hasGps then
                        hasGps = newGps
                        if not Notify.getActive() then
                            lastClk, lastSig, lastUnread = drawStatusBar(theme, settings, hasGps)
                        end
                    end
                elseif ev == "cave_role_changed" then
                    allIcons = buildIconList(currentRole, currentShopkeep)
                    icons = buildHomeEntries(allIcons)
                    totalPages = math.max(1, math.ceil(#icons / PER_PAGE))
                    if page > totalPages then page = totalPages end
                    if selIdx > #icons then selIdx = #icons end
                    needsDraw = true
                elseif ev == "cave_notify" or ev == "cave_notify_expire" then
                    needsDraw = true
                elseif ev == "mouse_scroll" then
                    if totalPages > 1 then
                        if a > 0 then
                            page = (page % totalPages) + 1
                        else
                            page = (page > 1) and (page - 1) or totalPages
                        end
                        selIdx = (page - 1) * PER_PAGE + 1
                        needsDraw = true
                    end
                elseif ev == "char" then
                    local startIdx = (page - 1) * PER_PAGE + 1
                    local ch = tostring(a):lower()
                    local num = tonumber(ch)
                    if num and num >= 1 and num <= PER_PAGE then
                        local target = startIdx + num - 1
                        if icons[target] then
                            selIdx = target
                            chosenApp = icons[target]
                            break
                        end
                    elseif ch == "d" then
                        if selIdx < #icons then
                            selIdx = selIdx + 1
                            page = math.ceil(selIdx / PER_PAGE)
                        else
                            selIdx = 1; page = 1
                        end
                        needsDraw = true
                    elseif ch == "a" then
                        if selIdx > 1 then
                            selIdx = selIdx - 1
                            page = math.ceil(selIdx / PER_PAGE)
                        else
                            selIdx = #icons; page = totalPages
                        end
                        needsDraw = true
                    elseif ch == "s" then
                        local target = selIdx + 3
                        if target <= math.min(#icons, startIdx + PER_PAGE - 1) then
                            selIdx = target
                            needsDraw = true
                        end
                    elseif ch == "w" then
                        local target = selIdx - 3
                        if target >= startIdx then
                            selIdx = target
                            needsDraw = true
                        end
                    elseif ch == "q" then
                        shouldExit = true
                        return
                    end
                elseif ev == "key" then
                    local startIdx = (page - 1) * PER_PAGE + 1
                    if a == keys.right then
                        if selIdx < #icons then
                            selIdx = selIdx + 1
                            page = math.ceil(selIdx / PER_PAGE)
                        else
                            selIdx = 1; page = 1
                        end
                        needsDraw = true
                    elseif a == keys.left then
                        if selIdx > 1 then
                            selIdx = selIdx - 1
                            page = math.ceil(selIdx / PER_PAGE)
                        else
                            selIdx = #icons; page = totalPages
                        end
                        needsDraw = true
                    elseif a == keys.down then
                        local target = selIdx + 3
                        if target <= math.min(#icons, startIdx + PER_PAGE - 1) then
                            selIdx = target
                            needsDraw = true
                        end
                    elseif a == keys.up then
                        local target = selIdx - 3
                        if target >= startIdx then
                            selIdx = target
                            needsDraw = true
                        end
                    elseif a == keys.tab then
                        page = (page % totalPages) + 1
                        selIdx = (page - 1) * PER_PAGE + 1
                        needsDraw = true
                    elseif a == keys.enter then
                        chosenApp = icons[selIdx]
                        break
                    end
                elseif ev == "mouse_click" then
                    local sw = term.getSize()
                    local nAct, nInfo = Notify.handleClick(b, c, sw)
                    if nAct == "open" and nInfo then
                        Notify.setPendingOpenThread(nInfo)
                        chosenApp = { id = "messages", label = "Msgs" }
                        break
                    elseif nAct == "dismissed" then
                        needsDraw = true
                    elseif c == 19 then
                        -- Dock bar taps (always find real app even when inside a folder)
                        if b >= 2 and b <= 7 then
                            chosenApp = findRawIcon("messages")
                            break
                        elseif b >= 8 and b <= 13 then
                            chosenApp = findRawIcon("gps")
                            break
                        elseif b >= 14 and b <= 19 then
                            chosenApp = findRawIcon("settings")
                            break
                        elseif b >= 20 then
                            if totalPages > 1 then
                                page = (page % totalPages) + 1
                                selIdx = (page - 1) * PER_PAGE + 1
                                needsDraw = true
                            else
                                chosenApp = findRawIcon("tables") or findRawIcon("store")
                                break
                            end
                        end
                    elseif c == 16 and totalPages > 1 then
                        page = (page % totalPages) + 1
                        selIdx = (page - 1) * PER_PAGE + 1
                        needsDraw = true
                    elseif c == 20 and b >= 19 then
                        shouldExit = true
                        return
                    else
                        local hit = hitTestGrid(b, c, page, #icons)
                        if hit then
                            selIdx = hit
                            chosenApp = icons[hit]
                            break
                        end
                    end
                elseif ev == "terminate" then
                    shouldExit = true
                    return
                end
            end

            if chosenApp then
                if chosenApp.isFolder then
                    local picked = openFolder(chosenApp)
                    if picked then
                        shouldExit = launchApp(picked)
                    end
                else
                    shouldExit = launchApp(chosenApp)
                end
                hasGps = (GpsClient.getLastFix() ~= nil)
            end
        end
    end

    -- Keep always-on GPS tracking & live message push notifications active across Home Screen and all apps.
    parallel.waitForAny(
        osMainLoop,
        function()
            local lastPresenceAt = 0
            local lastHadFix = (GpsClient.getLastFix() ~= nil)
            while not shouldExit do
                local delay = GpsClient.FAIL_BACKOFF or 10
                if not Transport.hasWireless() then
                    if Transport.openWireless() then
                        os.queueEvent("cave_gps_refreshed")
                    end
                end
                if Transport.hasWireless() then
                    local now = os.epoch and os.epoch("utc") or 0
                    if lastPresenceAt == 0 or (now - lastPresenceAt) >= 10000 then
                        pcall(GpsClient.pingPresence, settings)
                        lastPresenceAt = now
                    end
                    local okFix, fix, sent = pcall(GpsClient.pushBackgroundFix, settings, 1.0)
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
                            local pushed = Notify.pushFromEnvelope(nb, settings.username)
                            if pushed then
                                expireTimer = os.startTimer(5.2)
                            end
                        elseif nb.type == "admin_broadcast" then
                            local pushed = Notify.pushBroadcast(nb)
                            if pushed then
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
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    print(config.osName .. " closed. Run 'startup' to reopen.")
end

return CaveOS

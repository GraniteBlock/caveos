-- install.lua
-- One-command guided installer & updater for CaveOS, Home Server Hub, and Wired Workers.
-- Supports BOTH:
--   1. HTTP install (GitHub raw / Gist / custom host):  wget run <BASE_URL>/install.lua
--   2. Offline floppy disk install:                    disk/install.lua
-- Preserves /cave_data/ (settings, themes, profiles, matches) on updates.
-- Backs up any existing /startup.lua to /startup.lua.bak and enables auto-boot.

local DEFAULT_BASE_URL = "https://raw.githubusercontent.com/GraniteBlock/caveos/main"

local POCKET_FILES = {
    "cave/shared/config.lua",
    "cave/shared/storage.lua",
    "cave/shared/auth.lua",
    "cave/shared/palette.lua",
    "cave/shared/protocol.lua",
    "cave/shared/transport.lua",
    "cave/shared/wordle.lua",
    "cave/shared/crypto.lua",
    "cave/core/board.lua",
    "cave/core/chess.lua",
    "cave/core/notation.lua",
    "cave/os/themes.lua",
    "cave/os/settings.lua",
    "cave/os/gps_client.lua",
    "cave/os/notify.lua",
    "cave/os/theme_editor.lua",
    "cave/os/app_store.lua",
    "cave/os/files_app.lua",
    "cave/os/settings_ui.lua",
    "cave/os/os.lua",
    "cave/chess/client_net.lua",
    "cave/chess/board_ui.lua",
    "cave/chess/screens.lua",
    "cave/os/updater.lua",
    "cave/games/connect4_ui.lua",
    "cave/games/tictactoe_ui.lua",
    "cave/apps/messages.lua",
    "cave/apps/gps.lua",
    "cave/apps/chat.lua",
    "cave/apps/mail.lua",
    "cave/apps/directory.lua",
    "cave/apps/server_status.lua",
    "cave/games/wordle_ui.lua",
    "cave/games/battleship_ui.lua",
    "cave/games/checkers_ui.lua",
    "cave/games/minesweeper_ui.lua",
    "cave/apps/admin.lua",
    "cave/apps/coins.lua",
    "cave/apps/market.lua",
    "cave/apps/casino.lua",
    "cave/apps/casino_dice.lua",
    "cave/apps/blackjack.lua",
    "cave/apps/sketch.lua",
    "cave/apps/poker.lua",
    "cave/games/solitaire_ui.lua",
    "cave/casino/ui.lua",
    "cave/casino/uno.lua",
    "cave/casino/games.lua",
    "cave/casino/poker.lua",
    "cave/casino/dice_tables.lua",
    "cave/casino/family_tables.lua",
    "cave/casino/kiosk.lua",
    "cave/apps/tables.lua",
    "cave/desktop/os.lua",
    "cave/apps/uno.lua",
    "cave/apps/shop.lua",
    "cave/apps/music.lua",
    "cave/apps/werewolf.lua",
    "cave/apps/caveopoly.lua",
    "cave/apps/tycoon.lua",
    "startup.lua",
}

local SERVER_FILES = {
    "cave/shared/config.lua",
    "cave/shared/storage.lua",
    "cave/shared/auth.lua",
    "cave/shared/palette.lua",
    "cave/shared/protocol.lua",
    "cave/shared/transport.lua",
    "cave/shared/wordle.lua",
    "cave/shared/crypto.lua",
    "cave/core/board.lua",
    "cave/core/chess.lua",
    "cave/core/notation.lua",
    "cave/core/match.lua",
    "cave/server/games/plugin_registry.lua",
    "cave/server/games/chess.lua",
    "cave/server/games/_template.lua",
    "cave/server/sessions.lua",
    "cave/server/challenges.lua",
    "cave/server/lobby.lua",
    "cave/server/cluster.lua",
    "cave/server/persistence.lua",
    "cave/server/console.lua",
    "cave/server/hub.lua",
    "cave/server/worker.lua",
    "cave/server/gps_host.lua",
    "cave/server/casino_tables.lua",
    "cave/os/updater.lua",
    "cave/server/games/connect4.lua",
    "cave/server/games/tictactoe.lua",
    "cave/server/games/battleship.lua",
    "cave/server/games/checkers.lua",
    "cave/server/poker.lua",
    "cave/tv/os.lua",
    "cave/tv/youtube.lua",
    "cave/server/shops.lua",
    "cave/server/shop.lua",
    "cave/server/storage_sync.lua",
    "cave/server/storage_node.lua",
    "cave/server/music_box.lua",
    "cave/server/music_vault.lua",
    "cave/server/werewolf.lua",
    "cave/server/caveopoly.lua",
    "cave/server/tycoon.lua",
    "startup.lua",
    "cave/tests/test_perft.lua",
    "cave/tests/test_chess.lua",
    "cave/tests/test_server_cluster.lua",
    "cave/tests/test_runner.lua",
}

local ROLE_FILES = {
    ["casino"] = {
        "cave/casino/dice_tables.lua",
        "cave/casino/family_tables.lua",
        "cave/casino/games.lua",
        "cave/casino/kiosk.lua",
        "cave/casino/poker.lua",
        "cave/casino/ui.lua",
        "cave/casino/uno.lua",
        "cave/os/updater.lua",
        "cave/shared/config.lua",
        "cave/shared/protocol.lua",
        "cave/shared/storage.lua",
        "cave/shared/transport.lua",
        "startup.lua",
    },
    ["cave_tv"] = {
        "cave/os/updater.lua",
        "cave/shared/config.lua",
        "cave/shared/storage.lua",
        "cave/shared/transport.lua",
        "cave/tv/os.lua",
        "cave/tv/youtube.lua",
        "startup.lua",
    },
    ["desktop"] = {
        "cave/apps/admin.lua",
        "cave/apps/blackjack.lua",
        "cave/apps/casino.lua",
        "cave/apps/casino_dice.lua",
        "cave/apps/caveopoly.lua",
        "cave/apps/coins.lua",
        "cave/apps/directory.lua",
        "cave/apps/gps.lua",
        "cave/apps/market.lua",
        "cave/apps/messages.lua",
        "cave/apps/music.lua",
        "cave/apps/poker.lua",
        "cave/apps/server_status.lua",
        "cave/apps/shop.lua",
        "cave/apps/sketch.lua",
        "cave/apps/tables.lua",
        "cave/apps/tycoon.lua",
        "cave/apps/uno.lua",
        "cave/apps/werewolf.lua",
        "cave/casino/dice_tables.lua",
        "cave/casino/family_tables.lua",
        "cave/casino/games.lua",
        "cave/casino/kiosk.lua",
        "cave/casino/poker.lua",
        "cave/casino/ui.lua",
        "cave/casino/uno.lua",
        "cave/chess/board_ui.lua",
        "cave/chess/client_net.lua",
        "cave/chess/screens.lua",
        "cave/core/board.lua",
        "cave/core/chess.lua",
        "cave/core/notation.lua",
        "cave/desktop/os.lua",
        "cave/games/battleship_ui.lua",
        "cave/games/checkers_ui.lua",
        "cave/games/connect4_ui.lua",
        "cave/games/minesweeper_ui.lua",
        "cave/games/solitaire_ui.lua",
        "cave/games/tictactoe_ui.lua",
        "cave/games/wordle_ui.lua",
        "cave/os/app_store.lua",
        "cave/os/files_app.lua",
        "cave/os/gps_client.lua",
        "cave/os/notify.lua",
        "cave/os/settings.lua",
        "cave/os/settings_ui.lua",
        "cave/os/theme_editor.lua",
        "cave/os/themes.lua",
        "cave/os/updater.lua",
        "cave/shared/auth.lua",
        "cave/shared/config.lua",
        "cave/shared/crypto.lua",
        "cave/shared/palette.lua",
        "cave/shared/protocol.lua",
        "cave/shared/storage.lua",
        "cave/shared/transport.lua",
        "cave/shared/wordle.lua",
        "startup.lua",
    },
    ["gps"] = {
        "cave/os/updater.lua",
        "cave/server/gps_host.lua",
        "cave/shared/config.lua",
        "cave/shared/storage.lua",
        "cave/shared/transport.lua",
        "startup.lua",
    },
    ["hub"] = {
        "cave/core/board.lua",
        "cave/core/chess.lua",
        "cave/core/match.lua",
        "cave/core/notation.lua",
        "cave/os/updater.lua",
        "cave/server/casino_tables.lua",
        "cave/server/caveopoly.lua",
        "cave/server/challenges.lua",
        "cave/server/cluster.lua",
        "cave/server/console.lua",
        "cave/server/games/battleship.lua",
        "cave/server/games/checkers.lua",
        "cave/server/games/chess.lua",
        "cave/server/games/connect4.lua",
        "cave/server/games/plugin_registry.lua",
        "cave/server/games/tictactoe.lua",
        "cave/server/hub.lua",
        "cave/server/lobby.lua",
        "cave/server/persistence.lua",
        "cave/server/poker.lua",
        "cave/server/sessions.lua",
        "cave/server/shops.lua",
        "cave/server/storage_sync.lua",
        "cave/server/tycoon.lua",
        "cave/server/werewolf.lua",
        "cave/shared/auth.lua",
        "cave/shared/config.lua",
        "cave/shared/protocol.lua",
        "cave/shared/storage.lua",
        "cave/shared/transport.lua",
        "cave/shared/wordle.lua",
        "startup.lua",
    },
    ["music_box"] = {
        "cave/os/updater.lua",
        "cave/server/music_box.lua",
        "cave/shared/config.lua",
        "cave/shared/protocol.lua",
        "cave/shared/storage.lua",
        "cave/shared/transport.lua",
        "startup.lua",
    },
    ["music_vault"] = {
        "cave/server/music_vault.lua",
    },
    ["pocket"] = {
        "cave/apps/admin.lua",
        "cave/apps/blackjack.lua",
        "cave/apps/casino.lua",
        "cave/apps/casino_dice.lua",
        "cave/apps/caveopoly.lua",
        "cave/apps/coins.lua",
        "cave/apps/directory.lua",
        "cave/apps/gps.lua",
        "cave/apps/market.lua",
        "cave/apps/messages.lua",
        "cave/apps/music.lua",
        "cave/apps/poker.lua",
        "cave/apps/server_status.lua",
        "cave/apps/shop.lua",
        "cave/apps/sketch.lua",
        "cave/apps/tables.lua",
        "cave/apps/tycoon.lua",
        "cave/apps/uno.lua",
        "cave/apps/werewolf.lua",
        "cave/casino/dice_tables.lua",
        "cave/casino/family_tables.lua",
        "cave/casino/games.lua",
        "cave/casino/kiosk.lua",
        "cave/casino/poker.lua",
        "cave/casino/ui.lua",
        "cave/casino/uno.lua",
        "cave/chess/board_ui.lua",
        "cave/chess/client_net.lua",
        "cave/chess/screens.lua",
        "cave/core/board.lua",
        "cave/core/chess.lua",
        "cave/core/notation.lua",
        "cave/games/battleship_ui.lua",
        "cave/games/checkers_ui.lua",
        "cave/games/connect4_ui.lua",
        "cave/games/minesweeper_ui.lua",
        "cave/games/solitaire_ui.lua",
        "cave/games/tictactoe_ui.lua",
        "cave/games/wordle_ui.lua",
        "cave/os/app_store.lua",
        "cave/os/files_app.lua",
        "cave/os/gps_client.lua",
        "cave/os/notify.lua",
        "cave/os/os.lua",
        "cave/os/settings.lua",
        "cave/os/settings_ui.lua",
        "cave/os/theme_editor.lua",
        "cave/os/themes.lua",
        "cave/os/updater.lua",
        "cave/shared/auth.lua",
        "cave/shared/config.lua",
        "cave/shared/crypto.lua",
        "cave/shared/palette.lua",
        "cave/shared/protocol.lua",
        "cave/shared/storage.lua",
        "cave/shared/transport.lua",
        "cave/shared/wordle.lua",
        "startup.lua",
    },
    ["shop"] = {
        "cave/os/updater.lua",
        "cave/server/shop.lua",
        "cave/shared/auth.lua",
        "cave/shared/config.lua",
        "cave/shared/protocol.lua",
        "cave/shared/storage.lua",
        "cave/shared/transport.lua",
        "startup.lua",
    },
    ["storage"] = {
        "cave/os/updater.lua",
        "cave/server/storage_node.lua",
        "cave/shared/config.lua",
        "cave/shared/protocol.lua",
        "cave/shared/storage.lua",
        "cave/shared/transport.lua",
        "startup.lua",
    },
    ["worker"] = {
        "cave/core/board.lua",
        "cave/core/chess.lua",
        "cave/core/match.lua",
        "cave/core/notation.lua",
        "cave/os/updater.lua",
        "cave/server/games/battleship.lua",
        "cave/server/games/checkers.lua",
        "cave/server/games/chess.lua",
        "cave/server/games/connect4.lua",
        "cave/server/games/plugin_registry.lua",
        "cave/server/games/tictactoe.lua",
        "cave/server/worker.lua",
        "cave/shared/config.lua",
        "cave/shared/protocol.lua",
        "cave/shared/storage.lua",
        "cave/shared/transport.lua",
        "startup.lua",
    },
}

local args = { ... }
local cliBaseUrl = args[1]

local function ensureDir(dir)
    if dir and dir ~= "" and not fs.exists(dir) then
        fs.makeDir(dir)
    end
end

local function writeAtomic(path, content)
    ensureDir(fs.getDir(path))
    local tmp = path .. ".tmp"
    local bak = path .. ".bak"
    local isUserData = (path:match("^/cave_data/") ~= nil)
    if fs.exists(tmp) then fs.delete(tmp) end
    local fh = fs.open(tmp, "w")
    if not fh then
        if not isUserData and fs.exists(bak) then pcall(fs.delete, bak) end
        fh = fs.open(tmp, "w")
    end
    if not fh then
        if not isUserData then
            local direct = fs.open(path, "w")
            if direct then
                direct.write(content)
                direct.close()
                return true
            end
        end
        local free = (fs.getFreeSpace and fs.getFreeSpace("/")) or "?"
        return false, "Disk full (free " .. tostring(free) .. "B): " .. path
    end
    fh.write(content)
    fh.close()
    if fs.exists(path) then
        if fs.exists(bak) then fs.delete(bak) end
        fs.move(path, bak)
    end
    fs.move(tmp, path)
    if not isUserData and fs.exists(bak) then fs.delete(bak) end
    return true
end

local function detectLocalDisk()
    if fs.exists("/disk/cave/shared/config.lua") or fs.exists("/disk/pebble/shared/config.lua") then return "/disk" end
    if fs.exists("/cave_bundle/cave/shared/config.lua") then return "/cave_bundle" end
    if fs.exists("/pebble_bundle/pebble/shared/config.lua") then return "/pebble_bundle" end
    return nil
end

local function pickRole()
    local recommended = pocket and 1 or 2
    local inAdmin = false
    local rowActions = {}

    local userRoles = {
        { n = "1", role = "pocket", short = "CaveOS Pocket", wide = "CaveOS (Pocket Player)", rec = (recommended == 1) },
        { n = "2", role = "casino", short = "CaveTable (Screens)", wide = "CaveTable (Monitors)", rec = false },
        { n = "3", role = "desktop", short = "CaveDesktop OS", wide = "CaveDesktop OS (PC/Touch)", rec = false },
        { n = "4", role = "shop", short = "Shop & Logistics", wide = "Shop & Logistics (Create/PNC)", rec = false },
        { n = "5", role = "music_box", short = "CaveMusic Box (BT)", wide = "CaveMusic Box (BT Speaker)", rec = false },
        { n = "6", role = "cave_tv", short = "CaveTV (YouTube)", wide = "CaveTV + YouTube (Monitors)", rec = false },
    }
    local corpRoles = {
        { n = "6", role = "music_vault", short = "Media Vault (Aud/Vid)", wide = "Media Vault (Audio + Video row)", rec = false },
        { n = "7", role = "hub", short = "Home Hub (1)", wide = "Home Server Hub (only 1)", rec = (recommended == 2) },
        { n = "8", role = "worker", short = "Wired Worker Node", wide = "Wired Worker Node", rec = false },
        { n = "9", role = "gps", short = "GPS Tower (need 4)", wide = "GPS Tower Host (need 4)", rec = false },
        { n = "0", role = "storage", short = "Backup Storage", wide = "Hub Backup Storage (Wired)", rec = false },
    }

    local function drawMenu()
        rowActions = {}
        local w = term.getSize and term.getSize() or 51
        local narrow = (w < 34)
        local pad = narrow and " " or "  "

        term.setBackgroundColor(colors.black)
        term.clear()
        term.setCursorPos(1, 1)
        term.setTextColor(colors.yellow)
        print(narrow and "+-----------------------+" or "+------------------------------+")
        term.setTextColor(inAdmin and colors.orange or colors.lime)
        if inAdmin then
            print(narrow and "| CaveCorp Admin Setup  |" or "|     CaveCorp Admin Setup     |")
        else
            print(narrow and "|  CaveOS 2.1.51 Setup  |" or "|   CaveOS 2.1.51 Installer    |")
        end
        term.setTextColor(colors.yellow)
        print(narrow and "+-----------------------+" or "+------------------------------+")
        term.setTextColor(colors.white)
        print("")

        if not inAdmin then
            for i = 1, #userRoles do
                local r = userRoles[i]
                local _, ry = term.getCursorPos()
                rowActions[ry] = { kind = "role", role = r.role }
                term.setTextColor(colors.cyan)
                write(pad .. "[" .. r.n .. "] ")
                term.setTextColor(colors.white)
                write(narrow and r.short or r.wide)
                if r.rec then
                    term.setTextColor(colors.yellow)
                    write(" [REC]")
                end
                print("")
            end
            print("")
            local _, ay = term.getCursorPos()
            rowActions[ay] = { kind = "admin" }
            term.setTextColor(colors.orange)
            print(pad .. (narrow and "[A] Admin / CaveCorp >" or "[A] CaveCorp Admin Setup >"))
            local _, qy = term.getCursorPos()
            rowActions[qy] = { kind = "cancel" }
            term.setTextColor(colors.lightGray)
            print(pad .. "[Q] Cancel")
            print("")
            term.setTextColor(colors.yellow)
            write("Select [1-6, A, Q]: ")
        else
            term.setTextColor(colors.orange)
            print(narrow and " (Not for regular users)" or "CaveCorp setup (not for regular users)")
            print("")
            for i = 1, #corpRoles do
                local r = corpRoles[i]
                local _, ry = term.getCursorPos()
                rowActions[ry] = { kind = "role", role = r.role }
                term.setTextColor(colors.orange)
                write(pad .. "[" .. r.n .. "] ")
                term.setTextColor(colors.lightGray)
                write(narrow and r.short or r.wide)
                if r.rec then
                    term.setTextColor(colors.yellow)
                    write(" [REC]")
                end
                print("")
            end
            print("")
            local _, by = term.getCursorPos()
            rowActions[by] = { kind = "back" }
            term.setTextColor(colors.cyan)
            print(pad .. (narrow and "[B] Back" or "[B] Back to User Roles"))
            local _, qy = term.getCursorPos()
            rowActions[qy] = { kind = "cancel" }
            term.setTextColor(colors.lightGray)
            print(pad .. "[Q] Cancel")
            print("")
            term.setTextColor(colors.yellow)
            write("Select [6-0, B, Q]: ")
        end
        term.setTextColor(colors.white)
    end

    drawMenu()
    while true do
        local ev, k, _, py = os.pullEvent()
        if ev == "char" then
            local c = tostring(k):lower()
            if not inAdmin then
                if c == "1" then return "pocket" end
                if c == "2" then return "casino" end
                if c == "3" then return "desktop" end
                if c == "4" then return "shop" end
                if c == "5" then return "music_box" end
                if c == "6" then return "cave_tv" end
                if c == "a" then
                    inAdmin = true
                    drawMenu()
                elseif c == "q" then
                    return nil
                end
            else
                if c == "6" then return "music_vault" end
                if c == "7" then return "hub" end
                if c == "8" then return "worker" end
                if c == "9" then return "gps" end
                if c == "0" then return "storage" end
                if c == "b" then
                    inAdmin = false
                    drawMenu()
                elseif c == "q" then
                    return nil
                end
            end
        elseif ev == "key" then
            if k == keys.escape then
                if inAdmin then
                    inAdmin = false
                    drawMenu()
                else
                    return nil
                end
            elseif k == keys.backspace and inAdmin then
                inAdmin = false
                drawMenu()
            end
        elseif ev == "mouse_click" or ev == "monitor_touch" then
            local act = rowActions[py]
            if act then
                if act.kind == "role" then
                    return act.role
                elseif act.kind == "admin" then
                    inAdmin = true
                    drawMenu()
                elseif act.kind == "back" then
                    inAdmin = false
                    drawMenu()
                elseif act.kind == "cancel" then
                    return nil
                end
            end
        end
    end
end

local function installerHash(secret, salt)
    local MOD = 2147483647
    local s = tostring(salt or "") .. ":" .. tostring(secret or "")
    local h1 = 0x6a09e667 % MOD
    local h2 = 0x3c6ef372 % MOD
    local h3 = 0x510e527f % MOD
    local h4 = 0x1f83d9ab % MOD
    for i = 1, #s do
        local b = string.byte(s, i)
        h1 = (h1 * 131 + b + i) % MOD
        h2 = (h2 * 137 + b * 3 + h1) % MOD
        h3 = (h3 * 149 + b * 7 + h2) % MOD
        h4 = (h4 * 151 + b * 11 + h3) % MOD
    end
    local saltLen = #tostring(salt or "")
    for r = 1, 256 do
        local t1 = (h1 * 48271 + h3 + r * 31 + saltLen) % MOD
        local t2 = (h2 * 16807 + h4 + t1) % MOD
        local t3 = (h3 * 69621 + h1 + t2 + r) % MOD
        local t4 = (h4 * 33 + h2 + t3 + saltLen * 17) % MOD
        h1, h2, h3, h4 = t1, t2, t3, t4
    end
    return string.format("%08x%08x%08x%08x", h1, h2, h3, h4)
end

local function openAllModems()
    local any = false
    if not peripheral or not peripheral.getNames or not rednet then return false end
    for _, nm in ipairs(peripheral.getNames()) do
        if peripheral.getType(nm) == "modem" then
            if pcall(rednet.open, nm) then any = true end
        end
    end
    return any
end

local function findHubId()
    if not openAllModems() then return nil end
    local id = rednet.lookup("cave_hub", "cave_home_server")
    if id then return id end
    local req = { protocolVersion = 1, type = "discover_request", requestID = "inst_" .. tostring(os.getComputerID()), payload = {} }
    pcall(rednet.broadcast, req, "cave_hub")
    local deadline = os.clock() + 2.0
    while os.clock() < deadline do
        local sid, msg, proto = rednet.receive("cave_hub", 0.4)
        if proto == "cave_hub" and type(msg) == "table" and msg.type == "server_announcement" then
            return sid
        end
    end
    return nil
end

local function verifySetupPasswordWithHub(hubId, roleLabel)
    while true do
        print("")
        term.setTextColor(colors.orange)
        print("CaveCorp Setup Password required for: " .. roleLabel)
        term.setTextColor(colors.white)
        write("Setup Password (blank=cancel): ")
        local pw = read("*")
        if not pw or pw == "" then return false end
        local tok = installerHash(pw, "cave_client_v1:cave_setup")
        local reqId = "su_" .. tostring(os.getComputerID()) .. "_" .. tostring(math.floor(os.clock() * 1000))
        pcall(rednet.send, hubId, {
            protocolVersion = 1,
            type = "setup_auth_verify",
            requestID = reqId,
            payload = { passwordToken = tok },
        }, "cave_hub")
        local deadline = os.clock() + 3.0
        local replied = false
        while os.clock() < deadline do
            local sid, msg, proto = rednet.receive("cave_hub", 0.4)
            if sid == hubId and proto == "cave_hub" and type(msg) == "table" and msg.type == "setup_auth_result" and msg.requestID == reqId then
                replied = true
                if msg.payload and msg.payload.ok then
                    term.setTextColor(colors.lime)
                    print("Authorized!")
                    term.setTextColor(colors.white)
                    return true
                else
                    term.setTextColor(colors.red)
                    print(tostring((msg.payload and msg.payload.message) or "Wrong password"))
                    term.setTextColor(colors.white)
                    if msg.payload and msg.payload.hasPassword == false then
                        return false
                    end
                    break
                end
            end
        end
        if not replied then
            term.setTextColor(colors.red)
            print("Hub did not respond. Check modem/connection.")
            term.setTextColor(colors.white)
            return false
        end
    end
end

local function downloadFile(url)
    if not http or not http.get then
        return nil, "HTTP API disabled in CC config"
    end
    local sep = url:find("?", 1, true) and "&" or "?"
    local stamp = os.epoch and string.format("%.0f", os.epoch("utc")) or tostring(math.floor(os.clock() * 1000))
    local res, err = http.get(url .. sep .. "t=" .. stamp)
    if not res then
        return nil, tostring(err or "HTTP request failed")
    end
    local body = res.readAll()
    res.close()
    return body
end

local role = pickRole()
if not role then
    print("Cancelled.")
    return
end

local newHubSetupPw = nil
local isCorpRole = (role == "hub" or role == "worker" or role == "gps" or role == "storage" or role == "music_vault")
if isCorpRole then
    print("")
    print("Checking network for Home Server Hub...")
    local existingHub = findHubId()
    if role == "hub" then
        if existingHub then
            print("Existing Hub found (PC #" .. tostring(existingHub) .. ").")
            if not verifySetupPasswordWithHub(existingHub, "Home Server Hub") then
                print("Install cancelled.")
                return
            end
        else
            print("No active Hub detected. Create a CaveCorp Setup Password")
            print("(required to install Hub, Worker, GPS, or Storage nodes):")
            while true do
                write("New Setup Password (4+ chars): ")
                local p1 = read("*")
                if not p1 or p1 == "" then print("Install cancelled."); return end
                if #p1 < 4 then
                    print("Must be at least 4 characters.")
                else
                    write("Confirm Password: ")
                    local p2 = read("*")
                    if p1 == p2 then
                        newHubSetupPw = p1
                        break
                    else
                        print("Passwords did not match. Try again.")
                    end
                end
            end
        end
    else
        if not existingHub then
            term.setTextColor(colors.red)
            print("Home Server Hub not found on Rednet!")
            term.setTextColor(colors.white)
            print("Attach a modem (Ender/Wired) to reach the Hub, then retry.")
            return
        end
        if not verifySetupPasswordWithHub(existingHub, role) then
            print("Install cancelled.")
            return
        end
    end
end

local bucket = (role == "pocket" or role == "casino" or role == "desktop") and "pocket" or "server"
local isVault = (role == "music_vault")
local isTinyRole = (role == "music_vault" or role == "gps" or role == "storage" or role == "music_box")
local files = {}
if isVault then
    files = { "cave/server/music_vault.lua" }
elseif ROLE_FILES[role] and #ROLE_FILES[role] > 0 then
    for i = 1, #ROLE_FILES[role] do files[i] = ROLE_FILES[role][i] end
else
    local fallback = (bucket == "pocket") and POCKET_FILES or SERVER_FILES
    for i = 1, #fallback do files[i] = fallback[i] end
end
local staleToPrune = {}
local localSource = detectLocalDisk()
local baseUrl = cliBaseUrl or DEFAULT_BASE_URL

if not localSource and (not baseUrl or baseUrl == "") then
    print("")
    print("No floppy bundle found at /disk.")
    print("Enter the raw URL folder containing these files:")
    print("(Example: https://raw.githubusercontent.com/user/cave/main)")
    write("> ")
    local entered = read()
    if not entered or entered == "" then
        print("Aborted: no source URL provided.")
        return
    end
    baseUrl = entered:gsub("/+$", "")
end

if not isVault and not localSource and textutils and textutils.unserializeJSON then
    local mfRaw = downloadFile(baseUrl .. "/version.json")
    if mfRaw then
        local okJ, mf = pcall(textutils.unserializeJSON, mfRaw)
        if okJ and type(mf) == "table" and type(mf.files) == "table" then
            local dyn = {}
            local manifestHasRoles = false
            for _, entry in pairs(mf.files) do
                if type(entry) == "table" and type(entry.roles) == "table" then
                    manifestHasRoles = true
                    break
                end
            end
            for relPath, entry in pairs(mf.files) do
                if relPath ~= "README.md" and relPath ~= "apps.json" and relPath ~= "version.json" and type(entry) == "table" then
                    local applies = false
                    if manifestHasRoles and type(entry.roles) == "table" then
                        for ri = 1, #entry.roles do
                            if entry.roles[ri] == role then applies = true; break end
                        end
                    elseif not manifestHasRoles and type(entry.targets) == "table" then
                        for ti = 1, #entry.targets do
                            if entry.targets[ti] == bucket then applies = true; break end
                        end
                    end
                    if applies then
                        dyn[#dyn + 1] = relPath
                    elseif manifestHasRoles and relPath:sub(1, 5) == "cave/" then
                        staleToPrune[#staleToPrune + 1] = relPath
                    end
                end
            end
            if #dyn > 0 then
                table.sort(dyn)
                files = dyn
            end
        end
    end
end

-- If offline or manifest lacked roles, still know which /cave/* files are unused by this role.
if #staleToPrune == 0 and ROLE_FILES[role] then
    local keepSet = {}
    for i = 1, #files do keepSet[files[i]] = true end
    local function addStale(list)
        for i = 1, #list do
            local p = list[i]
            if p:sub(1, 5) == "cave/" and not keepSet[p] then
                staleToPrune[#staleToPrune + 1] = p
            end
        end
    end
    addStale(POCKET_FILES)
    addStale(SERVER_FILES)
end

-- Ensure /install.lua itself stays current on non-tiny roles (skip on tiny Vault/GPS/Storage/MusicBox)
if not isTinyRole then
    local hasInst = false
    for i = 1, #files do
        if files[i] == "install.lua" then hasInst = true; break end
    end
    if not hasInst and not localSource then
        files[#files + 1] = "install.lua"
    end
end

print("")
print("Installing " .. role .. " (" .. tostring(#files) .. " files)...")
print("User data in /cave_data/ will be preserved.")
print("")

local okCount = 0
for i = 1, #files do
    local rel = files[i]
    local target = "/" .. rel
    local content, err
    if localSource then
        local srcPath = localSource .. "/" .. rel
        if fs.exists(srcPath) then
            local fh = fs.open(srcPath, "r")
            content = fh.readAll()
            fh.close()
        else
            err = "Missing on disk: " .. srcPath
        end
    else
        content, err = downloadFile(baseUrl .. "/" .. rel)
    end

    if not content then
        term.setTextColor(colors.red)
        print("FAILED: " .. rel .. " (" .. tostring(err) .. ")")
        term.setTextColor(colors.white)
        return
    end

    local wOk, wErr = writeAtomic(target, content)
    if not wOk then
        term.setTextColor(colors.red)
        print("WRITE ERROR: " .. tostring(wErr))
        term.setTextColor(colors.white)
        return
    end
    okCount = okCount + 1
    write(string.format(" [%d/%d] %s\n", okCount, #files, rel))
end

-- Remove any previously installed /cave/* files this role does not need (never touches /cave_data/).
local prunedCount = 0
for i = 1, #staleToPrune do
    local sp = "/" .. staleToPrune[i]
    if sp:sub(1, 6) == "/cave/" and fs.exists(sp) and not fs.isDir(sp) then
        pcall(fs.delete, sp)
        prunedCount = prunedCount + 1
    end
end
if prunedCount > 0 then
    local function removeEmptyDirs(dir)
        if not fs.exists(dir) or not fs.isDir(dir) then return end
        local okL, list = pcall(fs.list, dir)
        if not okL or type(list) ~= "table" then return end
        for i = 1, #list do
            local child = dir .. "/" .. list[i]
            if fs.isDir(child) then removeEmptyDirs(child) end
        end
        local okL2, list2 = pcall(fs.list, dir)
        if okL2 and type(list2) == "table" and #list2 == 0 and dir ~= "/cave" then
            pcall(fs.delete, dir)
        end
    end
    removeEmptyDirs("/cave")
    print("Cleaned " .. tostring(prunedCount) .. " unused file(s) for " .. role .. ".")
end

-- Save chosen boot role without overwriting existing player settings/themes/stats.
-- On a Pocket Computer reinstall, clear the saved login token so the next launch asks for the password once.
local function migrateLegacyInstallData(src, dst)
    if not fs or not fs.exists or not fs.list or not fs.isDir then return end
    if not fs.exists(src) or not fs.isDir(src) then return end
    local function copyRec(s, d)
        if not fs.exists(s) then return end
        if fs.isDir(s) then
            ensureDir(d)
            local ok, list = pcall(fs.list, s)
            if ok and type(list) == "table" then
                for i = 1, #list do copyRec(s .. "/" .. list[i], d .. "/" .. list[i]) end
            end
        elseif not fs.exists(d) then
            ensureDir(fs.getDir(d))
            pcall(fs.copy, s, d)
        end
    end
    pcall(copyRec, src, dst)
end

ensureDir("/cave_data")
migrateLegacyInstallData("/pebble_data", "/cave_data")
if role == "pocket" and fs.exists("/cave_data/settings.tbl") then
    local sfh = fs.open("/cave_data/settings.tbl", "r")
    if sfh then
        local raw = sfh.readAll()
        sfh.close()
        local ok, data = pcall(textutils.unserialize, raw)
        if ok and type(data) == "table" then
            data.authToken = ""
            writeAtomic("/cave_data/settings.tbl", textutils.serialize(data))
        end
    end
end
if role == "gps" then
    local function readCoord(axis)
        while true do
            write("Tower " .. axis .. " coord: ")
            local v = tonumber(read())
            if v then return v end
            print("Enter a valid number.")
        end
    end
    print("")
    print("Enter this GPS tower's exact coordinates:")
    local gx = readCoord("X")
    local gy = readCoord("Y")
    local gz = readCoord("Z")
    writeAtomic("/cave_data/gps_host.tbl", textutils.serialize({ x = gx, y = gy, z = gz }))
elseif role == "music_box" then
    print("")
    write("Speaker Box Name [CaveBox]: ")
    local bname = read()
    if not bname or bname:gsub("%s+", "") == "" then bname = "CaveBox-" .. tostring(os.getComputerID()) end
    write("Bluetooth Range in blocks [10]: ")
    local brange = tonumber(read()) or 10
    local bx, by, bz
    if gps and gps.locate then
        print("Checking GPS...")
        local okG, gx, gy, gz = pcall(gps.locate, 1.5)
        if okG and tonumber(gx) and tonumber(gy) and tonumber(gz) then
            bx, by, bz = math.floor(gx * 10 + 0.5) / 10, math.floor(gy * 10 + 0.5) / 10, math.floor(gz * 10 + 0.5) / 10
            print("Found GPS: " .. bx .. ", " .. by .. ", " .. bz)
        end
    end
    if not bx then
        print("No GPS found. Enter Box X/Y/Z or leave blank to use PIN:")
        write("Box X: "); local ix = tonumber(read())
        if ix then
            write("Box Y: "); local iy = tonumber(read())
            write("Box Z: "); local iz = tonumber(read())
            if iy and iz then bx, by, bz = ix, iy, iz end
        end
    end
    writeAtomic("/cave_data/music_box.tbl", textutils.serialize({ name = bname:sub(1, 22), range = brange, x = bx, y = by, z = bz, volume = 1.0 }))
elseif role == "hub" and newHubSetupPw then
    local okAuth, Auth = pcall(require, "cave.shared.auth")
    if okAuth and Auth and Auth.deriveClientToken and Auth.hashForServer then
        local adminPath = "/cave_data/server/admin.tbl"
        local adm = {}
        if fs.exists(adminPath) then
            local fh = fs.open(adminPath, "r")
            if fh then
                local raw = fh.readAll(); fh.close()
                local okU, t = pcall(textutils.unserialize, raw)
                if okU and type(t) == "table" then adm = t end
            end
        end
        local tok = Auth.deriveClientToken("cave_setup", newHubSetupPw)
        local hash, salt = Auth.hashForServer(tok)
        adm.setupPasswordHash = hash
        adm.setupPasswordSalt = salt
        writeAtomic(adminPath, textutils.serialize(adm))
        print("CaveCorp Setup Password saved to Hub!")
    end
elseif role == "cave_tv" then
    print("")
    write("CaveTV Name [CaveTV-" .. os.getComputerID() .. "]: ")
    local tname = read()
    if not tname or tname:gsub("%s+", "") == "" then tname = "CaveTV-" .. tostring(os.getComputerID()) end
    writeAtomic("/cave_data/cave_tv.tbl", textutils.serialize({ name = tname:sub(1, 22), scale = 0.5, volume = 1.0, fitMode = "fit", fps = 10, searchApi = "", videoApi = "", streamApi = "" }))
elseif role == "music_vault" then
    ensureDir("/songs")
    print("")
    write("Media Vault Name [Vault-" .. os.getComputerID() .. "]: ")
    local vname = read()
    if not vname or vname:gsub("%s+", "") == "" then vname = "Vault-" .. tostring(os.getComputerID()) end
    writeAtomic("/songs/vault.tbl", textutils.serialize({ name = vname:sub(1, 18), rate = 12000, vidQuality = "compact", volume = 1.0 }))
    writeAtomic("/startup.lua", "-- Cave Media Vault standalone auto-boot\nif fs.exists(\"/cave/server/music_vault.lua\") then\n    shell.run(\"/cave/server/music_vault.lua\")\nend\n")
end
writeAtomic("/cave_data/role.tbl", textutils.serialize({ role = role, installedVersion = "2.1.51" }))

term.setTextColor(colors.lime)
print("")
print("Install complete! Auto-boot /startup.lua is ready.")
term.setTextColor(colors.white)
if role == "pocket" then
    print("Tip: Craft an Ender Modem onto this pocket computer.")
elseif role == "hub" then
    print("Tip: Attach an Ender Modem (+ Wired Modem for Workers/Storage Vault).")
elseif role == "worker" then
    print("Tip: Connect a Wired Modem + Network Cable to the Hub.")
elseif role == "gps" then
    print("Tip: Build 4 towers (3 flat, 1 higher) & chunk-load them.")
elseif role == "casino" then
    print("Tip: Attach 1+ Advanced Monitors (+ optional Ender Modem).")
elseif role == "desktop" then
    print("Tip: Use on an Advanced PC (+ optional Monitor & Ender Modem).")
elseif role == "shop" then
    print("Tip: Pick Main Shop, Stock Keeper, Train Post Office, or PNC Drone Bay.")
elseif role == "storage" then
    print("Tip: Wire Modem + Network Cable to Hub for auto-backup/recovery.")
elseif role == "music_box" then
    print("Tip: Attach a Speaker + Ender Modem. Pair within 10 blocks via CaveMusic!")
elseif role == "cave_tv" then
    print("Tip: Attach a big Adv Monitor (7x4 or 8x5 rec), Speaker(s), and Modem!")
elseif role == "music_vault" then
    print("Tip: Media Vault (Audio + Video + YT Search)! Chain Vaults with Cable; [U] updates all.")
end
print("")
write("Reboot now? [Y/n]: ")
while true do
    local ev, k = os.pullEvent()
    if ev == "char" then
        local c = tostring(k):lower()
        if c == "n" or c == "q" then break end
        os.reboot()
    elseif ev == "key" then
        if k == keys.escape then break end
        if k == keys.enter then os.reboot() end
    end
end

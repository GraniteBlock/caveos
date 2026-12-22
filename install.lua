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
    "startup.lua",
    "cave/tests/test_app_store.lua",
    "cave/tests/test_runner.lua",
}

local SERVER_FILES = {
    "cave/shared/config.lua",
    "cave/shared/storage.lua",
    "cave/shared/auth.lua",
    "cave/shared/palette.lua",
    "cave/shared/protocol.lua",
    "cave/shared/transport.lua",
    "cave/shared/wordle.lua",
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
    "cave/server/shops.lua",
    "cave/server/shop.lua",
    "cave/server/storage_sync.lua",
    "cave/server/storage_node.lua",
    "startup.lua",
    "cave/tests/test_perft.lua",
    "cave/tests/test_chess.lua",
    "cave/tests/test_server_cluster.lua",
    "cave/tests/test_runner.lua",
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
    if fs.exists(tmp) then fs.delete(tmp) end
    local fh = fs.open(tmp, "w")
    if not fh then return false, "Cannot write " .. path end
    fh.write(content)
    fh.close()
    if fs.exists(path) then
        if fs.exists(bak) then fs.delete(bak) end
        fs.move(path, bak)
    end
    fs.move(tmp, path)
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
    term.setBackgroundColor(colors.black)
    term.clear()
    term.setCursorPos(1, 1)
    term.setTextColor(colors.yellow)
    print("+------------------------------+")
    term.setTextColor(colors.lime)
    print("|    CaveOS 2.1.1 Installer    |")
    term.setTextColor(colors.yellow)
    print("+------------------------------+")
    term.setTextColor(colors.white)
    print("")
    print("Choose this computer's role:")
    local roles = {
        { n = "1", lbl = "CaveOS (Pocket Player)", rec = (recommended == 1) },
        { n = "2", lbl = "Home Server Hub (only 1)", rec = (recommended == 2) },
        { n = "3", lbl = "Wired Worker Node", rec = false },
        { n = "4", lbl = "GPS Tower Host (need 4)", rec = false },
        { n = "5", lbl = "CaveTable (Monitors)", rec = false },
        { n = "6", lbl = "CaveDesktop OS (PC/Touch)", rec = false },
        { n = "7", lbl = "Shop & Logistics (Create/PNC)", rec = false },
        { n = "8", lbl = "Hub Backup Storage (Wired)", rec = false },
    }
    for i = 1, #roles do
        local r = roles[i]
        term.setTextColor(colors.cyan)
        write("  [" .. r.n .. "] ")
        term.setTextColor(colors.white)
        write(r.lbl)
        if r.rec then
            term.setTextColor(colors.yellow)
            write(" [REC]")
        end
        print("")
    end
    term.setTextColor(colors.lightGray)
    print("  [Q] Cancel")
    print("")
    term.setTextColor(colors.yellow)
    write("Select [1-8]: ")
    term.setTextColor(colors.white)
    while true do
        local ev, k = os.pullEvent()
        if ev == "char" then
            local c = tostring(k):lower()
            if c == "1" then return "pocket" end
            if c == "2" then return "hub" end
            if c == "3" then return "worker" end
            if c == "4" then return "gps" end
            if c == "5" then return "casino" end
            if c == "6" then return "desktop" end
            if c == "7" then return "shop" end
            if c == "8" then return "storage" end
            if c == "q" then return nil end
        elseif ev == "key" then
            if k == keys.escape then return nil end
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

local bucket = (role == "pocket" or role == "casino" or role == "desktop") and "pocket" or "server"
local files = (bucket == "pocket") and POCKET_FILES or SERVER_FILES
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

if not localSource and textutils and textutils.unserializeJSON then
    local mfRaw = downloadFile(baseUrl .. "/version.json")
    if mfRaw then
        local okJ, mf = pcall(textutils.unserializeJSON, mfRaw)
        if okJ and type(mf) == "table" and type(mf.files) == "table" then
            local dyn = {}
            for relPath, entry in pairs(mf.files) do
                if relPath ~= "README.md" and relPath ~= "apps.json" and relPath ~= "version.json"
                    and type(entry) == "table" and type(entry.targets) == "table" then
                    for ti = 1, #entry.targets do
                        if entry.targets[ti] == bucket then
                            dyn[#dyn + 1] = relPath
                            break
                        end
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

-- Ensure /install.lua itself stays current on disk too
local hasInst = false
for i = 1, #files do
    if files[i] == "install.lua" then hasInst = true; break end
end
if not hasInst and not localSource then
    files[#files + 1] = "install.lua"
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
end
writeAtomic("/cave_data/role.tbl", textutils.serialize({ role = role, installedVersion = "2.1.1" }))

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

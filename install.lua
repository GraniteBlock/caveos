-- install.lua
-- One-command guided installer & updater for PebbleOS, Home Server Hub, and Wired Workers.
-- Supports BOTH:
--   1. HTTP install (GitHub raw / Gist / custom host):  wget run <BASE_URL>/install.lua
--   2. Offline floppy disk install:                    disk/install.lua
-- Preserves /pebble_data/ (settings, themes, profiles, matches) on updates.
-- Backs up any existing /startup.lua to /startup.lua.bak and enables auto-boot.

local DEFAULT_BASE_URL = "https://raw.githubusercontent.com/GraniteBlock/pebbleos/main"

local POCKET_FILES = {
    "pebble/shared/config.lua",
    "pebble/shared/storage.lua",
    "pebble/shared/auth.lua",
    "pebble/shared/palette.lua",
    "pebble/shared/protocol.lua",
    "pebble/shared/transport.lua",
    "pebble/shared/wordle.lua",
    "pebble/core/board.lua",
    "pebble/core/chess.lua",
    "pebble/core/notation.lua",
    "pebble/os/themes.lua",
    "pebble/os/settings.lua",
    "pebble/os/gps_client.lua",
    "pebble/os/notify.lua",
    "pebble/os/theme_editor.lua",
    "pebble/os/app_store.lua",
    "pebble/os/files_app.lua",
    "pebble/os/settings_ui.lua",
    "pebble/os/os.lua",
    "pebble/chess/client_net.lua",
    "pebble/chess/board_ui.lua",
    "pebble/chess/screens.lua",
    "pebble/os/updater.lua",
    "pebble/games/connect4_ui.lua",
    "pebble/games/tictactoe_ui.lua",
    "pebble/apps/messages.lua",
    "pebble/apps/gps.lua",
    "pebble/apps/chat.lua",
    "pebble/apps/mail.lua",
    "pebble/apps/directory.lua",
    "pebble/apps/server_status.lua",
    "pebble/games/wordle_ui.lua",
    "pebble/games/battleship_ui.lua",
    "pebble/games/checkers_ui.lua",
    "pebble/games/minesweeper_ui.lua",
    "startup.lua",
    "pebble/tests/test_app_store.lua",
    "pebble/tests/test_runner.lua",
}

local SERVER_FILES = {
    "pebble/shared/config.lua",
    "pebble/shared/storage.lua",
    "pebble/shared/auth.lua",
    "pebble/shared/palette.lua",
    "pebble/shared/protocol.lua",
    "pebble/shared/transport.lua",
    "pebble/shared/wordle.lua",
    "pebble/core/board.lua",
    "pebble/core/chess.lua",
    "pebble/core/notation.lua",
    "pebble/core/match.lua",
    "pebble/server/games/plugin_registry.lua",
    "pebble/server/games/chess.lua",
    "pebble/server/games/_template.lua",
    "pebble/server/sessions.lua",
    "pebble/server/challenges.lua",
    "pebble/server/lobby.lua",
    "pebble/server/cluster.lua",
    "pebble/server/persistence.lua",
    "pebble/server/console.lua",
    "pebble/server/hub.lua",
    "pebble/server/worker.lua",
    "pebble/server/gps_host.lua",
    "pebble/os/updater.lua",
    "pebble/server/games/connect4.lua",
    "pebble/server/games/tictactoe.lua",
    "pebble/server/games/battleship.lua",
    "pebble/server/games/checkers.lua",
    "startup.lua",
    "pebble/tests/test_perft.lua",
    "pebble/tests/test_chess.lua",
    "pebble/tests/test_server_cluster.lua",
    "pebble/tests/test_runner.lua",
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
    if fs.exists("/disk/pebble/shared/config.lua") then return "/disk" end
    if fs.exists("/pebble_bundle/pebble/shared/config.lua") then return "/pebble_bundle" end
    return nil
end

local function pickRole()
    local recommended = pocket and 1 or 2
    term.setBackgroundColor(colors.black)
    term.clear()
    term.setCursorPos(1, 1)
    term.setTextColor(colors.lime)
    print("PebbleOS Installer v1.3.14")
    term.setTextColor(colors.white)
    print("")
    print("Choose this computer's role:")
    print("  1. PebbleOS (Pocket Player)" .. (recommended == 1 and "  [rec]" or ""))
    print("  2. Home Server Hub (only 1)" .. (recommended == 2 and "  [rec]" or ""))
    print("  3. Wired Worker Node")
    print("  4. GPS Tower Host (need 4)")
    print("  Q. Cancel")
    print("")
    write("Select [1-4]: ")
    while true do
        local ev, k = os.pullEvent()
        if ev == "char" then
            local c = tostring(k):lower()
            if c == "1" then return "pocket" end
            if c == "2" then return "hub" end
            if c == "3" then return "worker" end
            if c == "4" then return "gps" end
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

local files = (role == "pocket") and POCKET_FILES or SERVER_FILES
local localSource = detectLocalDisk()
local baseUrl = cliBaseUrl or DEFAULT_BASE_URL

if not localSource and (not baseUrl or baseUrl == "") then
    print("")
    print("No floppy bundle found at /disk.")
    print("Enter the raw URL folder containing these files:")
    print("(Example: https://raw.githubusercontent.com/user/pebble/main)")
    write("> ")
    local entered = read()
    if not entered or entered == "" then
        print("Aborted: no source URL provided.")
        return
    end
    baseUrl = entered:gsub("/+$", "")
end

print("")
print("Installing " .. role .. " (" .. tostring(#files) .. " files)...")
print("User data in /pebble_data/ will be preserved.")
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
ensureDir("/pebble_data")
if role == "pocket" and fs.exists("/pebble_data/settings.tbl") then
    local sfh = fs.open("/pebble_data/settings.tbl", "r")
    if sfh then
        local raw = sfh.readAll()
        sfh.close()
        local ok, data = pcall(textutils.unserialize, raw)
        if ok and type(data) == "table" then
            data.authToken = ""
            writeAtomic("/pebble_data/settings.tbl", textutils.serialize(data))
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
    writeAtomic("/pebble_data/gps_host.tbl", textutils.serialize({ x = gx, y = gy, z = gz }))
end
writeAtomic("/pebble_data/role.tbl", textutils.serialize({ role = role, installedVersion = "1.3.14" }))

term.setTextColor(colors.lime)
print("")
print("Install complete! Auto-boot /startup.lua is ready.")
term.setTextColor(colors.white)
if role == "pocket" then
    print("Tip: Craft an Ender Modem onto this pocket computer.")
elseif role == "hub" then
    print("Tip: Attach an Ender Modem (+ optional wired modem).")
elseif role == "worker" then
    print("Tip: Connect a Wired Modem + Network Cable to the Hub.")
elseif role == "gps" then
    print("Tip: Build 4 towers (3 flat, 1 higher) & chunk-load them.")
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

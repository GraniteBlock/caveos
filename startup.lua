-- startup.lua
-- Automatic bootloader for PebbleOS (Pocket), Home Server Hub, and Wired Worker Nodes.
-- Runs automatically whenever the computer starts or its chunk reloads.
-- Hold Escape during the brief boot banner to drop into CraftOS shell safely.

local function addPath(p)
    if package and package.path and not package.path:find(p, 1, true) then
        package.path = p .. ";" .. package.path
    end
end

addPath("/?.lua")
addPath("/?/init.lua")

local function readRole()
    if not fs.exists("/pebble_data/role.tbl") then
        return pocket and "pocket" or "hub"
    end
    local fh = fs.open("/pebble_data/role.tbl", "r")
    if not fh then return pocket and "pocket" or "hub" end
    local raw = fh.readAll()
    fh.close()
    local ok, data = pcall(textutils.unserialize, raw)
    if ok and type(data) == "table" and data.role then
        return data.role
    end
    return pocket and "pocket" or "hub"
end

local role = readRole()
local label = (role == "hub" and "Pebble Home Server")
    or (role == "worker" and "Pebble Wired Worker")
    or (role == "gps" and "Pebble GPS Tower")
    or "PebbleOS"

term.setBackgroundColor(colors.black)
term.clear()
term.setCursorPos(2, 2)
term.setTextColor(colors.lime)
term.write("Starting " .. label .. "...")
term.setCursorPos(2, 4)
term.setTextColor(colors.lightGray)
term.write("Press Esc for CraftOS shell")

local timer = os.startTimer(1.2)
while true do
    local ev, a = os.pullEvent()
    if ev == "key" and a == keys.escape then
        term.setCursorPos(2, 6)
        term.setTextColor(colors.white)
        print("Boot cancelled. Type 'startup' anytime.")
        return
    elseif ev == "timer" and a == timer then
        break
    end
end

local ok, err = xpcall(function()
    if role == "hub" then
        require("pebble.server.hub").run()
    elseif role == "worker" then
        require("pebble.server.worker").run()
    elseif role == "gps" then
        require("pebble.server.gps_host").run()
    else
        require("pebble.os.os").run()
    end
end, function(e)
    return tostring(e)
end)

if not ok then
    pcall(function()
        if term.isColor and term.isColor() then
            term.setBackgroundColor(colors.black)
            term.setTextColor(colors.red)
        end
    end)
    print("")
    print(label .. " crashed: " .. tostring(err))
    print("Check /pebble_data/logs/latest.log or re-run install.lua to repair.")
end

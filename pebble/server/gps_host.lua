-- pebble/server/gps_host.lua
-- Auto-booting CC:Tweaked GPS Tower Host node.
-- Place 4 computers with Ender Modems in a 3D spread (3 on one level, 1 higher)
-- and chunk-load them so PebbleOS phones can run gps.locate() anywhere in the dimension.

local config = require("pebble.shared.config")
local Storage = require("pebble.shared.storage")
local Transport = require("pebble.shared.transport")

local GpsHost = {}

function GpsHost.run()
    local data = Storage.loadTable(config.paths.gpsHost, nil)
    if not data or type(data.x) ~= "number" or type(data.y) ~= "number" or type(data.z) ~= "number" then
        term.setBackgroundColor(colors.black)
        term.clear()
        term.setCursorPos(1, 1)
        term.setTextColor(colors.orange)
        print("GPS Host coordinates not set.")
        term.setTextColor(colors.white)
        print("Re-run install.lua and choose Role 4.")
        print("")
        print("Press any key to exit...")
        Storage.waitAnyKey()
        return
    end

    local ok, sideOrErr = Transport.openWireless()
    term.setBackgroundColor(colors.black)
    term.clear()
    term.setCursorPos(1, 1)
    term.setBackgroundColor(colors.gray)
    term.setTextColor(colors.white)
    local w = term.getSize()
    local title = " Pebble GPS Tower Host"
    term.write(title .. string.rep(" ", math.max(0, w - #title)))
    term.setBackgroundColor(colors.black)
    term.setCursorPos(1, 3)
    if not ok then
        term.setTextColor(colors.red)
        print("ERROR: " .. tostring(sideOrErr))
        print("Attach an Ender Modem and reboot.")
        Storage.waitAnyKey()
        return
    end

    term.setTextColor(colors.lime)
    print(string.format(" Coords: X=%d Y=%d Z=%d", data.x, data.y, data.z))
    term.setTextColor(colors.lightGray)
    print(" Modem:  " .. tostring(sideOrErr))
    print(" Keep this chunk loaded.")
    print("")
    term.setTextColor(colors.white)
    shell.run("gps", "host", tostring(data.x), tostring(data.y), tostring(data.z))
end

return GpsHost

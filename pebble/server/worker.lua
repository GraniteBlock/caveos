-- pebble/server/worker.lua
-- Optional Wired Worker Node for multi-computer Pebble Home Server racks.
-- Binds exclusively to a wired modem (never conflicts with the Hub Ender Modem).

local config = require("pebble.shared.config")
local Storage = require("pebble.shared.storage")
local Transport = require("pebble.shared.transport")
local Protocol = require("pebble.shared.protocol")
local Registry = require("pebble.server.games.plugin_registry")

local Worker = {}

function Worker.run()
    local myID = os.getComputerID and os.getComputerID() or 0
    local ok, sideOrErr = Transport.openWired()
    Registry.loadDefaults()

    local hubID = nil
    local assigned = {} -- lobbyID -> gameID
    local statusText = ok and ("Wired modem on " .. sideOrErr) or ("ERROR: " .. tostring(sideOrErr))

    local function draw()
        local w, h = term.getSize()
        term.setBackgroundColor(colors.black)
        term.clear()
        term.setCursorPos(1, 1)
        term.setBackgroundColor(colors.gray)
        term.setTextColor(colors.white)
        local title = " Pebble Wired Worker #" .. tostring(myID)
        term.write(title .. string.rep(" ", math.max(0, w - #title)))
        term.setBackgroundColor(colors.black)
        term.setCursorPos(1, 3)
        term.setTextColor(ok and colors.lime or colors.orange)
        term.write(" " .. statusText)
        term.setCursorPos(1, 4)
        term.setTextColor(colors.white)
        term.write(" Hub link: " .. (hubID and ("#" .. tostring(hubID)) or "searching..."))
        term.setCursorPos(1, 5)
        term.write(" Plugins:  " .. table.concat(Registry.getIds(), ", "))
        local count = 0
        for _ in pairs(assigned) do count = count + 1 end
        term.setCursorPos(1, 6)
        term.write(" Lobbies:  " .. tostring(count))
        term.setCursorPos(1, h)
        term.setTextColor(colors.lightGray)
        term.write(" [Q] Quit worker")
    end

    local function sendHello()
        if not Transport.hasWired() then return end
        Transport.sendCluster({
            clusterVersion = 1,
            type = "worker_hello",
            workerID = myID,
            games = Registry.getIds(),
        })
    end

    local function sendHeartbeat()
        if not Transport.hasWired() then return end
        Transport.sendCluster({
            clusterVersion = 1,
            type = "worker_heartbeat",
            workerID = myID,
            games = Registry.getIds(),
        })
    end

    sendHello()
    local hbTimer = os.startTimer(config.network.clusterHeartbeatInterval)
    draw()

    while true do
        local event, a, b, c, d = os.pullEvent()
        if event == "modem_message" then
            local side, channel, _, msg = a, b, c, d
            if side == Transport.getWiredSide() and channel == config.network.clusterChannel then
                local valid = Protocol.validateCluster(msg)
                if valid and (not msg.targetID or msg.targetID == myID) then
                    if msg.type == "worker_welcome" then
                        hubID = msg.hubID
                        statusText = "Connected to Home Server Hub"
                        draw()
                    elseif msg.type == "assign_lobby" then
                        assigned[msg.lobbyID] = msg.gameID
                        Storage.log("INFO", "Worker assigned " .. tostring(msg.lobbyID) .. " (" .. tostring(msg.gameID) .. ")")
                        draw()
                    elseif msg.type == "release_lobby" then
                        assigned[msg.lobbyID] = nil
                        draw()
                    elseif msg.type == "lobby_event" then
                        Transport.sendCluster({
                            clusterVersion = 1,
                            type = "lobby_result",
                            targetID = hubID,
                            workerID = myID,
                            lobbyID = msg.lobbyID,
                            matchID = msg.matchID,
                            ok = true,
                        })
                    end
                end
            end
        elseif event == "timer" and a == hbTimer then
            if hubID then sendHeartbeat() else sendHello() end
            hbTimer = os.startTimer(config.network.clusterHeartbeatInterval)
        elseif event == "char" and tostring(a):lower() == "q" then
            break
        elseif event == "terminate" then
            break
        end
    end

    Transport.closeAll()
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    term.setCursorPos(1, 1)
    print("Pebble Worker stopped.")
end

return Worker

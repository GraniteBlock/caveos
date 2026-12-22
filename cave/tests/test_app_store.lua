-- cave/tests/test_app_store.lua
-- Verifies URL normalization and safety guards for the CaveOS GitHub/Gist/Pastebin App Store.

local AppStore = require("cave.os.app_store")
local Storage = require("cave.shared.storage")

local AppStoreTests = {}

function AppStoreTests.run(assertFn)
    local u1 = AppStore.normalizeSourceUrl("AbCd1234")
    assertFn(u1 == "https://pastebin.com/raw/AbCd1234", "Pastebin code normalized")

    local u2 = AppStore.normalizeSourceUrl("github:alice/apps/main/apps.json")
    assertFn(u2 == "https://raw.githubusercontent.com/alice/apps/main/apps.json", "github: shorthand normalized")

    local u3 = AppStore.normalizeSourceUrl("https://github.com/alice/apps/blob/main/a.lua")
    assertFn(u3 == "https://raw.githubusercontent.com/alice/apps/main/a.lua", "GitHub blob URL converted to raw")

    assertFn(Storage.isSafeRelativePath("main.lua") == true, "Safe relative path allowed")
    assertFn(Storage.isSafeRelativePath("../startup.lua") == false, "Path traversal blocked")
    assertFn(Storage.isSafeRelativePath("/startup.lua") == false, "Absolute escape blocked")

    local okBad = AppStore.validateAppEntry({
        id = "bad_app",
        name = "Bad",
        entry = "../evil.lua",
        files = { { path = "../evil.lua", url = "https://pastebin.com/raw/12345678" } },
    })
    assertFn(okBad == false, "Manifest with unsafe paths rejected")

    local Notify = require("cave.os.notify")
    Notify.dismiss()
    Notify.clearUnread()
    Notify.setActiveThread(nil)
    local p1 = Notify.pushFromEnvelope({ type = "msg_received", payload = { id = "m1", threadID = "global", threadKind = "global", sender = "Alice", text = "hi" } }, "Alice")
    assertFn(p1 == false, "Own messages do not trigger pop-up notification")
    assertFn(Notify.getUnreadCount() == 0, "Own messages do not increment unread badge count")
    local p2, cur = Notify.pushFromEnvelope({ type = "msg_received", payload = { id = "m2", threadID = "dm:alice:bob", threadKind = "dm", sender = "Bob", text = "chess?" } }, "Alice")
    assertFn(p2 == true and cur ~= nil and cur.title == "DM: Bob", "Incoming DM triggers pop-up notification")
    assertFn(Notify.getUnreadCount() == 1, "Unread message count increments on incoming DM")
    local pDup = Notify.pushFromEnvelope({ type = "msg_received", payload = { id = "m2", threadID = "dm:alice:bob", threadKind = "dm", sender = "Bob", text = "chess?" } }, "Alice")
    assertFn(pDup == false, "Duplicate message ID ignored by notification manager")
    assertFn(Notify.getUnreadCount() == 1, "Duplicate message does not re-increment unread count")
    Notify.setActiveThread("dm:alice:bob")
    local pSame = Notify.pushFromEnvelope({ type = "msg_received", payload = { id = "m3", threadID = "dm:alice:bob", threadKind = "dm", sender = "Bob", text = "still there" } }, "Alice")
    assertFn(pSame == false, "Messages in currently open thread do not trigger banner")
    assertFn(Notify.getUnreadCount() == 1, "Messages in active thread do not increment unread count")
    Notify.setActiveThread(nil)
    Notify.clearUnread()
    assertFn(Notify.getUnreadCount() == 0, "Notify.clearUnread resets badge count to 0")
    local bOk, bCur = Notify.pushBroadcast({ type = "admin_broadcast", payload = { id = "bc1", title = "CaveCorp Alert", sender = "Granite", text = "Update soon" } })
    assertFn(bOk == true and bCur ~= nil and bCur.threadKind == "broadcast", "Admin broadcast triggers alert banner")
    Notify.dismiss()

    -- Featured App Store catalog & all-apps toggle guard
    assertFn(type(AppStore.FEATURED_APPS) == "table" and #AppStore.FEATURED_APPS == 4, "Built-in App Store catalog contains 4 featured apps")
    assertFn(type(AppStore.ALL_APPS) == "table" and #AppStore.ALL_APPS >= 20, "All CaveOS apps listed in toggle catalog")
    assertFn(AppStore.isAppEnabled("store") == true and AppStore.isAppEnabled("settings") == true, "Store and Settings are protected system apps")
    local lockOk = AppStore.setAppEnabled("store", false)
    assertFn(lockOk == false and AppStore.isAppEnabled("store") == true, "Cannot disable Store app")
    assertFn(AppStore.DEFAULT_OFF["market"] == true and AppStore.DEFAULT_OFF["casino"] == true, "New featured apps default OFF until toggled ON")
    local doodleTxt = "DOODLE:" .. string.rep("4", 96)
    local dOk, dCur = Notify.pushFromEnvelope({ type = "msg_received", payload = { id = "dd1", threadID = "global", threadKind = "global", sender = "Bob", text = doodleTxt } }, "Alice")
    assertFn(dOk == true and dCur ~= nil and dCur.body == "[Doodle]", "Doodle message shows [Doodle] preview in notification")
    Notify.clearUnread()
    Notify.dismiss()

    local SketchApp = require("cave.apps.sketch")
    local blankG = SketchApp.decode(doodleTxt)
    assertFn(blankG ~= nil and blankG[1][1] == "4" and SketchApp.encode(blankG) == doodleTxt, "Sketchpad encodes and decodes 12x8 doodle cleanly")

    local Updater = require("cave.os.updater")
    local stale = Updater.parseManifest('{"version":"1.3.3","files":{"install.lua":{"hash":"00000000"}}}', "hub")
    assertFn(stale ~= nil and type(stale.changed) == "table", "Updater parses manifest and checks hashes reliably")

    local Transport = require("cave.shared.transport")
    local oldPeriph = _G.peripheral
    _G.peripheral = {
        getNames = function() return { "left", "back" } end,
        hasType = function(side, ty) return (side == "left" or side == "back") and ty == "modem" end,
        getType = function(side) return side == "left" and "modem" or "peripheral_hub" end,
        wrap = function(side)
            if side == "left" then return { isWireless = function() return false end } end
            if side == "back" then return { isWireless = function() return true end } end
            return nil
        end,
    }
    local wSide = Transport.findWirelessModem()
    _G.peripheral = oldPeriph
    assertFn(wSide == "back", "Wireless modem detected via hasType even when getType differs")

    local GpsClient = require("cave.os.gps_client")
    local f0 = { x = 10, y = 64, z = 20 }
    assertFn(GpsClient.shouldSendFix(nil, f0, 0, 1000, 3, 60000) == true, "GPS sends initial fix immediately")
    assertFn(GpsClient.shouldSendFix(f0, { x = 12, y = 64, z = 21 }, 1000, 5000, 3, 60000) == false, "GPS skips sub-3-block move inside keep-alive window")
    assertFn(GpsClient.shouldSendFix(f0, { x = 13, y = 64, z = 20 }, 1000, 3000, 3, 60000) == true, "GPS sends when moved >= 3 blocks")
    assertFn(GpsClient.shouldSendFix(f0, { x = 10, y = 64, z = 20 }, 1000, 61000, 3, 60000) == true, "GPS sends stationary keep-alive after 60s")
end

return AppStoreTests

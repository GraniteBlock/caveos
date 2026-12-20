-- pebble/tests/test_app_store.lua
-- Verifies URL normalization and safety guards for the PebbleOS GitHub/Gist/Pastebin App Store.

local AppStore = require("pebble.os.app_store")
local Storage = require("pebble.shared.storage")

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
end

return AppStoreTests

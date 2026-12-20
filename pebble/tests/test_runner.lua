-- pebble/tests/test_runner.lua
-- Run inside CC:Tweaked shell with:   pebble/tests/test_runner.lua
-- Also works with standalone Lua 5.2+ from the extracted root directory.

if package and package.path then
    if not package.path:find("/?.lua", 1, true) then
        package.path = "/?.lua;./?.lua;" .. package.path
    end
end

local passed = 0
local failed = 0

local function assertTrue(cond, label)
    if cond then
        passed = passed + 1
        print("[PASS] " .. label)
    else
        failed = failed + 1
        print("[FAIL] " .. label)
    end
end

print("=== PebbleOS & Pebble Chess Test Suite ===")
print("")

local function runSuite(title, modName, opts)
    local ok, mod = pcall(require, modName)
    if not ok then
        print("--- " .. title .. " (skipped: not installed on this role) ---")
        return
    end
    print("--- " .. title .. " ---")
    mod.run(assertTrue, opts)
    print("")
end

runSuite("Chess Rules & Match Tests", "pebble.tests.test_chess")
runSuite("Perft Move Generation Verification", "pebble.tests.test_perft", { maxDepth = 3 })
runSuite("Multi-Lobby & Wired Cluster Tests", "pebble.tests.test_server_cluster")
runSuite("App Store Safety Tests", "pebble.tests.test_app_store")

print("")
print(string.format("=== Summary: %d passed, %d failed ===", passed, failed))
if failed > 0 then
    error("One or more tests failed")
end

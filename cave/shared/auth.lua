-- cave/shared/auth.lua
-- Salted iterative password hashing and constant-time verification for CC:Tweaked Lua 5.2.
-- Uses 4 independent 31-bit lanes (124-bit digest, 32 hex chars) stretched over 256 rounds.
-- Pure Lua arithmetic only: safe across CC:Tweaked Cobalt and standalone Lua 5.1/5.2/5.3+.
-- Never stores or compares plaintext passwords on disk.

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")

local Auth = {}

local MOD = 2147483647 -- Mersenne prime 2^31 - 1 (exact in IEEE-754 double)
local ROUNDS = 256

function Auth.isValidPassword(pw)
    if type(pw) ~= "string" then return false, "Password must be text" end
    local minLen = (config.profiles and config.profiles.minimumPasswordLength) or 4
    local maxLen = (config.profiles and config.profiles.maximumPasswordLength) or 32
    if #pw < minLen then return false, "At least " .. minLen .. " characters" end
    if #pw > maxLen then return false, "At most " .. maxLen .. " characters" end
    return true
end

function Auth.makeSalt()
    local parts = {}
    local t = math.floor(Storage.nowEpoch())
    local cid = (os.getComputerID and os.getComputerID()) or 0
    local seed = (t % 2147483647) + cid * 7919
    for i = 1, 4 do
        seed = (seed * 48271 + math.random(1, 999983) + i * 131) % MOD
        parts[i] = string.format("%08x", seed)
    end
    return table.concat(parts)
end

-- Pure-arithmetic iterative salted digest (returns 32 lowercase hex chars).
function Auth.hash(secret, salt)
    local s = tostring(salt or "") .. ":" .. tostring(secret or "")
    local h1 = 0x6a09e667 % MOD
    local h2 = 0x3c6ef372 % MOD
    local h3 = 0x510e527f % MOD
    local h4 = 0x1f83d9ab % MOD

    -- Absorb every input byte across 4 coupled lanes.
    for i = 1, #s do
        local b = string.byte(s, i)
        h1 = (h1 * 131 + b + i) % MOD
        h2 = (h2 * 137 + b * 3 + h1) % MOD
        h3 = (h3 * 149 + b * 7 + h2) % MOD
        h4 = (h4 * 151 + b * 11 + h3) % MOD
    end

    -- Stretch across ROUNDS iterations mixing all lanes and salt length.
    local saltLen = #tostring(salt or "")
    for r = 1, ROUNDS do
        local t1 = (h1 * 48271 + h3 + r * 31 + saltLen) % MOD
        local t2 = (h2 * 16807 + h4 + t1) % MOD
        local t3 = (h3 * 69621 + h1 + t2 + r) % MOD
        local t4 = (h4 * 33 + h2 + t3 + saltLen * 17) % MOD
        h1, h2, h3, h4 = t1, t2, t3, t4
    end

    return string.format("%08x%08x%08x%08x", h1, h2, h3, h4)
end

-- Derives a domain-separated client token so the Pocket Computer never writes
-- or transmits the raw typed password over Rednet.
function Auth.deriveClientToken(username, password)
    local lower = tostring(username or ""):lower()
    return Auth.hash(tostring(password or ""), "cave_client_v1:" .. lower)
end

-- Constant-time string equality check.
function Auth.secureEqual(a, b)
    if type(a) ~= "string" or type(b) ~= "string" then return false end
    if #a ~= #b then return false end
    local diff = 0
    for i = 1, #a do
        local ca = string.byte(a, i)
        local cb = string.byte(b, i)
        if ca ~= cb then
            diff = diff + 1
        end
    end
    return diff == 0
end

function Auth.hashForServer(clientToken, salt)
    local useSalt = salt or Auth.makeSalt()
    return Auth.hash(tostring(clientToken or ""), "cave_srv_v1:" .. useSalt), useSalt
end

function Auth.verifyServer(clientToken, salt, expectedHash)
    if type(clientToken) ~= "string" or type(salt) ~= "string" or type(expectedHash) ~= "string" then
        return false
    end
    if #clientToken < 16 or #salt < 8 or #expectedHash < 16 then
        return false
    end
    local computed = Auth.hashForServer(clientToken, salt)
    if Auth.secureEqual(computed, expectedHash) then
        return true
    end
    -- Legacy fallback for accounts created before the CaveOS rename.
    local legacyComputed = Auth.hash(tostring(clientToken or ""), "pebble_srv_v1:" .. salt)
    return Auth.secureEqual(legacyComputed, expectedHash)
end

return Auth

-- cave/shared/crypto.lua
-- End-to-end encryption primitives for CaveChat (pure Lua 5.2, strict 7-bit ASCII).
-- Provides SHA-256, HMAC-SHA256, X25519 (Curve25519 ECDH), and Encrypt-then-MAC
-- authenticated encryption (ENC1:<nonce24>:<tag32>:<cipherHex>).
-- Private keys stay strictly on each player's device (/cave_data/chat_keys.tbl).

local config = require("cave.shared.config")
local Storage = require("cave.shared.storage")
local Auth = require("cave.shared.auth")

local Crypto = {}

-- Bitwise 32-bit helpers (uses built-in bit32 in CC:Tweaked, with pure-Lua fallback)
local bxor, band, bnot, rshift, lshift, rrotate
if bit32 and bit32.bxor and bit32.band and bit32.bnot and bit32.rshift and bit32.lshift and bit32.rrotate then
    bxor = bit32.bxor
    band = bit32.band
    bnot = bit32.bnot
    rshift = bit32.rshift
    lshift = bit32.lshift
    rrotate = bit32.rrotate
else
    local MOD32 = 4294967296
    local function norm(x) return x % MOD32 end
    bxor = function(a, b)
        local r, bit = 0, 1
        a, b = norm(a), norm(b)
        for _ = 1, 32 do
            local aa, bb = a % 2, b % 2
            if aa ~= bb then r = r + bit end
            a = (a - aa) / 2
            b = (b - bb) / 2
            bit = bit * 2
        end
        return r
    end
    band = function(a, b)
        local r, bit = 0, 1
        a, b = norm(a), norm(b)
        for _ = 1, 32 do
            local aa, bb = a % 2, b % 2
            if aa == 1 and bb == 1 then r = r + bit end
            a = (a - aa) / 2
            b = (b - bb) / 2
            bit = bit * 2
        end
        return r
    end
    bnot = function(a) return (MOD32 - 1) - norm(a) end
    rshift = function(a, n) return math.floor(norm(a) / (2 ^ n)) end
    lshift = function(a, n) return (norm(a) * (2 ^ n)) % MOD32 end
    rrotate = function(a, n)
        a = norm(a)
        n = n % 32
        local right = math.floor(a / (2 ^ n))
        local left = (a * (2 ^ (32 - n))) % MOD32
        return (right + left) % MOD32
    end
end

-- Hex encoding / decoding helpers
function Crypto.bytesToHex(str)
    if type(str) ~= "string" then return "" end
    local out = {}
    for i = 1, #str do
        out[i] = string.format("%02x", string.byte(str, i))
    end
    return table.concat(out)
end

function Crypto.hexToBytes(hex)
    if type(hex) ~= "string" then return nil end
    local clean = hex:lower()
    if (#clean % 2) ~= 0 then return nil end
    if not clean:match("^[0-9a-f]*$") then return nil end
    local out = {}
    local n = 1
    for i = 1, #clean, 2 do
        out[n] = string.char(tonumber(clean:sub(i, i + 1), 16))
        n = n + 1
    end
    return table.concat(out)
end

function Crypto.isValidHex(hex, expectedChars)
    if type(hex) ~= "string" then return false end
    if expectedChars and #hex ~= expectedChars then return false end
    return hex:match("^[0-9a-fA-F]+$") ~= nil
end

local function u32be(n)
    n = n % 4294967296
    local b1 = math.floor(n / 16777216) % 256
    local b2 = math.floor(n / 65536) % 256
    local b3 = math.floor(n / 256) % 256
    local b4 = n % 256
    return string.char(b1, b2, b3, b4)
end

-- Standard SHA-256 (FIPS 180-4)
local K256 = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

function Crypto.sha256Bytes(msg)
    msg = tostring(msg or "")
    local len = #msg
    local bitLen = len * 8
    local padLen = (56 - ((len + 1) % 64)) % 64
    local hiLen = math.floor(bitLen / 4294967296)
    local loLen = bitLen % 4294967296
    local padded = msg .. "\128" .. string.rep("\0", padLen) .. u32be(hiLen) .. u32be(loLen)

    local h0, h1, h2, h3 = 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
    local h4, h5, h6, h7 = 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
    local w = {}

    for i = 1, #padded, 64 do
        for j = 1, 16 do
            local p = i + (j - 1) * 4
            local a, b, c, d = string.byte(padded, p, p + 3)
            w[j] = ((a * 16777216) + (b * 65536) + (c * 256) + d) % 4294967296
        end
        for j = 17, 64 do
            local x = w[j - 15]
            local s0 = bxor(rrotate(x, 7), rrotate(x, 18), rshift(x, 3))
            local y = w[j - 2]
            local s1 = bxor(rrotate(y, 17), rrotate(y, 19), rshift(y, 10))
            w[j] = (w[j - 16] + s0 + w[j - 7] + s1) % 4294967296
        end

        local a, b, c, d = h0, h1, h2, h3
        local e, f, g, h = h4, h5, h6, h7
        for j = 1, 64 do
            local S1 = bxor(rrotate(e, 6), rrotate(e, 11), rrotate(e, 25))
            local ch = bxor(band(e, f), band(bnot(e), g))
            local t1 = (h + S1 + ch + K256[j] + w[j]) % 4294967296
            local S0 = bxor(rrotate(a, 2), rrotate(a, 13), rrotate(a, 22))
            local maj = bxor(band(a, b), band(a, c), band(b, c))
            local t2 = (S0 + maj) % 4294967296
            h = g; g = f; f = e
            e = (d + t1) % 4294967296
            d = c; c = b; b = a
            a = (t1 + t2) % 4294967296
        end
        h0 = (h0 + a) % 4294967296
        h1 = (h1 + b) % 4294967296
        h2 = (h2 + c) % 4294967296
        h3 = (h3 + d) % 4294967296
        h4 = (h4 + e) % 4294967296
        h5 = (h5 + f) % 4294967296
        h6 = (h6 + g) % 4294967296
        h7 = (h7 + h) % 4294967296
    end

    return u32be(h0) .. u32be(h1) .. u32be(h2) .. u32be(h3) .. u32be(h4) .. u32be(h5) .. u32be(h6) .. u32be(h7)
end

function Crypto.sha256Hex(msg)
    return Crypto.bytesToHex(Crypto.sha256Bytes(msg))
end

-- Standard HMAC-SHA256 (RFC 2104)
function Crypto.hmacBytes(keyBytes, msgBytes)
    keyBytes = tostring(keyBytes or "")
    msgBytes = tostring(msgBytes or "")
    if #keyBytes > 64 then
        keyBytes = Crypto.sha256Bytes(keyBytes)
    end
    if #keyBytes < 64 then
        keyBytes = keyBytes .. string.rep("\0", 64 - #keyBytes)
    end
    local ipad = {}
    local opad = {}
    for i = 1, 64 do
        local kb = string.byte(keyBytes, i)
        ipad[i] = string.char(bxor(kb, 0x36))
        opad[i] = string.char(bxor(kb, 0x5c))
    end
    local inner = Crypto.sha256Bytes(table.concat(ipad) .. msgBytes)
    return Crypto.sha256Bytes(table.concat(opad) .. inner)
end

function Crypto.hmacHex(keyBytes, msgBytes)
    return Crypto.bytesToHex(Crypto.hmacBytes(keyBytes, msgBytes))
end

-- CSPRNG-style entropy mixer for CC:Tweaked (no OS CSPRNG available in-game)
local rngCounter = 0
local rngPool = ""
function Crypto.randomBytes(n)
    n = math.max(1, math.floor(tonumber(n) or 32))
    local out = {}
    local collected = 0
    while collected < n do
        rngCounter = rngCounter + 1
        local parts = {
            rngPool,
            tostring(rngCounter),
            tostring(os.epoch and os.epoch("utc") or 0),
            tostring(os.epoch and os.epoch("ingame") or 0),
            tostring(os.clock and os.clock() or 0),
            tostring(os.getComputerID and os.getComputerID() or 0),
            tostring(math.random(0, 2147483647)),
            tostring(math.random(0, 2147483647)),
        }
        local block = Crypto.sha256Bytes(table.concat(parts, "|"))
        rngPool = Crypto.sha256Bytes("pool|" .. block .. "|" .. rngPool)
        local take = math.min(32, n - collected)
        out[#out + 1] = block:sub(1, take)
        collected = collected + take
    end
    return table.concat(out)
end

function Crypto.randomHex(byteLen)
    return Crypto.bytesToHex(Crypto.randomBytes(byteLen))
end

-- X25519 (Curve25519 ECDH) using 16 limbs of 16 bits in exact IEEE-754 doubles
local function gf()
    return { [0] = 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
end

local function feCopy(a)
    local o = {}
    for i = 0, 15 do o[i] = a[i] end
    return o
end

local function car25519(o)
    for i = 0, 15 do
        o[i] = o[i] + 65536
        local c = math.floor(o[i] / 65536)
        if i < 15 then
            o[i + 1] = o[i + 1] + c - 1
        else
            o[0] = o[0] + 38 * (c - 1)
        end
        o[i] = o[i] - c * 65536
    end
end

local function sel25519(p, q, b)
    for i = 0, 15 do
        local t = b * (p[i] - q[i])
        p[i] = p[i] - t
        q[i] = q[i] + t
    end
end

local function unpack25519(bytes)
    local o = {}
    for i = 0, 15 do
        o[i] = bytes[2 * i] + 256 * bytes[2 * i + 1]
    end
    o[15] = o[15] % 32768
    return o
end

local function pack25519(n)
    local m = gf()
    local t = feCopy(n)
    car25519(t)
    car25519(t)
    car25519(t)
    for _ = 1, 2 do
        m[0] = t[0] - 0xffed
        for i = 1, 14 do
            local carry = (m[i - 1] < 0) and 1 or 0
            m[i] = t[i] - 0xffff - carry
            m[i - 1] = m[i - 1] % 65536
        end
        local carry14 = (m[14] < 0) and 1 or 0
        m[15] = t[15] - 0x7fff - carry14
        local b = (m[15] < 0) and 1 or 0
        m[14] = m[14] % 65536
        sel25519(t, m, 1 - b)
    end
    local out = {}
    for i = 0, 15 do
        out[2 * i] = t[i] % 256
        out[2 * i + 1] = math.floor(t[i] / 256) % 256
    end
    return out
end

local function feAdd(a, b)
    local o = {}
    for i = 0, 15 do o[i] = a[i] + b[i] end
    return o
end

local function feSub(a, b)
    local o = {}
    for i = 0, 15 do o[i] = a[i] - b[i] end
    return o
end

local function feMul(a, b)
    local t = {}
    for i = 0, 30 do t[i] = 0 end
    for i = 0, 15 do
        local ai = a[i]
        for j = 0, 15 do
            t[i + j] = t[i + j] + ai * b[j]
        end
    end
    for i = 0, 14 do
        t[i] = t[i] + 38 * t[i + 16]
    end
    local o = {}
    for i = 0, 15 do o[i] = t[i] end
    car25519(o)
    car25519(o)
    return o
end

local function feSq(a)
    return feMul(a, a)
end

local function feInv(inp)
    local c = feCopy(inp)
    for a = 253, 0, -1 do
        c = feSq(c)
        if a ~= 2 and a ~= 4 then
            c = feMul(c, inp)
        end
    end
    return c
end

local A121665 = gf()
A121665[0] = 0xdb41
A121665[1] = 1

function Crypto.x25519Hex(privHex, pubHex)
    local privBytes = Crypto.hexToBytes(privHex)
    local pubBytes = Crypto.hexToBytes(pubHex)
    if not privBytes or #privBytes ~= 32 or not pubBytes or #pubBytes ~= 32 then
        return nil, "Invalid key length"
    end
    local z = {}
    local pArr = {}
    for i = 0, 31 do
        z[i] = string.byte(privBytes, i + 1)
        pArr[i] = string.byte(pubBytes, i + 1)
    end
    z[0] = z[0] - (z[0] % 8)
    z[31] = (z[31] % 64) + 64

    local x = unpack25519(pArr)
    local a = gf(); a[0] = 1
    local b = feCopy(x)
    local c = gf()
    local d = gf(); d[0] = 1

    for i = 254, 0, -1 do
        local byteIdx = math.floor(i / 8)
        local bitIdx = i % 8
        local r = math.floor(z[byteIdx] / (2 ^ bitIdx)) % 2
        sel25519(a, b, r)
        sel25519(c, d, r)
        local e = feAdd(a, c)
        a = feSub(a, c)
        c = feAdd(b, d)
        b = feSub(b, d)
        d = feSq(e)
        local f = feSq(a)
        a = feMul(c, a)
        c = feMul(b, e)
        e = feAdd(a, c)
        a = feSub(a, c)
        b = feSq(a)
        c = feSub(d, f)
        a = feMul(c, A121665)
        a = feAdd(a, d)
        c = feMul(c, a)
        a = feMul(d, f)
        d = feMul(b, x)
        b = feSq(e)
        sel25519(a, b, r)
        sel25519(c, d, r)
    end
    c = feInv(c)
    a = feMul(a, c)
    local outArr = pack25519(a)
    local nonZero = false
    local chars = {}
    for i = 0, 31 do
        if outArr[i] ~= 0 then nonZero = true end
        chars[i + 1] = string.char(outArr[i])
    end
    if not nonZero then
        return nil, "Rejected low-order key"
    end
    return Crypto.bytesToHex(table.concat(chars))
end

local BASE9_HEX = "09" .. string.rep("00", 31)

function Crypto.x25519PublicHex(privHex)
    return Crypto.x25519Hex(privHex, BASE9_HEX)
end

-- Derive a 32-byte symmetric key from an ECDH shared secret
function Crypto.derivePairKeyHex(sharedHex, context)
    local sharedBytes = Crypto.hexToBytes(sharedHex)
    if not sharedBytes or #sharedBytes ~= 32 then return nil end
    return Crypto.hmacHex(sharedBytes, "cave_chat_kdf_v1|" .. tostring(context or "dm"))
end

-- Room key for Everyone (encrypts at rest/transit so Hub & Admin console cannot read raw logs)
local GLOBAL_ROOM_KEY_HEX = nil
function Crypto.globalRoomKeyHex()
    if not GLOBAL_ROOM_KEY_HEX then
        GLOBAL_ROOM_KEY_HEX = Crypto.sha256Hex("caveos_global_room_v1|everyone|e2ee")
    end
    return GLOBAL_ROOM_KEY_HEX
end

-- Authenticated symmetric encryption (Encrypt-then-MAC)
-- Format: ENC1:<nonceHex24>:<tagHex32>:<cipherHex>
function Crypto.isEncrypted(s)
    return type(s) == "string" and s:sub(1, 5) == "ENC1:"
end

local function xorKeystream(encKey, nonce, dataBytes)
    local n = #dataBytes
    if n == 0 then return "" end
    local out = {}
    local idx = 1
    local ctr = 0
    while idx <= n do
        local ks = Crypto.sha256Bytes(encKey .. nonce .. u32be(ctr))
        local take = math.min(32, n - idx + 1)
        for j = 1, take do
            out[idx] = string.char(bxor(string.byte(dataBytes, idx), string.byte(ks, j)))
            idx = idx + 1
        end
        ctr = ctr + 1
    end
    return table.concat(out)
end

function Crypto.encrypt(keyHex, plaintext, aad)
    local keyBytes = Crypto.hexToBytes(keyHex)
    if not keyBytes or #keyBytes ~= 32 then
        return nil, "Invalid encryption key"
    end
    plaintext = tostring(plaintext or "")
    local encKey = Crypto.hmacBytes(keyBytes, "cave_enc_v1")
    local macKey = Crypto.hmacBytes(keyBytes, "cave_mac_v1")
    local nonce = Crypto.randomBytes(12)
    local ct = xorKeystream(encKey, nonce, plaintext)
    local macInput = "ENC1|" .. nonce .. "|" .. tostring(aad or "") .. "|" .. ct
    local tag = Crypto.hmacBytes(macKey, macInput):sub(1, 16)
    return "ENC1:" .. Crypto.bytesToHex(nonce) .. ":" .. Crypto.bytesToHex(tag) .. ":" .. Crypto.bytesToHex(ct)
end

function Crypto.decrypt(keyHex, envelope, aad)
    if not Crypto.isEncrypted(envelope) then
        return nil, "Not encrypted"
    end
    local keyBytes = Crypto.hexToBytes(keyHex)
    if not keyBytes or #keyBytes ~= 32 then
        return nil, "Invalid decryption key"
    end
    local nonceHex, tagHex, ctHex = envelope:match("^ENC1:([0-9a-fA-F]+):([0-9a-fA-F]+):([0-9a-fA-F]*)$")
    if not nonceHex or #nonceHex ~= 24 or not tagHex or #tagHex ~= 32 then
        return nil, "Corrupt message"
    end
    local nonce = Crypto.hexToBytes(nonceHex)
    local ct = Crypto.hexToBytes(ctHex)
    if not nonce or not ct then
        return nil, "Bad encoding"
    end
    local encKey = Crypto.hmacBytes(keyBytes, "cave_enc_v1")
    local macKey = Crypto.hmacBytes(keyBytes, "cave_mac_v1")
    local macInput = "ENC1|" .. nonce .. "|" .. tostring(aad or "") .. "|" .. ct
    local expectedTagHex = Crypto.bytesToHex(Crypto.hmacBytes(macKey, macInput):sub(1, 16))
    if not Auth.secureEqual(expectedTagHex, tagHex:lower()) then
        return nil, "Tampered or wrong key"
    end
    return xorKeystream(encKey, nonce, ct)
end

-- Local device keystore (private key never leaves this pocket computer)
local sharedSecretCache = {} -- "peerPubHex|context" -> keyHex

function Crypto.loadOrCreateKeys()
    local path = (config.paths and config.paths.chatKeys) or "/cave_data/chat_keys.tbl"
    local ks = Storage.loadTable(path, nil)
    if type(ks) ~= "table"
        or not Crypto.isValidHex(ks.privHex, 64)
        or not Crypto.isValidHex(ks.pubHex, 64)
    then
        local privHex = Crypto.randomHex(32)
        local pubHex = Crypto.x25519PublicHex(privHex)
        ks = {
            version = 1,
            privHex = privHex,
            pubHex = pubHex,
            pinnedPeers = {},
            groupKeys = {},
        }
        Storage.saveTable(path, ks)
    end
    if type(ks.pinnedPeers) ~= "table" then ks.pinnedPeers = {} end
    if type(ks.groupKeys) ~= "table" then ks.groupKeys = {} end
    return ks
end

function Crypto.saveKeys(ks)
    if type(ks) ~= "table" then return false end
    local path = (config.paths and config.paths.chatKeys) or "/cave_data/chat_keys.tbl"
    return Storage.saveTable(path, {
        version = 1,
        privHex = ks.privHex,
        pubHex = ks.pubHex,
        pinnedPeers = ks.pinnedPeers or {},
        groupKeys = ks.groupKeys or {},
    })
end

function Crypto.pinPeerKey(ks, username, pubHex)
    if type(ks) ~= "table" or not username or not Crypto.isValidHex(pubHex, 64) then
        return false, "Invalid key"
    end
    local lower = tostring(username):lower()
    local normPub = pubHex:lower()
    if type(ks.pinnedPeers) ~= "table" then ks.pinnedPeers = {} end
    local existing = ks.pinnedPeers[lower]
    if existing and existing:lower() ~= normPub then
        -- Key rotated or changed: notify caller so UI can flag it honestly
        ks.pinnedPeers[lower] = normPub
        Crypto.saveKeys(ks)
        return true, "changed"
    end
    if not existing then
        ks.pinnedPeers[lower] = normPub
        Crypto.saveKeys(ks)
    end
    return true, "ok"
end

function Crypto.getPeerKey(ks, username)
    if type(ks) ~= "table" or not username or type(ks.pinnedPeers) ~= "table" then
        return nil
    end
    return ks.pinnedPeers[tostring(username):lower()]
end

function Crypto.getSharedKeyForPub(ks, peerPubHex, context)
    if type(ks) ~= "table" or not Crypto.isValidHex(peerPubHex, 64) then
        return nil, "No peer key"
    end
    local cacheId = peerPubHex:lower() .. "|" .. tostring(context or "dm")
    if sharedSecretCache[cacheId] then
        return sharedSecretCache[cacheId]
    end
    local secret, err = Crypto.x25519Hex(ks.privHex, peerPubHex)
    if not secret then return nil, err end
    local derived = Crypto.derivePairKeyHex(secret, context)
    if not derived then return nil, "KDF failed" end
    sharedSecretCache[cacheId] = derived
    return derived
end

function Crypto.getDmKey(ks, peerUsername, threadID)
    local peerPub = Crypto.getPeerKey(ks, peerUsername)
    if not peerPub then return nil, "waiting_key" end
    return Crypto.getSharedKeyForPub(ks, peerPub, threadID or "dm")
end

function Crypto.wrapGroupKey(ks, gid, recipientUsername, recipientPubHex, groupKeyHex)
    local kek, err = Crypto.getSharedKeyForPub(ks, recipientPubHex, "gkey_wrap")
    if not kek then return nil, err end
    local aad = "gkey|" .. tostring(gid) .. "|" .. tostring(recipientUsername):lower()
    local ct, eErr = Crypto.encrypt(kek, groupKeyHex, aad)
    if not ct then return nil, eErr end
    return {
        from = tostring(ks.owner or ""),
        fromPub = ks.pubHex,
        ct = ct,
    }
end

function Crypto.unwrapGroupKey(ks, gid, myUsername, wrappedEntry)
    if type(wrappedEntry) ~= "table" or not Crypto.isValidHex(wrappedEntry.fromPub, 64) or not Crypto.isEncrypted(wrappedEntry.ct) then
        return nil, "Missing group key"
    end
    local kek, err = Crypto.getSharedKeyForPub(ks, wrappedEntry.fromPub, "gkey_wrap")
    if not kek then return nil, err end
    local aad = "gkey|" .. tostring(gid) .. "|" .. tostring(myUsername):lower()
    local gKeyHex, dErr = Crypto.decrypt(kek, wrappedEntry.ct, aad)
    if not gKeyHex or not Crypto.isValidHex(gKeyHex, 64) then
        return nil, dErr or "Invalid group key"
    end
    if type(ks.groupKeys) ~= "table" then ks.groupKeys = {} end
    ks.groupKeys[tostring(gid)] = gKeyHex
    Crypto.saveKeys(ks)
    return gKeyHex
end

-- Helper to decrypt a CaveChat message locally without exposing errors as crashes
function Crypto.decryptThreadMessage(ks, threadID, myUsername, senderOrPeer, rawText)
    if not Crypto.isEncrypted(rawText) then
        return tostring(rawText or ""), false
    end
    local tid = tostring(threadID or "global")
    if tid == "global" then
        local pt = Crypto.decrypt(Crypto.globalRoomKeyHex(), rawText, "global")
        if pt ~= nil then return pt, true end
        return "[Encrypted]", false
    end
    local a, b = tid:match("^dm:([a-z0-9_]+):([a-z0-9_]+)$")
    if a and b then
        local myL = tostring(myUsername or ""):lower()
        local peerKey = (myL == a) and b or a
        local keyHex = Crypto.getDmKey(ks, peerKey, tid)
        if not keyHex and senderOrPeer then
            keyHex = Crypto.getDmKey(ks, senderOrPeer, tid)
        end
        if keyHex then
            local pt = Crypto.decrypt(keyHex, rawText, tid)
            if pt ~= nil then return pt, true end
        end
        return "[Encrypted - key missing]", false
    end
    if type(ks) == "table" and type(ks.groupKeys) == "table" and ks.groupKeys[tid] then
        local pt = Crypto.decrypt(ks.groupKeys[tid], rawText, tid)
        if pt ~= nil then return pt, true end
    end
    return "[Encrypted - waiting key]", false
end

return Crypto

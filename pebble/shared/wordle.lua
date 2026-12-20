-- pebble/shared/wordle.lua
-- Shared Wordle dictionary, deterministic Daily seed, Infinite word picker,
-- exact 2-pass duplicate-safe letter evaluator, and keyboard state aggregator.

local Wordle = {}

Wordle.WORDS = {
    -- Minecraft & adventure favorites
    "APPLE", "ARMOR", "ARROW", "AXIAL", "BLAZE", "BLOCK", "BOOTS", "BREAD", "BRICK", "CHEST",
    "CLOCK", "CLOUD", "CRAFT", "CREEP", "CROPS", "ELDER", "EMBER", "ENDER", "FLAME", "FLINT",
    "FROST", "GHAST", "GLASS", "GRASS", "GRAVE", "INGOT", "LEVER", "LIGHT", "MAGMA", "MELON",
    "MINER", "NIGHT", "OCEAN", "PEARL", "PLANK", "QUART", "RAILS", "SHEEP", "SHIELD",
    "SLIME", "SPAWN", "SPEAR", "SPIDER", "SQUID", "STONE", "SUGAR", "SWORD", "TORCH", "TOTEM",
    "WHEAT", "WITCH", "WORLD",
    -- Classic everyday 5-letter English words
    "ABOUT", "ABOVE", "ACTOR", "ACUTE", "ADMIT", "ADOPT", "ADULT", "AFTER", "AGAIN", "AGENT",
    "AGREE", "AHEAD", "ALARM", "ALBUM", "ALERT", "ALIEN", "ALIGN", "ALIKE", "ALIVE", "ALLOW",
    "ALONE", "ALONG", "ALTER", "AMBER", "AMONG", "ANGEL", "ANGER", "ANGLE", "ANGRY", "APART",
    "APPLY", "ARENA", "ARGUE", "ARISE", "ARRAY", "ASIDE", "ASSET", "AUDIO", "AUDIT", "AVOID",
    "AWARD", "AWARE", "BADGE", "BAKER", "BASIC", "BASIN", "BASIS", "BEACH", "BEARD", "BEAST",
    "BEGIN", "BEING", "BELOW", "BENCH", "BERRY", "BIRTH", "BLACK", "BLAME", "BLANK", "BLAST",
    "BLEED", "BLEND", "BLESS", "BLIND", "BLINK", "BLOOD", "BLOOM", "BOARD", "BOOST", "BOUND",
    "BRAIN", "BRAND", "BRASS", "BRAVE", "BREAK", "BREED", "BRIEF", "BRING", "BROAD", "BROKE",
    "BROWN", "BUILD", "BUILT", "BUNCH", "BURST", "BUYER", "CABIN", "CABLE", "CANDY", "CARGO",
    "CARRY", "CATCH", "CAUSE", "CHAIN", "CHAIR", "CHALK", "CHARM", "CHART", "CHASE", "CHEAP",
    "CHECK", "CHEER", "CHESS", "CHIEF", "CHILD", "CHILL", "CHIME", "CHOIR", "CHOSE", "CIVIC",
    "CLAIM", "CLASS", "CLEAN", "CLEAR", "CLERK", "CLICK", "CLIFF", "CLIMB", "CLONE", "CLOSE",
    "CLOTH", "COACH", "COAST", "COLOR", "COMET", "COMIC", "CORAL", "COUNT", "COURT", "COVER",
    "CRACK", "CRANE", "CRASH", "CRATE", "CRAZY", "CREAM", "CRIME", "CRISP", "CROSS", "CROWD",
    "CROWN", "CRUEL", "CRUSH", "CURVE", "CYCLE", "DAILY", "DANCE", "DEALT", "DEATH", "DEBUT",
    "DELAY", "DELTA", "DENSE", "DEPTH", "DEVIL", "DIARY", "DOUBT", "DOZEN", "DRAFT", "DRAIN",
    "DRAMA", "DRANK", "DRAWN", "DREAM", "DRESS", "DRIED", "DRIFT", "DRILL", "DRINK", "DRIVE",
    "DROVE", "DYING", "EAGER", "EARLY", "EARTH", "EIGHT", "ELECT", "ELITE", "EMPTY", "ENEMY",
    "ENJOY", "ENTER", "ENTRY", "EQUAL", "ERROR", "EVENT", "EVERY", "EXACT", "EXIST", "EXTRA",
    "FAITH", "FALSE", "FANCY", "FAULT", "FAVOR", "FEAST", "FENCE", "FERRY", "FEVER", "FIBER",
    "FIELD", "FIFTH", "FIFTY", "FIGHT", "FINAL", "FIRST", "FIXED", "FLASH", "FLEET", "FLESH",
    "FLOAT", "FLOCK", "FLOOD", "FLOOR", "FLOUR", "FLUID", "FLUSH", "FOCUS", "FORCE", "FORGE",
    "FORTH", "FORTY", "FORUM", "FOUND", "FRAME", "FRANK", "FRAUD", "FRESH", "FRONT", "FRUIT",
    "FULLY", "FUNNY", "GIANT", "GIVEN", "GLIDE", "GLOBE", "GLORY", "GLOVE", "GRACE", "GRADE",
    "GRAIN", "GRAND", "GRANT", "GRAPE", "GRAPH", "GRASP", "GREAT", "GREEN", "GREET", "GRILL",
    "GRIND", "GROSS", "GROUP", "GROVE", "GROWN", "GUARD", "GUESS", "GUEST", "GUIDE", "GUILD",
    "HABIT", "HAPPY", "HARSH", "HASTE", "HEART", "HEAVY", "HEDGE", "HELLO", "HENCE", "HERON",
    "HOBBY", "HONEY", "HONOR", "HORSE", "HOTEL", "HOUSE", "HUMAN", "HUMOR", "HURRY", "IDEAL",
    "IMAGE", "INDEX", "INNER", "INPUT", "ISSUE", "IVORY", "JELLY", "JEWEL", "JOINT", "JOKER",
    "JUDGE", "JUICE", "JUMBO", "KNACK", "KNEEL", "KNIFE", "KNOCK", "KNOWN", "LABEL", "LABOR",
    "LANCE", "LARGE", "LASER", "LATER", "LAUGH", "LAYER", "LEARN", "LEASE", "LEAST", "LEAVE",
    "LEGAL", "LEMON", "LEVEL", "LIMIT", "LINKS", "LIONS", "LOCAL", "LODGE", "LOGIC", "LOOSE",
    "LOVER", "LOWER", "LOYAL", "LUCKY", "LUNCH", "LYING", "MAGIC", "MAJOR", "MAKER", "MANGO",
    "MANOR", "MAPLE", "MARCH", "MARRY", "MATCH", "MAYBE", "MAYOR", "MEANT", "MEDAL", "MEDIA",
    "MERCY", "MERGE", "MERIT", "MERRY", "METAL", "METER", "MIGHT", "MINOR", "MINUS", "MIXED",
    "MODEL", "MONEY", "MONTH", "MORAL", "MOTOR", "MOUNT", "MOUSE", "MOUTH", "MOVIE", "MUDDY",
    "MUSIC", "NAIVE", "NERVE", "NEVER", "NEWLY", "NOBLE", "NOISE", "NORTH", "NOTCH", "NOVEL",
    "NURSE", "OCCUR", "OFFER", "OFTEN", "OLIVE", "ONION", "ORBIT", "ORDER", "OTHER", "OUGHT",
    "OUTER", "OWNER", "OXIDE", "OZONE", "PAINT", "PANEL", "PANIC", "PAPER", "PARTY", "PASTA",
    "PATCH", "PAUSE", "PEACE", "PEACH", "PEAKS", "PEDAL", "PENNY", "PHASE", "PHONE", "PHOTO",
    "PIANO", "PIECE", "PILOT", "PINCH", "PITCH", "PIZZA", "PLACE", "PLAIN", "PLANE", "PLANT",
    "PLATE", "PLAZA", "PLEAD", "POINT", "POLAR", "POUND", "POWER", "PRESS", "PRICE", "PRIDE",
    "PRIME", "PRINT", "PRIOR", "PRIZE", "PROOF", "PROUD", "PROVE", "PULSE", "PUNCH", "PUPIL",
    "PURSE", "QUEEN", "QUEST", "QUICK", "QUIET", "QUILT", "QUITE", "QUOTA", "QUOTE", "RADAR",
    "RADIO", "RAISE", "RALLY", "RANCH", "RANGE", "RAPID", "RATIO", "REACH", "REACT", "READY",
    "REALM", "REBEL", "REFER", "REIGN", "RELAX", "RELAY", "REMIX", "REPLY", "RIDER", "RIDGE",
    "RIFLE", "RIGHT", "RIGID", "RISKY", "RIVAL", "RIVER", "ROAST", "ROBOT", "ROCKY", "ROGER",
    "ROMAN", "ROUGH", "ROUND", "ROUTE", "ROYAL", "RULER", "RURAL", "RUSTY", "SADLY", "SAINT",
    "SALAD", "SALON", "SALTY", "SANDY", "SAUCE", "SCALE", "SCARE", "SCARF", "SCENE", "SCENT",
    "SCOPE", "SCORE", "SCOUT", "SCRAP", "SCREW", "SEIZE", "SENSE", "SERVE", "SEVEN", "SHADE",
    "SHAFT", "SHAKE", "SHALL", "SHAME", "SHAPE", "SHARE", "SHARK", "SHARP", "SHELF", "SHELL",
    "SHIFT", "SHINE", "SHIRT", "SHOCK", "SHOOT", "SHORE", "SHORT", "SHOUT", "SHOWN", "SHRUG",
    "SIGHT", "SILLY", "SINCE", "SIXTH", "SIXTY", "SIZED", "SKILL", "SKIRT", "SKULL", "SLATE",
    "SLAVE", "SLEEP", "SLICE", "SLIDE", "SLOPE", "SMALL", "SMART", "SMELL", "SMILE", "SMOKE",
    "SNACK", "SNAKE", "SOLAR", "SOLID", "SOLVE", "SORRY", "SOUND", "SOUTH", "SPACE", "SPARE",
    "SPARK", "SPEAK", "SPEED", "SPELL", "SPEND", "SPENT", "SPICE", "SPICY", "SPIKE", "SPINE",
    "SPLIT", "SPOKE", "SPOON", "SPORT", "SPRAY", "SQUAD", "STACK", "STAFF", "STAGE", "STAIN",
    "STAIR", "STAKE", "STALE", "STAMP", "STAND", "STARE", "STARK", "START", "STATE", "STEAK",
    "STEAL", "STEAM", "STEEL", "STEEP", "STEER", "STICK", "STIFF", "STILL", "STOCK", "STOLE",
    "STOOD", "STORM", "STORY", "STOVE", "STRAP", "STRAW", "STRIP", "STUCK", "STUDY", "STUFF",
    "STYLE", "SUITE", "SUNNY", "SUPER", "SURGE", "SWAMP", "SWEAR", "SWEAT", "SWEEP", "SWEET",
    "SWIFT", "SWING", "SWIRL", "TABLE", "TASTE", "TEACH", "TEARS", "TEETH", "TEMPO", "THANK",
    "THEFT", "THEIR", "THEME", "THERE", "THESE", "THICK", "THIEF", "THING", "THINK", "THIRD",
    "THOSE", "THREE", "THREW", "THROW", "THUMB", "TIGER", "TIGHT", "TIMER", "TIRED", "TITLE",
    "TODAY", "TOKEN", "TOPIC", "TOTAL", "TOUCH", "TOUGH", "TOWER", "TRACE", "TRACK", "TRADE",
    "TRAIL", "TRAIN", "TRAIT", "TRASH", "TREAT", "TREND", "TRIAL", "TRIBE", "TRICK", "TRIED",
    "TRUCK", "TRULY", "TRUMP", "TRUNK", "TRUST", "TRUTH", "TULIP", "TUNER", "TWICE", "TWIST",
    "ULTRA", "UNCLE", "UNDER", "UNION", "UNITY", "UNTIL", "UPPER", "UPSET", "URBAN", "USAGE",
    "USUAL", "VALID", "VALUE", "VALVE", "VAULT", "VENUE", "VERSE", "VIDEO", "VIGOR", "VIRAL",
    "VIRUS", "VISIT", "VITAL", "VIVID", "VOCAL", "VOICE", "VOTER", "WAGON", "WAIST", "WASTE",
    "WATCH", "WATER", "WEAVE", "WEDGE", "WEIGH", "WEIRD", "WHALE", "WHEEL", "WHERE", "WHICH",
    "WHILE", "WHITE", "WHOLE", "WHOSE", "WIDEN", "WIDTH", "WOMAN", "WOMEN", "WORRY", "WORSE",
    "WORST", "WORTH", "WOULD", "WOUND", "WOVEN", "WRECK", "WRIST", "WRITE", "WRONG", "WROTE",
    "YACHT", "YEARN", "YIELD", "YOUNG", "YOUTH", "ZEBRA",
}

-- Filter strictly to 5-letter A-Z words at load time so dictionary is always consistent.
Wordle.ANSWER_POOL = {}
Wordle.WORD_SET = {}
for i = 1, #Wordle.WORDS do
    local w = Wordle.WORDS[i]
    if type(w) == "string" and #w == 5 and w:match("^[A-Z][A-Z][A-Z][A-Z][A-Z]$") and not Wordle.WORD_SET[w] then
        Wordle.WORD_SET[w] = true
        Wordle.ANSWER_POOL[#Wordle.ANSWER_POOL + 1] = w
    end
end

function Wordle.getDayKey(epochMs)
    local ms = epochMs or (os.epoch and os.epoch("utc")) or (os.time() * 1000)
    return math.floor(ms / 86400000)
end

function Wordle.formatDate(epochMs)
    local ms = epochMs or (os.epoch and os.epoch("utc")) or (os.time() * 1000)
    local sec = math.floor(ms / 1000)
    if os.date then
        local ok, s = pcall(os.date, "!%Y-%m-%d", sec)
        if ok and type(s) == "string" then return s end
    end
    return "Day " .. tostring(Wordle.getDayKey(ms))
end

function Wordle.pickDailyWord(dayKey)
    local n = #Wordle.ANSWER_POOL
    local k = math.abs(math.floor(tonumber(dayKey) or Wordle.getDayKey()))
    -- Deterministic permutation over pool size using large prime multiplier
    local h = ((k * 2654435761) + 1013904223) % 2147483647
    local idx = (h % n) + 1
    return Wordle.ANSWER_POOL[idx]
end

function Wordle.pickInfiniteWord(prevWord, seedHint)
    local n = #Wordle.ANSWER_POOL
    if n <= 1 then return Wordle.ANSWER_POOL[1] end
    local ms = (os.epoch and os.epoch("utc")) or (os.time() * 1000)
    local extra = tonumber(seedHint) or 0
    local idx = ((math.random(1, n) + ms + extra) % n) + 1
    if Wordle.ANSWER_POOL[idx] == prevWord then
        idx = (idx % n) + 1
    end
    return Wordle.ANSWER_POOL[idx]
end

function Wordle.normalizeGuess(str)
    if type(str) ~= "string" then return "" end
    return str:gsub("^%s+", ""):gsub("%s+$", ""):upper()
end

function Wordle.isValidGuess(str)
    local w = Wordle.normalizeGuess(str)
    if #w ~= 5 then return false, "Need 5 letters" end
    if not w:match("^[A-Z][A-Z][A-Z][A-Z][A-Z]$") then
        return false, "Letters A-Z only"
    end
    if Wordle.WORD_SET[w] then return true, w end
    -- Accept real 5-letter English words outside curated pool while rejecting obvious gibberish
    if not w:match("[AEIOUY]") then
        return false, "Word needs a vowel"
    end
    if not w:match("[BCDFGHJKLMNPQRSTVWXZ]") then
        return false, "Not a valid word"
    end
    if w:match("(.)%1%1") then
        return false, "Too many repeats"
    end
    return true, w
end

-- Exact 2-pass Wordle evaluation: "G" = green, "Y" = yellow, "X" = gray.
function Wordle.evaluate(guess, secret)
    local g = Wordle.normalizeGuess(guess)
    local s = Wordle.normalizeGuess(secret)
    if #g ~= 5 or #s ~= 5 then return "XXXXX" end

    local res = { "X", "X", "X", "X", "X" }
    local counts = {}

    -- Pass 1: exact matches & remaining secret character inventory
    for i = 1, 5 do
        local gc = g:sub(i, i)
        local sc = s:sub(i, i)
        if gc == sc then
            res[i] = "G"
        else
            counts[sc] = (counts[sc] or 0) + 1
        end
    end

    -- Pass 2: yellow matches without over-counting duplicates
    for i = 1, 5 do
        if res[i] ~= "G" then
            local gc = g:sub(i, i)
            local rem = counts[gc] or 0
            if rem > 0 then
                res[i] = "Y"
                counts[gc] = rem - 1
            end
        end
    end

    return table.concat(res)
end

-- Returns map { ["A"] = "G" | "Y" | "X", ... } keeping strongest clue per letter.
function Wordle.computeKeyboard(guesses)
    local rank = { X = 1, Y = 2, G = 3 }
    local keysState = {}
    if type(guesses) ~= "table" then return keysState end
    for i = 1, #guesses do
        local entry = guesses[i]
        local w = tostring(entry.word or ""):upper()
        local ev = tostring(entry.eval or ""):upper()
        for j = 1, 5 do
            local ch = w:sub(j, j)
            local st = ev:sub(j, j)
            if ch ~= "" and rank[st] then
                local prev = keysState[ch]
                if not prev or rank[st] > rank[prev] then
                    keysState[ch] = st
                end
            end
        end
    end
    return keysState
end

function Wordle.formatShareText(mode, dateLabel, roundNum, guesses, status, streak)
    local header
    if mode == "daily" then
        header = "Wordle " .. tostring(dateLabel or "Today")
    else
        header = "Wordle Inf #" .. tostring(roundNum or 1)
    end
    local score = (status == "won") and (tostring(#guesses) .. "/6") or "X/6"
    local rows = {}
    for i = 1, #guesses do
        rows[#rows + 1] = tostring(guesses[i].eval or "XXXXX")
    end
    local streakTxt = (streak and streak > 1) and (" (Streak " .. tostring(streak) .. ")") or ""
    return header .. " " .. score .. streakTxt .. ": " .. table.concat(rows, " ")
end

return Wordle

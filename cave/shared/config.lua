-- cave/shared/config.lua
-- Central configuration for CaveOS, Home Server Hub, Wired Cluster, and Cave Chess.
-- Strictly online-only multiplayer over Cave Servers. No AI. No avatars.

local config = {}

config.osName = "CaveOS"
config.appName = "Cave Chess"
config.version = "2.1.51"
config.protocolVersion = 1

config.network = {
    hubProtocol = "cave_hub",
    legacyProtocol = "cave_chess",
    legacyPebbleHubProtocol = "pebble_hub",
    legacyPebbleProtocol = "pebble_chess",
    tableProtocol = "cave_table",
    serverHostname = "cave_home_server",
    legacyPebbleHostname = "pebble_home_server",
    serverDisplayName = "Cave Home Server",
    serverAnnounceInterval = 4,

    -- Internal wired-modem cluster channel (strictly wired, never wireless)
    clusterChannel = 48210,
    clusterHeartbeatInterval = 4,
    clusterWorkerTimeout = 14,

    -- Client session & challenge timing (seconds)
    heartbeatInterval = 7,
    connectionTimeout = 25,
    challengeTimeout = 30,
    reconnectTimeout = 60,
    requestCacheSize = 64,
    maxMessageBytes = 65536,
}

config.server = {
    defaultLobbies = 3,
    minLobbies = 3,
    maxLobbies = 12,
    defaultGameId = "any",
    maxPlayersPerLobby = 16,
    allowPlayerCreatedLobbies = true,
    allowSpectators = true,
    allowDrawOffers = true,
    allowRematches = true,
    clusterEnabled = true,
    autoLoadPlugins = true,
}

config.display = {
    pieceStyle = "letters", -- "letters" (default, crisp everywhere) or "unicode"
    showCoordinates = true,
    showMoveHistory = true,
    boardOrientation = "white",
    paletteRemapping = true,
    compactMode = false,
}

config.game = {
    defaultPromotion = "Q",
    allowSpectators = true,
    allowDrawOffers = true,
    allowRematches = true,
}

config.profiles = {
    minimumUsernameLength = 3,
    maximumUsernameLength = 16,
    minimumPasswordLength = 4,
    maximumPasswordLength = 32,
    maxFailedLogins = 5,
    lockoutSeconds = 15,
    reservedNames = {
        SERVER = true,
        ADMIN = true,
        SYSTEM = true,
        HOST = true,
        LOBBY = true,
        HUB = true,
    },
}

config.admin = {
    defaultOwner = "Granite",
    dailyCoinReward = 25,
    starterCoinBalance = 100,
    maxCoinTx = 1000000,
}

config.market = {
    maxListings = 80,
    maxTitleLen = 28,
    maxDescLen = 80,
    maxPriceLen = 20,
}

config.casino = {
    defaultChips = 250,
    dailyChipRefill = 100,
    minBet = 1,
    maxBet = 100000,
}

config.appStore = {
    -- Point this to your own GitHub raw or Gist raw apps.json URL.
    defaultRegistryUrl = "https://raw.githubusercontent.com/GraniteBlock/caveos/main/apps.json",
    allowPastebin = true,
    allowGist = true,
    allowGithub = true,
    maxFileBytes = 131072,
    maxFilesPerApp = 40,
}

config.updater = {
    enabledOnBoot = true,
    manifestUrl = "https://raw.githubusercontent.com/GraniteBlock/caveos/main/version.json",
    defaultBaseUrl = "https://raw.githubusercontent.com/GraniteBlock/caveos/main",
    timeoutSec = 3,
    checkIntervalSec = 60,
}

config.music = {
    -- Paste your deployed 24/7 converter server URLs here once so every CaveOS
    -- player can paste YouTube links & search without setting anything in CFG!
    -- Example:
    --   defaultSearchApi = "https://your-music-api.example.com/search?q={q}"
    --   defaultStreamApi = "https://your-music-api.example.com/stream?id={id}"
    defaultSearchApi = "https://cavemusic.onrender.com/search?q={q}",
    defaultStreamApi = "https://cavemusic.onrender.com/stream?id={id}",
    defaultVideoApi = "https://cavemusic.onrender.com/video?id={id}&w={w}&h={h}&fps={fps}",
    -- Optional Hub keep-alive ping (only runs when defaultStreamApi or healthUrl is set).
    -- Sends a tiny GET /health every 10 min so a free cloud host (like Render) stays awake.
    healthUrl = "https://cavemusic.onrender.com/health",
    keepAliveEnabled = true,
    keepAliveIntervalSec = 600,
}

config.paths = {
    dataRoot = "/cave_data",
    settings = "/cave_data/settings.tbl",
    profile = "/cave_data/profile.tbl",
    themesDir = "/cave_data/themes",
    playersDir = "/cave_data/players",
    matchesDir = "/cave_data/matches",
    appsRegistry = "/cave_data/installed_apps.tbl",
    appToggles = "/cave_data/app_toggles.tbl",
    appsDir = "/cave_apps",
    roleFile = "/cave_data/role.tbl",
    lastHub = "/cave_data/last_hub.tbl",
    updateState = "/cave_data/update_state.tbl",
    logFile = "/cave_data/logs/latest.log",
    serverState = "/cave_data/server/state.tbl",
    serverPlayers = "/cave_data/server/players.tbl",
    serverAccounts = "/cave_data/server/accounts.tbl",
    serverMail = "/cave_data/server/mail.tbl",
    serverChat = "/cave_data/server/chat.tbl",
    serverGroups = "/cave_data/server/groups.tbl",
    serverDms = "/cave_data/server/dms.tbl",
    serverLocations = "/cave_data/server/locations.tbl",
    serverWordle = "/cave_data/server/wordle.tbl",
    serverAdmin = "/cave_data/server/admin.tbl",
    serverCoins = "/cave_data/server/coins.tbl",
    serverMarket = "/cave_data/server/market.tbl",
    gpsHost = "/cave_data/gps_host.tbl",
    musicLibrary = "/cave_data/music_library.tbl",
    musicInbox = "/cave_data/music_inbox.tbl",
    musicBox = "/cave_data/music_box.tbl",
    musicBoxLibrary = "/cave_data/music_box_library.tbl",
    tvConfig = "/cave_data/cave_tv.tbl",
    tvHistory = "/cave_data/cave_tv_history.tbl",
    chatKeys = "/cave_data/chat_keys.tbl",
    serverMusicShares = "/cave_data/server/music_shares.tbl",
    serverMusicCatalog = "/cave_data/server/music_catalog.tbl",
    serverChatKeys = "/cave_data/server/chat_keys.tbl",
    serverMatchesDir = "/cave_data/server/matches",
    serverPluginsDir = "/cave/server/games",
}

return config

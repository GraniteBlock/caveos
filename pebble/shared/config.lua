-- pebble/shared/config.lua
-- Central configuration for PebbleOS, Home Server Hub, Wired Cluster, and Pebble Chess.
-- Strictly online-only multiplayer over Pebble Servers. No AI. No avatars.

local config = {}

config.osName = "PebbleOS"
config.appName = "Pebble Chess"
config.version = "1.3.14"
config.protocolVersion = 1

config.network = {
    hubProtocol = "pebble_hub",
    legacyProtocol = "pebble_chess",
    serverHostname = "pebble_home_server",
    serverDisplayName = "Pebble Home Server",
    serverAnnounceInterval = 8,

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
    maxMessageBytes = 16384,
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

config.appStore = {
    -- Point this to your own GitHub raw or Gist raw apps.json URL.
    defaultRegistryUrl = "https://raw.githubusercontent.com/GraniteBlock/pebbleos/main/apps.json",
    allowPastebin = true,
    allowGist = true,
    allowGithub = true,
    maxFileBytes = 131072,
    maxFilesPerApp = 40,
}

config.updater = {
    enabledOnBoot = true,
    manifestUrl = "https://raw.githubusercontent.com/GraniteBlock/pebbleos/main/version.json",
    defaultBaseUrl = "https://raw.githubusercontent.com/GraniteBlock/pebbleos/main",
    timeoutSec = 3,
    checkIntervalSec = 60,
}

config.paths = {
    dataRoot = "/pebble_data",
    settings = "/pebble_data/settings.tbl",
    profile = "/pebble_data/profile.tbl",
    themesDir = "/pebble_data/themes",
    playersDir = "/pebble_data/players",
    matchesDir = "/pebble_data/matches",
    appsRegistry = "/pebble_data/installed_apps.tbl",
    appsDir = "/pebble_apps",
    roleFile = "/pebble_data/role.tbl",
    updateState = "/pebble_data/update_state.tbl",
    logFile = "/pebble_data/logs/latest.log",
    serverState = "/pebble_data/server/state.tbl",
    serverPlayers = "/pebble_data/server/players.tbl",
    serverAccounts = "/pebble_data/server/accounts.tbl",
    serverMail = "/pebble_data/server/mail.tbl",
    serverChat = "/pebble_data/server/chat.tbl",
    serverGroups = "/pebble_data/server/groups.tbl",
    serverDms = "/pebble_data/server/dms.tbl",
    serverLocations = "/pebble_data/server/locations.tbl",
    serverWordle = "/pebble_data/server/wordle.tbl",
    gpsHost = "/pebble_data/gps_host.tbl",
    serverMatchesDir = "/pebble_data/server/matches",
    serverPluginsDir = "/pebble/server/games",
}

return config

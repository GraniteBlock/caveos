-- cave/shared/wordle.lua
-- Shared Wordle dictionary, deterministic Daily seed, Infinite word picker,
-- exact 2-pass duplicate-safe letter evaluator, and keyboard state aggregator.

local Wordle = {}

Wordle.WORDS = {
    -- Minecraft, CaveOS & tech favorites (152 words)
    "ANVIL", "APPLE", "ARMOR", "ARROW", "BIOME", "BIRCH", "BLADE", "BLAZE", "BLOCK", "BOOTS",
    "BREAD", "BRICK", "CACTI", "CAMEL", "CAVES", "CHEST", "CHUNK", "CLOCK", "CLOUD", "CRAFT",
    "CREEP", "CROPS", "CURSE", "DEBUG", "DEEPS", "DELVE", "DEPOT", "DIODE", "DROPS", "ELDER",
    "EMBER", "ENDER", "EQUIP", "FARMS", "FENCE", "FLAME", "FLARE", "FLINT", "FORGE", "FROST",
    "FUNGI", "GATES", "GEARS", "GHAST", "GHOST", "GLASS", "GOLEM", "GRASS", "GRAVE", "GRIND",
    "HERBS", "HOARD", "INGOT", "ITEMS", "LATCH", "LEVER", "LIGHT", "LOBBY", "LOOTS", "MACRO",
    "MAGMA", "MELON", "MINED", "MINER", "MINES", "MODEM", "MOSSY", "MOUND", "NEXUS", "NIGHT",
    "NODES", "OASIS", "OCEAN", "PEARL", "PIPES", "PIXEL", "PLANK", "PLOTS", "POKER", "PORTS",
    "PRISM", "PROXY", "PUMPS", "QUART", "QUEST", "QUEUE", "RADAR", "RAIDS", "RAILS", "REEDS",
    "RELAY", "RELIC", "RUINS", "RUNES", "SEEDS", "SHACK", "SHARD", "SHEEP", "SHELL", "SHINY",
    "SLABS", "SLASH", "SLIME", "SLOTS", "SMELT", "SMITH", "SNARE", "SNOWY", "SOULS", "SPAWN",
    "SPEAR", "SPIRE", "SPOOL", "SPORE", "SPRIG", "SQUID", "STACK", "STATS", "STEAM", "STONE",
    "STUMP", "SUGAR", "SWAMP", "SWARM", "SWORD", "SYNTH", "TERRA", "TILES", "TIMER", "TOMBS",
    "TORCH", "TOTEM", "TOWER", "TRAPS", "TROLL", "TURBO", "TWIGS", "UNZIP", "VAULT", "VENTS",
    "VINES", "WANDS", "WARDS", "WARPS", "WHEAT", "WINCH", "WIRED", "WIRES", "WITCH", "WOOLS",
    "WORLD", "ZONES",
    -- Everyday 5-letter English words (3086 words)
    "ABBEY", "ABIDE", "ABORT", "ABOUT", "ABOVE", "ABYSS", "ACORN", "ACRES", "ACTED", "ACTOR",
    "ACUTE", "ADDED", "ADEPT", "ADMIN", "ADMIT", "ADOPT", "ADORE", "ADORN", "ADULT", "AEGIS",
    "AFFIX", "AFTER", "AGAIN", "AGENT", "AGILE", "AGING", "AGONY", "AGREE", "AHEAD", "AIRED",
    "AISLE", "ALARM", "ALBUM", "ALERT", "ALGAE", "ALIBI", "ALIEN", "ALIGN", "ALIKE", "ALIVE",
    "ALLAY", "ALLEY", "ALLOT", "ALLOW", "ALLOY", "ALOFT", "ALOHA", "ALONE", "ALONG", "ALOOF",
    "ALOUD", "ALPHA", "ALTAR", "ALTER", "AMASS", "AMAZE", "AMBER", "AMEND", "AMISS", "AMITY",
    "AMONG", "AMPLE", "AMUSE", "ANGEL", "ANGER", "ANGLE", "ANGRY", "ANKLE", "ANNEX", "ANNOY",
    "ANTIC", "APART", "APING", "APPLY", "APRON", "APTLY", "ARBOR", "ARDOR", "ARENA", "ARGUE",
    "ARISE", "AROMA", "AROSE", "ARRAY", "ARSON", "ASHEN", "ASIDE", "ASKED", "ASPEN", "ASSAY",
    "ASSET", "ATLAS", "ATOLL", "ATONE", "ATTIC", "AUDIO", "AUDIT", "AUGUR", "AUNTS", "AURAL",
    "AVERT", "AVIAN", "AVOID", "AWAIT", "AWAKE", "AWARD", "AWARE", "AWFUL", "AWOKE", "AXIAL",
    "AXIOM", "AZURE", "BACON", "BADGE", "BADLY", "BAGEL", "BAGGY", "BAKED", "BAKER", "BALER",
    "BALMY", "BANAL", "BANDS", "BANJO", "BANKS", "BARGE", "BARKS", "BARON", "BASED", "BASIC",
    "BASIL", "BASIN", "BASIS", "BATCH", "BATHE", "BATON", "BAYOU", "BEACH", "BEADS", "BEAMS",
    "BEANS", "BEARD", "BEARS", "BEAST", "BEATS", "BEECH", "BEEFS", "BEETS", "BEGAN", "BEGET",
    "BEGIN", "BEGUN", "BEING", "BELCH", "BELIE", "BELLE", "BELLS", "BELLY", "BELOW", "BELTS",
    "BENCH", "BENDY", "BERET", "BERRY", "BERTH", "BESET", "BIBLE", "BICEP", "BIDED", "BIKER",
    "BIKES", "BILLS", "BINDS", "BINGE", "BINGO", "BIPED", "BIRDS", "BIRTH", "BISON", "BITER",
    "BITES", "BITTY", "BLACK", "BLAME", "BLAND", "BLANK", "BLARE", "BLAST", "BLEAK", "BLEAT",
    "BLEED", "BLEND", "BLESS", "BLIMP", "BLIND", "BLINK", "BLISS", "BLITZ", "BLOAT", "BLOND",
    "BLOOD", "BLOOM", "BLOWN", "BLUES", "BLUFF", "BLUNT", "BLURB", "BLURT", "BLUSH", "BOARD",
    "BOAST", "BOATS", "BOGEY", "BOILS", "BOLTS", "BOMBS", "BONDS", "BONES", "BONGO", "BONUS",
    "BOOKS", "BOOST", "BOOTH", "BOOTY", "BOOZE", "BORAX", "BORED", "BORNE", "BOSSY", "BOTCH",
    "BOUGH", "BOUND", "BOWEL", "BOWLS", "BOXER", "BOXES", "BRACE", "BRAID", "BRAIN", "BRAKE",
    "BRAND", "BRASH", "BRASS", "BRAVE", "BRAWL", "BRAWN", "BRAZE", "BREAK", "BREED", "BRIAR",
    "BRIBE", "BRIDE", "BRIEF", "BRINE", "BRING", "BRINK", "BRINY", "BRISK", "BROAD", "BROIL",
    "BROKE", "BROOD", "BROOK", "BROOM", "BROTH", "BROWN", "BROWS", "BRUNT", "BRUSH", "BRUTE",
    "BUDDY", "BUDGE", "BUGGY", "BUGLE", "BUILD", "BUILT", "BULGE", "BULKY", "BULLY", "BUNCH",
    "BUNNY", "BURLY", "BURNS", "BURNT", "BURRO", "BURST", "BUSHY", "BUTTE", "BUYER", "BYLAW",
    "CABIN", "CABLE", "CACHE", "CADDY", "CADET", "CAGED", "CAGES", "CAKES", "CALLS", "CALMS",
    "CAMPS", "CANAL", "CANDY", "CANOE", "CANON", "CAPER", "CAPES", "CARAT", "CARDS", "CARED",
    "CARES", "CARGO", "CAROL", "CARRY", "CARVE", "CASED", "CASES", "CASTE", "CASTS", "CATCH",
    "CATER", "CAULK", "CAUSE", "CAVER", "CAVIL", "CEASE", "CEDAR", "CELLO", "CELLS", "CENTS",
    "CHAFE", "CHAFF", "CHAIN", "CHAIR", "CHALK", "CHAMP", "CHANT", "CHAOS", "CHARD", "CHARM",
    "CHART", "CHASE", "CHASM", "CHATS", "CHEAP", "CHEAT", "CHECK", "CHEEK", "CHEER", "CHEFS",
    "CHERT", "CHESS", "CHICK", "CHIDE", "CHIEF", "CHILD", "CHILL", "CHIME", "CHIMP", "CHINA",
    "CHIPS", "CHIRP", "CHIVE", "CHOCK", "CHOIR", "CHOMP", "CHOPS", "CHORD", "CHORE", "CHOSE",
    "CHUCK", "CHUMP", "CHURN", "CHUTE", "CIDER", "CIGAR", "CINCH", "CIRCA", "CITED", "CITES",
    "CIVET", "CIVIC", "CLACK", "CLAIM", "CLAMP", "CLAMS", "CLANG", "CLANK", "CLASH", "CLASP",
    "CLASS", "CLAWS", "CLEAN", "CLEAR", "CLEAT", "CLEFT", "CLERK", "CLICK", "CLIFF", "CLIMB",
    "CLING", "CLINK", "CLIPS", "CLOAK", "CLOGS", "CLONE", "CLOSE", "CLOTH", "CLOTS", "CLOVE",
    "CLOWN", "CLUBS", "CLUCK", "CLUED", "CLUES", "CLUMP", "CLUNG", "COACH", "COALS", "COAST",
    "COATS", "COBRA", "COCOA", "CODED", "CODER", "CODES", "COILS", "COINS", "COLDS", "COLIC",
    "COLON", "COLOR", "COMBO", "COMES", "COMET", "COMFY", "COMIC", "COMMA", "CONCH", "CONDO",
    "CONES", "CONIC", "COOKS", "COOLS", "COPSE", "CORAL", "CORDS", "CORES", "CORKS", "CORNY",
    "CORPS", "COSTS", "COUCH", "COUGH", "COULD", "COUNT", "COUPE", "COURT", "COVER", "COVES",
    "COWER", "COYLY", "CRABS", "CRACK", "CRAGS", "CRAMP", "CRANE", "CRANK", "CRASH", "CRASS",
    "CRATE", "CRAVE", "CRAWL", "CRAZE", "CRAZY", "CREAK", "CREAM", "CREDO", "CREED", "CREEK",
    "CREME", "CREPE", "CREPT", "CRESS", "CREST", "CREWS", "CRICK", "CRIED", "CRIER", "CRIES",
    "CRIME", "CRIMP", "CRISP", "CROAK", "CRONE", "CRONY", "CROOK", "CROON", "CROSS", "CROWD",
    "CROWN", "CROWS", "CRUEL", "CRUMB", "CRUMP", "CRUSH", "CRUST", "CRYPT", "CUBES", "CUBIC",
    "CUFFS", "CUMIN", "CURBS", "CURDS", "CURED", "CURES", "CURLS", "CURLY", "CURRY", "CURVE",
    "CURVY", "CUSHY", "CUTIE", "CYBER", "CYCLE", "CYNIC", "DADDY", "DAILY", "DAIRY", "DAISY",
    "DALLY", "DANCE", "DANDY", "DARES", "DARKS", "DARTS", "DATED", "DATES", "DATUM", "DAUNT",
    "DAWNS", "DEALS", "DEALT", "DEANS", "DEARS", "DEATH", "DEBIT", "DEBTS", "DEBUT", "DECAY",
    "DECKS", "DECOR", "DECOY", "DECRY", "DEEDS", "DEITY", "DELAY", "DELLS", "DELTA", "DEMON",
    "DEMUR", "DENIM", "DENSE", "DENTS", "DEPTH", "DERBY", "DESKS", "DETER", "DETOX", "DEUCE",
    "DEVIL", "DIALS", "DIARY", "DICED", "DICEY", "DIETS", "DIGIT", "DILLY", "DIMES", "DIMLY",
    "DINER", "DINGO", "DINGY", "DIRGE", "DIRTY", "DISCO", "DISCS", "DISKS", "DITCH", "DITTO",
    "DITTY", "DIVAN", "DIVER", "DIVES", "DIZZY", "DOCKS", "DODGE", "DODGY", "DOGMA", "DOING",
    "DOLLS", "DOLLY", "DOMED", "DOMES", "DONOR", "DONUT", "DOOMS", "DOORS", "DOSED", "DOSES",
    "DOUBT", "DOUGH", "DOUSE", "DOVES", "DOWDY", "DOWEL", "DOWNY", "DOWRY", "DOWSE", "DOZED",
    "DOZEN", "DOZES", "DRAFT", "DRAIN", "DRAMA", "DRANK", "DRAPE", "DRAWL", "DRAWN", "DREAD",
    "DREAM", "DREGS", "DRESS", "DRIED", "DRIER", "DRIES", "DRIFT", "DRILL", "DRINK", "DRIVE",
    "DROLL", "DRONE", "DROOL", "DROOP", "DROSS", "DROVE", "DROWN", "DRUID", "DRUMS", "DRUNK",
    "DRYER", "DRYLY", "DUCKS", "DUCTS", "DUDES", "DUELS", "DUETS", "DUMMY", "DUMPS", "DUMPY",
    "DUNCE", "DUNES", "DUNKS", "DUSKY", "DUSTY", "DUTCH", "DUVET", "DWARF", "DWELL", "DWELT",
    "DYING", "EAGER", "EARLY", "EARTH", "EASEL", "EATEN", "EATER", "EAVES", "EBONY", "ECLAT",
    "EDICT", "EDIFY", "EDITS", "EERIE", "EGRET", "EIGHT", "EJECT", "EKING", "ELATE", "ELBOW",
    "ELECT", "ELEGY", "ELFIN", "ELIDE", "ELITE", "ELOPE", "ELUDE", "EMAIL", "EMBED", "EMCEE",
    "EMITS", "EMPTY", "ENACT", "ENDED", "ENDOW", "ENEMY", "ENJOY", "ENNUI", "ENSUE", "ENTER",
    "ENTRY", "ENVOY", "EPOCH", "EPOXY", "EQUAL", "ERASE", "ERECT", "ERODE", "ERROR", "ERUPT",
    "ESSAY", "ESTER", "ETHER", "ETHIC", "ETHOS", "EVADE", "EVENS", "EVENT", "EVERY", "EVOKE",
    "EXACT", "EXALT", "EXAMS", "EXCEL", "EXERT", "EXILE", "EXIST", "EXITS", "EXPEL", "EXTOL",
    "EXTRA", "EXULT", "EYING", "FABLE", "FACED", "FACES", "FACET", "FACTS", "FADED", "FADES",
    "FAILS", "FAINT", "FAIRS", "FAIRY", "FAITH", "FAKED", "FALLS", "FALSE", "FAMED", "FANCY",
    "FANGS", "FARED", "FARES", "FATAL", "FATED", "FATES", "FATTY", "FAULT", "FAUNA", "FAVOR",
    "FAWNS", "FEARS", "FEAST", "FEEDS", "FEELS", "FEIGN", "FEINT", "FELLA", "FELON", "FEMUR",
    "FERAL", "FERNS", "FERRY", "FETAL", "FETCH", "FETID", "FETUS", "FEUDS", "FEVER", "FEWER",
    "FIBER", "FICUS", "FIELD", "FIEND", "FIERY", "FIFTH", "FIFTY", "FIGHT", "FILET", "FILLS",
    "FILLY", "FILMS", "FILMY", "FILTH", "FINAL", "FINCH", "FINDS", "FINED", "FINER", "FINES",
    "FIRED", "FIRES", "FIRMS", "FIRST", "FISHY", "FISTS", "FITLY", "FIVER", "FIVES", "FIXED",
    "FIZZY", "FJORD", "FLACK", "FLAGS", "FLAIL", "FLAIR", "FLAKE", "FLAKY", "FLANK", "FLAPS",
    "FLASH", "FLASK", "FLATS", "FLAWS", "FLEAS", "FLECK", "FLEET", "FLESH", "FLICK", "FLIER",
    "FLIES", "FLING", "FLIPS", "FLIRT", "FLITS", "FLOAT", "FLOCK", "FLOES", "FLOGS", "FLOOD",
    "FLOOR", "FLOPS", "FLORA", "FLOSS", "FLOUR", "FLOWN", "FLOWS", "FLUBS", "FLUES", "FLUFF",
    "FLUID", "FLUKE", "FLUME", "FLUNG", "FLUNK", "FLUSH", "FLUTE", "FLYER", "FOAMS", "FOAMY",
    "FOCAL", "FOCUS", "FOGGY", "FOILS", "FOLDS", "FOLIO", "FOLKS", "FOLLY", "FONTS", "FOODS",
    "FOOLS", "FORAY", "FORCE", "FORDS", "FORGO", "FORKS", "FORMS", "FORTH", "FORTS", "FORTY",
    "FORUM", "FOUND", "FOURS", "FOWLS", "FOXES", "FOYER", "FRAIL", "FRAME", "FRANK", "FRATS",
    "FRAUD", "FREAK", "FREED", "FREER", "FREES", "FRESH", "FRETS", "FRIAR", "FRIED", "FRIER",
    "FRIES", "FRILL", "FRISK", "FRITZ", "FROCK", "FROGS", "FROND", "FRONT", "FROTH", "FROWN",
    "FROZE", "FRUIT", "FUDGE", "FUELS", "FUGUE", "FULLY", "FUMES", "FUNDS", "FUNKY", "FUNNY",
    "FURRY", "FUSSY", "FUSTY", "FUZZY", "GABLE", "GAFFE", "GAILY", "GAINS", "GALES", "GAMER",
    "GAMES", "GAMMA", "GAMUT", "GANGS", "GAPED", "GAPES", "GARBS", "GASES", "GASPS", "GASSY",
    "GAUGE", "GAUNT", "GAUZE", "GAVEL", "GAWKY", "GAZED", "GAZES", "GECKO", "GEEKS", "GEEKY",
    "GEESE", "GENES", "GENIE", "GENRE", "GENTS", "GERMS", "GIANT", "GIDDY", "GIFTS", "GILDS",
    "GILLS", "GIRDS", "GIRLS", "GIRLY", "GIRTH", "GIVEN", "GIVER", "GIVES", "GIZMO", "GLADE",
    "GLAND", "GLARE", "GLAZE", "GLEAM", "GLEAN", "GLIDE", "GLINT", "GLOAT", "GLOBE", "GLOOM",
    "GLORY", "GLOSS", "GLOVE", "GLOWS", "GLUED", "GLUES", "GLUEY", "GLYPH", "GNARL", "GNASH",
    "GNATS", "GNOME", "GOADS", "GOALS", "GOATS", "GODLY", "GOERS", "GOING", "GOLFS", "GONER",
    "GONGS", "GOODS", "GOOEY", "GOOFY", "GOOSE", "GORGE", "GOUGE", "GOURD", "GOWNS", "GRABS",
    "GRACE", "GRADE", "GRAFT", "GRAIL", "GRAIN", "GRAMS", "GRAND", "GRANT", "GRAPE", "GRAPH",
    "GRASP", "GRATE", "GRAVY", "GRAYS", "GRAZE", "GREAT", "GREED", "GREEN", "GREET", "GRIEF",
    "GRILL", "GRIME", "GRIMY", "GRINS", "GRIPE", "GRIPS", "GRIST", "GRITS", "GROAN", "GROOM",
    "GROSS", "GROUP", "GROUT", "GROVE", "GROWL", "GROWN", "GROWS", "GRUBS", "GRUEL", "GRUFF",
    "GRUNT", "GUARD", "GUAVA", "GUESS", "GUEST", "GUIDE", "GUILD", "GUILE", "GUILT", "GUISE",
    "GULCH", "GULFS", "GULLS", "GULLY", "GULPS", "GUMMY", "GUPPY", "GUSTO", "GUSTS", "GUSTY",
    "GYPSY", "HABIT", "HACKS", "HAIKU", "HAILS", "HAIRS", "HAIRY", "HALES", "HALLS", "HALTS",
    "HALVE", "HANDS", "HANDY", "HANGS", "HAPPY", "HARDY", "HARMS", "HARPS", "HARPY", "HARRY",
    "HARSH", "HASTE", "HASTY", "HATCH", "HATED", "HATER", "HATES", "HAULS", "HAUNT", "HAVEN",
    "HAVOC", "HAWKS", "HAZEL", "HEADS", "HEADY", "HEALS", "HEAPS", "HEARD", "HEARS", "HEART",
    "HEATH", "HEAVE", "HEAVY", "HEDGE", "HEELS", "HEFTY", "HEIRS", "HEIST", "HELIX", "HELLO",
    "HELMS", "HELPS", "HENCE", "HERDS", "HERON", "HERTZ", "HEXED", "HIDER", "HIDES", "HIGHS",
    "HIKED", "HIKER", "HIKES", "HILLS", "HILLY", "HILTS", "HINGE", "HINTS", "HIPPO", "HIPPY",
    "HIRED", "HIRES", "HITCH", "HIVES", "HOBBY", "HOIST", "HOLDS", "HOLED", "HOLES", "HOLLY",
    "HOMER", "HOMES", "HOMEY", "HONEY", "HONOR", "HOODS", "HOOFS", "HOOKS", "HOOPS", "HOOTS",
    "HOPED", "HOPES", "HORDE", "HORNS", "HORSE", "HOSES", "HOSTS", "HOTEL", "HOUND", "HOURS",
    "HOUSE", "HOVEL", "HOVER", "HOWDY", "HOWLS", "HUBBY", "HUFFS", "HUFFY", "HUGER", "HULKS",
    "HULLS", "HUMAN", "HUMID", "HUMOR", "HUMPS", "HUMUS", "HUNCH", "HUNKS", "HUNTS", "HURLS",
    "HURRY", "HURTS", "HUSKS", "HUSKY", "HUTCH", "HYDRA", "HYENA", "HYMNS", "HYPED", "HYPER",
    "ICIER", "ICILY", "ICING", "ICONS", "IDEAL", "IDEAS", "IDIOM", "IDIOT", "IDLED", "IDLER",
    "IDLES", "IDOLS", "IDYLL", "IGLOO", "IMAGE", "IMBUE", "IMPEL", "IMPLY", "INANE", "INBOX",
    "INCUR", "INDEX", "INDIE", "INEPT", "INERT", "INFER", "INKED", "INLAY", "INLET", "INNER",
    "INPUT", "INTER", "INTRO", "IONIC", "IRATE", "IRKED", "IRONY", "ISLES", "ISLET", "ISSUE",
    "ITCHY", "IVORY", "JACKS", "JADED", "JAILS", "JAMBS", "JAUNT", "JAWED", "JAZZY", "JEANS",
    "JEEPS", "JEERS", "JELLY", "JERKS", "JERKY", "JESTS", "JETTY", "JEWEL", "JIFFY", "JINKS",
    "JIVED", "JIVES", "JOINS", "JOINT", "JOKED", "JOKER", "JOKES", "JOLLY", "JOLTS", "JOUST",
    "JOWLS", "JOYED", "JUDGE", "JUICE", "JUICY", "JUMBO", "JUMPY", "JUNCO", "JUNKS", "JUNTA",
    "JUROR", "KAPPA", "KARMA", "KAYAK", "KEBAB", "KEELS", "KEEPS", "KELPS", "KEYED", "KHAKI",
    "KICKS", "KIDDY", "KILLS", "KILNS", "KILOS", "KILTS", "KINDS", "KINGS", "KINKS", "KIOSK",
    "KITES", "KITTY", "KNACK", "KNAPS", "KNAVE", "KNEAD", "KNEEL", "KNEES", "KNELT", "KNIFE",
    "KNITS", "KNOBS", "KNOCK", "KNOLL", "KNOTS", "KNOWN", "KNOWS", "KOALA", "KRILL", "LABEL",
    "LABOR", "LACED", "LACES", "LACKS", "LADEN", "LADLE", "LAGER", "LAIRS", "LAKES", "LAMBS",
    "LAMPS", "LANCE", "LANDS", "LANES", "LANKY", "LAPEL", "LAPSE", "LARCH", "LARDS", "LARGE",
    "LARKS", "LARVA", "LASER", "LASSO", "LASTS", "LATER", "LATEX", "LATHE", "LATTE", "LAUDS",
    "LAUGH", "LAVAS", "LAWNS", "LAXLY", "LAYER", "LEACH", "LEADS", "LEAFS", "LEAFY", "LEAKS",
    "LEAKY", "LEANS", "LEAPS", "LEAPT", "LEARN", "LEASE", "LEASH", "LEAST", "LEAVE", "LEDGE",
    "LEECH", "LEERY", "LEFTS", "LEFTY", "LEGAL", "LEGGY", "LEMON", "LEMUR", "LENDS", "LEVEL",
    "LIARS", "LIBEL", "LICKS", "LIEGE", "LIFTS", "LIKED", "LIKEN", "LIKES", "LILAC", "LIMBO",
    "LIMBS", "LIMES", "LIMIT", "LINED", "LINEN", "LINER", "LINES", "LINGO", "LINKS", "LIONS",
    "LIPID", "LISPS", "LISTS", "LITHE", "LIVED", "LIVEN", "LIVER", "LIVES", "LIVID", "LLAMA",
    "LOADS", "LOAFS", "LOAMY", "LOANS", "LOATH", "LOBES", "LOCAL", "LOCKS", "LOCUS", "LODGE",
    "LOFTY", "LOGIC", "LOGOS", "LONER", "LONGS", "LOOKS", "LOOMS", "LOONS", "LOONY", "LOOPS",
    "LOOPY", "LOOSE", "LOPES", "LORDS", "LORRY", "LOSER", "LOSES", "LOTUS", "LOUSE", "LOUSY",
    "LOVED", "LOVER", "LOVES", "LOWER", "LOWLY", "LOYAL", "LUCID", "LUCKS", "LUCKY", "LULLS",
    "LUMPS", "LUMPY", "LUNAR", "LUNCH", "LUNGE", "LUNGS", "LURCH", "LURED", "LURES", "LURKS",
    "LUSTY", "LUTES", "LYING", "LYMPH", "LYRIC", "MACAW", "MACHO", "MADAM", "MADLY", "MAFIA",
    "MAGIC", "MAIDS", "MAILS", "MAIMS", "MAINS", "MAIZE", "MAJOR", "MAKER", "MALES", "MALLS",
    "MALTS", "MAMBA", "MAMBO", "MANGA", "MANGE", "MANGO", "MANGY", "MANIA", "MANIC", "MANLY",
    "MANOR", "MANSE", "MAPLE", "MARCH", "MARKS", "MARRY", "MARSH", "MARTS", "MASKS", "MASON",
    "MASTS", "MATCH", "MATED", "MATES", "MATHS", "MATTE", "MAULS", "MAUVE", "MAXIM", "MAYAN",
    "MAYBE", "MAYOR", "MAZES", "MEADS", "MEALS", "MEALY", "MEANS", "MEANT", "MEATS", "MEATY",
    "MEDAL", "MEDIA", "MEETS", "MELDS", "MELTS", "MEMES", "MEMOS", "MENDS", "MENUS", "MEOWS",
    "MERCY", "MERGE", "MERIT", "MERRY", "MESSY", "METAL", "METED", "METER", "MEZZO", "MICRO",
    "MIDDY", "MIDGE", "MIDST", "MIFFS", "MIGHT", "MILES", "MILKS", "MILKY", "MILLS", "MIMIC",
    "MINCE", "MINDS", "MINKS", "MINOR", "MINTS", "MINTY", "MINUS", "MIRTH", "MISER", "MISTS",
    "MISTY", "MITER", "MITES", "MITTS", "MIXED", "MIXER", "MIXES", "MOANS", "MOATS", "MOCHA",
    "MOCKS", "MODEL", "MODES", "MOGUL", "MOIST", "MOLAR", "MOLDS", "MOLDY", "MOLES", "MOLTS",
    "MOMMY", "MONEY", "MONKS", "MONTH", "MOODS", "MOODY", "MOONS", "MOORS", "MOOSE", "MOPED",
    "MOPES", "MORAL", "MORPH", "MOTEL", "MOTHS", "MOTIF", "MOTOR", "MOTTO", "MOULD", "MOULT",
    "MOUNT", "MOURN", "MOUSE", "MOUSY", "MOUTH", "MOVED", "MOVER", "MOVES", "MOVIE", "MOWED",
    "MOWER", "MUCUS", "MUDDY", "MUFFS", "MULES", "MULLS", "MULTI", "MUMMY", "MUMPS", "MUNCH",
    "MURAL", "MURKY", "MUSED", "MUSES", "MUSHY", "MUSIC", "MUSKY", "MUSTY", "MUTED", "MUTES",
    "MYRRH", "MYTHS", "NACHO", "NADIR", "NAILS", "NAIVE", "NAMED", "NAMES", "NANNY", "NASAL",
    "NASTY", "NATAL", "NAVAL", "NAVEL", "NEARS", "NECKS", "NEEDS", "NEEDY", "NEIGH", "NERDS",
    "NERDY", "NERVE", "NESTS", "NEVER", "NEWER", "NEWLY", "NEWTS", "NICER", "NICHE", "NICKS",
    "NIECE", "NIFTY", "NINJA", "NINNY", "NINTH", "NIPPY", "NITRO", "NOBLE", "NOBLY", "NOISE",
    "NOISY", "NOMAD", "NOOKS", "NOONS", "NOOSE", "NORMS", "NORTH", "NOSES", "NOSEY", "NOTCH",
    "NOTES", "NOUNS", "NOVEL", "NUDGE", "NUKES", "NULLS", "NUMBS", "NURSE", "NUTTY", "NYLON",
    "NYMPH", "OAKEN", "OASES", "OATEN", "OATHS", "OBESE", "OBEYS", "OCCUR", "ODDER", "ODDLY",
    "ODORS", "OFFAL", "OFFER", "OFTEN", "OGRES", "OILED", "OILER", "OLDEN", "OLDER", "OLIVE",
    "OMBRE", "OMEGA", "OMENS", "ONION", "ONSET", "OPALS", "OPENS", "OPERA", "OPINE", "OPTED",
    "OPTIC", "ORALS", "ORBIT", "ORCAS", "ORDER", "ORGAN", "OTHER", "OTTER", "OUGHT", "OUNCE",
    "OUTDO", "OUTED", "OUTER", "OUTGO", "OVALS", "OVARY", "OVATE", "OVENS", "OVERS", "OVERT",
    "OVINE", "OWING", "OWNED", "OWNER", "OXIDE", "OZONE", "PACED", "PACER", "PACES", "PACKS",
    "PACTS", "PAGAN", "PAGED", "PAGER", "PAGES", "PAILS", "PAINS", "PAINT", "PAIRS", "PALED",
    "PALER", "PALES", "PALMS", "PALSY", "PANDA", "PANEL", "PANES", "PANGS", "PANIC", "PANSY",
    "PANTS", "PAPAL", "PAPER", "PARCH", "PARED", "PARES", "PARKA", "PARKS", "PARRY", "PARSE",
    "PARTS", "PARTY", "PASTA", "PASTE", "PASTY", "PATCH", "PATIO", "PATSY", "PATTY", "PAUSE",
    "PAVED", "PAVES", "PAWNS", "PAYEE", "PAYER", "PEACE", "PEACH", "PEAKS", "PEALS", "PEARS",
    "PEATS", "PECAN", "PECKS", "PEDAL", "PEEKS", "PEELS", "PEEPS", "PEERS", "PENAL", "PENCE",
    "PENNE", "PENNY", "PEONS", "PEPPY", "PERCH", "PERIL", "PERKS", "PERKY", "PESKY", "PESOS",
    "PESTS", "PETAL", "PETIT", "PETTY", "PHASE", "PHONE", "PHONY", "PHOTO", "PIANO", "PICKS",
    "PICKY", "PIECE", "PIERS", "PIETY", "PIGGY", "PILES", "PILLS", "PILOT", "PINCH", "PINES",
    "PINGS", "PINKS", "PINTS", "PIOUS", "PIPED", "PIPER", "PITCH", "PITHY", "PIVOT", "PIXIE",
    "PIZZA", "PLACE", "PLAID", "PLAIN", "PLAIT", "PLANE", "PLANS", "PLANT", "PLASM", "PLATE",
    "PLAYS", "PLAZA", "PLEAD", "PLEAT", "PLIED", "PLIES", "PLODS", "PLONK", "PLOPS", "PLOWS",
    "PLOYS", "PLUCK", "PLUMB", "PLUME", "PLUMP", "PLUMS", "PLUNK", "PLUSH", "POACH", "POCKS",
    "POEMS", "POETS", "POINT", "POISE", "POKED", "POKES", "POLAR", "POLES", "POLKA", "POLLS",
    "POLYP", "PONDS", "POOCH", "POOLS", "POPPY", "PORCH", "PORED", "PORES", "PORKY", "POSER",
    "POSES", "POSIT", "POSSE", "POSTS", "POTTY", "POUCH", "POUND", "POURS", "POUTS", "POWER",
    "PRANK", "PRAWN", "PRAYS", "PREEN", "PREPS", "PRESS", "PREYS", "PRICE", "PRICK", "PRIDE",
    "PRIED", "PRIES", "PRIME", "PRIMP", "PRINT", "PRIOR", "PRIVY", "PRIZE", "PROBE", "PRODS",
    "PRONE", "PRONG", "PROOF", "PROPS", "PROSE", "PROUD", "PROVE", "PROWL", "PRUDE", "PRUNE",
    "PSALM", "PUDGY", "PUFFS", "PUFFY", "PULLS", "PULPS", "PULPY", "PULSE", "PUNCH", "PUNKS",
    "PUPIL", "PUPPY", "PUREE", "PURER", "PURGE", "PURLS", "PURRS", "PURSE", "PUSHY", "PUTTY",
    "PYGMY", "PYLON", "QUACK", "QUAFF", "QUAIL", "QUAKE", "QUALM", "QUARK", "QUASH", "QUASI",
    "QUEEN", "QUELL", "QUERY", "QUICK", "QUIET", "QUILT", "QUIRK", "QUITE", "QUOTA", "QUOTE",
    "RABBI", "RABID", "RACED", "RACER", "RACES", "RACKS", "RADII", "RADIO", "RAFTS", "RAGED",
    "RAGES", "RAINS", "RAINY", "RAISE", "RAKED", "RAKES", "RALLY", "RAMEN", "RAMPS", "RANCH",
    "RANGE", "RANGY", "RANKS", "RANTS", "RAPID", "RASPY", "RATED", "RATES", "RATIO", "RATTY",
    "RAVED", "RAVEN", "RAVES", "RAWLY", "RAZOR", "REACH", "REACT", "READS", "READY", "REALM",
    "REAMS", "REAPS", "REARM", "REBAR", "REBEL", "REBUS", "REBUT", "RECAP", "RECUR", "RECUT",
    "REDID", "REEFS", "REEKS", "REELS", "REFER", "REFIT", "REGAL", "REHAB", "REIGN", "REINS",
    "RELAX", "REMIX", "RENEW", "RENTS", "REPAY", "REPEL", "REPLY", "RERUN", "RESIN", "RESTS",
    "RETCH", "RETRO", "RETRY", "REUSE", "REVEL", "REVUE", "RHINO", "RHYME", "RICER", "RIDER",
    "RIDES", "RIDGE", "RIFFS", "RIFLE", "RIFTS", "RIGHT", "RIGID", "RIGOR", "RILED", "RINDS",
    "RINGS", "RINSE", "RIOTS", "RIPEN", "RIPER", "RISEN", "RISER", "RISES", "RISKS", "RISKY",
    "RITES", "RITZY", "RIVAL", "RIVER", "ROACH", "ROADS", "ROAMS", "ROARS", "ROAST", "ROBED",
    "ROBES", "ROBIN", "ROBOT", "ROCKS", "ROCKY", "RODEO", "ROGER", "ROGUE", "ROLES", "ROLLS",
    "ROMAN", "ROMPS", "ROOFS", "ROOKS", "ROOMS", "ROOMY", "ROOST", "ROOTS", "ROPED", "ROPES",
    "ROSES", "ROSIN", "ROTOR", "ROUGE", "ROUGH", "ROUND", "ROUSE", "ROUTE", "ROUTS", "ROVED",
    "ROVER", "ROWDY", "ROWED", "ROWER", "ROYAL", "RUBES", "RUDDY", "RUDER", "RUGBY", "RULED",
    "RULER", "RULES", "RUMBA", "RUMOR", "RUNGS", "RUNTS", "RUPEE", "RURAL", "RUSKS", "RUSTY",
    "SABER", "SABLE", "SACKS", "SADLY", "SAFES", "SAGGY", "SAILS", "SAINT", "SAKES", "SALAD",
    "SALON", "SALTS", "SALTY", "SALVE", "SALVO", "SAMBA", "SANDS", "SANDY", "SANER", "SAPPY",
    "SASSY", "SATIN", "SATYR", "SAUCE", "SAUCY", "SAUNA", "SAUTE", "SAVED", "SAVER", "SAVES",
    "SAVOR", "SAVVY", "SAWED", "SCALD", "SCALE", "SCALP", "SCALY", "SCAMP", "SCANS", "SCANT",
    "SCARE", "SCARF", "SCARS", "SCARY", "SCENE", "SCENT", "SCOFF", "SCOLD", "SCONE", "SCOOP",
    "SCOPE", "SCORE", "SCORN", "SCOUR", "SCOUT", "SCOWL", "SCRAM", "SCRAP", "SCREE", "SCREW",
    "SCRUB", "SCRUM", "SCUBA", "SEALS", "SEAMS", "SEARS", "SEATS", "SECTS", "SEDAN", "SEEDY",
    "SEEKS", "SEEMS", "SEEPS", "SEERS", "SEGUE", "SEIZE", "SELLS", "SENDS", "SENSE", "SEPIA",
    "SERIF", "SERUM", "SERVE", "SETUP", "SEVEN", "SEVER", "SEWED", "SEWER", "SHADE", "SHADY",
    "SHAFT", "SHAKE", "SHAKY", "SHALE", "SHALL", "SHALT", "SHAME", "SHANK", "SHAPE", "SHARE",
    "SHARK", "SHARP", "SHAVE", "SHAWL", "SHEAR", "SHEDS", "SHEEN", "SHEER", "SHEET", "SHELF",
    "SHIED", "SHIES", "SHIFT", "SHINE", "SHINS", "SHIPS", "SHIRE", "SHIRK", "SHIRT", "SHOAL",
    "SHOCK", "SHOES", "SHONE", "SHOOK", "SHOOT", "SHOPS", "SHORE", "SHORN", "SHORT", "SHOUT",
    "SHOWN", "SHOWS", "SHRED", "SHREW", "SHRUB", "SHRUG", "SHUCK", "SHUNT", "SHUSH", "SHYLY",
    "SIDED", "SIDES", "SIEGE", "SIEVE", "SIFTS", "SIGHS", "SIGHT", "SIGNS", "SILKS", "SILKY",
    "SILLS", "SILLY", "SILOS", "SILTS", "SINCE", "SINEW", "SINGE", "SINGS", "SINKS", "SIREN",
    "SITED", "SITES", "SIXES", "SIXTH", "SIXTY", "SIZED", "SIZES", "SKATE", "SKEET", "SKIER",
    "SKIES", "SKIFF", "SKILL", "SKIMP", "SKINS", "SKIPS", "SKIRT", "SKITS", "SKULK", "SKULL",
    "SKUNK", "SLAGS", "SLAMS", "SLANG", "SLANT", "SLAPS", "SLATE", "SLAVE", "SLEDS", "SLEEK",
    "SLEEP", "SLEET", "SLEPT", "SLICE", "SLICK", "SLIDE", "SLIMS", "SLIMY", "SLING", "SLINK",
    "SLIPS", "SLITS", "SLOBS", "SLOGS", "SLOOP", "SLOPE", "SLOPS", "SLOSH", "SLOTH", "SLOWS",
    "SLUGS", "SLUMP", "SLUMS", "SLUNG", "SLUNK", "SLURP", "SLURS", "SLUSH", "SLYLY", "SMACK",
    "SMALL", "SMART", "SMASH", "SMEAR", "SMELL", "SMILE", "SMIRK", "SMITE", "SMOCK", "SMOKE",
    "SMOKY", "SMOTE", "SNACK", "SNAFU", "SNAGS", "SNAIL", "SNAKE", "SNAKY", "SNAPS", "SNARL",
    "SNEAK", "SNEER", "SNIDE", "SNIFF", "SNIPE", "SNIPS", "SNOBS", "SNOOP", "SNORE", "SNORT",
    "SNOUT", "SNOWS", "SNUBS", "SNUCK", "SNUFF", "SOAKS", "SOAPS", "SOAPY", "SOARS", "SOBER",
    "SOCKS", "SODAS", "SOFAS", "SOFTY", "SOGGY", "SOILS", "SOLAR", "SOLES", "SOLID", "SOLOS",
    "SOLVE", "SONAR", "SONGS", "SONIC", "SOOTY", "SORES", "SORRY", "SORTS", "SOUND", "SOUPS",
    "SOUPY", "SOURS", "SOUTH", "SOWED", "SPACE", "SPADE", "SPANS", "SPARE", "SPARK", "SPARS",
    "SPASM", "SPATE", "SPATS", "SPEAK", "SPECK", "SPEED", "SPELL", "SPELT", "SPEND", "SPENT",
    "SPICE", "SPICY", "SPIED", "SPIEL", "SPIES", "SPIFF", "SPIKE", "SPILL", "SPILT", "SPINE",
    "SPINS", "SPINY", "SPITE", "SPITS", "SPLAT", "SPLIT", "SPOIL", "SPOKE", "SPOON", "SPORK",
    "SPORT", "SPOTS", "SPOUT", "SPRAY", "SPREE", "SPUDS", "SPUME", "SPUNK", "SPURN", "SPURS",
    "SPURT", "SQUAD", "SQUAT", "SQUIB", "STABS", "STAFF", "STAGE", "STAGS", "STAIN", "STAIR",
    "STAKE", "STALE", "STALK", "STALL", "STAMP", "STAND", "STANK", "STARE", "STARK", "STARS",
    "START", "STASH", "STATE", "STAVE", "STAYS", "STEAD", "STEAK", "STEAL", "STEED", "STEEL",
    "STEEP", "STEER", "STEMS", "STEPS", "STERN", "STEWS", "STICK", "STIFF", "STILL", "STILT",
    "STING", "STINK", "STINT", "STOCK", "STOIC", "STOKE", "STOLE", "STOMP", "STONY", "STOOD",
    "STOOL", "STOOP", "STOPS", "STORE", "STORK", "STORM", "STORY", "STOUT", "STOVE", "STOWS",
    "STRAP", "STRAW", "STRAY", "STREP", "STRIP", "STRUM", "STRUT", "STUBS", "STUCK", "STUDS",
    "STUDY", "STUFF", "STUNG", "STUNK", "STUNS", "STUNT", "STYLE", "SUAVE", "SUEDE", "SUITE",
    "SUITS", "SULKS", "SULKY", "SULLY", "SUMAC", "SUMPS", "SUNKS", "SUNNY", "SUPER", "SURER",
    "SURFS", "SURGE", "SURLY", "SUSHI", "SWABS", "SWAGS", "SWANS", "SWAPS", "SWATH", "SWATS",
    "SWAYS", "SWEAR", "SWEAT", "SWEEP", "SWEET", "SWELL", "SWEPT", "SWIFT", "SWIGS", "SWILL",
    "SWIMS", "SWINE", "SWING", "SWIPE", "SWIRL", "SWISH", "SWOON", "SWOOP", "SWORE", "SWORN",
    "SWUNG", "SYRUP", "TABBY", "TABLE", "TABOO", "TACIT", "TACKS", "TACKY", "TACOS", "TAFFY",
    "TAILS", "TAINT", "TAKEN", "TAKER", "TAKES", "TALES", "TALKS", "TALKY", "TALLY", "TALON",
    "TAMED", "TAMER", "TAMES", "TANGO", "TANGY", "TANKS", "TAPED", "TAPER", "TAPES", "TARDY",
    "TAROT", "TARPS", "TARTS", "TASKS", "TASTE", "TASTY", "TATTY", "TAUNT", "TAWNY", "TAXED",
    "TAXES", "TAXIS", "TEACH", "TEAMS", "TEARS", "TEASE", "TEDDY", "TEENS", "TEENY", "TEETH",
    "TELLS", "TEMPO", "TEMPT", "TENDS", "TENET", "TENOR", "TENSE", "TENTH", "TENTS", "TEPEE",
    "TEPID", "TERMS", "TERSE", "TESTS", "TESTY", "TEXTS", "THANK", "THAWS", "THEFT", "THEIR",
    "THEME", "THERE", "THESE", "THETA", "THICK", "THIEF", "THIGH", "THING", "THINK", "THINS",
    "THIRD", "THORN", "THOSE", "THREE", "THREW", "THROB", "THROE", "THROW", "THUDS", "THUGS",
    "THUMB", "THUMP", "THYME", "TIARA", "TIBIA", "TICKS", "TIDAL", "TIDES", "TIERS", "TIGER",
    "TIGHT", "TILDE", "TILED", "TILLS", "TILTS", "TIMED", "TIMES", "TIMID", "TINES", "TINGE",
    "TINTS", "TIPSY", "TIRED", "TIRES", "TITAN", "TITHE", "TITLE", "TOADS", "TOAST", "TODAY",
    "TODDY", "TOFFS", "TOILS", "TOKEN", "TOLLS", "TONAL", "TONED", "TONER", "TONES", "TONGS",
    "TONIC", "TOOLS", "TOOTH", "TOPAZ", "TOPIC", "TOPSY", "TORSO", "TORUS", "TOTAL", "TOTED",
    "TOTES", "TOUCH", "TOUGH", "TOURS", "TOUTS", "TOWED", "TOWEL", "TOWNS", "TOXIC", "TOXIN",
    "TOYED", "TRACE", "TRACK", "TRACT", "TRADE", "TRAIL", "TRAIN", "TRAIT", "TRAMP", "TRAMS",
    "TRASH", "TRAWL", "TREAD", "TREAT", "TREES", "TREKS", "TREND", "TRESS", "TRIAD", "TRIAL",
    "TRIBE", "TRICE", "TRICK", "TRIED", "TRIMS", "TRIOS", "TRIPE", "TRIPS", "TRITE", "TROOP",
    "TROPE", "TROTS", "TROUT", "TROVE", "TRUCE", "TRUCK", "TRUER", "TRULY", "TRUMP", "TRUNK",
    "TRUSS", "TRUST", "TRUTH", "TUBAL", "TUBAS", "TUBED", "TUBER", "TUBES", "TUCKS", "TUFTS",
    "TULIP", "TUMMY", "TUMOR", "TUNAS", "TUNED", "TUNER", "TUNES", "TUNIC", "TURFS", "TURNS",
    "TUSKS", "TUTOR", "TWANG", "TWEAK", "TWEED", "TWEET", "TWERP", "TWICE", "TWILL", "TWINE",
    "TWINS", "TWIST", "TYING", "TYPED", "TYPES", "TYPOS", "UDDER", "ULCER", "ULTRA", "UMBRA",
    "UNARM", "UNBOX", "UNCAP", "UNCLE", "UNCUT", "UNDER", "UNDID", "UNDUE", "UNFED", "UNFIT",
    "UNIFY", "UNION", "UNITE", "UNITS", "UNITY", "UNLIT", "UNMET", "UNSET", "UNTIE", "UNTIL",
    "UNWED", "UPEND", "UPPER", "UPSET", "URBAN", "URGED", "URGES", "USAGE", "USERS", "USHER",
    "USING", "USUAL", "USURP", "UTTER", "VAGUE", "VALES", "VALET", "VALID", "VALUE", "VALVE",
    "VAMPS", "VANES", "VAPID", "VAPOR", "VASES", "VASTS", "VEERS", "VEGAN", "VEILS", "VEINS",
    "VEINY", "VELDT", "VENOM", "VENUE", "VENUS", "VERBS", "VERGE", "VERSA", "VERSE", "VESTS",
    "VEXED", "VEXES", "VIALS", "VIBES", "VICAR", "VIDEO", "VIEWS", "VIGOR", "VILLA", "VINYL",
    "VIOLA", "VIPER", "VIRAL", "VIRUS", "VISIT", "VISOR", "VISTA", "VITAL", "VIVID", "VIXEN",
    "VOCAL", "VODKA", "VOGUE", "VOICE", "VOIDS", "VOLTS", "VOTED", "VOTER", "VOTES", "VOUCH",
    "VOWED", "VOWEL", "WACKY", "WADED", "WADER", "WADES", "WAFER", "WAFTS", "WAGED", "WAGER",
    "WAGES", "WAGON", "WAIFS", "WAILS", "WAIST", "WAITS", "WAIVE", "WAKED", "WAKEN", "WAKES",
    "WALKS", "WALLS", "WALTZ", "WANED", "WANES", "WANTS", "WARMS", "WARNS", "WARTS", "WARTY",
    "WASHY", "WASPS", "WASTE", "WATCH", "WATER", "WATTS", "WAVED", "WAVER", "WAVES", "WAXED",
    "WAXES", "WEARY", "WEAVE", "WEDGE", "WEEDS", "WEEDY", "WEEKS", "WEEPS", "WEIGH", "WEIRD",
    "WELDS", "WELLS", "WELSH", "WELTS", "WHACK", "WHALE", "WHARF", "WHEEL", "WHELP", "WHERE",
    "WHICH", "WHIFF", "WHILE", "WHIMS", "WHINE", "WHINY", "WHIPS", "WHIRL", "WHIRR", "WHISK",
    "WHITE", "WHITS", "WHOLE", "WHOOP", "WHOSE", "WICKS", "WIDEN", "WIDER", "WIDOW", "WIDTH",
    "WIELD", "WIGHT", "WILDS", "WILES", "WILLS", "WILTS", "WIMPS", "WIMPY", "WINCE", "WINDS",
    "WINDY", "WINES", "WINGS", "WINKS", "WIPED", "WIPER", "WIPES", "WIRER", "WISER", "WISPS",
    "WISPY", "WITTY", "WOKEN", "WOLFS", "WOMAN", "WOMBS", "WOMEN", "WOODS", "WOODY", "WOOED",
    "WOOFS", "WOOZY", "WORDS", "WORDY", "WORKS", "WORMS", "WORMY", "WORRY", "WORSE", "WORST",
    "WORTH", "WOULD", "WOUND", "WOVEN", "WRAPS", "WRATH", "WRECK", "WRENS", "WRING", "WRIST",
    "WRITE", "WRITS", "WRONG", "WROTE", "WRYLY", "YACHT", "YARDS", "YARNS", "YAWNS", "YEARN",
    "YEARS", "YEAST", "YELLS", "YELPS", "YIELD", "YODEL", "YOKED", "YOKES", "YOLKS", "YOUNG",
    "YOURS", "YOUTH", "YOWLS", "YUMMY", "ZEALS", "ZEBRA", "ZEROS", "ZESTY", "ZILCH", "ZINCS",
    "ZINGS", "ZINGY", "ZIPPY", "ZONAL", "ZONED", "ZOOMS",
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
    return false, "Not in word list"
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

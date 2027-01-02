# CaveOS 2.1.53, Home Server & Online Suite (CC:Tweaked)

A complete, modular **CC:Tweaked Lua** suite for Minecraft:

- **CaveOS 2.1.53**  --  smartphone-style OS for **26x20 Advanced Pocket Computers** with **true end-to-end encrypted CaveChat DMs and Groups (X25519 + HMAC-SHA256, device-only keys, zero Hub decryption key, clean badge-free chat headers; Hub & Admin Chats view shows thread/sender names with masked ciphertext only)**, **zero-flicker double-buffered rendering**, **CaveCorp pixel boot logo**, **tappable app folders** (`Msgs`, `Games`, `Tables`, `Social`, `Tools`, `System`), standalone **UNO** (**2x3 color-coded cards** vs 1-3 bots), **CaveMusic** (DFPWM & YouTube link streaming via `https://cavemusic.onrender.com`, progressive instant-start `/prepare` + 32KB/64KB `/chunk` streaming with sliding half-song / quarter-refill buffer and `/stream` fallback, continuous hardware-full speaker top-up with stall watchdog, start-of-chunk pause/resume, empty-stream error reporting, Hub `/health` keep-alive ping, one-tap `[BT]` -> `[Connect]` Speaker Box pairing, working DM / Everyone / P2P song & playlist sharing **in Chats & Inbox**), **CaveTV (User Role 6)** dedicated **big-screen Smart TV** with exclusive **YouTube App** (wall-clock A/V synced 2x3 teletext video + FIFO-queued DFPWM multi-speaker audio on 7x4 / 8x5 monitors, progressive `/video/prepare` + `/video/chunk` streaming, YouTube Search with **+Both (Video + Audio)** / `+Vid` / `+Aud` Media Vault saving, Media Vault video playback, and built-in Demo TV Reel), **Media Vaults (Admin Role 6)** compact standalone **Audio (.cdf) + Video (.cvf) + YouTube Search** storage row (daisy-chainable with Wired Modems + Cable!), **CaveCorp Setup Password** gating Admin installs (Media Vault/Hub/Worker/GPS/Storage), **automatic OTA `.bak` disk-space cleanup & in-place fallback**, **`1-6` quick-launch**, mouse-wheel paging, smart bottom dock, exact status bar, **live message & broadcast pop-up notifications**, **scrollable Messages**, **smart GPS tracking**, **password-protected accounts**, **automatic OTA updates**, and unified **CaveCorp** styling.
- **CaveCorp Owner Setup Password (`install.lua` `[A]` Admin Roles 6-0)**  --  regular player roles (`1-6`) sit on the main installer screen, while **Media Vault, Hub, Worker, GPS Tower, and Storage** sit inside the `[A] Admin / CaveCorp` category and require the **Setup Password** set on the Hub (**Tab `5:Exp` -> `[I] SetupPw`**).
- **CaveTV + YouTube (User Role 6)**  --  dedicated Smart TV OS for **large 16:9 Advanced Monitors** (`7x4` or `8x5` @ `0.5` scale recommended) + multi-speaker audio. Hosts the **exclusive YouTube app** (only installed on CaveTV computers!) supporting 2x3 teletext `.cvf` (CVF1) video playback with custom per-frame 16-color palettes, wall-clock A/V synced interleaved DFPWM audio, built-in YouTube Search, Media Vault video saving/playback, and an instant offline **Demo TV Reel**.
- **CaveMusic (`Social -> Music`) & Bluetooth Speaker Box (User Role 5)**  --  built-in **DFPWM audio streamer** with Play/Pause/Stop/Skip, live Queue management, Volume (`0%-300%`), Loop (`OFF / QUE / SNG`), Shuffle, persistent **Saved Songs & Playlists** (`/cave_data/music_library.tbl`), **Bluetooth Speaker Box** pairing (attach Speaker + Ender Modem, run Role 5, auto-connect within 10 blocks via GPS or 4-digit PIN, full remote control!), **whole-mall multi-speaker wiring** (1 computer/CaveMusic Box + 1 Wired Modem right-clicked red + Networking Cable spanning any number of Speakers each with a Wired Modem right-clicked red -- no extra computers needed, hot-plugs automatically), and **Song & Playlist Sharing right inside Messages Chats** (tap any `[Music]` bubble to save/import in one tap!).
- **Media Vault Storage Row (Admin Role 6)**  --  compact standalone script (`cave/server/music_vault.lua`, ~60 KB zero-dependency footprint, compact index serialization, automatic orphan sweep, skips full OTA) storing **Audio (`.cdf` defaulting to 12 kHz, cycle 12k/16k/24k/48kHz via `[R]`)** AND **Video (`.cvf` CaveVideo with `[V]` Compact 72x26@5fps / Balanced 100x36@10fps / HD 143x52@10fps presets)**, plus built-in **`[Y]` YouTube Search**. Setting `[R]` audio or `[V]` video quality on any Vault syncs automatically across the entire chained row (including newly booted Vaults & CaveTV saves). Chain multiple Vault computers side-by-side with **Wired Modems + Networking Cable** (optional Ender Modem) to pool all audio, video & free space into one row: `[S]`/`[Y]` saves route automatically to the Vault with the most free space, CaveTVs & CaveMusicBoxes play directly across the row, and `[D]` Delete / `[F]` Refresh work across the entire row.
- **Verified Shopkeeps + Create Stock Keepers, Trains & PNC Drones (Role 4 + `Shops` App)**  --  **`Shops`** only appears and functions for **Owner-verified Shopkeeps** (managed from the Owner phone's **Admin -> `[K] Shopkeeps`**). Role 4 computers can run as **Storefront (`main`)**, **Wireless Create Stock Keeper Warehouse (`stock_keeper`)**, **Wireless Create Train Post Office / Station (`train_station`)**, or **Wireless PneumaticCraft Drone Bay (`drone_bay`)** over protocol `"cave_stock"`, backed by a **7-page in-game `[H]` Wiring Guide**, auto-GPS or custom `X/Y/Z` drone delivery, one-button **`[BUY]`**, and 35s timeout auto-refunds!
- **Wired Hub Backup Storage Vault (Role 0)**  --  wire a second dedicated computer directly to the Home Server Hub using **Wired Modems + Networking Cable** (channel `48210`). Mirrors every `/cave_data/server/` write atomically into `/cave_storage/` in real time and **automatically restores corrupted or missing Hub databases on boot** (plus manual `[B] Sync` / `[R] Restore` on the Hub Console).
- **CaveDesktop OS (Role 3)**  --  full-size desktop OS for **51x19 Advanced Computers** and attached **Advanced Touchscreen Monitors** (`[MON]`/`[PC]` toggle, `M` key, + `[SC:x]` scale cycle), featuring desktop icon tiles, **folder windows**, a bottom **Taskbar & Start Menu** (with **Check Updates**), **live message/broadcast toast banners**, **background GPS presence & role sync**, automatic OTA updates on boot, and a gold-trimmed **CaveCorp Hub** sidebar widget.
- **CaveTable Multi-Monitor Tabletop Mode (Role 5 + `Tables` Phone App)**  --  place one Advanced Computer in the center and attach **Advanced Monitors in any direction** (`left`, `right`, `top`, `bottom`, `front`, `back`, or wired network monitors). Every monitor is **100% touchscreen-only** (`monitor_touch`, no keyboard/physical buttons), **enforces a strict 1-to-1 exclusive wallet lock per monitor** (unique rotating 4-digit codes, zero wallet hijacking), **renders independently per screen** for smooth multi-machine performance, **scales cleanly** (`[SC]`: `auto / 0.5 / 1.0 / 1.5 / 2.0`), and runs **22 tabletop & casino games**: a **smooth circular European Roulette (0-36) wheel** rendered with 2x3 teletext pixels (mahogany bowl, gold studs, orbiting ball trail, live spin history & highlighted bets), **Go Fish**, **Connect 4**, **Shut the Box**, **Memory Match**, **Mancala**, **Pig Dice 100**, **Liar's Dice**, **Craps 2d6**, **Chuck-a-Luck 3d6**, **Farkle 6d6**, **Yacht 5d6**, **3-Card Poker**, **Table UNO**, **Table Poker**, **Shared 21 Shoe**, **Solo Blackjack**, framed **Slots**, **Dice Hi-Lo** (with die pips), **Coin Flip**, **Hub Online Poker**, and a **Live Marquee**.
- **Phone-to-Table Private Hands & Wallet Link (`Tables`)**  --  connect your CaveOS Pocket Computer to any nearby monitor table via 4-digit table code or beacon scan to link your **CaveCoins (`C$`)** wallet securely AND receive **private cards & secret dice cups** on your phone for **Table UNO** (**2x3 color-coded mini-cards**, 8 per row x 2 rows = **16 cards visible at once** with preview bar & touch hitboxes), **Table Poker** (framed hole cards), **Liar's Dice**, and **Go Fish** while the monitor displays the shared tabletop.
- **Featured App Store Apps**  --  install or remove **Market & Jobs** (`WTB / WTS / SVC / JOB` zero-trust listings with direct DM links), **CaveTable** (Coin Flip, 1d8 Dice Hi-Lo, weighted 27-stop Slots, plus mobile **Dice & Family** arcade with Craps, Chuck-a-Luck, Farkle, Mini-Yacht, Shut the Box, and Pig Dice 100), **Blackjack** (classic 21 with custom bets & 3:2 payout), and **Pixel Sketchpad** (12x8 16-color drawing app that sends live doodles into Messages).
- **CaveCorp Admin Console & Owner Phone**  --  full **5-tab Hub Admin Console** (`1:Lob | 2:Ply | 3:Chat | 4:GPS | 5:Exp`) with **Owner** (default `Granite`, editable), selected **Admins**, and verified **Shopkeeps** managed directly from the **Owner phone** (`[A] Admins`, `[K] Shopkeeps`), **full chat message inspector** (Everyone, Groups, and DMs), player moderation (**kick/mute/ban/delete account/password reset**), maintenance mode, server-wide broadcasts, and a remote **Admin** app visible **only** on Owner and Admin phones.
- **Password-Locked Experimental Mode**  --  currently gates **CaveCoins** (wallet, transfers, daily check-in, leaderboard, ledger, plus real-coin Casino/Blackjack/Poker/Roulette/Craps/Chuck/Shop bets when unlocked; Practice Chips automatically when locked/offline) behind a salted Hub password.
- **New Games Suite**  --  featuring **Go Fish**, **Connect 4**, **Mancala**, **Shut the Box**, **Memory Match**, **Pig Dice 100**, **Liar's Dice**, **Craps**, **Chuck-a-Luck**, **Farkle**, **Yacht**, **Table UNO**, multiplayer **Texas Hold'em Poker**, single-player **Klondike Solitaire**, multiplayer **Battleship**, classic **Checkers**, **Daily & Infinite Wordle**, **Chess**, **Tic-Tac-Toe**, and **Minesweeper**.
- **Unified Messages (WhatsApp-style)**  --  combines **Everyone** (shared group chat), **custom Group Chats** (create, add members, leave), and persistent offline **1-on-1 DMs** with left/right chat bubbles.
- **Always-On GPS Radar & 4-Tower Host Setup**  --  continuous background location tracking on every phone, top-down zoomable radar & distance list, **[G] GPS** operator view on the Hub, and **Role 4** auto-booting GPS Tower Hosts.
- **Cave Home Server Hub**  --  **single** dedicated **Advanced Computer with an Ender Modem** (enforces only one Hub on the Rednet network) running **3 default universal lobbies** (`Lobby 1`, `Lobby 2`, `Lobby 3`, expandable up to 12 with **L**) where **Chess, Connect 4, Tic-Tac-Toe, and future plugins** can all be played in any lobby.
- **Optional Wired Worker Cluster**  --  wire extra computers together with **Wired Modems + Network Cables** to offload lobbies with automatic failover back to the Hub.

---

## 1. Easy Installation (Pick Either Method)

### Option A  --  One-command HTTP install (easiest)
1. Upload the extracted bundle contents to a GitHub repository (or Gist host).
2. On any Minecraft computer or pocket computer, run:
   ```
   wget run https://raw.githubusercontent.com/GraniteBlock/caveos/main/install.lua
   ```
3. Enter your raw base URL when prompted (or paste it into `DEFAULT_BASE_URL` inside `install.lua`).
4. Pick the computer's role:
   - `1`  --  **CaveOS (Pocket Player)**
   - `2`  --  **CaveTable (Multi-Monitor Touchscreen)**
   - `3`  --  **CaveDesktop OS (PC & Touchscreen Monitor)**
   - `4`  --  **Shop & Logistics (Create Stock Keepers, Trains, PNC Drones)**
   - `5`  --  **CaveMusic Box (BT Speaker)**
   - `6`  --  **CaveTV + YouTube (Big Screen Monitors)**
   - `A -> 6`  --  **Media Vault (Audio + Video + YT Search row)**
   - `A -> 7`  --  **Home Server Hub (Ender Modem, only 1)**
   - `A -> 8`  --  **Wired Worker Node**
   - `A -> 9`  --  **GPS Tower Host (need 4)**
   - `A -> 0`  --  **Hub Backup Storage Vault (Wired Modem -> Hub)**
5. Press **Y** to reboot. Every role installs `/startup.lua` so it **loads automatically on every startup or chunk reload**.

### Option B  --  Offline floppy disk install
1. Put a Floppy Disk in a Disk Drive next to your computer and extract this ZIP into the disk folder.
2. Run:
   ```
   /disk/install.lua
   ```
3. No HTTP API required!

### Automatic updates (sell a phone once, update everyone automatically)
Once phones and the Hub are on **v1.1.0+**, every CaveOS launch silently checks `version.json` on GitHub, downloads **only changed or missing files**, verifies checksums, writes atomically with `.bak` backups, keeps `/cave_data/` untouched, and reboots automatically. If a phone is offline, it skips quietly without stalling.

- **Manual check on Pocket**: **Settings -> Check Updates** or **Apps -> Server Status -> [U] Update OS**.
- **Manual check on Hub**: press **U** on the Home Server console.
- **Pushing a release**: upload the updated Lua files plus the new `version.json` to GitHub  --  no player needs to re-run `install.lua` again.

### Safe Boot Recovery
When any computer boots, a brief **1.2 second** screen shows `Press Esc for CraftOS shell`. Press **Esc** to exit safely to CraftOS shell anytime.

---

## 2. Setting Up the Home Server Hub

1. Place an **Advanced Computer** in your base (chunk-load it if players play far away).
2. Attach an **Ender Modem** to any side (preferably `back` or `top`).
3. Optional: attach an **Advanced Monitor** to mirror the live server dashboard.
4. Run `install.lua` -> choose `7. Home Server Hub`.
5. Reboot. The Hub automatically:
   - Calls `rednet.host("cave_hub", "cave_home_server")` and broadcasts announcements every 8s.
   - Opens **3 universal lobbies** by default (`Lobby 1`, `Lobby 2`, `Lobby 3`; press **L** or click **New Lobby** in-game for up to 12). Any game can run in any lobby.
   - Tracks sessions, heartbeats (7s / 25s timeout), challenges (30s expiry), and reconnects (60s window).
   - Enforces read-only spectator permissions and saves stats & match archives atomically with `.bak` backups.

**Operator keys on Hub:** `L` Add Lobby | `G` Toggle GPS View | `U` Check Updates | `R` Refresh | `Q` Stop Server.

### Setting Up 4 GPS Tower Hosts (Optional for GPS Radar)
Build 4 chunk-loaded computers with **Ender Modems** in the same dimension, spread in 3D so all 4 are **not** on the same flat height:
- Tower 1: `(0, 120, 0)`
- Tower 2: `(10, 120, 0)`
- Tower 3: `(5, 120, 9)`
- Tower 4: `(5, 130, 3)` *(raised higher!)*

On each tower, run `install.lua` -> choose `9. GPS Tower Host`, enter its exact `X / Y / Z`, and reboot.

---

## 3. Optional: Wiring Multiple Server Computers Together

Want a multi-computer server rack?
1. Attach a **Wired Modem** to the Hub computer and connect **Network Cables** to extra Advanced Computers (each with its own **Wired Modem** -- right-click every modem so its ring turns **red**).
2. On each extra computer, run `install.lua` -> choose `8. Wired Worker Node`.
3. Reboot. Workers communicate solely over the **private wired channel (`48210`)**, never colliding with the Ender Modem.
4. The Hub auto-discovers workers, balances lobbies across them, and **automatically fails over back to the Hub** if a worker loses power or gets broken.

*(No wired computers? Everything still runs seamlessly on the single Hub computer.)*

---

## 4. Setting Up Advanced Pocket Computers (Players)

1. Craft an **Advanced Pocket Computer** with an **Ender Modem** (wireless crafting).
2. Run `install.lua` -> choose `1. CaveOS (Pocket Player)`.
3. Reboot. On first launch, choose a username (3-16 chars: letters, numbers, underscores).
4. Tap icons on the home screen (or dock) to open **Messages** (Everyone, Groups, DMs), **GPS**, **Chess**, **Connect 4**, **Tic-Tac-Toe**, **People**, **Store**, **Hub**, **Themes**, **Files**, and **Settings**.
5. Inside any lobby, press **Q** / **Esc** or tap **[Q]Leave** on the bottom bar to leave cleanly anytime.

> **Online-only:** If an Ender Modem is missing or the Home Server is offline, Cave Chess shows a clear notice with **[R] Retry** -- there is no local pass-and-play mode.

### Player Controls (Touch & Keyboard Fallback)
- **Board**: Tap a piece to see legal moves (`.` empty, `x` capture), tap destination to move.
- **Keyboard**: `WASD` / `Arrows` move cursor | `Enter` select | `Esc` cancel.
- **Match actions**: `H` Move history | `O` Flip board | `U` Toggle **Letters / Unicode** pieces | `R` Resign (confirm) | `D` Offer draw (confirm) | `Y`/`N` Accept/decline draw or challenge | `Q` Leave.
- **Promotion**: Choose `Q`, `R`, `B`, or `N` (`Esc` cancels safely without spending your turn).

---

## 5. Adding Apps to CaveOS (GitHub / Gist / Pastebin)

1. Edit `apps.json` (included in this bundle) and host it on GitHub or a Gist.
2. In CaveOS, open **Get Apps -> Set Registry URL** and paste the raw `apps.json` URL.
3. Players can then browse, confirm, install, update, and remove apps right from their Pocket Computer.
4. You can also install a single script directly via **Get Apps -> Install URL/Code** using:
   - a Pastebin code (e.g. `AbCd1234`)
   - `github:user/repo/branch/path.lua`
   - `gist:user/gist_id/raw/file.lua`
   - any raw `https://` URL

> Note: CC:Tweaked requires `http.enabled = true` in your server config for GitHub/Gist/Pastebin downloads.

---

## 6. Expanding the Home Server with New Games

1. Copy `/cave/server/games/_template.lua` to e.g. `/cave/server/games/connect4.lua`.
2. Implement `createRoom`, `onAction`, `getPublicSnapshot`, and `getLobbySummary`.
3. Restart the Home Server Hub (and any wired Workers). The plugin registry **auto-loads it** -- no Hub or cluster edits needed!

---

## 7. Running the Test Suite (Including Perft)

In the CC:Tweaked shell (or standalone Lua 5.2+):
```
cave/tests/test_runner.lua
```
Runs:
- Chess rules, Fool's Mate, stalemate, castling, rook-capture rights, en passant & pins, promotion, insufficient material, 50-move rule, threefold repetition, SAN, draw agreement, resignation.
- **Perft node counts**: Startpos (d1=20, d2=400, d3=8902), Kiwipete (d1=48, d2=2039), Position 3 (d1=14, d2=191), Position 4 (d1=6, d2=264).
- Multi-lobby (3+ concurrent), sessions, spoofing guard, bounded `requestID` dedup, challenges, spectator read-only guard, and wired cluster failover.
- App Store URL normalization & path-traversal security checks.

---

## 8. Notes & CC:Tweaked Limitations

- **Piece font**: Default CC:Tweaked font does **not** include Unicode chess glyphs (``). Cave Chess defaults to crisp **high-contrast letters** (`K Q R B N P`) and lets you toggle Unicode anytime in Settings or with `U`.
- **Security model**: Usernames are protected by salted iterative hashes stored on the Hub (`/cave_data/server/accounts.tbl`), and only the derived token is sent over Rednet (login stays saved on each device until CaveOS is reinstalled). Rednet sender IDs bind sessions, and received messages are strictly validated (never passed to `load()`). Only one Home Server Hub is allowed on the Rednet network.
- **Palette remapping**: *Classic*, *Ocean*, and *Forest* use `setPaletteColor` for richer colors and automatically restore original CraftOS colors when closing CaveOS. You can disable palette remapping inside **Settings -> Palette**.

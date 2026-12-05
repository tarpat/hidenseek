# Hide n Seek

A real-world, location-based hide-and-seek game for iPhone, in the style of Manhunt and Scram. Friends join a game with a code, hiders hide inside a play area drawn on a map, and seekers hunt them on foot using periodic location pings. When a seeker tags a hider in person, the hider joins the seekers.

It's built for a group of friends (designed for about 20 players at once) and runs entirely on free services: a small TypeScript server on Render's free tier and a native SwiftUI app that is sideloaded, not distributed through the App Store.

For the full requirements and the reasoning behind the design, see [SPEC.md](SPEC.md).

## Contents

- [How a game works](#how-a-game-works)
- [Features](#features)
- [Power-ups](#power-ups)
- [Tech stack](#tech-stack)
- [Architecture](#architecture)
- [Getting started](#getting-started)
- [Configuration](#configuration)
- [Testing](#testing)
- [Project structure](#project-structure)
- [Privacy](#privacy)
- [Limitations](#limitations)
- [Not built yet](#not-built-yet)

## How a game works

1. **Create or join.** One player creates a game and gets a 6-character code (or an invite link like `hidenseek://join/ABC123`). Everyone else joins with it. There's no sign-in. Your name, color and photo live on your phone.
2. **Set up.** The leader assigns roles (by hand or randomly), drops a pin and sets the radius of the play area, and adjusts the rules. The leader can change nearly all of these during the game too.
3. **Head start.** When the game starts, hiders get a head start (5 minutes by default) to hide. Seekers wait.
4. **Hunt.** The first ping fires when the head start ends, and then one fires every 5 minutes. At every ping, **everyone sees everyone's location** as of that moment. Between pings, teammates' locations are live by default. The leader can also let hiders track seekers live. The hunt lasts 30 minutes by default.
5. **Tag.** A seeker who catches a hider in person taps **Tag** in the app, and the hider becomes a seeker. Hiders can also mark themselves tagged.
6. **Stay inside.** A player who leaves the play area triggers an alert to everyone with their location. Hiders then have 60 seconds to get back or they become seekers. Seekers who leave just get a warning. A hider who stops sharing their location for 2 minutes also becomes a seeker. If the leader turns on the **shrinking zone**, the play area gets smaller in steps during the hunt. The next, smaller zone shows on the map as a dashed red circle, with a countdown to the shrink.
7. **Win.** Seekers win if every hider is tagged before time runs out. Hiders win if at least one is still free when the clock ends.
8. **Results.** The end screen shows everyone's route on one map, plus stats, awards and a speed chart.

The timings above are defaults. Head start, hunt length, ping interval, grace period and the offline limit are all configurable.

## Features

**Game**
- Join codes, share links, and automatic rejoin if the app crashes or loses signal
- Manual or random role assignment, plus a leader who can instead act as a referee who sees everyone
- Circular play area with live out-of-bounds handling that tolerates GPS noise
- Optional shrinking zone (off by default). The leader sets when the first shrink happens (10 minutes into the hunt by default), how often it repeats (every 5 minutes), how much of the radius each shrink removes (25%), and the smallest the zone can get (50 m). Everyone sees the next zone and a countdown in advance, and the results map shows the final zone.
- Optional power-ups (off by default), set up on their own **Game rules → Power-ups** page. The leader picks which power-ups are allowed and how players get charges. See [Power-ups](#power-ups).
- Server-enforced visibility based on player roles and the leader's settings between pings
- Pause and resume, a manual "ping now", leader role changes, and removing players
- Late joining (leader setting), and automatic leader hand-over if the leader disconnects
- A Live Activity counts down the head start, the next scheduled ping, and the time left after the last ping. The Lock Screen and expanded Dynamic Island show your role and how many hiders are left. During the countdown to the next ping, they also show how many scheduled pings remain. On iOS 27 and later, the compact Dynamic Island can show just the phase icon when space is limited.

**Tracking and results**
- Live speed and distance for yourself, and teammates' speed (leader setting)
- Each phone records its full route and saves and uploads new points in batches about every 30 seconds during play. The app resends missing points after reconnecting and uploads remaining points when the game ends.
- Results screen with every player's route overlaid on a map (the selected player's route is colored by speed), stats (distance, top speed, average moving speed, moving versus still time, time survived, tags), awards, and a speed-over-time chart
- Imperial or metric units

**Chat**
- Three channels: Everyone, Seekers only, and Hiders only. A tagged hider loses access to the hiders' channel.
- Text, photos, videos and GIFs (GIFs come from GIPHY)
- Photos and videos are sent **losslessly**, with no resizing or recompression. The only change is that location metadata is stripped without re-encoding, so a photo can't give away a hiding spot.
- At the end of a game the app offers to save everyone's photos and videos (not GIFs) to your Photos library, or you can turn on automatic saving

**Privacy and resilience**
- Profile and past games are stored only on the phone
- Chat and media are stored only on the phones. The server just relays them briefly.
- If the free server restarts mid-game, the phones hand back an encrypted snapshot and the game resumes

## Power-ups

When the leader turns power-ups on, each use costs one charge, and a player has to wait 1 minute between uses. Power-ups unlock when the head start ends. The server checks every use and applies its effect, so a modified app can't fake one.

| Power-up | Team | Effect | Who's told |
|---|---|---|---|
| Decoy | Hiders | At the next ping seekers see, you appear 50–120 m from your real spot | Hiders |
| Ghost | Hiders | You're left out of the next ping seekers see. Once per game. | Hiders |
| Radar | Hiders | See every seeker's live location for 30 seconds | Hiders |
| Zone delay | Hiders | Push the next zone shrink back 2 minutes (needs the shrinking zone) | Everyone |
| Pulse | Seekers | A ping right now that only seekers see | Seekers |
| Proximity sense | Seekers | Find out whether any hider is within 150 m | Seekers |
| Freeze | Seekers | Every hider's live location shows to seekers for 60 seconds | Everyone |

Players get charges in one of three ways, chosen by the leader:

- **Starting charges:** everyone starts with the same number (1–10, 2 by default).
- **Earned:** seekers get a charge for each tag, and hiders get one for every scheduled ping they survive.
- **Map pickups:** power-up spots appear inside the play area during the hunt (2–6 at a time, depending on the number of players, with a new one every 2 minutes). Walking within 20 m of a spot claims it. Spots the shrinking zone closes over disappear.

## Tech stack

| Part | Technology |
|---|---|
| App | Swift, SwiftUI, MapKit, Swift Charts, Core Location, ActivityKit and WidgetKit (iOS 17+) |
| Server | Node.js 22, TypeScript, [`ws`](https://github.com/websockets/ws) (no framework, no database) |
| Realtime | WebSockets for game state, HTTP for media upload/download |
| Hosting | [Render](https://render.com) free web service |
| GIFs | [GIPHY](https://developers.giphy.com) API, called through the server so the key never ships in the app |
| Project generation | [XcodeGen](https://github.com/yonaskolb/XcodeGen) builds the Xcode project from `ios/project.yml` |

## Architecture

```
┌──────────────── iPhone (SwiftUI) ────────────────┐
│ Profile, chat, media, routes, past games: local  │
│ CoreLocation (background) · MapKit · Swift Charts│
└───────────────┬──────────────────────────────────┘
                │ wss:// (JSON)        https:// (media, GIFs)
┌───────────────▼────── Render (free) ─────────────┐
│ Node + TypeScript, one process, all in memory    │
│  • rules engine: roles, pings, geofence, tags    │
│  • per-player visibility filter (anti-cheat)     │
│  • transient chat/media relay                    │
│  • route stats and results                       │
│  • encrypted snapshots, sent to every phone      │
└──────────────────────────────────────────────────┘
```

Key ideas:

- **The server is the referee.** Clients send their location and commands. The server validates everything, advances the game clock, and sends each player only the view they're allowed to see.
- **There is no database.** Each active game lives in memory and is deleted shortly after it ends.
- **The phones are the backup.** Whenever the game state changes, the server sends every phone an AES-GCM encrypted snapshot that only the server can read. If the server restarts, the phones reconnect and hand the newest snapshot back (the leader's wins), and the game resumes. Each phone also keeps its own full route and re-uploads it after a restart.
- **The rules engine is pure.** `server/src/engine.ts` has no sockets or timers, so it's tested with a fake clock.

## Getting started

### Prerequisites

- A Mac with Xcode 27 or later and [Homebrew](https://brew.sh). The Live Activity extension uses an API from the iOS 27 SDK. See [Apple's Xcode system requirements](https://developer.apple.com/xcode/system-requirements/).
- Node.js 20 or newer
- An iPhone running iOS 17 or later
- A free Apple ID. A paid Apple Developer account is **not** required.

### 1. Run the server locally

```bash
cd server
npm install
npm run dev        # listens on http://localhost:8080
```

Check it with `curl localhost:8080/health`, which returns `{"ok":true,...}`.

### 2. Build and run the app

```bash
brew install xcodegen
cd ios
xcodegen generate
open HideNSeek.xcodeproj
```

In Xcode:
1. In **Signing & Capabilities**, select the same free **Personal Team** for both **HideNSeek** and **HideNSeekLiveActivity**. If you don't see one, add your Apple Account under **Xcode → Settings → Accounts**.
2. If Xcode reports an unavailable bundle identifier, give the app a unique identifier and use that same identifier with `.LiveActivity` appended for the extension.
3. Plug in and unlock your iPhone. Tap **Trust** if prompted. Enable **Developer Mode** in **Settings → Privacy & Security** if Xcode asks for it.
4. Select the **HideNSeek** scheme and your iPhone as the destination, then press **Run**. If prompted to trust the developer certificate, do so under **Settings → General → VPN & Device Management**.

`xcodegen generate` recreates the Xcode project from `project.yml` and **clears your signing team**, so pick it again after regenerating.

In the app, open **Profile & Settings** and set **Server**:
- Local Mac: `ws://<your Mac's LAN IP>:8080/ws` (phone and Mac on the same Wi-Fi)
- Render: `wss://<your-service>.onrender.com/ws`

### 3. Deploy to Render

1. Push the repo to GitHub.
2. In the Render dashboard choose **New → Blueprint**, connect the repo, and apply. [`render.yaml`](render.yaml) creates a free web service for the `server` folder and generates a `SNAPSHOT_SECRET`.
3. In the service's **Environment** tab, add `GIPHY_API_KEY` (a free key of type **API** from developers.giphy.com). Without it, the GIF button reports that GIFs aren't available.
4. Open `https://<your-service>.onrender.com/health` to confirm the server is up, then use `wss://<your-service>.onrender.com/ws` in the app.

Render's free tier puts the service to sleep after about 15 minutes without traffic, and the first request afterward takes up to a minute. The app calls `/health` when you open it to wake the server early.

### 4. Share the app with friends

The app isn't on the App Store or TestFlight. Friends install it with a sideloading tool such as [SideStore](https://sidestore.io) or [AltStore](https://altstore.io), using their own Apple ID. Apps signed with a free Apple ID **expire after 7 days** and need to be refreshed, so ask friends to refresh before game day. Each friend's phone also needs Developer Mode turned on.

### Try a game with one phone

```bash
cd server
npm run bot -- <GAME CODE> Bot1     # a fake player that walks in circles around the play area
```

Create a game on your phone, add one or two bots, assign roles in the lobby, set a play area, and start. Use short rules (a 1-minute head start and 1-minute pings) to see a whole game quickly. To point a bot at Render, set `URL=wss://<your-service>.onrender.com/ws`.

To check the Live Activity, start the game with the app open, then return to the Home Screen or lock the phone. Check that the head-start countdown changes to the next ping, the number of pings remaining decreases, and the countdown turns red after the final ping to show the time left in the game. Pause and resume from the leader menu, and check that the activity disappears when the game ends or you leave. Tap the activity to reopen the app.

## Configuration

### Server environment variables

| Variable | Required | Purpose |
|---|---|---|
| `PORT` | no | Port to listen on (default `8080`; Render sets this itself) |
| `SNAPSHOT_SECRET` | yes for restart recovery | Long random string used to encrypt the snapshots the phones hold. If it changes, games in progress can't be restored. `render.yaml` generates one for you. |
| `GIPHY_API_KEY` | no | Enables the GIF picker |

### Leader settings (in the app)

In **Game rules**, tap a duration to open the hours, minutes, and seconds wheels, then tap **Set** to apply it. The wheels cover the head start, hunt length, ping interval, out-of-bounds grace period, and offline hider conversion time. Set the offline hider conversion time to zero to turn it off. Other rules control seeker warnings, hider self-tagging, late joining, chat, media, and awards.

Under **Players**, **Seekers see each other live** lets seekers track their teammates between pings. **Hiders see seekers live** is off by default. When enabled, hiders see seekers' positions and speeds between pings, even if **Show teammates' speed** is off.

Set the play area from the map. When the leader changes a rule or the play area, other connected players see what changed in a banner and in game chat. With notifications enabled, they also get a local notification if the app receives the update in the background. Deploy the updated server and install the updated app to use the new settings and alerts.

### Server limits

| Limit | Value |
|---|---|
| Players per game | 50 (soft cap) |
| Chat relay lifetime | 10 minutes for text, 20 minutes for media |
| Media relay buffer | 200 MB total, 150 MB per file |
| Text message length | 2,000 characters |

Phones that are offline longer than the relay lifetime miss the messages sent meanwhile. There is no backfill by design.

## Testing

```bash
cd server
npm test           # all tests
npm run test:unit  # rules engine and stats only
npm run typecheck
```

The automated tests cover:
- **Rules engine:** head start timing, pings, role-based visibility, tagging, geofence and GPS-noise handling, offline hiders, pause, late pings, and random role assignment
- **Stats:** distance, speed, GPS glitch filtering, and route simplification
- **End to end over real WebSockets and HTTP:** a full game from lobby to results, leader settings notifications, optional live seeker locations for hiders, chat channel privacy, media relay (including byte-for-byte integrity and deletion after delivery), kick/leave/leader hand-over, bad input, and restart recovery including tampered and wrong-key snapshots

The iOS app builds with no errors or warnings, and its models decode real server messages. The SwiftUI screens, background location with the screen locked, camera, and Photos saving have no automated tests, so check those on a real phone.

## Project structure

```
hidenseek/
├── SPEC.md                  Requirements, architecture and design decisions
├── render.yaml              Render blueprint
├── server/
│   ├── src/
│   │   ├── engine.ts        Pure game rules (roles, pings, geofence, tagging, visibility)
│   │   ├── room.ts          A game room: members, chat/media relay, snapshots, registry
│   │   ├── app.ts           WebSocket commands, HTTP media and GIF endpoints, timers
│   │   ├── stats.ts         Route cleaning, stats, simplification, awards
│   │   └── index.ts         Entry point
│   ├── scripts/bot.ts       Fake player for solo testing
│   └── test/                Unit and end-to-end tests
└── ios/
    ├── project.yml               XcodeGen definition for the app and extension
    ├── HideNSeekLiveActivity/     Lock Screen and Dynamic Island layouts
    ├── Shared/                   Activity data shared by the app and extension
    └── HideNSeek/
        ├── Assets.xcassets/          Radar-style Home Screen icon
        ├── HideNSeekApp.swift         App entry, navigation by game state
        ├── GameClient.swift          Connection, game state, tracking, chat, snapshots
        ├── GameLiveActivity.swift    Starts, updates, and ends the Live Activity
        ├── Models.swift              Data types shared with the server's JSON
        ├── HomeView / LobbyView / GameView / ChatView / ResultsView
        ├── LocationService.swift     Gameplay tracking and one-time map location
        ├── Media.swift               Lossless photo/video handling, uploads, Photos saving
        └── ProfileStore / ChatStore / Storage   On-device storage
```

## Privacy

- Location is only shared during an active game, and only with players in that game.
- Your name, color and photo are stored on your phone. A small 128 px version of your photo is sent to the server when you join and held in memory only until the game is cleaned up.
- Chat, photos, videos, routes, and past games are stored on the phones. The server never writes them to disk.
- The server keeps a game in memory for about 30 minutes after it ends (so everyone can fetch results), then deletes it. Restart snapshots exist only as encrypted blobs on the players' phones.
- Server logs contain no coordinates, names, or message contents.
- Photos and videos have GPS metadata removed before sending.

Location sharing is sensitive. If anyone playing is a minor, make sure their parent or guardian knows. Always play somewhere safe: stay off roads and private property.

## Limitations

- **Free Apple ID builds expire after 7 days** and must be re-signed. A paid Apple Developer account would remove this (and unlock TestFlight and push notifications) but isn't required.
- **The free Render server sleeps** when idle and can restart at any time. A restart mid-game is recovered from the phones' snapshots, but if every phone is closed at that moment, the game is lost.
- **Live Activities use local updates.** iOS displays the countdown from the last synced deadline, even when the app is suspended. Phase changes, pauses, and early endings update when the app receives game state. Open the app if the activity asks you to sync. A free Personal Team can run this build. Server-driven ActivityKit push updates require the paid Apple Developer Program.
- **Location and battery.** Continuous tracking starts when the phone receives active game state and stops when the game ends or you leave. Keep the app open until the game starts so tracking is ready before you lock the phone. The play-area editor's **Use my location** button requests a single fix. During play, the app uses a 10 m movement filter and sends live position and speed at most once every 5 seconds. If no new fix arrives, the running app resends its last fix after about 15–20 seconds.
- **The GIPHY beta key** has a low hourly request limit, which is fine for a small group.
- Lossless media means large files. Videos have no size limit in the app, but the free server rejects single files over 150 MB.

## Not built yet

- Animated replay of a finished game (the full-resolution routes are kept, so it can be added)
- Players choosing their own role in the lobby
- Phones backfilling missed chat from each other
- Push notifications and Apple App Store distribution, which would need a paid Apple Developer account

## License

No license has been chosen yet, so all rights are reserved by default. Add a `LICENSE` file if you want others to be able to use the code.

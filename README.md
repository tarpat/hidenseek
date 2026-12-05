# Hide n Seek

A real-world, location-based hide-and-seek game for iPhone, in the style of Manhunt and Scram. Friends join a game with a code, hiders hide inside a play area drawn on a map (a circle, a rectangle, or any shape you draw), and seekers hunt them on foot using periodic location pings. When a seeker tags a hider in person, the hider joins the seekers.

It's built for a group of friends (designed for about 20 players at once) and runs entirely on free services: a small TypeScript server on Render's free tier and a native SwiftUI app that is sideloaded, not distributed through the App Store.

For the full requirements and the reasoning behind the design, see [SPEC.md](SPEC.md).

## Contents

- [How a game works](#how-a-game-works)
- [Features](#features)
- [Play areas and the shrinking zone](#play-areas-and-the-shrinking-zone)
- [Power-ups](#power-ups)
- [Tech stack](#tech-stack)
- [Architecture](#architecture)
- [Getting started](#getting-started)
- [Configuration](#configuration)
- [Testing](#testing)
- [Linting and formatting](#linting-and-formatting)
- [CI/CD](#cicd)
- [Project structure](#project-structure)
- [Privacy](#privacy)
- [Limitations](#limitations)
- [Not built yet](#not-built-yet)

## How a game works

1. **Create or join.** One player creates a game and gets a 6-character code (or an invite link like `hidenseek://join/ABC123`). Everyone else joins with it. There's no sign-in. Your name, color and photo live on your phone.
2. **Set up.** The leader assigns roles (by hand or randomly) or lets everyone pick hider or seeker for themselves, sets the play area (a circle, a rectangle, or a boundary you draw by tapping its corners), and adjusts the rules, including the optional shrinking zone and power-ups. The leader can change nearly all of these during the game too.
3. **Head start.** When the game starts, hiders get a head start (5 minutes by default) to hide. Seekers wait.
4. **Hunt.** The first ping fires when the head start ends, and then one fires every 5 minutes. At every ping, **everyone sees everyone's location** as of that moment. Between pings, teammates' locations are live by default. The leader can also let hiders track seekers live. The hunt lasts 30 minutes by default.
5. **Tag.** A seeker who catches a hider in person taps **Tag** in the app, and the hider becomes a seeker. Hiders can also mark themselves tagged.
6. **Use power-ups.** If the leader turned them on, players spend charges on abilities like Ghost (skip a ping) or Freeze (expose hiders for a minute). Everyone is told whenever one is used.
7. **Stay inside.** A player who leaves the play area triggers an alert to everyone with their location. Hiders then have 60 seconds to get back or they become seekers. Seekers who leave just get a warning. A hider who stops sharing their location for 2 minutes also becomes a seeker. If the leader turns on the **shrinking zone**, the play area gets smaller in steps during the hunt. The next, smaller zone shows on the map as a dashed red outline, with a countdown to the shrink.
8. **Win.** Seekers win if every hider is tagged before time runs out. Hiders win if at least one is still free when the clock ends.
9. **Results.** The end screen shows everyone's route on one map with the play area (and the final zone, if it shrank), plus an animated replay, stats, awards and a speed chart.

The timings above are defaults. Head start, hunt length, ping interval, grace period, the offline limit, and the shrinking-zone schedule are all configurable.

## Features

**Game**
- A **Rules** page on the Home screen (below Past games) explains how to play in short, skimmable cards
- Join codes, share links, and automatic rejoin if the app crashes or loses signal
- Manual or random role assignment, players choosing their own role, or an optional mode where players pick hider or seeker themselves in the lobby, plus a leader who can instead act as a referee who sees everyone
- Play area as a circle, a rectangle, or a custom boundary drawn on the map, with live out-of-bounds handling that tolerates GPS noise. See [Play areas and the shrinking zone](#play-areas-and-the-shrinking-zone).
- Optional shrinking zone (off by default) with an adjustable schedule. Everyone sees the next zone and a countdown in advance.
- Optional power-ups (off by default), set up on their own **Game rules → Power-ups** page: 7 abilities, 3 ways to earn charges, and every use announced to everyone. See [Power-ups](#power-ups).
- Server-enforced visibility based on player roles and the leader's settings between pings
- On the map, each player appears as their profile photo (or initial on their color) ringed in their role's color. Positions from the last ping are smaller and faded.
- Pause and resume, a manual "ping now", leader role changes, and removing players
- Late joining (leader setting), and automatic leader hand-over if the leader disconnects
- A Live Activity counts down the head start, the next scheduled ping, and the time left after the last ping. The Lock Screen and expanded Dynamic Island show your role and how many hiders are left. During the countdown to the next ping, they also show how many scheduled pings remain. On iOS 27 and later, the compact Dynamic Island can show just the phase icon when space is limited.

**Tracking and results**
- Live speed and distance for yourself, and teammates' speed (leader setting)
- Each phone records its full route and saves and uploads new points in batches about every 30 seconds during play. The app resends missing points after reconnecting and uploads remaining points when the game ends.
- Results screen with every player's route overlaid on a map (the selected player's route is colored by speed), stats (distance in miles or km, top speed, average moving speed, moving / still / total time, time survived, tags), awards, and a speed-over-time chart
- Animated replay of the whole game: everyone moves along their route with optional trails, the zone shrinks, pings and tags are called out, roles change color as hiders are tagged, and a timeline with play/pause, ±1 minute, 15–300× speed, tap-to-jump moments, and a filter to watch everyone or only some players
- Imperial or metric units

**Chat**
- Three channels: Everyone, Seekers only, and Hiders only, shown as pills with unread counts. A tagged hider can still read the hiders' chat up to when they were tagged, but gets no new messages there and can't post. They join the seekers' chat instead.
- A messaging-app layout: blue bubbles for your messages, grouped messages with the sender's photo, time separators, big emoji-only messages, and a rounded composer whose photo and GIF buttons turn into **Send** while you type
- Text, photos, videos and GIFs (GIFs come from GIPHY). GIFs use small versions, download once, and are decoded in the background, so chat scrolls smoothly. The GIF search shows animated previews.
- While the app runs in the background during a game, each new message posts a notification ("Alex: on my way", or "Alex sent a photo"). With the app open, unread counts show on the chat button and channel pills.
- Photos and videos are sent **losslessly**, with no resizing or recompression. The only change is that location metadata is stripped without re-encoding, so a photo can't give away a hiding spot.
- At the end of a game the app offers to save everyone's photos and videos (not GIFs) to your Photos library, or you can turn on automatic saving

**Privacy and resilience**
- Profile and past games are stored only on the phone
- Chat and media are stored only on the phones. The server just relays them briefly.
- If the free server restarts mid-game, the phones hand back an encrypted snapshot and the game resumes

## Play areas and the shrinking zone

In **Play area**, the leader picks a shape. If no area is set yet, the map opens on about 1 mile × 1 mile around you. The map is flat (no 3D buildings) to keep it smooth.

- **Circle:** tap the map to place the center and drag the slider to set the radius (50 m to 3 km). Changes apply as you make them.
- **Rectangle:** tap one corner, then the opposite corner. After that, drag a corner dot to resize it (the opposite corner stays put), or drag the handle in the middle to move the whole rectangle. **Clear** starts over. The rectangle is aligned north-up. Tap **Save area** to apply it.
- **Draw:** tap the map to place each corner of the boundary in order, up to 50. The outline closes itself. **Undo** removes the last corner and **Clear** starts over. If two edges cross, the outline turns red and can't be saved until you fix it. Tap **Save area** to apply it. The server also rejects a boundary whose edges cross, or one that's too small or too large.

Out-of-bounds checks use the real shape, with the same GPS-noise tolerance as circles: a player is only out when they're clearly outside for two readings in a row.

**Shrinking zone.** Turn it on in **Game rules → Shrinking zone**. These are the settings and their defaults:

| Setting | Default | Range |
|---|---|---|
| First shrink after (counted from the end of the head start) | 10 min | 0–6 h |
| Shrink every | 5 min | 30 s–1 h |
| Each shrink removes | 25% of the radius | 5–75% |
| Smallest zone | 50 m radius | 10–1000 m |

A circle keeps its center and loses radius. A rectangle or drawn shape keeps its outline and shrinks toward its middle (its area centroid). For those shapes, the size and minimum are measured as the radius of a circle with the same area. The settings page previews the sequence of sizes.

The next zone shows as a dashed red outline, with a countdown in the top bar that turns red in the last minute. Each shrink triggers a banner, a notification and a chat message. Players left outside get the usual out-of-bounds alert and grace period. Shrinks pause with the game and survive a server restart, and none happen after the hunt ends.

## Power-ups

When the leader turns power-ups on, each use costs one charge. Each power-up has its own cooldown (1 minute by default, set per power-up by the leader) before the same player can use it again. Power-ups unlock when the head start ends. **Every use is announced to everyone** with a banner and a chat message. The server checks every use and applies its effect, so a modified app can't fake one.

| Power-up | Team | Effect |
|---|---|---|
| Decoy | Hiders | Tap the map to pick a spot. At the next ping seekers see, you appear there |
| Ghost | Hiders | You're left out of the next ping seekers see. Once per game. |
| Radar | Hiders | See every seeker's live location for 30 seconds |
| Zone delay | Hiders | Push the next zone shrink back 2 minutes (needs the shrinking zone) |
| Pulse | Seekers | A ping right now that only seekers see. Hiders are told it happened, but not what seekers saw. |
| Proximity sense | Seekers | Find out whether any hider is within 150 m. Hiders are told it was used, but only seekers get the answer. |
| Freeze | Seekers | Every hider's live location shows to seekers for 60 seconds |

Seekers' phones never receive a Ghosted or Decoyed hider's real position for that ping. Teammates, referees and the results screen see the true positions.

In the game, the yellow ⚡ button floating above the bottom bar shows your charges and opens your team's power-ups. A power-up that can't be used yet is greyed out with the reason, such as "Ready in 0:42". Small labels under the timer show active effects (Radar, Freeze, Ghost or Decoy ready).

Players get charges in one of three ways, chosen by the leader:

- **Starting charges:** everyone starts with the same number (1–10, 2 by default). Changing it during a game gives or takes the difference from everyone.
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
- **There is no database.** Each active game lives in memory. It's deleted as soon as its last player leaves, about 30 minutes after it ends, or after 30 minutes with nobody connected.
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

**Game rules** is organized as: Timing, Rules, **Shrinking zone**, **Power-ups** (its own page), Players, and Chat & results. The **Play area** editor is separate (see [Play areas](#play-areas-and-the-shrinking-zone)).

In **Game rules**, tap a duration to open the hours, minutes, and seconds wheels, then tap **Set** to apply it. The wheels cover the head start, hunt length, ping interval, out-of-bounds grace period, offline hider conversion time, and the shrinking zone's timing. Set the offline hider conversion time to zero to turn it off. Other rules control seeker warnings, hider self-tagging, late joining, chat, media, and awards.

Under **Players**, **Seekers see each other live** lets seekers track their teammates between pings. **Hiders see seekers live** is off by default. When enabled, hiders see seekers' positions and speeds between pings, even if **Show teammates' speed** is off.

When the leader changes a rule or the play area, other connected players see what changed in a banner and in game chat. With notifications enabled, they also get a local notification if the app receives the update in the background. Deploy the updated server and install the updated app to use the new settings and alerts.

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
npm run test:unit  # rules engine, geometry and stats only
npm run typecheck
npm run check      # typecheck, lint, format check and tests: the same as CI
```

The automated tests cover:
- **Rules engine:** head start timing, pings, role-based visibility, tagging, geofence and GPS-noise handling, offline hiders, pause, late pings, random role assignment, the shrinking zone's schedule (including pause and restore), and every power-up with all three ways of getting charges
- **Geometry:** polygon area, centroid, inside/outside distance, scaling, and rejecting bad boundaries; out-of-bounds, shrinking and pickups on rectangles and drawn shapes
- **Stats:** distance, speed, GPS glitch filtering, and route simplification
- **End to end over real WebSockets and HTTP:** a full game from lobby to results, deleting a game when its last player leaves, a tagged hider keeping the hider chat from before the tag but nothing after, leader settings notifications, setting rectangle and drawn play areas, power-up announcements (with Pulse locations and Proximity sense answers kept to seekers), optional live seeker locations for hiders, chat channel privacy, media relay (including byte-for-byte integrity and deletion after delivery), kick/leave/leader hand-over, bad input, and restart recovery including tampered and wrong-key snapshots

The iOS app builds with no errors or warnings, and its models decode real server messages. The SwiftUI screens, background location with the screen locked, camera, and Photos saving have no automated tests, so check those on a real phone.

## Linting and formatting

| | Linter | Formatter | Config |
|---|---|---|---|
| Server | [ESLint](https://eslint.org) with [typescript-eslint](https://typescript-eslint.io)'s recommended rules | [Prettier](https://prettier.io) | `server/eslint.config.mjs`, `server/.prettierrc.json` |
| iOS app | [SwiftLint](https://github.com/realm/SwiftLint) | [swift-format](https://github.com/swiftlang/swift-format) (included with Xcode) | `ios/.swiftlint.yml`, `ios/.swift-format` |

```bash
# Server
cd server
npm run lint            # ESLint
npm run format          # rewrite files with Prettier
npm run format:check    # what CI runs

# iOS (brew install swiftlint)
cd ios
swiftlint lint --strict
swift format --in-place --recursive HideNSeek HideNSeekLiveActivity Shared
swift format lint --strict --recursive HideNSeek HideNSeekLiveActivity Shared
```

The configs follow the code's existing style: 4-space Swift indentation, long one-line SwiftUI modifier chains, and short local names like `s` and `e`. SwiftLint leaves formatting to swift-format, and ESLint leaves formatting to Prettier, so the two tools never disagree.

## CI/CD

GitHub Actions runs on every pull request and every push to `main`:

| Workflow | Runs when | Checks |
|---|---|---|
| [`Server`](.github/workflows/server.yml) | `server/` changes | Typecheck, ESLint, Prettier check, all tests, production build (Node 22, as on Render) |
| [`iOS`](.github/workflows/ios.yml) | `ios/` changes | SwiftLint (strict), swift-format check, and an unsigned simulator build (`xcodegen` + `xcodebuild`) |

**Deploys:** [`render.yaml`](render.yaml) sets `autoDeployTrigger: checksPass`, so Render deploys a new commit on `main` only after all its GitHub checks pass. A failing check blocks the deploy. If a service was created from the blueprint before this setting existed, sync the blueprint in Render (or set **Auto-Deploy → After CI Checks Pass** in the service's settings) to apply it.

The iOS app isn't deployed by CI. It's sideloaded with a free Apple ID (see [Share the app with friends](#4-share-the-app-with-friends)).

## Project structure

```
hidenseek/
├── SPEC.md                  Requirements, architecture and design decisions
├── render.yaml              Render blueprint (deploys after CI passes)
├── .github/workflows/       CI: server.yml and ios.yml
├── server/
│   ├── src/
│   │   ├── engine.ts        Pure game rules (roles, pings, play area, shrinking zone, power-ups, tagging, visibility)
│   │   ├── geo.ts           Polygon geometry for rectangles and drawn play areas
│   │   ├── room.ts          A game room: members, chat/media relay, snapshots, registry
│   │   ├── app.ts           WebSocket commands, HTTP media and GIF endpoints, timers
│   │   ├── stats.ts         Route cleaning, stats, simplification, awards
│   │   └── index.ts         Entry point
│   ├── scripts/bot.ts       Fake player for solo testing
│   ├── test/                Unit and end-to-end tests
│   └── eslint.config.mjs, .prettierrc.json   Lint and format config
└── ios/
    ├── project.yml               XcodeGen definition for the app and extension
    ├── .swiftlint.yml, .swift-format   Lint and format config
    ├── HideNSeekLiveActivity/     Lock Screen and Dynamic Island layouts
    ├── Shared/                   Activity data shared by the app and extension
    └── HideNSeek/
        ├── Assets.xcassets/          Radar-style Home Screen icon
        ├── HideNSeekApp.swift         App entry, navigation by game state
        ├── GameClient.swift          Connection, game state, tracking, chat, snapshots
        ├── GameLiveActivity.swift    Starts, updates, and ends the Live Activity
        ├── Models.swift              Data types shared with the server's JSON
        ├── HomeView / LobbyView / GameView / ChatView / ResultsView
        ├── PlayAreaView.swift         Play-area editor: circle, rectangle, or drawn boundary
        ├── PowerupsView.swift         Power-ups settings page, in-game power-up sheet, status labels
        ├── RulesView.swift            How-to-play guide on the Home screen
        ├── LocationService.swift     Gameplay tracking and one-time map location
        ├── Media.swift               Lossless photo/video handling, uploads, Photos saving, GIF loading, notifications
        └── ProfileStore / ChatStore / Storage   On-device storage
```

## Privacy

- Location is only shared during an active game, and only with players in that game.
- Your name, color and photo are stored on your phone. A small 128 px version of your photo is sent to the server when you join and held in memory only until the game is cleaned up.
- Chat, photos, videos, routes, and past games are stored on the phones. The server never writes them to disk.
- Power-ups that hide or move a hider (Ghost, Decoy) are applied on the server, so seekers' phones never receive the real position for that ping.
- The server deletes a game as soon as its last player leaves. Otherwise it keeps a game in memory for about 30 minutes after it ends (so everyone can fetch results), or 30 minutes after everyone disconnects, then deletes it. Restart snapshots exist only as encrypted blobs on the players' phones.
- Server logs contain no coordinates, names, or message contents.
- Photos and videos have GPS metadata removed before sending.

Location sharing is sensitive. If anyone playing is a minor, make sure their parent or guardian knows. Always play somewhere safe: stay off roads and private property.

## Limitations

- **Free Apple ID builds expire after 7 days** and must be re-signed. A paid Apple Developer account would remove this (and unlock TestFlight and push notifications) but isn't required.
- **The free Render server sleeps** when idle and can restart at any time. A restart mid-game is recovered from the phones' snapshots, but if every phone is closed at that moment, the game is lost.
- **Live Activities use local updates.** iOS displays the countdown from the last synced deadline, even when the app is suspended. Phase changes, pauses, and early endings update when the app receives game state. Open the app if the activity asks you to sync. A free Personal Team can run this build. Server-driven ActivityKit push updates require the paid Apple Developer Program.
- **Location and battery.** Continuous tracking starts when the phone receives active game state and stops when the game ends or you leave. Keep the app open until the game starts so tracking is ready before you lock the phone. The play-area editor's **Use my location** button requests a single fix. During play, the app uses a 10 m movement filter and sends live position and speed at most once every 5 seconds. If no new fix arrives, the running app resends its last fix after about 15–20 seconds.
- **No push notifications.** Chat and game notifications only appear while the app is running in the background, which it does during a game. A suspended app (often in the lobby) gets nothing until it's opened.
- **The GIPHY beta key** has a low hourly request limit, which is fine for a small group.
- **Drawn play areas** are scaled toward their area centroid when the zone shrinks. For an unusual shape like a crescent, the centroid can sit outside the shape, so the shrunken copy can drift partly outside the original outline. Rectangles and ordinary shapes aren't affected.
- **The iOS CI build** uses the newest Xcode on GitHub's runners (Xcode 26.6 as of December 2026). The Live Activity's iOS 27-only check for a narrow Dynamic Island is compiled only with Xcode 27 or later, so CI builds the app without that one refinement. Builds from your own Xcode 27 include it.
- Lossless media means large files. Videos have no size limit in the app, but the free server rejects single files over 150 MB.

## Not built yet

- Moving the zone's center between shrinks
- Phones backfilling missed chat from each other
- Push notifications and Apple App Store distribution, which would need a paid Apple Developer account

## License

No license has been chosen yet, so all rights are reserved by default. Add a `LICENSE` file if you want others to be able to use the code.

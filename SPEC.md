# Hide n Seek: Design & Architecture

A real-world, location-based hide-and-seek game for iPhone, in the style of Manhunt and Scram. This document describes the system **as built**: what it does, how it's put together, why the main choices were made, and what is still unverified or not built. For setup and usage, see [README.md](README.md).

**Scope.** Friends only, about 20 players at a time (soft cap 50). iOS 17 or later. Runs on free services. No App Store release: the app is sideloaded with a free Apple ID.

**Contents**

1. [Game rules](#1-game-rules)
2. [Requirements and status](#2-requirements-and-status)
3. [Architecture](#3-architecture)
4. [Server design](#4-server-design)
5. [iOS app design](#5-ios-app-design)
6. [Hosting, distribution and cost](#6-hosting-distribution-and-cost)
7. [Privacy and safety](#7-privacy-and-safety)
8. [Testing and verification](#8-testing-and-verification)
9. [Design decisions](#9-design-decisions)
10. [Known limitations and unverified assumptions](#10-known-limitations-and-unverified-assumptions)

---

## 1. Game rules

### 1.1 Roles

| Role | What they can do |
|---|---|
| **Leader** | Creates the game and controls roles and rules before and during play. Can play as a hider or seeker, or act as a **referee** who sees everyone and doesn't play. If the leader is disconnected for 2 minutes, the longest-present connected player becomes leader. |
| **Seeker** | Hunts hiders and can tag them. |
| **Hider** | Hides. Can mark themselves tagged. |

A tagged hider becomes a seeker. There is no elimination, so nobody sits out.

### 1.2 Flow of a game

1. A player creates a game and gets a **6-character code** (alphabet without `0 O 1 I L`) and an invite link `hidenseek://join/CODE`. Others join with it. No sign-in.
2. In the **lobby** the leader assigns roles (manually or randomly), or turns on **Players choose their roles** so each player picks hider or seeker themselves, sets the play area (circle, rectangle or a drawn shape), and tunes the rules, including the optional shrinking zone and power-ups. A game can't start until everyone has a role and there's at least one hider and one seeker.
3. **Head start** (5 minutes by default): hiders hide, seekers wait. Tagging is disabled.
4. The **hunt** (30 minutes by default) starts when the head start ends. The total game is head start plus hunt, 35 minutes with defaults.
5. **Pings:** the first fires when the head start ends, then one every 5 minutes. At every ping, **everyone receives everyone's position** as of that moment. With defaults that is at 5, 10, 15, 20, 25 and 30 minutes, and the game ends at 35. If the head start is 0, the first ping fires after one interval.
6. A seeker who catches a hider in person taps **Tag**. There is no location or proximity check. Hiders may also tag themselves ("I'm out"), and the leader can force a hider to become a seeker.
   - If enabled, the **zone shrinks** on a schedule during the hunt (section 1.4), and players can spend charges on **power-ups** (section 1.8).
7. The game ends when **every hider is tagged** (seekers win) or **time runs out** with at least one hider free (hiders win), or the leader ends it.
8. A **results** screen shows routes, stats and awards. The server then deletes the game.

### 1.3 Visibility

| Viewer | Live between pings | At each ping |
|---|---|---|
| Seeker | Seekers (self and teammates) | Everyone, as of that moment |
| Hider | Hiders (self and teammates), plus seekers if the leader enables it | Everyone, as of that moment |
| Referee | Everyone | n/a |

Power-ups can change this for a moment: **Radar** shows one hider the seekers live for 30 s, **Freeze** shows every seeker the hiders live for 60 s, **Pulse** is an extra ping only seekers receive, and **Ghost** or **Decoy** hide or move one hider in the next ping seekers receive (section 1.8).

A player converted to a seeker gets the seeker view only from then on. They keep a read-only view of the hiders' chat up to the moment they were converted, receive no new hider messages, and can't post there. After the game ends, everyone's live data and full routes are visible to everyone.

Players can see their own speed and, if enabled, their teammates' speeds. When hiders can see seekers live, they can also see seekers' speeds. The server shares all speeds with referees during the game and with everyone after the game ends.

### 1.4 Play area (geofence)

The leader chooses one of three shapes, and can change it during the game:

| Shape | How it's set | Stored as |
|---|---|---|
| **Circle** | Tap the center, drag a slider for the radius | Center and radius (10 m to 50 km on the server; the slider offers 50 m to 3 km) |
| **Rectangle** | Tap two opposite corners, then drag a corner to resize or the middle handle to move it. North-up | 4 corners |
| **Drawn** | Tap each corner in order. The outline closes itself. Undo and Clear. Crossing edges are flagged in red and can't be saved | Up to 50 corners |

For rectangles and drawn shapes the server checks the outline (3–50 points, edges don't cross, equivalent radius 10 m to 50 km), then stores its **area centroid** as `center` and the **radius of a circle with the same area** as `radiusM`, so code that needs a center or size works for every shape. Circles apply as the leader edits. Rectangles and drawn shapes apply when the leader taps **Save area**, so players don't get an alert for every tap or stroke.

- Inside/outside uses the **signed distance to the edge** (negative inside): `distance − radius` for a circle, and the distance to the nearest edge for a polygon, computed on a flat local projection.
- A player counts as **outside** only after **two consecutive** samples where `edge distance − accuracy > 0`, so GPS noise near the edge doesn't cause false alarms.
- When that happens, **everyone gets an alert with that player's current location**.
- **Hiders** then have a grace period (60 s by default) to come back. If they do, the alert is cleared. If not, they become seekers.
- **Seekers** get the alert and warning only. They are never converted. The leader can turn seeker warnings off.
- If no area is set, the geofence is simply off.

**Shrinking zone** (optional, off by default). The zone shrinks in steps during the hunt:

| Setting | Default | Range |
|---|---|---|
| First shrink after (from the end of the head start) | 10 min | 0–6 h |
| Shrink every | 5 min | 30 s–1 h |
| Each shrink removes | 25% of the radius | 1–90% on the server, 5–75% in the app |
| Smallest zone | 50 m radius | 10 m–50 km on the server, 10–1000 m in the app |

- Size after *k* shrinks is `max(min(minRadius, radius), round(radius × (1 − pct)^k))`. A circle keeps its center. A rectangle or drawn shape is **scaled toward its centroid**, keeping its outline, by `size_k / radius`.
- The current step is a **pure function of time and settings** (plus any Zone delay power-ups), not stored state. Pausing (timers shift on resume), restoring from a snapshot, and changing settings mid-game therefore stay consistent. Steps missed while the server was down arrive as one `zone_shrink` event. No shrink happens after the hunt ends, and none once the minimum is reached.
- Every `state` carries `zone {step, radiusM, nextRadiusM, nextShrinkAt, polygon, nextPolygon}`. The app draws the next zone as a dashed red outline with a countdown, and the results map shows the final zone.
- Players left outside get the normal out-of-bounds alert and grace period on their next location report (within about 15–20 s even when standing still).

### 1.5 Offline hiders

A hider who sends no location for 2 minutes (airplane mode, killed app, no location permission) is converted to a seeker. This closes the loophole of going dark to avoid pings. The setting is configurable and 0 turns it off. While the app is running, it checks every 5 seconds and resends its last fix once 15 seconds have elapsed without a report. After a server restart or a pause, these timers are reset so nobody is converted because of downtime.

### 1.6 Leader settings

All editable before and during the game. The server clamps values to sane ranges and drops unknown keys.

| Setting | Default | Notes |
|---|---|---|
| Head start | 5 min | 0 to 60 min |
| Hunt length | 30 min | Counted after the head start. Changing it mid-game moves the end time |
| Ping interval | 5 min | |
| Out-of-bounds grace | 60 s | |
| Warn seekers who leave the area | on | Warning only |
| Convert offline hiders after | 2 min | 0 = never |
| Hiders can tag themselves | on | |
| Allow joining after start | on | Late joiners become seekers or hiders per setting (default seekers) |
| Players choose their roles | off | In the lobby, each player picks hider or seeker. The leader can still change anyone's role, and a referee the leader appointed can't switch out. Toggled from the lobby's Roles section |
| Seekers see each other live | on | |
| Hiders see seekers live | off | Shares seeker positions and speeds with hiders between pings |
| Show teammates' speed | on | |
| Chat / photos and videos | on / on | |
| End-of-game awards | on | |
| Play area | unset (circle, 500 m) | Circle, rectangle or drawn shape (section 1.4) |
| Shrinking zone | off | First shrink 10 min, every 5 min, −25%, min 50 m (section 1.4) |
| Power-ups | off | All 7 allowed, starting charges mode, 2 charges, 1 min cooldown each (section 1.8). Set on a separate **Power-ups** page |

Timing values use hours, minutes, and seconds wheels. Other connected players receive a notification when the leader changes a rule or the play area.

The leader can also pause and resume (all timers shift by the paused time), trigger an immediate ping, force a hider to become a seeker, change anyone's role, and remove players.

### 1.7 Stats and awards

Each phone records its own route (position, speed, accuracy, timestamp) at up to about 1 sample per second while the game is active.

Samples are cleaned before any stat is computed:
- Drop fixes with accuracy worse than 25 m.
- Drop jumps implying more than 12 m/s (about 27 mph), which are GPS glitches. After 5 consecutive drops the reference point resets so a real relocation isn't stuck.
- Ignore movement under 3 m between samples, so GPS jitter while standing still doesn't add distance.
- Speed uses CoreLocation's speed when valid, otherwise distance over time, smoothed with a 3-point average. "Moving" means above 0.5 m/s. Gaps longer than 30 s count as "no data", not "still".

Per-player stats: total distance (split into hider and seeker distance for converted players), top speed, average moving speed, moving, still and total time (total is moving plus still, so gaps with no data aren't counted), time survived (hiders), tags made, and a downsampled speed-over-time series. Awards: Fastest, Marathoner (farthest), Statue (least movement among hiders), Last one standing, Top tagger.

### 1.8 Power-ups

Optional and off by default. The leader turns them on and chooses which are allowed on a **Game rules → Power-ups** page.

| Power-up | Team | Effect |
|---|---|---|
| Decoy | Hiders | The hider taps a spot on a map (inside the zone, if one is set). In the next ping seekers receive, they appear there. Only that hider sees the spot on their map. If the zone has shrunk past it by the ping, or no spot was sent (older apps), a random spot 50–120 m from their real one is used, kept inside the zone when possible |
| Ghost | Hiders | Left out of the next ping seekers receive. Once per game |
| Radar | Hiders | See every seeker live for 30 s |
| Zone delay | Hiders | Push the next shrink, and every later one, back 2 min. Needs a shrink to be coming. Not offered in the game when the shrinking zone is off |
| Pulse | Seekers | An immediate ping that only seekers (and referees) receive |
| Proximity sense | Seekers | Is any hider within 150 m of you? |
| Freeze | Seekers | Every hider is visible live to seekers for 60 s. One at a time |

**Rules for every power-up:** usable only during the hunt (not the head start, not while paused), only by the right team, only if allowed. Each use costs **one charge**. Each power-up has its own **cooldown** (default 1 minute, 0–60 min, set per power-up by the leader): after using one, a player waits that long before using the same one again, while their other power-ups stay available. A cooldown change applies from the next use. Ghost and Decoy can't both be armed at once. Converting a hider clears their armed Ghost or Decoy and their Radar. Charges are kept after conversion.

**Charges**, by the leader's choice of mode:
- **Starting charges:** everyone gets 1–10 (default 2) at the start. Late joiners and a mid-game switch to this mode top players up to that number. Changing the number mid-game gives or takes the difference from everyone (never below 0), so charges already spent stay spent.
- **Earned:** a seeker gets one per tag. Every hider still free at a scheduled hunt ping gets one.
- **Map pickups** (needs a play area): during the hunt the server keeps 2–6 spots inside the zone (about one per 3 players), spawning a new one every 2 minutes. Spots are placed away from the edge (inside 85% of a circle's radius, or up to 15 m in from a polygon's edge). Walking within **20 m** (allowing up to 10 m of GPS error) claims one charge. Spots the shrinking zone closes over disappear.

**Who is told.** Every use is announced to **everyone** with a `powerup` event (banner and chat line). Two results stay with seekers: the Pulse ping itself is sent only to seekers and referees, and only seekers and referees receive Proximity sense's `near` answer.

---

## 2. Requirements and status

| Area | Requirement | Status |
|---|---|---|
| Identity | No sign-in. Name, color, photo stored on the phone only. Per-game secret token allows rejoining as the same player | Built |
| Joining | Codes, share links, rejoin after crash or signal loss, soft cap of 50 players | Built |
| Roles | Manual, random, players pick their own, referee, leader hand-over | Built |
| Play area | Circle, rectangle (drag to adjust) or drawn shape (tap the corners), live edit, noise-tolerant out-of-bounds flow | Built |
| Shrinking zone | Optional, adjustable schedule, works for every shape | Built |
| Power-ups | 7 power-ups, leader picks which, 3 charge modes, server-enforced | Built |
| Rules page | How-to-play guide on the Home screen | Built |
| Timing | Head start, pings to everyone, pause/resume, manual ping, configurable | Built |
| Visibility | Enforced per player on the server | Built |
| Tagging | Seeker tag, hider self-tag, leader override | Built |
| Tracking | Live speed and distance, full routes, gap-free upload | Built |
| Results | Routes map, speed chart, stats, awards, saved on-device | Built |
| Chat | Three channels, text, photos, videos, GIFs, on-device storage | Built |
| Media | Lossless, GPS stripped, no app-side size limit, save to Photos at the end | Built |
| Resilience | Restart recovery from encrypted snapshots held on the phones | Built |
| Settings page | Units (mph/km/h), auto-save media, profile, server address | Built |
| Code quality | ESLint + Prettier (server), SwiftLint + swift-format (app), GitHub Actions CI, deploys only after CI passes | Built |
| Past games | Saved on-device, deletable | Built |
| Notifications | Local notifications and haptics for pings, tags, out-of-bounds, zone shrinks, power-ups, chat (while the app runs in the background) | Built |
| Replay | Animated playback of a finished game with a scrubber | Built |
| Players pick their own role | Optional lobby mode | Built |
| Live Activities | Head-start and hunt countdown on the Lock Screen and Dynamic Island | Implemented with on-device ActivityKit updates |
| Chat backfill | Phones syncing missed messages from each other | Not built (decided against) |
| Push (APNs), TestFlight, App Store | Need a paid Apple account | Out of scope |

---

## 3. Architecture

```
┌──────────────────── iPhone (SwiftUI, iOS 17+) ────────────────────┐
│  GameClient        connection, state, tracking, chat, snapshots   │
│  LocationService   CoreLocation with background updates           │
│  Local stores      profile · chat + media · route · snapshot ·    │
│                    results (all on the phone only)                │
└───────────────┬───────────────────────────────────────────────────┘
                │ wss:// JSON (game)        https:// (media, GIF search)
┌───────────────▼────────────── Render free web service ────────────┐
│  Node 22 + TypeScript, single process, no database                │
│                                                                   │
│  app.ts     WebSocket commands · HTTP endpoints · timers          │
│  room.ts    a game room: members, chat/media relay, snapshots     │
│  engine.ts  pure rules: roles, pings, zone, power-ups, visibility │
│  geo.ts     polygon geometry for rectangles and drawn areas       │
│  stats.ts   route cleaning, stats, simplification, awards         │
└───────────────────────────────────────────────────────────────────┘
        External: GIPHY API (via the server) · Apple MapKit (free)
```

### Core design ideas

1. **The server is the referee.** Phones send locations and commands. The server validates them, runs the clock, and sends each player only the view they're allowed to see. Clients never decide pings, geofence violations, or timer expiry.
2. **No database.** Each active game is an object in memory. It is deleted as soon as its last player leaves, about 30 minutes after it ends, or after 30 minutes with nobody connected.
3. **The phones are the backup.** Whenever the game changes meaningfully, the server sends every phone an encrypted snapshot only the server can read. After a restart, phones hand it back and the game resumes (section 4.7).
4. **Chat and media live on the phones.** The server is a short-lived relay that forgets a message once everyone has it.
5. **A pure rules engine.** `engine.ts` has no sockets or timers. Time and randomness are injected, so the rules are tested with a fake clock.

### Why a custom server instead of a backend-as-a-service

A game with roles, hidden information, timers, and per-player filtered views fits an authoritative server better than database rules plus a scheduler. One small Node process handles all of it, and its single thread processes commands one at a time, so two simultaneous tags can't race. See the decisions in section 9.

---

## 4. Server design

### 4.1 Files

| File | Responsibility |
|---|---|
| `src/engine.ts` | `GameEngine`: players, roles, settings, head start, pings, play area and shrinking zone, power-ups and pickups, tagging, pause, win conditions, visibility (`viewFor`), serialization for snapshots |
| `src/geo.ts` | Polygon helpers on a flat local projection: area, centroid, equivalent radius, scaling, signed distance to the edge, self-intersection, and validating a client-drawn outline |
| `src/room.ts` | `Room` (members, sockets, chat and media relay), `Registry` (create, find, restore, sweep), snapshot encryption |
| `src/app.ts` | WebSocket message handling, HTTP routes, the 1-second tick loop, results timing, restore handling, rate limiting |
| `src/stats.ts` | Route cleaning, per-player stats, route simplification, speed series, awards, the results payload |
| `src/index.ts` | Starts the server on `PORT` |

### 4.2 Rules engine

`GameEngine` holds the game status (`lobby`, `active`, `ended`), settings, players, pings, and an event log. Key behaviors:

- `start()` requires a hider, a seeker, and no unassigned players. It computes `huntStartsAt = start + headStart` and `endsAt = huntStartsAt + duration`.
- `tick()` (about once per second) converts hiders past their out-of-bounds grace, converts offline hiders, announces a zone shrink when one is due, fires a ping when due (and hands out earned charges), keeps map pickups topped up, and checks win conditions. If it's late (for example after a restart), missed pings and missed shrinks each collapse into one.
- `onLocation()` stores the position, claims any pickup within reach, and applies the geofence rules against the current zone.
- `usePowerup(playerId, power)` checks the rules in section 1.8, applies the effect, spends the charge, and returns the `powerup` event (plus the Pulse ping).
- `zone()` / `zoneEdgeDistM()` compute the current and next zone and a point's signed distance to its edge for any shape.
- `viewFor(playerId)` is the only way game data reaches a client (section 4.4).
- `toJSON()` / `fromJSON()` serialize the game for snapshots, including zone delays, Freeze, pickups and each player's charges and armed power-ups. `resetTimersAfterRestore()` restarts the dark-hider and out-of-bounds timers.

### 4.3 Protocol

Game traffic is JSON over a WebSocket at `/ws`. Media and GIFs use HTTP.

**Client to server**

| Message | Purpose |
|---|---|
| `create`, `join {code}` | Start or join a game. Carry `name`, `color`, and a small base64 `avatar` |
| `rejoin {code, token}` | Resume as the same player |
| `restore {code, token, version, blob}` | Hand the server an encrypted snapshot after a restart |
| `location {lat, lng, acc, speed}` | Live position and speed, at most once every 5 s, with cached fixes resent after about 15–20 s while idle |
| `track_batch {from, points}` | Route history starting at point index `from`. The server replies `track_ack {epoch, count}` |
| `track_done` | The phone has uploaded its full route after the game ended |
| `set_role`, `assign_random`, `update_settings` | Leader only |
| `choose_role {role}` | Pick your own role (`hider`, `seeker` or `unassigned`). Lobby only, and only when the leader turned on `rolePick` |
| `set_geofence {shape: "circle", lat, lng, radius}` or `{shape: "rectangle" \| "polygon", points}` | Leader only. Outlines are validated and the server works out their center and size |
| `use_powerup {power, lat?, lng?}` | Use a power-up (section 1.8). `lat`/`lng` are where a Decoy should appear |
| `start`, `end`, `pause`, `resume`, `manual_ping`, `force_seeker`, `kick` | Leader only |
| `tag {hiderId}`, `self_tag` | Tagging |
| `chat {id, channel, kind, body, mediaId, mime, size}`, `chat_received {id}` | Send a message and acknowledge one |
| `set_avatar`, `get_results`, `leave`, `ping` | Misc |

**Server to client**

| Message | Purpose |
|---|---|
| `joined {code, playerId, token, epoch}` | Entry confirmed |
| `state` | The player's filtered view of the game (section 4.4): includes `zone` and, when power-ups are on, `powerups {charges, cooldowns, cooldownUntil, ghostUsed, ghostPending, decoyPending, radarUntil, freezeUntil, pickups}` (`cooldowns` maps each power-up to when it can be used again; `cooldownUntil`, the latest of them, is kept for older apps). Sent immediately on structural changes and at most every 5 s for live positions, and only to players whose view changed (a reconnecting phone always gets one) |
| `event` | Game lifecycle, pings, conversions, boundary events, zone shrinks, power-up uses, pickups, and settings changes. Settings changes go to the other players. An event with an `audience` (a Pulse ping) goes only to that team and referees |
| `avatars` | Map of player id to small photo |
| `chat`, `chat_ack` | An incoming message, and confirmation that the server took yours |
| `track_ack` | How many route points the server holds for you |
| `snapshot {version, blob}` | Encrypted restart snapshot |
| `need_restore` | The server restarted and doesn't know this game. Send `restore` |
| `game_over`, `results {version, results}` | The game ended, and the final results |
| `error {message, fatal}` | A rejected command, or a fatal condition such as being removed |

**HTTP**

| Route | Purpose |
|---|---|
| `GET /health` | Health check, also used by the app to wake the free server |
| `POST /media` | Upload a photo or video to the relay. Returns `mediaId`. Authenticated with `x-code` and `x-token` headers |
| `GET /media/:id` | Download media. Only a recipient who still needs it may fetch it |
| `GET /gifs?q=` | GIPHY search proxy so the API key stays on the server. Returns small renditions: `url` is `fixed_width_downsampled` (about 200 px wide, fewer frames) for messages, and `preview` is the smaller animated `fixed_width_small` for the picker |

### 4.4 Visibility enforcement (anti-cheat)

Every outgoing game payload is built by `viewFor(playerId)`:

- **Between pings:** a hider receives live hider positions and can optionally receive live seeker positions. A seeker receives live seeker positions according to the seeker visibility setting. A referee receives everyone.
- **At a ping:** one ping carrying everyone's position goes to everyone, filtered per viewer: seekers don't receive a Ghosted hider at all, and receive a Decoyed hider's fake spot instead of the real one. Hiders, referees and the results see the truth. A Pulse ping is stored as seekers-only and never sent to hiders.
- **Power-up effects:** Radar adds seekers to one hider's live view, Freeze adds hiders to every seeker's live view, each until its end time. Only seekers and referees receive Proximity sense's answer.
- **Speed** is visible for yourself, optionally teammates, and seekers shared with hiders between pings. The server sends all speeds to referees and to all players when the game ends.
- **Roster and counts** (names, roles, hiders left) go to everyone.
- After a role change, the player's next `state` reflects their new role at once.
- **Chat** recipients are fixed when a message is posted, from each player's role at that moment. A hider-channel message posted after someone is converted never reaches them. Messages (and photos and videos) posted before the conversion stay theirs, including ones delivered after a reconnect. A converted player can't post to the hiders channel, and receives and posts seeker-channel messages from then on.
- **Routes and stats** are sent to everyone only after the game ends.

If the app never receives the other team's coordinates, a modified client can't leak them.

### 4.5 Chat and media relay

Chat and media are held on the phones. The server only relays:

1. A text or GIF message arrives as a `chat` message. The server checks the sender may post in that channel, works out which players may read it, and forwards it. Each recipient replies `chat_received`. When everyone has acknowledged, the server deletes it. Anything unacknowledged expires after **10 minutes**.
2. **Photos and videos** are uploaded first with `POST /media`, then referenced by `mediaId` in a `chat` message. Recipients download with `GET /media/:id`. Media is deleted once all recipients have it, or after **20 minutes**. A file nobody references is dropped after 5 minutes.
3. The sender keeps an outbox and re-sends text and GIFs the server hasn't acknowledged. A phone offline longer than the lifetimes above misses those messages. There is no backfill, by design.
4. Safety ceilings for the 512 MB free server: **150 MB per file**, **200 MB total** buffered. If the buffer is full the upload returns 503 and the app retries.

Media is **lossless**: the server stores and serves the exact bytes the phone uploaded.

### 4.6 Tracks, results and timing

- Each phone uploads its route in batches of up to 300 points. `track_batch {from}` is index-based, so re-sending after a dropout or restart is harmless: the server keeps only what it's missing and replies with its total, and the phone continues from there.
- When the game ends, phones flush the rest of their routes and send `track_done`. The server builds the results when everyone connected has finished, or after **15 seconds**, whichever is first. A late `track_done` triggers a recomputed results message.
- The results payload contains per-player stats, a simplified route (Ramer–Douglas–Peucker at 2 m, coordinates rounded to about 10 cm), a downsampled speed series, awards, pings, and events. Each phone saves it locally.

### 4.7 Restart recovery

Render can restart a free instance at any time, wiping memory. Instead of an external database, the phones hold the backup.

**Saving.** On meaningful changes (and at least every 60 s), at most one per 3 s, the server builds a snapshot and sends it to every connected phone. It contains settings, timers, players (names, colors, roles, token hashes, last locations), pings and events. It does **not** contain avatars, chat, media, or routes. It is encrypted with **AES-256-GCM** using a key derived (HKDF) from the server's `SNAPSHOT_SECRET` and the game code, so phones store it but can't read it, and any tampering is detected.

**Restoring.**
1. After a restart each phone reconnects with `rejoin`. The server doesn't know the game, so it replies `need_restore` and opens a **6-second window**.
2. Each phone answers `restore` with its token and its latest snapshot.
3. The server decrypts the candidates. It only accepts a snapshot whose sender's token matches a member inside it. **The leader's snapshot wins** if the leader is present. Otherwise the highest version wins.
4. The game is rebuilt, `epoch` increases by one, and every phone with a valid token is admitted. Timers continue from their absolute timestamps. Missed pings collapse into one. Dark-hider and out-of-bounds timers restart.
5. Because routes aren't in the snapshot, each phone re-uploads its full route from index 0 (about 70 KB for 30 minutes). Avatars are re-sent, and chat history is already on the phones.

If every phone is closed during the restart, nothing can restore the game. For a friends-only game this is accepted.

### 4.8 Security and abuse protection

- Tokens are random 128-bit values. The server stores only a SHA-256 hash, and a token is valid for one game.
- Commands check the sender's token, role and the game state. Leader-only commands are rejected for anyone else.
- Inputs are validated and clamped: names, colors, coordinates, settings, message sizes, batch sizes (600 points per batch, 20,000 per player), and avatar size.
- Entry messages (create, join, rejoin, restore) are limited to 60 per minute per IP. Locations closer than 400 ms apart are ignored.
- A WebSocket heartbeat every 20 seconds detects dead phones and stops proxies idling connections out.
- All traffic is TLS (Render provides HTTPS and WSS). Join codes have about 887 million combinations.

---

## 5. iOS app design

### 5.1 Structure

| File | Responsibility |
|---|---|
| `HideNSeekApp.swift` | App entry, deep links, and which screen shows for the current game state |
| `GameClient.swift` | The app's brain: WebSocket, session, game state, events, tracking, chat, snapshots, results |
| `LocationService.swift` | CoreLocation with background updates |
| `Models.swift` | Codable types matching the server's JSON, plus formatting |
| `HomeView`, `LobbyView`, `GameView`, `ChatView`, `ResultsView` | Screens |
| `PlayAreaView` | Play-area editor: circle, rectangle (draggable corners and move handle), or drawn boundary (tap each corner). Flat map (no 3D terrain or buildings) with points of interest and your location. It renders once from the settings passed in, not on every state update |
| `PowerupsView` | Power-ups settings page, the in-game power-up sheet, and status labels |
| `RulesView` | How-to-play guide |
| `Media.swift` | Lossless photo and video preparation, uploads and downloads, Photos saving, camera, GIF display, notifications |
| `ProfileStore`, `ChatStore`, `Storage` | On-device storage |

The app uses SwiftUI with the iOS 17 `@Observable` model. `GameClient` is the single source of truth, and views only display what it publishes.

### 5.2 Screens and navigation

The root view picks the screen from the game state: Home (no game), a connecting screen, Lobby, Game, or Results.

- **Home:** profile, create or join, past games, **rules** (a how-to-play guide of short cards), profile and settings.
- **Lobby:** join code and an icon-only share button, roster, role assignment, random roles, game rules (with Shrinking zone and a Power-ups page), play area, start.
- **Game:** full-screen map with the play area (and the next zone, dashed), live teammates, last-ping positions of everyone else (each marker is the player's photo, or their initial on their color, ringed in their role's color, faded for ping positions), out-of-bounds markers, power-up spots, a HUD (role, countdown, next ping, next shrink, hiders left, your speed and distance), labels for active power-up effects, Tag or "I'm out", a floating ⚡ power-up button above the bottom bar with your charge count, chat, roster, and a leader menu.
- **Chat:** messaging-app layout: channel pills with unread badges, blue bubbles for your messages and grey for others, consecutive messages grouped with the sender's avatar on the last one, time separators after 10-minute gaps, large emoji-only messages, and a rounded composer (camera, photo library and GIF buttons that turn into **Send** while typing).
- **Confirmation dialogs** are attached to the button that opens them, because iOS 26+ shows them as popovers pointing at that view.
- **Play area:** opens on the current area. With no area set, it opens on about 1 mile × 1 mile around the leader, using the last known location and then a fresh fix.
- **Results:** winner, media-save prompt, awards, and four tabs (routes map, replay, stats, speed chart). The replay animates every player along their route, interpolating between samples, with short or full trails, the zone as it stood at each moment (from `zone_shrink` events), the latest ping's positions, role rings that turn red when a hider is tagged, a timeline marked with pings and tags, and a player filter (All, Hiders, Seekers, or tap players to hide or show them). Every player is shown by default: ping and out-of-bounds positions fill gaps in a route or stand in for one that never uploaded, and players wait, faded, at their first known position until their data starts. Distances show in miles, or km with metric units. Time shows moving / still / total.

### 5.3 Location and background operation

- The app asks for When In Use, then Always. The play-area editor requests a single fix when the leader taps **Use my location**. The continuous background session (`UIBackgroundModes: location`) starts when the app receives active game state and stops when the game ends or the player leaves. Referees don't run it, since the server never shows a referee's position; it stops or starts if the leader changes a player's role to or from referee mid-game.
- An iPhone suspended in the lobby may miss the start event while locked. On return to the foreground, the app rejoins to fetch current state and starts tracking if the game is active.
- Location uses 10 m accuracy (`kCLLocationAccuracyNearestTenMeters`; route stats drop fixes worse than 25 m anyway) and a 10 m distance filter. It drops to 100 m accuracy while the game is paused and for seekers during the head start, switching back about 30 seconds before the hunt so the first ping has a precise seeker position. The app waits at least 5 seconds between live reports. When fixes are sparse, a timer resends the last fix and records a stationary track point every 5 seconds during the game.
- If location permission is denied, the HUD warns that the player will be removed as a hider.
- If the player has turned **Precise Location** off, fixes are only accurate to a few kilometres, so route points are dropped and pings show them in the wrong place. When the game starts (or the app returns to the foreground during it), the app asks once per game for precise location for the session (`requestTemporaryFullAccuracyAuthorization`). If the player still declines, an orange banner and a HUD line warn them, and tapping the banner asks again. Referees aren't asked.

### 5.4 Connection handling

- The session (code, token, server, player id) is saved so killing the app and reopening it rejoins the game.
- Reconnect uses exponential backoff (up to 15 s). A fresh create or join that can't reach the server gives up after 3 tries with a clear message.
- Any message from the server counts as a sign of life. A 10-second timer sends `ping` only when nothing has arrived for 15 seconds; if nothing arrives for 35 seconds the app drops the socket and reconnects, which catches half-dead connections iOS doesn't report.
- Countdowns are computed from server timestamps and a measured clock offset, never from local timers alone.

### 5.5 Local storage

Everything for one game is in `Documents/Games/<CODE>/`:

```
chat.json      this game's messages
media/         received and sent photos and videos
track.jsonl    append-only batches of route points
snapshot.json  latest encrypted snapshot (deleted when the game ends)
results.json   final results, which makes it a "past game"
```

Profile and preferences are in UserDefaults, with the avatar in Application Support. Leaving a game before it has results deletes its folder. Finished games stay until the player deletes them.

The app saves and uploads new route points about every 30 seconds during play. It checkpoints the route when entering the background and saves and flushes remaining points at game end. Older `track.json` files are used as the starting route when present.

### 5.6 Media pipeline

- **Sending a photo:** the original bytes are copied through ImageIO without re-encoding and with GPS metadata excluded. If the location can't be removed, the photo isn't sent.
- **Sending a video:** exported with the passthrough preset (no re-encode) with location metadata filtered out.
- **In-app camera:** uses iOS's high-quality setting. A photo taken in-app is encoded once at maximum JPEG quality.
- **Receiving:** photos download automatically, videos on tap. The phone acknowledges only after saving the file, and shows "no longer available" if the relay timed out.
- **Thumbnails** are generated without decoding full-size files.
- **GIFs** are GIPHY URLs. Nothing is stored on the server. The app downloads each GIF once (shared requests and a 100 MB disk cache), decodes it off the main thread at display size with at most 60 frames, keeps decoded GIFs in a 48 MB memory cache, and only animates GIFs that are on screen. The picker shows animated previews, and falls back to the GIF itself when an older server sends a still preview.
- **Notifications:** while the app runs in the background (as it does during a game), every chat message posts a local notification: the text, or "sent a GIF / photo / video". With the app open, chat shows only unread badges. Without push notifications, a suspended app (for example, in the lobby) gets nothing until it wakes.
- **Save to Photos** uses add-only permission, creates an album named "Hide n Seek – date", skips GIFs, and never saves the same item twice. The end screen asks, and a setting can auto-save.

### 5.7 Permissions

Location (When In Use and Always, plus a temporary precise-location reason in `NSLocationTemporaryUsageDescriptionDictionary`), local network (development), notifications, camera, microphone, and Photos (add-only). Each has a plain-language reason in `Info.plist`, generated from `project.yml`.

### 5.8 Project generation

The Xcode project is generated from `ios/project.yml` by XcodeGen and is not committed. Regenerating clears the signing team, which must be selected again in Xcode.

---

## 6. Hosting, distribution and cost

| Component | Choice | Cost |
|---|---|---|
| Server | Render free web service, Node 22, blueprint in `render.yaml` | $0 |
| Maps | Apple MapKit | $0 |
| GIFs | GIPHY API (free beta key) through the server | $0 |
| Code and CI | GitHub and GitHub Actions | $0 |
| App distribution | Sideloading with each friend's own free Apple ID | $0 |

**Deploys.** `render.yaml` sets `autoDeployTrigger: checksPass`: Render deploys a commit on `main` only after its GitHub Actions checks pass (section 8).

**Render free-tier behavior to design around** (verify current terms):
- The service sleeps after about 15 minutes without traffic and takes up to a minute to wake. The app calls `/health` when opened to wake it early.
- It can restart at any time, which section 4.7 handles.
- About 512 MB RAM and no persistent disk, which shapes the in-memory design and media ceilings.
- Limited monthly bandwidth. Lossless media is the main consumer: a 15 MB video sent to 20 players is about 300 MB.

**Distribution without a paid Apple account.**
- Apps signed with a free Apple ID **expire after 7 days** and must be refreshed. A free Apple ID allows only a few sideloaded apps at a time.
- Friends install through SideStore, AltStore or Sideloadly, each signing with their own Apple ID, and turn on Developer Mode. Hosting the unsigned `.ipa` as a GitHub Release is the intended path.
- Without a paid account there are no push notifications, no TestFlight, and no universal links, so invites use a custom URL scheme.
- A web app (PWA) isn't viable: iOS Safari can't track location in the background.
- The $99/year Apple Developer Program would remove the 7-day expiry and unlock TestFlight and push. It was deliberately declined.

---

## 7. Privacy and safety

- Location is shared only during an active game, and only with players in it.
- **Profile** (name, color, photo) is stored on the phone. A small 128 px version of the photo, plus name and color, goes to the server on joining and lives in memory only until cleanup.
- **Chat, media, routes and past games** are stored on the phones. The server never writes them to disk.
- **Restart snapshots** exist only as encrypted blobs on the phones. The server keeps no database.
- **Cleanup:** an ended game is kept about 30 minutes so everyone can fetch results, then deleted. A game is deleted immediately when its last player leaves. Games nobody is connected to are deleted after 30 minutes, which leaves time to reconnect after a dropped signal or a server restart.
- **Photos and videos** have GPS metadata removed so they can't reveal a hiding spot. Routes are revealed to everyone only after the game ends.
- Server logs contain no coordinates, names or message contents.
- Safety: obey traffic laws, stay off roads and private property. A "Leave game" control is always available. If any players are minors, their guardians should know about the location sharing.

---

## 8. Testing and verification

**Automated (53 tests, `npm test`)**
- Rules engine (33): validation to start, the 35-minute timeline and ping times, pings carrying everyone, visibility between and at pings, a tagged hider's view, tagging rules and win condition, out-of-bounds with GPS noise and grace, seekers never converted, offline hiders, late pings after a restart, settings changes mid-game, random roles, players choosing their own role, referee view, nothing mutable after the end; the shrinking zone (schedule, minimum, pause, collapse of missed steps, snapshot round trip, clamping); and every power-up, role and charge gating, cooldown, all three charge modes, and snapshot round trips.
- Geometry and drawn areas (6): polygon area, centroid, signed distance, scaling, validation (too few points, too small, self-crossing); out-of-bounds, shrinking and pickups on rectangles and drawn shapes.
- Stats (7): distance and speed, glitch and accuracy filtering, jitter, hider/seeker distance split, route simplification, downsampling.
- End to end over real WebSockets and HTTP (7): the full game flow (including a tagged hider keeping hider chat and media sent before the tag, getting nothing new, and joining seeker chat), deleting a game when its last player leaves, lobby behavior (including players choosing their own role), leader settings notifications and optional live seeker visibility, restart recovery, power-up announcements (Pulse pings and Sense answers kept to seekers), and setting rectangle and drawn play areas.

**Lint, format and CI.** The server uses ESLint (typescript-eslint recommended) and Prettier. The app uses SwiftLint and swift-format, configured to the code's existing style. GitHub Actions runs two workflows on pull requests and pushes to `main`, each only when its folder changes:
- `Server`: typecheck, ESLint, Prettier check, tests and a production build on Node 22.
- `iOS`: SwiftLint (strict), swift-format check, and an unsigned simulator build with XcodeGen and `xcodebuild`. GitHub's runners have Xcode 26.6, so the Live Activity's one iOS 27-only check is compiled only on Xcode 27 or later (`#if compiler(>=6.4)`).

**Also verified**
- The server builds and runs in production mode.
- The iOS app compiles for iPhone with no errors or warnings.
- The app's Swift models decode real server messages from a played game.
- The app ran on a real iPhone against a local server, and the Render deployment answered its health check. A full multi-phone game on Render has not been played yet.

**Not covered by automation:** the SwiftUI screens themselves (including tapping out a boundary, dragging the rectangle, and the chat layout), background location with the screen locked, the camera, Photos saving, GIF search, Render's free-tier behavior over time, and the sideloading flow on friends' phones. Check these on real devices.

---

## 9. Design decisions

| Decision | Why | Alternatives considered |
|---|---|---|
| Native SwiftUI app, iOS only | Best background location and MapKit behavior | Cross-platform frameworks: not needed |
| Custom authoritative Node server | Hidden information, timers and per-player views are simplest in one process | Supabase or Firebase: need row-level rules, a scheduler, and anonymous auth. Firebase's functions and storage need a paid plan |
| In-memory game state, no database | Games are short-lived, and the server is trivially simple | An external database for restart recovery |
| Encrypted snapshots held by the phones | Restart recovery with no database or extra account | Neon free Postgres (considered, then replaced) |
| Render free tier | Free, supports WebSockets, simple deploy | Oracle Always Free VM: generous but capacity, idle-reclamation and ops burden. It remains a fallback, and the same server runs there unchanged |
| TypeScript on Node | A single-threaded game loop avoids locking bugs, with fast iteration | Go: lower memory but needs locks around shared state |
| Pings show everyone to everyone | Fair, simple, and keeps both sides in play | Role-specific pings (the first idea) |
| Head start first, then a 30-minute hunt | The hunt keeps its full length regardless of head start | Counting the head start inside the 30 minutes |
| Server-side visibility filtering | A modified app can't read what it never receives | UI-only hiding |
| Seekers aren't converted for leaving the area | They're already seekers. They get a warning and the alert | Converting or penalizing seekers |
| Offline hiders convert to seekers after 2 minutes | Prevents going dark to avoid pings | Honor system; showing a stale marker |
| Tagging has no proximity check | The group wanted it simple | A distance requirement |
| Chat and media held only on phones, relayed transiently | Privacy, and the free server has no storage | Storing media on the server or Cloudflare R2 |
| Lossless media, no app-side limits, GPS stripped | The group asked for no compression. Stripping location is a lossless privacy requirement | 720p transcoding and size caps (the first plan) |
| No chat backfill | Accepted for simplicity | Phones syncing from each other |
| Index-based route upload | Makes re-sending idempotent after dropouts and restarts | Sequence-numbered batches |
| GIPHY via the server | Keeps the API key out of the app | Tenor, whose API is changing |
| Profile on the phone, no sign-in | The group wanted no accounts | Anonymous server accounts |
| Past games saved on the phone | Matches the device-only data model | Server history |
| Sideloading with free Apple IDs | The group declined the $99 program | TestFlight, a PWA |
| Custom URL scheme for invites | Universal links need a paid account | Universal links |
| mph by default, km/h optional | The group's preference | |
| Replay built on the phone from the results payload | No new server data or protocol needed. The simplified routes are detailed enough to animate | A server-side replay format |
| Role picking is a leader-controlled setting, off by default | The leader keeps control of team balance and can override any choice | Always letting players pick |
| Zone shrink computed from time and settings | Pause, restore and mid-game edits stay consistent with no extra state | Storing the current radius and mutating it each step |
| Drawn shapes shrink toward their area centroid | Keeps the outline the leader drew | Insetting the edges (changes the shape, can collapse thin parts) |
| Drawn areas are stored with a centroid and equivalent radius | Size-based settings (shrink %, minimum) and code that needs a center work for every shape | Separate settings per shape |
| Drawn boundaries are made by tapping corners | Precise, and the map still pans and zooms normally. The group preferred it after trying both | Tracing the outline with a finger (built, then removed) |
| Every power-up use is announced to everyone | The group wanted everyone to know when one is used | Secret power-ups announced only to the user's team (the first version) |
| Power-up effects applied on the server | A modified app can't fake a use or read a Ghosted/Decoyed position | Client-side effects |
| One charge pool per player, with a cooldown per power-up (1 min by default) | Simple to explain; stops spamming one power-up without locking out the others | Separate charges per power-up; one shared cooldown (the first version) |
| Deploy only after CI passes | A broken commit on `main` can't reach players | Deploying every commit |
| Auto-save media is an optional setting, off by default | Asking first avoids filling the Photos library | Always auto-save |
| Bundle ID `com.tarunpatanjali.hidenseek` | Chosen by the owner | |

**Changed during the build**
- Restart snapshots moved from an external database to the phones.
- Video limits (15 seconds) and recompression were removed in favor of lossless sending.
- Head start changed from 0 to 5 minutes and became a first-class part of the timeline.
- Dark-hider conversion was added after the loophole was found.
- The route upload protocol changed from numbered batches to index-based batches.
- In-app video recording uses iOS's high-quality setting instead of an explicit 1080p, which the simple camera API doesn't offer.
- Power-ups started as partly secret (Ghost, Decoy, Radar, Pulse and Sense told only the user's team). They are now announced to everyone.
- The drawn play area was briefly traced with a finger (two fingers to move the map). The group preferred tapping corners, so that came back, with a check for crossing edges.
- The rectangle started as tap-two-corners only. Its corners and position can now be dragged.

---

## 10. Known limitations and unverified assumptions

**Limitations**
- Free Apple ID builds expire every 7 days, so friends must refresh before a game.
- The free Render server sleeps and can restart. A restart is recovered from the phones' snapshots, but if every phone is closed at that moment, the game is lost.
- No push notifications. If iOS suspends the app, updates can be delayed until it wakes.
- Continuous GPS drains the battery.
- Phones offline for more than about 10 to 20 minutes miss chat sent meanwhile.
- The GIPHY beta key has a low hourly limit.
- A file over 150 MB can't be relayed by the free server.
- A drawn shape is shrunk toward its area centroid. For an unusual shape like a crescent, the centroid can sit outside the shape, so the shrunken copy can drift partly outside the original outline.
- The zone keeps the same center as it shrinks. It doesn't move between shrinks.

**Assumptions to confirm over time**
- Render keeps an active game's instance awake, and its free-tier limits (bandwidth, sleep, restarts) hold up.
- Background location reliably keeps reporting with the screen locked for a full game, including on a friend's older iPhone.
- The sideloading flow (SideStore or AltStore) works smoothly for friends, including the weekly refresh.
- GPS accuracy and the out-of-bounds noise rule behave well near buildings and trees.
- The 20 m pickup radius and spot placement feel right outdoors, and power-up balance (charges, cooldown, durations) is fun in practice.

**Possible future work**
- Spectators.
- Moving the zone's center between shrinks.
- Push notifications and TestFlight, if a paid Apple account is ever bought.

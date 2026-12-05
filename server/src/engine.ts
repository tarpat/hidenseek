import { bounds, polygonCentroid, scalePolygon, signedDistToPolygonM, type LL } from './geo';

/**
 * Pure game rules for Hide n Seek. No sockets, no timers: callers feed in
 * time (via the clock) and locations, and call tick() regularly.
 * Everything here is deterministic given a clock and an RNG, so it is unit-tested.
 */

export type Role = 'unassigned' | 'hider' | 'seeker' | 'referee';
export type Status = 'lobby' | 'active' | 'ended';

// ---- power-ups -----------------------------------------------------------------

export const POWERS = ['decoy', 'ghost', 'radar', 'zone_delay', 'pulse', 'sense', 'freeze'] as const;
export type Power = (typeof POWERS)[number];
export type PowerupMode = 'charges' | 'earned' | 'pickups';
export const POWER_ROLE: Record<Power, 'hider' | 'seeker'> = {
  decoy: 'hider',
  ghost: 'hider',
  radar: 'hider',
  zone_delay: 'hider',
  pulse: 'seeker',
  sense: 'seeker',
  freeze: 'seeker',
};
export const isPower = (x: unknown): x is Power => typeof x === 'string' && (POWERS as readonly string[]).includes(x);

export const POWERUP_COOLDOWN_MS = 60_000; // default wait before a player can use the same power-up again
export const MAX_POWERUP_COOLDOWN_MS = 3_600_000;
export const RADAR_MS = 30_000;
export const FREEZE_MS = 60_000;
export const ZONE_DELAY_MS = 2 * 60_000;
export const SENSE_RADIUS_M = 150;
export const DECOY_MIN_M = 50;
export const DECOY_MAX_M = 120;
export const PICKUP_RADIUS_M = 20;
export const PICKUP_INTERVAL_MS = 2 * 60_000;

export interface Pickup {
  id: string;
  lat: number;
  lng: number;
  at: number;
}

export type AreaShape = 'circle' | 'rectangle' | 'polygon';

export interface Settings {
  durationMs: number; // hunt length, counted AFTER the head start
  headStartMs: number; // hiders hide; 0 allowed
  pingIntervalMs: number;
  graceMs: number; // out-of-bounds grace period
  warnSeekers: boolean; // warn/ping seekers who leave the area (never converts them)
  darkHiderMs: number; // hider with no location this long becomes a seeker; 0 = off
  hiderSelfTag: boolean;
  center?: { lat: number; lng: number }; // circle center; for drawn shapes, their centroid
  radiusM: number; // circle radius; for drawn shapes, the radius of a circle with the same area
  shape: AreaShape;
  polygon?: LL[]; // corners of a rectangle or drawn boundary
  allowLateJoin: boolean;
  lateJoinRole: 'hider' | 'seeker';
  rolePick: boolean; // players choose hider or seeker for themselves in the lobby
  chatEnabled: boolean;
  mediaEnabled: boolean;
  showTeamSpeed: boolean; // teammates' live speed
  seekersSeeEachOther: boolean;
  hidersSeeSeekers: boolean;
  awards: boolean;
  // Shrinking zone: the play area shrinks in steps around the same center during the hunt.
  shrinkEnabled: boolean;
  shrinkStartMs: number; // delay after the hunt starts before the first shrink
  shrinkIntervalMs: number; // time between shrinks
  shrinkPct: number; // each shrink removes this % of the current radius (1-90)
  shrinkMinRadiusM: number; // the zone never gets smaller than this
  powerupsEnabled: boolean;
  powerups: Power[]; // which power-ups are allowed
  powerupMode: PowerupMode; // charges: start with N; earned: tags and surviving pings; pickups: walk to loot spots
  powerupCharges: number; // starting charges in 'charges' mode
  powerupCooldownsMs: Record<Power, number>; // per power-up: wait after using it before that power-up works again
}

export const DEFAULT_SETTINGS: Settings = {
  durationMs: 30 * 60_000,
  headStartMs: 5 * 60_000,
  pingIntervalMs: 5 * 60_000,
  graceMs: 60_000,
  warnSeekers: true,
  darkHiderMs: 2 * 60_000,
  hiderSelfTag: true,
  radiusM: 500,
  shape: 'circle',
  allowLateJoin: true,
  lateJoinRole: 'seeker',
  rolePick: false,
  chatEnabled: true,
  mediaEnabled: true,
  showTeamSpeed: true,
  seekersSeeEachOther: true,
  hidersSeeSeekers: false,
  awards: true,
  shrinkEnabled: false,
  shrinkStartMs: 10 * 60_000,
  shrinkIntervalMs: 5 * 60_000,
  shrinkPct: 25,
  shrinkMinRadiusM: 50,
  powerupsEnabled: false,
  powerups: [...POWERS],
  powerupMode: 'charges',
  powerupCharges: 2,
  powerupCooldownsMs: Object.fromEntries(POWERS.map((k) => [k, POWERUP_COOLDOWN_MS])) as Record<Power, number>,
};

/** Validate and clamp a settings patch from a client. Unknown keys are dropped. */
export function sanitizeSettings(p: any): Partial<Settings> {
  const out: any = {};
  if (!p || typeof p !== 'object') return out;
  const num = (k: string, min: number, max: number) => {
    if (typeof p[k] === 'number' && Number.isFinite(p[k])) out[k] = Math.min(max, Math.max(min, p[k]));
  };
  const bool = (k: string) => {
    if (typeof p[k] === 'boolean') out[k] = p[k];
  };
  num('durationMs', 1000, 6 * 3_600_000);
  num('headStartMs', 0, 3_600_000);
  num('pingIntervalMs', 1000, 3_600_000);
  num('graceMs', 0, 3_600_000);
  num('darkHiderMs', 0, 3_600_000);
  num('radiusM', 10, 50_000);
  num('shrinkStartMs', 0, 6 * 3_600_000);
  num('shrinkIntervalMs', 30_000, 3_600_000);
  num('shrinkPct', 1, 90);
  num('shrinkMinRadiusM', 10, 50_000);
  num('powerupCharges', 1, 10);
  if (typeof out.powerupCharges === 'number') out.powerupCharges = Math.round(out.powerupCharges);
  const cd = p.powerupCooldownsMs;
  if (cd && typeof cd === 'object' && !Array.isArray(cd)) {
    // Partial patches are fine: updateSettings merges them over the current cooldowns. Whole seconds only.
    const ok: Partial<Record<Power, number>> = {};
    for (const k of POWERS) {
      const v = cd[k];
      if (typeof v === 'number' && Number.isFinite(v)) ok[k] = Math.round(Math.min(MAX_POWERUP_COOLDOWN_MS, Math.max(0, v)) / 1000) * 1000;
    }
    if (Object.keys(ok).length) out.powerupCooldownsMs = ok;
  }
  if (Array.isArray(p.powerups)) out.powerups = POWERS.filter((k) => p.powerups.includes(k));
  if (p.powerupMode === 'charges' || p.powerupMode === 'earned' || p.powerupMode === 'pickups') out.powerupMode = p.powerupMode;
  for (const k of [
    'warnSeekers',
    'hiderSelfTag',
    'allowLateJoin',
    'rolePick',
    'chatEnabled',
    'mediaEnabled',
    'showTeamSpeed',
    'seekersSeeEachOther',
    'hidersSeeSeekers',
    'awards',
    'shrinkEnabled',
    'powerupsEnabled',
  ])
    bool(k);
  if (p.lateJoinRole === 'hider' || p.lateJoinRole === 'seeker') out.lateJoinRole = p.lateJoinRole;
  const c = p.center;
  if (c && typeof c.lat === 'number' && typeof c.lng === 'number' && Math.abs(c.lat) <= 90 && Math.abs(c.lng) <= 180) {
    out.center = { lat: c.lat, lng: c.lng };
  }
  return out;
}

export interface Loc {
  lat: number;
  lng: number;
  acc: number;
  speed: number;
  at: number;
}

export interface EPlayer {
  id: string;
  name: string;
  color: string;
  role: Role;
  startRole?: Role; // role when the game started (or when they joined late)
  isLeader: boolean;
  joinedAt: number;
  loc?: Loc;
  outStrikes: number;
  oobSince?: number;
  convertedAt?: number;
  convertedBy?: string;
  charges: number;
  powerCooldowns?: Partial<Record<Power, number>>; // when each power-up can be used again
  ghostUsed?: boolean;
  ghostPending?: boolean; // left out of the next ping seekers see
  decoyPending?: boolean; // shown at a fake spot in the next ping seekers see
  decoyAt?: { lat: number; lng: number }; // the spot the hider picked for it, if any
  radarUntil?: number; // sees seekers live until then
}

export type ConvertReason = 'tag' | 'self_tag' | 'out_of_bounds' | 'dark' | 'leader';
export type GameEvent =
  | { type: 'started'; at: number }
  | { type: 'settings_changed'; at: number; changeId: string; by: string; changedKeys: (keyof Settings)[]; settings: Settings }
  | { type: 'ping'; at: number; seq: number; number?: number; seekersOnly?: boolean; audience?: 'seeker' }
  | {
      type: 'powerup';
      at: number;
      playerId: string;
      power: Power;
      until?: number;
      near?: boolean;
      nextShrinkAt?: number | null; // near is only sent to seekers
    }
  | { type: 'pickups_spawned'; at: number; count: number }
  | { type: 'pickup_claimed'; at: number; playerId: string; pickupId: string }
  | { type: 'oob_start'; at: number; playerId: string; lat: number; lng: number; willConvert: boolean }
  | { type: 'oob_return'; at: number; playerId: string }
  | { type: 'converted'; at: number; playerId: string; reason: ConvertReason; by?: string }
  | { type: 'zone_shrink'; at: number; step: number; radiusM: number; nextRadiusM: number | null; nextShrinkAt: number | null; pct: number }
  | { type: 'paused'; at: number }
  | { type: 'resumed'; at: number }
  | { type: 'ended'; at: number; winner: 'hiders' | 'seekers'; reason: 'time' | 'all_tagged' | 'leader' };

export interface PingPosition {
  id: string;
  lat: number;
  lng: number;
  at: number;
  ghost?: boolean; // hidden from seekers
  decoy?: { lat: number; lng: number }; // what seekers see instead
}
export interface Ping {
  seq: number;
  at: number;
  seekersOnly?: boolean; // a seeker Pulse
  positions: PingPosition[]; // EVERYONE's position, sent to EVERYONE
}

const R = 6371000;
export function haversineM(a: { lat: number; lng: number }, b: { lat: number; lng: number }): number {
  const rad = (d: number) => (d * Math.PI) / 180;
  const dLat = rad(b.lat - a.lat);
  const dLng = rad(b.lng - a.lng);
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(rad(a.lat)) * Math.cos(rad(b.lat)) * Math.sin(dLng / 2) ** 2;
  return 2 * R * Math.asin(Math.min(1, Math.sqrt(h)));
}

/** The point `m` meters from `l` toward `bearing` (radians, 0 = north). Fine for game-sized distances. */
export function offsetM(l: { lat: number; lng: number }, m: number, bearing: number): { lat: number; lng: number } {
  const dLat = (m * Math.cos(bearing)) / 111_320;
  const dLng = (m * Math.sin(bearing)) / (111_320 * Math.cos((l.lat * Math.PI) / 180));
  return { lat: l.lat + dLat, lng: l.lng + dLng };
}

export class GameEngine {
  status: Status = 'lobby';
  settings: Settings;
  readonly players = new Map<string, EPlayer>();
  pings: Ping[] = [];
  events: GameEvent[] = [];
  startsAt = 0;
  huntStartsAt = 0;
  endsAt = 0;
  nextPingAt = 0;
  endedAt = 0;
  paused = false;
  pausedAt = 0;
  winner?: 'hiders' | 'seekers';
  zoneStep = 0; // shrinks already announced
  zoneDelays: { fromStep: number; ms: number }[] = []; // Zone delay power-ups
  freezeUntil = 0; // seekers see hiders live until then
  pickups: Pickup[] = [];
  nextPickupAt = 0;
  pickupSeq = 0;

  constructor(
    private readonly now: () => number = Date.now,
    private readonly rng: () => number = Math.random,
    settings: Partial<Settings> = {},
  ) {
    this.settings = { ...DEFAULT_SETTINGS, ...settings };
  }

  // ---- lobby -------------------------------------------------------------

  addPlayer(id: string, name: string, color: string, isLeader = false): EPlayer {
    const p: EPlayer = { id, name, color, role: 'unassigned', isLeader, joinedAt: this.now(), outStrikes: 0, charges: 0 };
    this.players.set(id, p);
    return p;
  }

  setRole(id: string, role: Role): void {
    const p = this.players.get(id);
    if (!p) throw new Error('no such player');
    if (this.status === 'ended') throw new Error('game ended');
    p.role = role;
    if (this.status === 'active' && p.startRole === undefined) {
      p.startRole = role;
      if (this.chargesMode()) p.charges = Math.max(p.charges, this.settings.powerupCharges); // late joiner
    }
  }

  /**
   * A player picks their own role in the lobby, when the leader allows it.
   * Only hider or seeker (or back to unassigned). A referee keeps the role the leader gave them.
   */
  chooseRole(id: string, role: Role): void {
    const p = this.players.get(id);
    if (!p) throw new Error('no such player');
    if (this.status !== 'lobby') throw new Error('roles can only be chosen before the game starts');
    if (!this.settings.rolePick) throw new Error('the leader assigns roles in this game');
    if (role !== 'hider' && role !== 'seeker' && role !== 'unassigned') throw new Error('you can only choose hider or seeker');
    if (p.role === 'referee' && !p.isLeader) throw new Error('the leader made you a referee');
    p.role = role;
  }

  /** Remove a player (leave or kick). May end the game if it was the last hider. */
  removePlayer(id: string): GameEvent[] {
    this.players.delete(id);
    return this.finish([]);
  }

  setLeader(id: string): void {
    for (const p of this.players.values()) p.isLeader = p.id === id;
  }

  /** Randomly pick `seekers` players (non-referees) as seekers and the rest as hiders. */
  assignRandom(seekers: number): void {
    const pool = [...this.players.values()].filter((p) => p.role !== 'referee');
    for (let i = pool.length - 1; i > 0; i--) {
      const j = Math.floor(this.rng() * (i + 1));
      [pool[i], pool[j]] = [pool[j], pool[i]];
    }
    pool.forEach((p, i) => (p.role = i < seekers ? 'seeker' : 'hider'));
  }

  updateSettings(patch: Partial<Settings>): (keyof Settings)[] {
    if (patch.powerupCooldownsMs) patch = { ...patch, powerupCooldownsMs: { ...this.settings.powerupCooldownsMs, ...patch.powerupCooldownsMs } };
    const changed = (Object.keys(patch) as (keyof Settings)[]).filter((key) => {
      if (key === 'center') {
        return patch.center?.lat !== this.settings.center?.lat || patch.center?.lng !== this.settings.center?.lng;
      }
      if (typeof patch[key] === 'object') return JSON.stringify(patch[key]) !== JSON.stringify(this.settings[key]);
      return patch[key] !== this.settings[key];
    });
    if (!changed.length) return changed;
    const wasChargesMode = this.chargesMode();
    const oldCharges = this.settings.powerupCharges;
    this.settings = { ...this.settings, ...patch };
    if (this.status === 'active' && wasChargesMode && this.chargesMode() && changed.includes('powerupCharges')) {
      // Changing the starting charges mid-game gives or takes the difference, so charges already spent stay spent.
      const delta = this.settings.powerupCharges - oldCharges;
      for (const p of this.players.values()) p.charges = Math.max(0, p.charges + delta);
    }
    if (this.status === 'active' && (changed.includes('powerupsEnabled') || changed.includes('powerupMode'))) {
      // Turning on charges mid-game hands out the starting charges; leaving pickups mode clears the map.
      if (this.chargesMode()) for (const p of this.players.values()) p.charges = Math.max(p.charges, this.settings.powerupCharges);
      if (!this.pickupsMode()) this.pickups = [];
      this.nextPickupAt = 0;
    }
    if (this.status === 'active' && changed.some((key) => key === 'headStartMs' || key === 'durationMs' || key === 'pingIntervalMs')) {
      this.huntStartsAt = this.startsAt + this.settings.headStartMs;
      this.endsAt = this.huntStartsAt + this.settings.durationMs;
      this.nextPingAt = this.pings.length ? this.pings[this.pings.length - 1].at + this.settings.pingIntervalMs : this.firstPingAt();
    }
    return changed;
  }

  private firstPingAt(): number {
    const { headStartMs, pingIntervalMs } = this.settings;
    return headStartMs > 0 ? this.startsAt + headStartMs : this.startsAt + pingIntervalMs;
  }

  start(): void {
    if (this.status !== 'lobby') throw new Error('already started');
    const roles = [...this.players.values()].map((p) => p.role);
    if (!roles.includes('hider')) throw new Error('need at least one hider');
    if (!roles.includes('seeker')) throw new Error('need at least one seeker');
    if (roles.includes('unassigned')) throw new Error('everyone needs a role');
    const t = this.now();
    this.status = 'active';
    this.startsAt = t;
    this.huntStartsAt = t + this.settings.headStartMs;
    this.endsAt = this.huntStartsAt + this.settings.durationMs;
    this.nextPingAt = this.firstPingAt();
    for (const p of this.players.values()) {
      p.startRole = p.role;
      p.charges = this.chargesMode() ? this.settings.powerupCharges : 0;
    }
    this.events.push({ type: 'started', at: t });
  }

  // ---- pause -------------------------------------------------------------

  pause(): GameEvent[] {
    if (this.status !== 'active' || this.paused) throw new Error('cannot pause');
    this.paused = true;
    this.pausedAt = this.now();
    const e: GameEvent = { type: 'paused', at: this.pausedAt };
    this.events.push(e);
    return [e];
  }

  /** Resume and shift every timer forward by the time spent paused. */
  resume(): GameEvent[] {
    if (this.status !== 'active' || !this.paused) throw new Error('not paused');
    const t = this.now();
    const d = t - this.pausedAt;
    this.paused = false;
    this.startsAt += d;
    this.huntStartsAt += d;
    this.endsAt += d;
    this.nextPingAt += d;
    if (this.freezeUntil) this.freezeUntil += d;
    if (this.nextPickupAt) this.nextPickupAt += d;
    for (const p of this.players.values()) {
      if (p.loc) p.loc.at += d;
      if (p.oobSince !== undefined) p.oobSince += d;
      if (p.radarUntil) p.radarUntil += d;
      for (const k of POWERS) if (p.powerCooldowns?.[k]) p.powerCooldowns[k]! += d;
    }
    const e: GameEvent = { type: 'resumed', at: t };
    this.events.push(e);
    return [e];
  }

  // ---- gameplay ----------------------------------------------------------

  /** Record a location. Runs the geofence rules. Returns new events. */
  onLocation(id: string, l: { lat: number; lng: number; acc?: number; speed?: number }): GameEvent[] {
    const p = this.players.get(id);
    if (!p || this.status === 'ended') return [];
    const t = this.now();
    p.loc = { lat: l.lat, lng: l.lng, acc: l.acc ?? 0, speed: l.speed ?? 0, at: t };
    const out: GameEvent[] = [];
    const { warnSeekers } = this.settings;
    if (this.status !== 'active' || this.paused || !this.hasZone() || p.role === 'referee' || p.role === 'unassigned') return out;
    out.push(...this.claimPickups(p, l.acc ?? 0));
    if (p.role === 'seeker' && !warnSeekers) {
      this.events.push(...out);
      return out;
    }

    const edge = this.zoneEdgeDistM(l); // negative inside
    const inside = edge <= 0;
    // Tolerate GPS noise: only "outside" when clearly outside, and for 2 samples in a row.
    const clearlyOutside = edge - (l.acc ?? 0) > 0;
    if (clearlyOutside) p.outStrikes++;
    else if (inside) p.outStrikes = 0;

    if (p.outStrikes >= 2 && p.oobSince === undefined) {
      p.oobSince = t;
      out.push({ type: 'oob_start', at: t, playerId: id, lat: l.lat, lng: l.lng, willConvert: p.role === 'hider' });
    } else if (inside && p.oobSince !== undefined) {
      p.oobSince = undefined;
      out.push({ type: 'oob_return', at: t, playerId: id });
    }
    this.events.push(...out);
    return out;
  }

  /** A seeker tags a hider. No proximity check by design. */
  tag(seekerId: string, hiderId: string): GameEvent[] {
    const s = this.players.get(seekerId);
    const h = this.players.get(hiderId);
    if (this.status !== 'active') throw new Error('game not active');
    if (this.paused) throw new Error('game is paused');
    if (!s || s.role !== 'seeker') throw new Error('only seekers can tag');
    if (!h || h.role !== 'hider') throw new Error('target is not a hider');
    if (this.now() < this.huntStartsAt) throw new Error('head start still running');
    if (this.earnedMode()) s.charges++;
    return this.finish([this.convert(h, 'tag', seekerId)]);
  }

  selfTag(hiderId: string): GameEvent[] {
    const h = this.players.get(hiderId);
    if (this.status !== 'active' || this.paused || !h || h.role !== 'hider' || !this.settings.hiderSelfTag) throw new Error('cannot self-tag');
    return this.finish([this.convert(h, 'self_tag')]);
  }

  /** Leader override. */
  forceSeeker(id: string): GameEvent[] {
    const h = this.players.get(id);
    if (this.status !== 'active' || !h || h.role !== 'hider') throw new Error('not an active hider');
    return this.finish([this.convert(h, 'leader')]);
  }

  manualPing(): GameEvent[] {
    if (this.status !== 'active' || this.paused) throw new Error('cannot ping now');
    return [this.makePing()];
  }

  endNow(): GameEvent[] {
    if (this.status !== 'active') return [];
    return this.end(this.hidersLeft() > 0 ? 'hiders' : 'seekers', 'leader');
  }

  /** Advance time-driven rules. Call about once per second. Returns new events. */
  tick(): GameEvent[] {
    if (this.status !== 'active' || this.paused) return [];
    const t = this.now();
    const out: GameEvent[] = [];

    // 1. Out-of-bounds timers: hiders who stay out past the grace period become seekers.
    for (const p of this.players.values()) {
      if (p.role === 'hider' && p.oobSince !== undefined && t - p.oobSince >= this.settings.graceMs) {
        out.push(this.convert(p, 'out_of_bounds'));
      }
    }

    // 2. Dark hiders: no location for too long (airplane mode, app killed).
    const dark = this.settings.darkHiderMs;
    if (dark > 0) {
      for (const p of this.players.values()) {
        const lastSeen = Math.max(p.loc?.at ?? 0, this.startsAt);
        if (p.role === 'hider' && t - lastSeen >= dark) out.push(this.convert(p, 'dark'));
      }
    }

    // 3. Zone shrink. Missed steps (e.g. after a restart) collapse into one event.
    const step = this.zoneStepAt(t);
    if (step !== this.zoneStep) {
      const grew = step < this.zoneStep;
      this.zoneStep = step;
      if (!grew && step > 0) {
        const z = this.zone(t);
        const e: GameEvent = {
          type: 'zone_shrink',
          at: t,
          step,
          radiusM: z.radiusM,
          nextRadiusM: z.nextRadiusM,
          nextShrinkAt: z.nextShrinkAt,
          pct: Math.round((z.radiusM / this.settings.radiusM) * 100), // size as a share of the original
        };
        this.events.push(e);
        out.push(e);
      }
    }

    // 4. Ping: ONE ping carrying everyone's positions, sent to everyone.
    //    If we're late (e.g. after a server restart) missed pings collapse into one.
    if (t >= this.nextPingAt && this.nextPingAt < this.endsAt) {
      out.push(this.makePing());
      // Earned mode: every hider still free at a scheduled hunt ping earns a charge.
      if (this.earnedMode() && t >= this.huntStartsAt) for (const p of this.players.values()) if (p.role === 'hider') p.charges++;
      const step = this.settings.pingIntervalMs;
      while (this.nextPingAt <= t) this.nextPingAt += step;
    }

    // 5. Pickups: keep a few loot spots inside the zone during the hunt.
    out.push(...this.tickPickups(t));

    return this.finish(out);
  }

  /** A ping. Hiders' Ghost and Decoy apply to the next ping seekers see, and are used up by it. */
  private makePing(seekersOnly = false): GameEvent {
    const t = this.now();
    const seq = this.pings.length + 1;
    const positions: PingPosition[] = [];
    for (const p of this.players.values()) {
      if (!p.loc || p.role === 'referee') continue;
      const pos: PingPosition = { id: p.id, lat: p.loc.lat, lng: p.loc.lng, at: p.loc.at };
      if (p.role === 'hider' && p.ghostPending) {
        pos.ghost = true;
        p.ghostPending = false;
      } else if (p.role === 'hider' && p.decoyPending) {
        // The hider's chosen spot, unless the zone has since shrunk past it: then a random believable one.
        const chosen = p.decoyAt && (!this.hasZone() || this.zoneEdgeDistM(p.decoyAt) <= 0) ? p.decoyAt : undefined;
        pos.decoy = chosen ?? this.decoySpot(p.loc);
        p.decoyPending = false;
        p.decoyAt = undefined;
      }
      positions.push(pos);
    }
    const ping: Ping = { seq, at: t, positions };
    if (seekersOnly) ping.seekersOnly = true;
    this.pings.push(ping);
    const e: GameEvent = seekersOnly
      ? { type: 'ping', at: t, seq, seekersOnly: true, audience: 'seeker' }
      : { type: 'ping', at: t, seq, number: this.pings.filter((x) => !x.seekersOnly).length };
    this.events.push(e);
    return e;
  }

  /** A believable fake spot 50-120 m away, kept inside the zone when possible. */
  private decoySpot(l: { lat: number; lng: number }): { lat: number; lng: number } {
    let best = l;
    for (let i = 0; i < 12; i++) {
      const d = DECOY_MIN_M + this.rng() * (DECOY_MAX_M - DECOY_MIN_M);
      const spot = offsetM(l, d, this.rng() * 2 * Math.PI);
      best = spot;
      if (!this.hasZone() || this.zoneEdgeDistM(spot) <= 0) break;
    }
    return best;
  }

  // ---- power-ups -----------------------------------------------------------

  private chargesMode() {
    return this.settings.powerupsEnabled && this.settings.powerupMode === 'charges';
  }
  private earnedMode() {
    return this.settings.powerupsEnabled && this.settings.powerupMode === 'earned';
  }
  private pickupsMode() {
    return this.settings.powerupsEnabled && this.settings.powerupMode === 'pickups' && this.hasZone();
  }

  usePowerup(id: string, power: unknown, spot?: { lat: number; lng: number }): GameEvent[] {
    const p = this.players.get(id);
    const s = this.settings;
    if (this.status !== 'active' || this.paused) throw new Error('power-ups only work during the game');
    if (!s.powerupsEnabled) throw new Error('power-ups are turned off');
    if (!isPower(power) || !s.powerups.includes(power)) throw new Error('that power-up is turned off');
    const role = POWER_ROLE[power];
    if (!p || p.role !== role) throw new Error(`only ${role}s can use that power-up`);
    const t = this.now();
    if (t < this.huntStartsAt) throw new Error('power-ups unlock when the head start ends');
    if (p.charges < 1) throw new Error('no power-up charges left');
    if ((p.powerCooldowns?.[power] ?? 0) > t) throw new Error('that power-up is recharging');

    // Everyone is told who used what. Only Proximity sense's result stays with the seekers.
    const e: Extract<GameEvent, { type: 'powerup' }> = { type: 'powerup', at: t, playerId: id, power };
    const extra: GameEvent[] = [];
    switch (power) {
      case 'ghost':
        if (p.ghostUsed) throw new Error('Ghost can only be used once per game');
        p.ghostUsed = true;
        p.ghostPending = true;
        p.decoyPending = false;
        break;
      case 'decoy':
        if (p.decoyPending || p.ghostPending) throw new Error('you already have a ping trick ready');
        if (spot && this.hasZone() && this.zoneEdgeDistM(spot) > 0) throw new Error('put the decoy inside the play area');
        p.decoyPending = true;
        p.decoyAt = spot ? { lat: spot.lat, lng: spot.lng } : undefined;
        break;
      case 'radar':
        p.radarUntil = t + RADAR_MS;
        e.until = p.radarUntil;
        break;
      case 'zone_delay': {
        const z = this.zone(t);
        if (z.nextShrinkAt === null) throw new Error('the zone has no shrink coming');
        this.zoneDelays.push({ fromStep: z.step + 1, ms: ZONE_DELAY_MS });
        e.nextShrinkAt = this.zone(t).nextShrinkAt;
        break;
      }
      case 'pulse':
        break; // ping is made below, after the event, so it lands in order
      case 'sense':
        if (!p.loc) throw new Error('your location is needed for that');
        e.near = [...this.players.values()].some((h) => h.role === 'hider' && h.loc && haversineM(p.loc!, h.loc) <= SENSE_RADIUS_M);
        break;
      case 'freeze':
        if (this.freezeUntil > t) throw new Error('Freeze is already active');
        this.freezeUntil = t + FREEZE_MS;
        e.until = this.freezeUntil;
        break;
    }
    p.charges--;
    p.powerCooldowns = { ...p.powerCooldowns, [power]: t + (s.powerupCooldownsMs?.[power] ?? POWERUP_COOLDOWN_MS) };
    this.events.push(e);
    if (power === 'pulse') extra.push(this.makePing(true));
    return [e, ...extra];
  }

  private maxPickups(): number {
    let n = 0;
    for (const p of this.players.values()) if (p.role === 'hider' || p.role === 'seeker') n++;
    return Math.min(6, Math.max(2, Math.ceil(n / 3)));
  }

  private tickPickups(t: number): GameEvent[] {
    if (!this.pickupsMode() || t < this.huntStartsAt) return [];
    this.pickups = this.pickups.filter((k) => this.zoneEdgeDistM(k, t) <= 0); // the zone closed over them
    if (t < this.nextPickupAt) return [];
    const max = this.maxPickups();
    const want = this.nextPickupAt === 0 ? max : 1;
    this.nextPickupAt = t + PICKUP_INTERVAL_MS;
    let count = 0;
    while (count < want && this.pickups.length < max) {
      const spot = this.randomSpotInZone(t);
      if (!spot) break;
      this.pickups.push({ id: `k${++this.pickupSeq}`, lat: spot.lat, lng: spot.lng, at: t });
      count++;
    }
    if (!count) return [];
    const e: GameEvent = { type: 'pickups_spawned', at: t, count };
    this.events.push(e);
    return [e];
  }

  /** A random spot comfortably inside the current zone (not hugging the edge). */
  private randomSpotInZone(t: number): LL | null {
    const r = this.zoneRadiusM(t);
    const poly = this.zonePolygon(this.zoneStepAt(t));
    if (!poly) return offsetM(this.settings.center!, r * 0.85 * Math.sqrt(this.rng()), this.rng() * 2 * Math.PI);
    const b = bounds(poly);
    const margin = Math.min(15, r * 0.15);
    for (let i = 0; i < 60; i++) {
      const p = { lat: b.minLat + this.rng() * (b.maxLat - b.minLat), lng: b.minLng + this.rng() * (b.maxLng - b.minLng) };
      if (signedDistToPolygonM(poly, p) <= -margin) return p;
    }
    return null;
  }

  /** Walking over a loot spot (within 20 m, allowing some GPS error) gives a charge. Not pushed to events here. */
  private claimPickups(p: EPlayer, acc: number): GameEvent[] {
    if (!this.pickupsMode() || !p.loc || this.now() < this.huntStartsAt) return [];
    if (p.role !== 'hider' && p.role !== 'seeker') return [];
    const out: GameEvent[] = [];
    this.pickups = this.pickups.filter((k) => {
      if (haversineM(p.loc!, k) - Math.min(acc, 10) > PICKUP_RADIUS_M) return true;
      p.charges++;
      out.push({ type: 'pickup_claimed', at: this.now(), playerId: p.id, pickupId: k.id });
      return false;
    });
    return out;
  }

  // ---- shrinking zone ------------------------------------------------------

  /**
   * Zone steps are a pure function of time and settings, so pausing (timers shift on resume),
   * restoring from a snapshot, and changing settings mid-game all stay consistent.
   */
  private zoneClock(): number {
    if (this.status === 'ended') return this.endedAt;
    return this.paused ? this.pausedAt : this.now();
  }

  /** When shrink k (1-based) happens, including any Zone delay power-ups. */
  private shrinkAt(k: number): number {
    let at = this.huntStartsAt + this.settings.shrinkStartMs + (k - 1) * this.settings.shrinkIntervalMs;
    for (const d of this.zoneDelays) if (k >= d.fromStep) at += d.ms;
    return at;
  }

  /** Number of shrinks that have happened by time t (capped so the radius stops at the minimum). */
  private zoneStepAt(t: number): number {
    const s = this.settings;
    if (!s.shrinkEnabled || this.status === 'lobby') return 0;
    const last = Math.min(t, this.endsAt - 1);
    const max = this.maxZoneSteps();
    let k = 0;
    while (k < max && this.shrinkAt(k + 1) <= last) k++;
    return k;
  }

  private radiusForStep(k: number): number {
    const { radiusM, shrinkPct, shrinkMinRadiusM } = this.settings;
    const floor = Math.min(shrinkMinRadiusM, radiusM);
    return Math.max(floor, Math.round(radiusM * (1 - shrinkPct / 100) ** k));
  }

  /** Steps until the radius reaches its floor; further steps change nothing. */
  private maxZoneSteps(): number {
    let k = 0;
    while (k < 1000 && this.radiusForStep(k + 1) < this.radiusForStep(k)) k++;
    return k;
  }

  hasZone(): boolean {
    const s = this.settings;
    return s.shape === 'circle' ? !!s.center : (s.polygon?.length ?? 0) >= 3;
  }

  /** The drawn shape after `step` shrinks, scaled toward its centroid. Null for circles. */
  zonePolygon(step: number): LL[] | null {
    const s = this.settings;
    if (s.shape === 'circle' || !s.polygon || s.polygon.length < 3) return null;
    if (step === 0) return s.polygon;
    return scalePolygon(s.polygon, polygonCentroid(s.polygon), this.radiusForStep(step) / s.radiusM);
  }

  /** Meters from the zone's edge: negative inside, positive outside. */
  zoneEdgeDistM(p: LL, t = this.zoneClock()): number {
    const step = this.zoneStepAt(t);
    const poly = this.zonePolygon(step);
    if (poly) return signedDistToPolygonM(poly, p);
    return haversineM(this.settings.center!, p) - this.radiusForStep(step);
  }

  /** Current play-area radius, accounting for shrinks. */
  zoneRadiusM(t = this.zoneClock()): number {
    return this.radiusForStep(this.zoneStepAt(t));
  }

  zone(t = this.zoneClock()) {
    const step = this.zoneStepAt(t);
    const radiusM = this.radiusForStep(step);
    let nextShrinkAt: number | null = null;
    let nextRadiusM: number | null = null;
    if (this.settings.shrinkEnabled && this.status !== 'ended' && step < this.maxZoneSteps()) {
      const at = this.shrinkAt(step + 1);
      if (at < this.endsAt) {
        nextShrinkAt = at;
        nextRadiusM = this.radiusForStep(step + 1);
      }
    }
    return {
      step,
      radiusM,
      nextRadiusM,
      nextShrinkAt,
      polygon: this.zonePolygon(step),
      nextPolygon: nextShrinkAt === null ? null : this.zonePolygon(step + 1),
    };
  }

  // ---- visibility (anti-cheat) -------------------------------------------

  /**
   * Filter live locations by role and the leader's visibility settings.
   * At each ping, everyone gets everyone.
   */
  viewFor(id: string) {
    const me = this.players.get(id);
    if (!me) throw new Error('no such player');
    const s = this.settings;
    const t = this.now();
    const radar = me.role === 'hider' && (me.radarUntil ?? 0) > t;
    const frozen = this.freezeUntil > t;
    const canHiderSeeSeeker = (p: EPlayer) => (s.hidersSeeSeekers || radar) && me.role === 'hider' && p.role === 'seeker';
    const canSeeLive = (p: EPlayer) => {
      if (me.role === 'referee') return true;
      if (p.id === me.id) return true;
      if (frozen && me.role === 'seeker' && p.role === 'hider') return true;
      if (me.role === 'seeker' && !s.seekersSeeEachOther) return false;
      return p.role === me.role || canHiderSeeSeeker(p);
    };
    const canSeeSpeed = (p: EPlayer) =>
      p.id === me.id || me.role === 'referee' || this.status === 'ended' || (s.showTeamSpeed && p.role === me.role) || canHiderSeeSeeker(p);
    const live = [...this.players.values()]
      .filter((p) => p.loc && p.role !== 'referee' && (canSeeLive(p) || this.status === 'ended'))
      .map((p) => ({
        id: p.id,
        lat: p.loc!.lat,
        lng: p.loc!.lng,
        speed: canSeeSpeed(p) ? p.loc!.speed : null,
        at: p.loc!.at,
      }));
    return {
      status: this.status,
      role: me.role,
      paused: this.paused,
      timing: { startsAt: this.startsAt, huntStartsAt: this.huntStartsAt, endsAt: this.endsAt, nextPingAt: this.nextPingAt },
      settings: this.settings,
      zone: this.zone(),
      roster: [...this.players.values()].map((p) => ({ id: p.id, name: p.name, color: p.color, role: p.role, isLeader: p.isLeader })),
      hidersLeft: this.hidersLeft(),
      live,
      lastPing: this.pingFor(me),
      winner: this.winner ?? null,
      powerups: s.powerupsEnabled
        ? {
            charges: me.charges,
            cooldowns: Object.fromEntries(POWERS.map((k) => [k, me.powerCooldowns?.[k] ?? 0])),
            // Older apps show one shared cooldown: the latest of them.
            cooldownUntil: Math.max(0, ...POWERS.map((k) => me.powerCooldowns?.[k] ?? 0)),
            ghostUsed: !!me.ghostUsed,
            ghostPending: !!me.ghostPending,
            decoyPending: !!me.decoyPending,
            decoyAt: me.decoyPending ? (me.decoyAt ?? null) : null, // only ever sent to the hider who placed it
            radarUntil: me.radarUntil ?? 0,
            freezeUntil: this.freezeUntil,
            pickups: this.pickups.map(({ id, lat, lng }) => ({ id, lat, lng })),
          }
        : null,
    };
  }

  /**
   * The latest ping this player may see. Hiders don't see seekers' Pulses, and seekers see
   * Ghosted hiders left out and Decoyed hiders at their fake spot.
   */
  private pingFor(me: EPlayer): Ping | null {
    const truth = me.role === 'referee' || me.role === 'hider' || this.status === 'ended';
    const seesPulses = me.role === 'seeker' || me.role === 'referee' || this.status === 'ended';
    for (let i = this.pings.length - 1; i >= 0; i--) {
      const ping = this.pings[i];
      if (ping.seekersOnly && !seesPulses) continue;
      const positions: PingPosition[] = [];
      for (const pos of ping.positions) {
        if (!truth && pos.ghost) continue;
        const spot = !truth && pos.decoy ? pos.decoy : pos;
        positions.push({ id: pos.id, lat: spot.lat, lng: spot.lng, at: pos.at });
      }
      return { seq: ping.seq, at: ping.at, ...(ping.seekersOnly ? { seekersOnly: true } : {}), positions };
    }
    return null;
  }

  // ---- internals ---------------------------------------------------------

  hidersLeft(): number {
    let n = 0;
    for (const p of this.players.values()) if (p.role === 'hider') n++;
    return n;
  }

  private convert(p: EPlayer, reason: ConvertReason, by?: string): GameEvent {
    p.role = 'seeker';
    p.oobSince = undefined;
    p.outStrikes = 0;
    p.convertedAt = this.now();
    p.convertedBy = by;
    p.ghostPending = false;
    p.decoyPending = false;
    p.decoyAt = undefined;
    p.radarUntil = undefined;
    const e: GameEvent = { type: 'converted', at: this.now(), playerId: p.id, reason, by };
    this.events.push(e);
    return e;
  }

  /** After any change, check win conditions. Returns events plus an `ended` event if the game ended. */
  private finish(out: GameEvent[]): GameEvent[] {
    if (this.status !== 'active') return out;
    if (this.hidersLeft() === 0) return [...out, ...this.end('seekers', 'all_tagged')];
    if (!this.paused && this.now() >= this.endsAt) return [...out, ...this.end('hiders', 'time')];
    return out;
  }

  private end(winner: 'hiders' | 'seekers', reason: 'time' | 'all_tagged' | 'leader'): GameEvent[] {
    this.status = 'ended';
    this.winner = winner;
    this.endedAt = this.now();
    const e: GameEvent = { type: 'ended', at: this.endedAt, winner, reason };
    this.events.push(e);
    return [e];
  }

  // ---- persistence (for restart recovery) ---------------------------------

  toJSON() {
    return {
      status: this.status,
      settings: this.settings,
      players: [...this.players.values()],
      pings: this.pings,
      events: this.events,
      startsAt: this.startsAt,
      huntStartsAt: this.huntStartsAt,
      endsAt: this.endsAt,
      nextPingAt: this.nextPingAt,
      endedAt: this.endedAt,
      paused: this.paused,
      pausedAt: this.pausedAt,
      winner: this.winner ?? null,
      zoneStep: this.zoneStep,
      zoneDelays: this.zoneDelays,
      freezeUntil: this.freezeUntil,
      pickups: this.pickups,
      nextPickupAt: this.nextPickupAt,
      pickupSeq: this.pickupSeq,
    };
  }

  static fromJSON(d: any, now: () => number = Date.now, rng: () => number = Math.random): GameEngine {
    const g = new GameEngine(now, rng, d.settings);
    g.settings.powerupCooldownsMs = { ...DEFAULT_SETTINGS.powerupCooldownsMs, ...d.settings?.powerupCooldownsMs };
    g.status = d.status;
    for (const { powerCooldownUntil, ...p } of d.players) {
      // Snapshots from before per-power cooldowns had one shared cooldown: apply it to every power-up.
      const legacy = powerCooldownUntil ? Object.fromEntries(POWERS.map((k) => [k, powerCooldownUntil])) : undefined;
      g.players.set(p.id, { charges: 0, ...(legacy ? { powerCooldowns: legacy } : {}), ...p });
    }
    g.pings = d.pings ?? [];
    g.events = d.events ?? [];
    g.startsAt = d.startsAt;
    g.huntStartsAt = d.huntStartsAt;
    g.endsAt = d.endsAt;
    g.nextPingAt = d.nextPingAt;
    g.endedAt = d.endedAt ?? 0;
    g.paused = !!d.paused;
    g.pausedAt = d.pausedAt ?? 0;
    g.winner = d.winner ?? undefined;
    g.zoneStep = d.zoneStep ?? 0;
    g.zoneDelays = d.zoneDelays ?? [];
    g.freezeUntil = d.freezeUntil ?? 0;
    g.pickups = d.pickups ?? [];
    g.nextPickupAt = d.nextPickupAt ?? 0;
    g.pickupSeq = d.pickupSeq ?? 0;
    return g;
  }

  /**
   * After a restore the server was down for an unknown time. Give everyone a fair fresh start
   * for time-based rules: dark-hider and out-of-bounds timers restart from now.
   */
  resetTimersAfterRestore(): void {
    const t = this.now();
    for (const p of this.players.values()) {
      if (p.loc) p.loc.at = t;
      p.oobSince = undefined;
      p.outStrikes = 0;
    }
    if (this.paused) this.pausedAt = t;
  }
}

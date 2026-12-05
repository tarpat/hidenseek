import test from 'node:test';
import assert from 'node:assert/strict';
import { GameEngine, haversineM } from '../src/engine';

const MIN = 60_000;
const CENTER = { lat: 30.2849, lng: -97.7341 };
// ~0.001 deg lat ≈ 111 m
const at = (metersNorth: number) => ({ lat: CENTER.lat + metersNorth / 111_000, lng: CENTER.lng, acc: 3 });

function setup(opts: Partial<ConstructorParameters<typeof GameEngine>[2]> = {}) {
  let t = 1_000_000;
  const clock = { now: () => t, advance: (ms: number) => (t += ms), set: (v: number) => (t = v) };
  const g = new GameEngine(clock.now, () => 0.5, { center: CENTER, radiusM: 200, ...opts });
  g.addPlayer('L', 'Leader', '#f00', true);
  g.addPlayer('H1', 'Hider1', '#0f0');
  g.addPlayer('H2', 'Hider2', '#00f');
  g.addPlayer('S1', 'Seeker1', '#ff0');
  g.setRole('L', 'seeker');
  g.setRole('H1', 'hider');
  g.setRole('H2', 'hider');
  g.setRole('S1', 'seeker');
  return { g, clock };
}
const locAll = (g: GameEngine) => {
  g.onLocation('L', at(0));
  g.onLocation('H1', at(50));
  g.onLocation('H2', at(60));
  g.onLocation('S1', at(10));
};

test('haversine is roughly right', () => {
  assert.ok(Math.abs(haversineM(CENTER, at(111)) - 111) < 1);
});

test('cannot start without a hider and a seeker, or with unassigned players', () => {
  const g = new GameEngine();
  g.addPlayer('a', 'a', '#fff');
  assert.throws(() => g.start(), /hider/);
  g.setRole('a', 'hider');
  assert.throws(() => g.start(), /seeker/);
  g.addPlayer('b', 'b', '#fff');
  assert.throws(() => g.start(), /seeker/);
  g.setRole('b', 'seeker');
  g.addPlayer('c', 'c', '#fff');
  assert.throws(() => g.start(), /role/);
});

test('players choose their own role only in the lobby and only when the leader allows it', () => {
  const g = new GameEngine();
  g.addPlayer('L', 'L', '#fff', true);
  g.addPlayer('a', 'a', '#fff');
  g.addPlayer('b', 'b', '#fff');
  assert.throws(() => g.chooseRole('a', 'hider'), /leader assigns/);
  g.updateSettings({ rolePick: true });
  g.chooseRole('a', 'hider');
  g.chooseRole('b', 'seeker');
  assert.equal(g.players.get('a')!.role, 'hider');
  assert.throws(() => g.chooseRole('a', 'referee'), /hider or seeker/);
  g.chooseRole('a', 'unassigned');
  g.chooseRole('a', 'hider');
  // A referee the leader appointed can't switch themselves out of it.
  g.setRole('b', 'referee');
  assert.throws(() => g.chooseRole('b', 'seeker'), /referee/);
  // The leader overrides choices.
  g.setRole('b', 'seeker');
  g.chooseRole('L', 'seeker');
  g.start();
  assert.throws(() => g.chooseRole('a', 'seeker'), /before the game starts/);
});

test('timeline: 5 min head start, first ping at 5:00, every 5 min, ends at 35:00', () => {
  const { g, clock } = setup();
  const t0 = clock.now();
  g.start();
  assert.equal(g.huntStartsAt, t0 + 5 * MIN);
  assert.equal(g.endsAt, t0 + 35 * MIN);
  locAll(g);

  const pingTimes: number[] = [];
  for (let s = 1; s <= 35 * 60; s++) {
    clock.advance(1000);
    // Everyone keeps reporting so nobody is treated as "dark".
    if (s % 30 === 0) locAll(g);
    for (const e of g.tick()) if (e.type === 'ping') pingTimes.push((e.at - t0) / MIN);
  }
  assert.deepEqual(pingTimes, [5, 10, 15, 20, 25, 30]);
  assert.equal(g.status, 'ended');
  assert.equal(g.winner, 'hiders');
});

test('every ping contains everyone, and is the same for every player', () => {
  const { g, clock } = setup();
  g.start();
  locAll(g);
  clock.advance(5 * MIN);
  g.tick();
  const ping = g.pings[0];
  assert.equal(ping.positions.length, 4);
  for (const id of ['L', 'H1', 'H2', 'S1']) assert.deepEqual(g.viewFor(id).lastPing, ping);
});

test('between pings: hiders see only live hiders, seekers only live seekers', () => {
  const { g } = setup();
  g.start();
  locAll(g);
  const ids = (v: ReturnType<GameEngine['viewFor']>) => v.live.map((p) => p.id).sort();
  assert.deepEqual(ids(g.viewFor('H1')), ['H1', 'H2']);
  assert.deepEqual(ids(g.viewFor('S1')), ['L', 'S1']);
  assert.equal(g.viewFor('H1').lastPing, null); // nothing from the other side before the first ping
});

test('a tagged hider gets seeker view only, and never sees hiders live again', () => {
  const { g, clock } = setup({ headStartMs: 0 });
  g.start();
  locAll(g);
  g.tag('S1', 'H1');
  const v = g.viewFor('H1');
  assert.equal(v.role, 'seeker');
  assert.deepEqual(v.live.map((p) => p.id).sort(), ['H1', 'L', 'S1']);
  assert.equal(v.hidersLeft, 1);
  clock.advance(1);
});

test('tagging is blocked during the head start, then works, and the last tag ends the game', () => {
  const { g, clock } = setup();
  g.start();
  locAll(g);
  assert.throws(() => g.tag('S1', 'H1'), /head start/);
  clock.advance(5 * MIN);
  assert.throws(() => g.tag('H2', 'H1'), /only seekers/);
  assert.throws(() => g.tag('S1', 'L'), /not a hider/);
  g.tag('S1', 'H1');
  assert.equal(g.status, 'active');
  const ev = g.tag('S1', 'H2');
  assert.ok(ev.some((e) => e.type === 'ended' && e.winner === 'seekers' && e.reason === 'all_tagged'));
  assert.equal(g.status, 'ended');
});

test('out of bounds needs 2 clear samples; hider converts after grace; returning cancels', () => {
  const { g, clock } = setup();
  g.start();
  locAll(g);
  let ev = g.onLocation('H1', at(400)); // 1st sample outside
  assert.equal(ev.length, 0);
  ev = g.onLocation('H1', at(400)); // 2nd sample outside
  assert.equal(ev[0].type, 'oob_start');
  // Re-enter in time
  clock.advance(30_000);
  ev = g.onLocation('H1', at(100));
  assert.equal(ev[0].type, 'oob_return');
  clock.advance(2 * MIN);
  g.onLocation('H1', at(100));
  assert.equal(g.players.get('H1')!.role, 'hider');

  // Leave again and stay out
  g.onLocation('H2', at(400));
  g.onLocation('H2', at(400));
  clock.advance(59_000);
  g.onLocation('H2', at(400));
  assert.equal(
    g.tick().some((e) => e.type === 'converted'),
    false,
  );
  clock.advance(2000);
  g.onLocation('H2', at(400));
  const conv = g.tick().find((e) => e.type === 'converted');
  assert.ok(conv && conv.type === 'converted' && conv.reason === 'out_of_bounds');
  assert.equal(g.players.get('H2')!.role, 'seeker');
});

test('GPS noise: a poor-accuracy fix near the edge does not count as outside', () => {
  const { g } = setup();
  g.start();
  locAll(g);
  const edge = { ...at(210), acc: 50 }; // 210 m away but ±50 m, so possibly inside
  g.onLocation('H1', edge);
  assert.equal(g.onLocation('H1', edge).length, 0);
});

test('seekers who leave get a warning but are never converted', () => {
  const { g, clock } = setup();
  g.start();
  locAll(g);
  g.onLocation('S1', at(500));
  const ev = g.onLocation('S1', at(500));
  assert.equal(ev[0].type, 'oob_start');
  clock.advance(10 * MIN);
  g.onLocation('S1', at(500));
  g.tick();
  assert.equal(g.players.get('S1')!.role, 'seeker');
});

test('hider who goes dark for 2 min is converted; setting 0 turns it off', () => {
  const a = setup();
  a.g.start();
  locAll(a.g);
  a.clock.advance(2 * MIN - 1000);
  a.g.onLocation('H2', at(60)); // H2 keeps reporting
  a.g.onLocation('S1', at(10));
  a.g.tick();
  assert.equal(a.g.players.get('H1')!.role, 'hider');
  a.clock.advance(1000);
  const ev = a.g.tick();
  assert.ok(ev.some((e) => e.type === 'converted' && e.playerId === 'H1' && e.reason === 'dark'));
  assert.equal(a.g.players.get('H2')!.role, 'hider');

  const b = setup({ darkHiderMs: 0 });
  b.g.start();
  locAll(b.g);
  b.clock.advance(20 * MIN);
  b.g.tick();
  assert.equal(b.g.players.get('H1')!.role, 'hider');
});

test('late pings (e.g. after a server restart) collapse into one', () => {
  const { g, clock } = setup({ darkHiderMs: 0 });
  g.start();
  locAll(g);
  clock.advance(18 * MIN); // missed pings at 5, 10, 15
  const pings = g.tick().filter((e) => e.type === 'ping');
  assert.equal(pings.length, 1);
  assert.equal(g.nextPingAt, g.startsAt + 20 * MIN);
});

test('changing settings mid-game moves the end time', () => {
  const { g } = setup();
  g.start();
  g.updateSettings({ durationMs: 10 * MIN });
  assert.equal(g.endsAt, g.startsAt + 15 * MIN);
  g.updateSettings({ headStartMs: 2 * MIN });
  assert.equal(g.huntStartsAt, g.startsAt + 2 * MIN);
});

test('zero head start: first ping after one interval', () => {
  const { g } = setup({ headStartMs: 0 });
  g.start();
  assert.equal(g.nextPingAt, g.startsAt + 5 * MIN);
});

test('random assignment makes the requested number of seekers and skips referees', () => {
  const g = new GameEngine(Date.now, () => 0.3);
  for (const id of 'abcdefg') g.addPlayer(id, id, '#fff');
  g.setRole('a', 'referee');
  g.assignRandom(2);
  const roles = [...g.players.values()].map((p) => p.role);
  assert.equal(roles.filter((r) => r === 'seeker').length, 2);
  assert.equal(roles.filter((r) => r === 'hider').length, 4);
  assert.equal(g.players.get('a')!.role, 'referee');
});

test('referee sees everyone live, and nobody can mutate state after the game ends', () => {
  const { g } = setup();
  g.setRole('L', 'referee');
  g.start();
  locAll(g);
  assert.equal(g.viewFor('L').live.length, 3); // referee isn't a tracked player
  g.endNow();
  assert.equal(g.status, 'ended');
  assert.throws(() => g.tag('S1', 'H1'), /not active/);
  assert.deepEqual(g.onLocation('H1', at(0)), []);
});

test('zone shrink: off by default, radius never changes', () => {
  const { g, clock } = setup();
  g.start();
  clock.advance(30 * MIN);
  assert.equal(g.zoneRadiusM(), 200);
  assert.equal(g.zone().nextShrinkAt, null);
});

test('zone shrink: steps on schedule, stops at the minimum, and moves the boundary', () => {
  // 1 min head start, 20 min hunt; first shrink 2 min into the hunt, then every 3 min, -50% each, min 60 m.
  const { g, clock } = setup({
    headStartMs: MIN,
    durationMs: 20 * MIN,
    pingIntervalMs: 60 * MIN,
    darkHiderMs: 0,
    shrinkEnabled: true,
    shrinkStartMs: 2 * MIN,
    shrinkIntervalMs: 3 * MIN,
    shrinkPct: 50,
    shrinkMinRadiusM: 60,
  });
  g.start();
  locAll(g);
  const firstShrink = g.huntStartsAt + 2 * MIN;
  assert.deepEqual(g.zone(), { step: 0, radiusM: 200, nextRadiusM: 100, nextShrinkAt: firstShrink, polygon: null, nextPolygon: null });

  const shrinks: { at: number; radiusM: number }[] = [];
  for (let s = 0; s < 15 * 60; s++) {
    clock.advance(1000);
    for (const e of g.tick()) if (e.type === 'zone_shrink') shrinks.push({ at: e.at, radiusM: e.radiusM });
  }
  // 200 -> 100 -> 60 (floor), then no more events.
  assert.deepEqual(shrinks, [
    { at: firstShrink, radiusM: 100 },
    { at: firstShrink + 3 * MIN, radiusM: 60 },
  ]);
  assert.equal(g.zone().nextShrinkAt, null);

  // H1 is 50 m out: still inside. H2 at 80 m is now outside the 60 m zone.
  g.onLocation('H2', at(80));
  const ev = g.onLocation('H2', at(80));
  assert.ok(ev.some((e) => e.type === 'oob_start' && e.playerId === 'H2'));
  assert.deepEqual(g.onLocation('H1', at(50)), []);
});

test('zone shrink: pause freezes the schedule and missed steps collapse into one event', () => {
  const { g, clock } = setup({
    headStartMs: 0,
    durationMs: 60 * MIN,
    pingIntervalMs: 60 * MIN,
    darkHiderMs: 0,
    shrinkEnabled: true,
    shrinkStartMs: MIN,
    shrinkIntervalMs: MIN,
    shrinkPct: 10,
    shrinkMinRadiusM: 10,
  });
  g.start();
  clock.advance(30_000);
  g.pause();
  clock.advance(10 * MIN);
  assert.equal(g.zoneRadiusM(), 200, 'no shrink while paused');
  g.resume();
  assert.equal(g.zone().nextShrinkAt, clock.now() + 30_000);

  // Jump 3 minutes without ticking: three steps (at +0.5, +1.5, +2.5) are due, one event is emitted.
  clock.advance(3 * MIN);
  const ev = g.tick().filter((e) => e.type === 'zone_shrink');
  assert.equal(ev.length, 1);
  assert.equal(g.zoneRadiusM(), Math.round(200 * 0.9 ** 3));

  // Survives a snapshot round trip.
  const g2 = GameEngine.fromJSON(JSON.parse(JSON.stringify(g.toJSON())), clock.now);
  assert.equal(g2.zoneRadiusM(), g.zoneRadiusM());
  assert.deepEqual(
    g2.tick().filter((e) => e.type === 'zone_shrink'),
    [],
  );
});

test('zone shrink: settings are clamped', async () => {
  const { sanitizeSettings } = await import('../src/engine');
  assert.deepEqual(sanitizeSettings({ shrinkEnabled: true, shrinkPct: 500, shrinkIntervalMs: 1, shrinkMinRadiusM: 0, shrinkStartMs: -5 }), {
    shrinkEnabled: true,
    shrinkPct: 90,
    shrinkIntervalMs: 30_000,
    shrinkMinRadiusM: 10,
    shrinkStartMs: 0,
  });
});

// ---- power-ups ------------------------------------------------------------------

const POWER_OPTS = { headStartMs: MIN, durationMs: 30 * MIN, pingIntervalMs: 5 * MIN, darkHiderMs: 0, powerupsEnabled: true, powerupCharges: 3 } as const;
function startHunt(opts: Record<string, unknown> = {}) {
  const r = setup({ ...POWER_OPTS, ...opts } as any);
  r.g.start();
  locAll(r.g);
  r.clock.advance(MIN); // head start over
  return r;
}

test('power-ups: off by default, gated by role, head start, charges and cooldown', () => {
  const off = setup();
  off.g.start();
  off.clock.advance(6 * MIN);
  assert.throws(() => off.g.usePowerup('S1', 'pulse'), /turned off/);
  assert.equal(off.g.viewFor('S1').powerups, null);

  const { g, clock } = setup({ ...POWER_OPTS, powerupCharges: 2 } as any);
  g.start();
  locAll(g);
  assert.throws(() => g.usePowerup('S1', 'pulse'), /head start/);
  clock.advance(MIN);
  assert.throws(() => g.usePowerup('H1', 'pulse'), /only seekers/);
  assert.throws(() => g.usePowerup('S1', 'radar'), /only hiders/);
  assert.throws(() => g.usePowerup('S1', 'nope'), /turned off/);
  g.usePowerup('S1', 'sense');
  assert.throws(() => g.usePowerup('S1', 'sense'), /recharging/);
  g.usePowerup('S1', 'pulse'); // each power-up has its own cooldown
  clock.advance(MIN);
  assert.throws(() => g.usePowerup('S1', 'sense'), /no power-up charges/);
  assert.equal(g.viewFor('S1').powerups!.charges, 0);
});

test('power-ups: each power-up uses its own cooldown from settings, shifted by pauses', () => {
  const { g, clock } = startHunt({ powerupCharges: 5 });
  g.updateSettings({ powerupCooldownsMs: { sense: 3 * MIN } } as any);
  assert.equal(g.settings.powerupCooldownsMs.pulse, MIN); // a partial patch keeps the others
  const t0 = clock.now();
  g.usePowerup('S1', 'sense');
  const cd = g.viewFor('S1').powerups!.cooldowns;
  assert.equal(cd.sense, t0 + 3 * MIN);
  assert.equal(cd.pulse, 0);
  clock.advance(2 * MIN);
  assert.throws(() => g.usePowerup('S1', 'sense'), /recharging/);
  g.pause();
  clock.advance(5 * MIN);
  g.resume();
  assert.throws(() => g.usePowerup('S1', 'sense'), /recharging/);
  clock.advance(MIN);
  g.usePowerup('S1', 'sense');
  g.updateSettings({ powerupCooldownsMs: { pulse: 0 } } as any);
  g.usePowerup('S1', 'pulse');
  g.usePowerup('S1', 'pulse'); // no cooldown at all
});

test('power-ups: changing starting charges mid-game gives or takes the difference', () => {
  const { g } = startHunt({ powerupCharges: 3 });
  g.usePowerup('S1', 'pulse'); // S1 has 2 left
  g.updateSettings({ powerupCharges: 5 });
  assert.equal(g.viewFor('S1').powerups!.charges, 4);
  assert.equal(g.viewFor('H1').powerups!.charges, 5);
  g.updateSettings({ powerupCharges: 1 });
  assert.equal(g.viewFor('S1').powerups!.charges, 0);
  assert.equal(g.viewFor('H1').powerups!.charges, 1);
  // Outside charges mode the setting doesn't touch anyone's charges.
  g.updateSettings({ powerupMode: 'earned' });
  g.updateSettings({ powerupCharges: 4 });
  assert.equal(g.viewFor('H1').powerups!.charges, 1);
});

test('power-ups: snapshots keep per-power cooldowns and upgrade the old shared one', () => {
  const { g, clock } = startHunt();
  g.usePowerup('S1', 'sense');
  const back = GameEngine.fromJSON(JSON.parse(JSON.stringify(g.toJSON())), clock.now);
  assert.throws(() => back.usePowerup('S1', 'sense'), /recharging/);
  const old = JSON.parse(JSON.stringify(g.toJSON()));
  delete old.settings.powerupCooldownsMs;
  for (const p of old.players) {
    delete p.powerCooldowns;
    if (p.id === 'H1') p.powerCooldownUntil = clock.now() + MIN;
  }
  const legacy = GameEngine.fromJSON(old, clock.now);
  assert.equal(legacy.settings.powerupCooldownsMs.radar, MIN);
  assert.throws(() => legacy.usePowerup('H1', 'radar'), /recharging/);
});

test('power-ups: leader can disable individual power-ups', () => {
  const { g } = startHunt({ powerups: ['pulse'] });
  assert.throws(() => g.usePowerup('H1', 'radar'), /turned off/);
  g.usePowerup('S1', 'pulse');
});

test('power-ups: ghost hides a hider from the next ping seekers see, once per game', () => {
  const { g, clock } = startHunt();
  const [e] = g.usePowerup('H1', 'ghost');
  assert.equal(e.type, 'powerup');
  g.manualPing();
  const ids = (who: string) =>
    g
      .viewFor(who)
      .lastPing!.positions.map((p) => p.id)
      .sort();
  assert.deepEqual(ids('S1'), ['H2', 'L', 'S1']);
  assert.deepEqual(ids('H2'), ['H1', 'H2', 'L', 'S1'], 'teammates see the truth');
  g.manualPing();
  assert.ok(ids('S1').includes('H1'), 'only the next ping');
  clock.advance(2 * MIN);
  assert.throws(() => g.usePowerup('H1', 'ghost'), /once per game/);
});

test('power-ups: decoy shows seekers a fake spot 50-120 m away', () => {
  const { g } = startHunt({ radiusM: 1000 });
  g.usePowerup('H2', 'decoy');
  g.manualPing();
  const seen = g.viewFor('S1').lastPing!.positions.find((p) => p.id === 'H2')!;
  const truth = g.viewFor('H1').lastPing!.positions.find((p) => p.id === 'H2')!;
  const d = haversineM(seen, truth);
  assert.ok(d >= 49 && d <= 121, `decoy offset ${d}`);
  assert.equal((seen as any).decoy, undefined, 'the real spot is not leaked');
});

test('power-ups: a hider can pick where the decoy appears, inside the play area', () => {
  const { g } = startHunt(); // 200 m circle
  assert.throws(() => g.usePowerup('H2', 'decoy', at(500)), /inside the play area/);
  assert.equal(g.viewFor('H2').powerups!.charges, 3, 'a rejected spot costs nothing');
  g.usePowerup('H2', 'decoy', at(-150));
  assert.deepEqual(g.viewFor('H2').powerups!.decoyAt, { lat: at(-150).lat, lng: at(-150).lng });
  assert.equal(g.viewFor('H1').powerups!.decoyAt, null, 'teammates are not told where it is');
  assert.equal(g.viewFor('S1').powerups!.decoyAt, null);
  g.manualPing();
  const seen = g.viewFor('S1').lastPing!.positions.find((p) => p.id === 'H2')!;
  assert.ok(haversineM(seen, at(-150)) < 0.5);
  assert.equal(g.viewFor('H2').powerups!.decoyAt, null, 'used up by the ping');
});

test('power-ups: pulse is a seeker-only ping and uses up a pending ghost', () => {
  const { g } = startHunt();
  g.usePowerup('H1', 'ghost');
  const ev = g.usePowerup('S1', 'pulse');
  const ping = ev.find((e) => e.type === 'ping')!;
  assert.equal(ping.type === 'ping' && ping.audience, 'seeker');
  assert.equal(g.viewFor('S1').lastPing!.seekersOnly, true);
  assert.equal(g.viewFor('H2').lastPing, null, 'hiders never see pulses');
  assert.ok(!g.viewFor('S1').lastPing!.positions.some((p) => p.id === 'H1'));
});

test('power-ups: radar shows seekers to the hider for 30 s; freeze shows hiders to seekers for 60 s', () => {
  const { g, clock } = startHunt();
  const live = (who: string) =>
    g
      .viewFor(who)
      .live.map((p) => p.id)
      .sort();
  assert.deepEqual(live('H1'), ['H1', 'H2']);
  g.usePowerup('H1', 'radar');
  assert.deepEqual(live('H1'), ['H1', 'H2', 'L', 'S1']);
  assert.deepEqual(live('H2'), ['H1', 'H2'], 'only the player who used it');
  clock.advance(31_000);
  assert.deepEqual(live('H1'), ['H1', 'H2']);

  assert.deepEqual(live('S1'), ['L', 'S1']);
  g.usePowerup('L', 'freeze');
  assert.deepEqual(live('S1'), ['H1', 'H2', 'L', 'S1']);
  clock.advance(MIN / 2);
  assert.throws(() => g.usePowerup('S1', 'freeze'), /already active/);
  clock.advance(MIN / 2);
  assert.deepEqual(live('S1'), ['L', 'S1']);
});

test('power-ups: sense tells a seeker whether a hider is within 150 m', () => {
  const { g, clock } = startHunt({ radiusM: 2000 });
  const [near] = g.usePowerup('S1', 'sense'); // S1 at 10 m, H1 at 50 m
  assert.equal(near.type === 'powerup' && near.near, true);
  g.onLocation('L', at(-600));
  clock.advance(MIN);
  const [far] = g.usePowerup('L', 'sense');
  assert.equal(far.type === 'powerup' && far.near, false);
});

test('power-ups: zone delay pushes the next shrink back 2 minutes', () => {
  const { g, clock } = startHunt({ shrinkEnabled: true, shrinkStartMs: 5 * MIN, shrinkIntervalMs: 5 * MIN });
  const before = g.zone().nextShrinkAt!;
  const [e] = g.usePowerup('H1', 'zone_delay');
  assert.equal(g.zone().nextShrinkAt, before + 2 * MIN);
  assert.equal(e.type === 'powerup' && e.nextShrinkAt, before + 2 * MIN);
  clock.set(before + MIN);
  g.tick();
  assert.equal(g.zoneRadiusM(), 200, 'not shrunk yet');
  clock.set(before + 2 * MIN);
  assert.ok(g.tick().some((x) => x.type === 'zone_shrink'));

  const noShrink = startHunt();
  assert.throws(() => noShrink.g.usePowerup('H1', 'zone_delay'), /no shrink/);
});

test('power-ups: earned mode gives seekers a charge per tag and hiders one per ping survived', () => {
  const { g, clock } = startHunt({ powerupMode: 'earned' });
  assert.equal(g.viewFor('H1').powerups!.charges, 0);
  g.tick(); // first ping, at the end of the head start
  assert.equal(g.viewFor('H1').powerups!.charges, 1);
  clock.advance(5 * MIN);
  g.tick();
  assert.equal(g.viewFor('H1').powerups!.charges, 2);
  assert.equal(g.viewFor('S1').powerups!.charges, 0, 'seekers do not earn from pings');
  g.tag('S1', 'H1');
  assert.equal(g.viewFor('S1').powerups!.charges, 1);
  assert.equal(g.viewFor('H1').powerups!.charges, 2, 'charges are kept after conversion');
});

test('power-ups: pickups spawn inside the zone and are claimed by walking over them', () => {
  const { g, clock } = startHunt({ powerupMode: 'pickups', radiusM: 300 });
  let seed = 7;
  (g as any).rng = () => (seed = (seed * 16807) % 2147483647) / 2147483647; // varied spots
  assert.equal(g.viewFor('H1').powerups!.charges, 0);
  const ev = g.tick();
  assert.ok(ev.some((e) => e.type === 'pickups_spawned'));
  const pickups = g.viewFor('S1').powerups!.pickups;
  assert.equal(pickups.length, 2);
  for (const k of pickups) assert.ok(haversineM(CENTER, k) <= 300 * 0.85 + 1);

  const k = pickups[0];
  const claimed = g.onLocation('H1', { lat: k.lat, lng: k.lng, acc: 5 });
  assert.ok(claimed.some((e) => e.type === 'pickup_claimed' && e.pickupId === k.id));
  assert.equal(g.viewFor('H1').powerups!.charges, 1);
  assert.equal(g.viewFor('H1').powerups!.pickups.length, 1);

  // One more spawns every 2 minutes, up to the cap.
  clock.advance(2 * MIN);
  g.tick();
  assert.equal(g.viewFor('H1').powerups!.pickups.length, 2);
});

test('power-ups: state survives a snapshot and pause shifts power timers', () => {
  const { g, clock } = startHunt();
  g.usePowerup('H1', 'radar');
  g.usePowerup('S1', 'freeze');
  g.pause();
  clock.advance(10 * MIN);
  g.resume();
  assert.ok(
    g.viewFor('S1').live.some((p) => p.id === 'H1'),
    'freeze still running after pause',
  );
  const g2 = GameEngine.fromJSON(JSON.parse(JSON.stringify(g.toJSON())), clock.now);
  assert.equal(g2.viewFor('H1').powerups!.charges, 2);
  assert.equal(g2.freezeUntil, g.freezeUntil);
});

test('power-ups: settings are sanitized', async () => {
  const { sanitizeSettings } = await import('../src/engine');
  assert.deepEqual(sanitizeSettings({ powerups: ['ghost', 'bogus', 'pulse'], powerupMode: 'cheat', powerupCharges: 99.4, powerupsEnabled: true }), {
    powerups: ['ghost', 'pulse'],
    powerupCharges: 10,
    powerupsEnabled: true,
  });
  assert.deepEqual(sanitizeSettings({ powerupCooldownsMs: { radar: 90_400, pulse: -5, freeze: 1e9, bogus: 1, sense: 'x' } }), {
    powerupCooldownsMs: { radar: 90_000, pulse: 0, freeze: 3_600_000 },
  });
  assert.deepEqual(sanitizeSettings({ powerupCooldownsMs: [1, 2] }), {});
});

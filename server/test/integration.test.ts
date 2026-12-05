import test from 'node:test';
import assert from 'node:assert/strict';
import WebSocket from 'ws';
import { createApp } from '../src/app';
import { decryptSnapshot } from '../src/room';

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
async function until(fn: () => any, ms = 4000, what = 'condition') {
  const end = Date.now() + ms;
  for (;;) {
    const v = fn();
    if (v) return v;
    if (Date.now() > end) throw new Error('timeout waiting for ' + what);
    await sleep(15);
  }
}

class Client {
  msgs: any[] = [];
  state: any;
  token = '';
  code = '';
  id = '';
  snapshot: any;
  snaps: any[] = [];
  chats: any[] = [];
  results: any;
  events: any[] = [];
  constructor(readonly ws: WebSocket) {
    ws.on('message', (d) => {
      const m = JSON.parse(d.toString());
      this.msgs.push(m);
      if (m.type === 'state') this.state = m;
      if (m.type === 'joined') ({ token: this.token, code: this.code, playerId: this.id } = m);
      if (m.type === 'snapshot') {
        this.snapshot = m;
        this.snaps.push(m);
      }
      if (m.type === 'chat') this.chats.push(m.msg);
      if (m.type === 'results') this.results = m;
      if (m.type === 'event') this.events.push(m.event);
    });
  }
  static async connect(port: number) {
    const ws = new WebSocket(`ws://localhost:${port}/ws`);
    await new Promise((res, rej) => (ws.once('open', res), ws.once('error', rej)));
    return new Client(ws);
  }
  send(o: any) {
    this.ws.send(JSON.stringify(o));
  }
  has(pred: (m: any) => boolean) {
    return this.msgs.find(pred);
  }
  errorCount() {
    return this.msgs.filter((m) => m.type === 'error').length;
  }
  async expectError(action: () => void, re: RegExp) {
    const before = this.errorCount();
    action();
    await until(() => this.errorCount() > before, 2000, 'error ' + re);
    const e = this.msgs.filter((m) => m.type === 'error').pop();
    assert.match(e.message, re);
  }
  headers() {
    return { 'x-code': this.code, 'x-token': this.token };
  }
}

const fast = { resultsDelayMs: 500, tickMs: 50, statePushMs: 50, restoreWindowMs: 500, secret: 'test-secret' };

test('leader settings notify other players and optionally reveal live seeker positions to hiders', async () => {
  const app = createApp(fast);
  const port = await app.listen(0);
  try {
    const leader = await Client.connect(port);
    leader.send({ type: 'create', name: 'Leader' });
    await until(() => leader.code);
    const hider = await Client.connect(port);
    const seeker = await Client.connect(port);
    hider.send({ type: 'join', code: leader.code, name: 'Hider' });
    seeker.send({ type: 'join', code: leader.code, name: 'Seeker' });
    await until(() => hider.id && seeker.id);

    const changes = (client: Client) => client.events.filter((e) => e.type === 'settings_changed');
    await hider.expectError(() => hider.send({ type: 'update_settings', patch: { hidersSeeSeekers: true } }), /leader/);
    assert.equal(hider.state.settings.hidersSeeSeekers, false);
    leader.send({ type: 'set_geofence', lat: 30, lng: -97, radius: 800 });
    await until(() => changes(hider).length === 1 && changes(seeker).length === 1);
    const areaChange = changes(hider)[0];
    assert.deepEqual(areaChange.changedKeys, ['center', 'radiusM']);
    assert.deepEqual(areaChange.settings.center, { lat: 30, lng: -97 });
    assert.equal(areaChange.settings.radiusM, 800);
    assert.equal(areaChange.changeId, changes(seeker)[0].changeId);

    leader.send({ type: 'set_geofence', lat: 30, lng: -97, radius: 800 });
    leader.send({ type: 'update_settings', patch: { hidersSeeSeekers: 'true' } });
    leader.send({ type: 'set_role', playerId: leader.id, role: 'referee' });
    leader.send({ type: 'set_role', playerId: hider.id, role: 'hider' });
    leader.send({ type: 'set_role', playerId: seeker.id, role: 'seeker' });
    leader.send({ type: 'update_settings', patch: { headStartMs: 0 } });
    leader.send({ type: 'start' });
    await until(() => hider.state?.status === 'active' && seeker.state?.status === 'active');
    assert.deepEqual(
      changes(hider).map((e) => e.changedKeys),
      [['center', 'radiusM'], ['headStartMs']],
    );

    seeker.send({ type: 'location', lat: 30, lng: -97, acc: 5, speed: 2 });
    hider.send({ type: 'location', lat: 30.0001, lng: -97, acc: 5, speed: 1 });
    await until(() => hider.state.live.some((p: any) => p.id === hider.id) && seeker.state.live.some((p: any) => p.id === seeker.id));
    assert.equal(
      hider.state.live.some((p: any) => p.id === seeker.id),
      false,
    );

    leader.send({ type: 'update_settings', patch: { hidersSeeSeekers: true, seekersSeeEachOther: false, showTeamSpeed: false } });
    await until(() => hider.state.settings.hidersSeeSeekers && seeker.state.settings.hidersSeeSeekers);
    const enabled = changes(hider)[2];
    assert.deepEqual(new Set(enabled.changedKeys), new Set(['hidersSeeSeekers', 'seekersSeeEachOther', 'showTeamSpeed']));
    assert.equal(enabled.settings.hidersSeeSeekers, true);
    const liveSeeker = hider.state.live.find((p: any) => p.id === seeker.id);
    assert.equal(liveSeeker.lat, 30);
    assert.equal(liveSeeker.speed, 2);
    assert.equal(
      seeker.state.live.some((p: any) => p.id === hider.id),
      false,
    );

    leader.send({ type: 'update_settings', patch: { hidersSeeSeekers: false } });
    await until(() => !hider.state.settings.hidersSeeSeekers && !leader.state.settings.hidersSeeSeekers);
    assert.equal(
      hider.state.live.some((p: any) => p.id === seeker.id),
      false,
    );
    assert.equal(changes(hider)[3].settings.hidersSeeSeekers, false);
    assert.equal(changes(leader).length, 0);
  } finally {
    await app.close();
  }
});

test('a full game: roles, head start, pings, visibility, tagging, chat, media, tracks, results', async () => {
  const app = createApp(fast);
  const port = await app.listen(0);
  try {
    const L = await Client.connect(port);
    L.send({ type: 'create', name: 'Lead', color: '#ff0000', avatar: 'AAAA' });
    await until(() => L.code, 2000, 'create');
    const [H1, H2, S1] = [await Client.connect(port), await Client.connect(port), await Client.connect(port)];
    H1.send({ type: 'join', code: L.code.toLowerCase(), name: 'H1', color: '#00ff00' });
    H2.send({ type: 'join', code: L.code, name: 'H2', color: '#0000ff' });
    S1.send({ type: 'join', code: L.code, name: 'S1', color: '#ffff00' });
    await until(() => H1.id && H2.id && S1.id, 2000, 'joins');
    await until(() => L.state?.roster.length === 4, 2000, 'roster');
    assert.ok(
      L.has((m) => m.type === 'avatars' && Object.values(m.avatars).includes('AAAA')) ||
        H1.has((m) => m.type === 'avatars' && Object.values(m.avatars).includes('AAAA')),
      'avatars are relayed',
    );

    // only the leader can change things
    await H1.expectError(() => H1.send({ type: 'set_role', playerId: H1.id, role: 'seeker' }), /leader/);
    await H1.expectError(() => H1.send({ type: 'start' }), /leader/);

    // can't start with unassigned players
    await L.expectError(() => L.send({ type: 'start' }), /hider|seeker|role/);

    L.send({ type: 'set_role', playerId: L.id, role: 'seeker' });
    L.send({ type: 'set_role', playerId: S1.id, role: 'seeker' });
    L.send({ type: 'set_role', playerId: H1.id, role: 'hider' });
    L.send({ type: 'set_role', playerId: H2.id, role: 'hider' });
    L.send({ type: 'update_settings', patch: { headStartMs: 800, pingIntervalMs: 1000, durationMs: 9000, darkHiderMs: 0, bogus: 1 } });
    L.send({ type: 'set_geofence', lat: 30.2849, lng: -97.7341, radius: 5000 });
    await until(() => H1.state?.settings.headStartMs === 800 && H1.state?.settings.center, 2000, 'settings');
    assert.equal(H1.state.settings.bogus, undefined, 'unknown settings are dropped');

    for (const [c, off] of [
      [L, 0],
      [S1, 1],
      [H1, 2],
      [H2, 3],
    ] as [Client, number][]) {
      c.send({ type: 'location', lat: 30.2849 + off * 1e-4, lng: -97.7341, acc: 5, speed: 1 + off });
    }
    await sleep(120);
    L.send({ type: 'start' });
    await until(() => H1.state?.status === 'active', 2000, 'start');

    // visibility between pings
    await until(() => H1.state.live.length > 0, 2000, 'live');
    const ids = (c: Client) => c.state.live.map((p: any) => p.id).sort();
    assert.deepEqual(ids(H1), [H1.id, H2.id].sort(), 'hiders see only hiders live');
    assert.deepEqual(ids(S1), [L.id, S1.id].sort(), 'seekers see only seekers live');
    assert.equal(H1.state.lastPing, null);

    // tagging blocked during head start
    await S1.expectError(() => S1.send({ type: 'tag', hiderId: H1.id }), /head start/);

    // first ping gives everyone everyone
    await until(() => H1.state.lastPing && S1.state.lastPing, 3000, 'first ping');
    assert.equal(H1.state.lastPing.positions.length, 4);
    assert.deepEqual(H1.state.lastPing, S1.state.lastPing, 'same ping for everyone');

    // chat channels
    S1.send({ type: 'chat', id: 'c1', channel: 'seekers', kind: 'text', body: 'seekers only' });
    S1.send({ type: 'chat', id: 'c2', channel: 'all', kind: 'text', body: 'hello all' });
    await until(() => L.chats.length === 2 && H2.chats.length === 1, 2000, 'chat');
    assert.equal(H2.chats[0].body, 'hello all');
    assert.ok(!H1.chats.some((c) => c.channel === 'seekers'), 'hiders never receive seeker chat');
    await H2.expectError(() => H2.send({ type: 'chat', channel: 'seekers', kind: 'text', body: 'sneaky' }), /cannot post/);

    // media: lossless bytes in memory, only for authorized recipients, deleted after ack
    const bytes = Buffer.from(Array.from({ length: 5000 }, (_, i) => i % 251));
    const up = await fetch(`http://localhost:${port}/media`, { method: 'POST', headers: { ...L.headers(), 'content-type': 'image/heic' }, body: bytes });
    const { mediaId } = (await up.json()) as any;
    assert.ok(mediaId);
    L.send({ type: 'chat', id: 'm1', channel: 'seekers', kind: 'photo', mediaId, mime: 'image/heic', size: bytes.length });
    await until(() => S1.chats.some((c) => c.id === 'm1'), 2000, 'media envelope');
    const get = (c: Client) => fetch(`http://localhost:${port}/media/${mediaId}`, { headers: c.headers() });
    const ok = await get(S1);
    assert.equal(ok.status, 200);
    assert.equal(ok.headers.get('content-type'), 'image/heic');
    assert.ok(Buffer.from(await ok.arrayBuffer()).equals(bytes), 'media is byte-identical (lossless)');
    assert.equal((await get(H2)).status, 404, 'a hider cannot download seeker media');
    assert.equal((await fetch(`http://localhost:${port}/media/${mediaId}`)).status, 401, 'no auth, no media');
    S1.send({ type: 'chat_received', id: 'm1' });
    await until(async () => true);
    await sleep(100);
    assert.equal((await get(S1)).status, 404, 'media is deleted from the server once delivered');

    // tracks: out-of-order and duplicate batches are handled
    const pts = (n: number, t0: number) => Array.from({ length: n }, (_, i) => [t0 + i * 1000, 30.2849 + (t0 + i) * 2e-5, -97.7341, 2, 5]);
    const base = Date.now();
    H2.send({ type: 'track_batch', from: 0, points: pts(30, base) });
    await until(() => H2.has((m) => m.type === 'track_ack' && m.count === 30), 2000, 'track ack');
    H2.send({ type: 'track_batch', from: 100, points: pts(5, base) }); // gap: ignored, ack says 30
    H2.send({ type: 'track_batch', from: 20, points: pts(30, base + 20_000) }); // overlap: only the new tail is kept
    await until(() => H2.msgs.filter((m) => m.type === 'track_ack').pop().count === 50, 2000, 'overlap ack');
    S1.send({ type: 'track_batch', from: 0, points: pts(20, base) });

    // a hider-channel photo H1 hasn't downloaded yet
    const hup = await fetch(`http://localhost:${port}/media`, { method: 'POST', headers: { ...H2.headers(), 'content-type': 'image/jpeg' }, body: bytes });
    const hiderMedia = ((await hup.json()) as any).mediaId;
    H2.send({ type: 'chat', id: 'hm', channel: 'hiders', kind: 'photo', mediaId: hiderMedia, mime: 'image/jpeg', size: bytes.length });
    await until(() => H1.chats.some((c) => c.id === 'hm'), 2000, 'hider photo envelope');
    const getHiderMedia = () => fetch(`http://localhost:${port}/media/${hiderMedia}`, { headers: H1.headers() });

    // tag during hunt
    await until(() => Date.now() - H1.state.timing.startsAt > 900, 2000, 'head start over');
    S1.send({ type: 'tag', hiderId: H1.id });
    await until(() => H1.state.role === 'seeker', 2000, 'tag converts');
    assert.equal(H1.state.hidersLeft, 1);
    assert.ok(!ids(H1).includes(H2.id), 'a tagged hider no longer sees hiders live');
    assert.ok(L.events.some((e) => e.type === 'converted' && e.reason === 'tag'));

    // hider -> seeker loses hider-channel access
    H2.send({ type: 'chat', id: 'h1', channel: 'hiders', kind: 'text', body: 'psst' });
    await sleep(150);
    assert.ok(!H1.chats.some((c) => c.id === 'h1'), 'converted player no longer receives hider chat');
    assert.equal((await getHiderMedia()).status, 200, 'converted player can still download hider media posted before the tag');
    await H1.expectError(() => H1.send({ type: 'chat', id: 'h2', channel: 'hiders', kind: 'text', body: 'still here?' }), /cannot post/);
    S1.send({ type: 'chat', id: 's2', channel: 'seekers', kind: 'text', body: 'welcome' });
    await until(() => H1.chats.some((c) => c.id === 's2'), 2000, 'converted player receives seeker chat');
    H1.send({ type: 'chat', id: 's3', channel: 'seekers', kind: 'text', body: 'thanks' });
    await until(() => S1.chats.some((c) => c.id === 's3'), 2000, 'converted player can post to seekers');
    assert.ok(!H2.chats.some((c) => c.id === 's2' || c.id === 's3'), 'hiders never see seeker chat');

    // last tag ends the game and produces results
    L.send({ type: 'tag', hiderId: H2.id });
    S1.send({ type: 'tag', hiderId: H2.id });
    await until(() => L.state.status === 'ended', 2000, 'game end');
    assert.equal(L.state.winner, 'seekers');
    await until(() => L.has((m) => m.type === 'game_over'), 2000, 'game over');
    for (const c of [L, S1, H1, H2]) c.send({ type: 'track_done' });
    await until(() => L.results && H2.results, 4000, 'results');
    const r = L.results.results;
    assert.equal(r.winner, 'seekers');
    assert.equal(r.players.length, 4);
    const h2 = r.players.find((p: any) => p.id === H2.id);
    assert.equal(h2.startRole, 'hider');
    assert.ok(h2.stats.distanceM > 30, `distance ${h2.stats.distanceM}`);
    assert.ok(h2.route.length >= 2 && h2.speedSeries.length > 0);
    assert.ok(r.pings.length >= 1 && r.geofence);
    assert.ok(Array.isArray(r.awards));
    // after the game everyone can see everyone
    assert.equal(H2.state.live.length >= 3, true);

    for (const c of [L, H1, H2, S1]) c.ws.close();
  } finally {
    await app.close();
  }
});

test('lobby: random roles, late join, kick, leave, leader hand-over, bad input', async () => {
  const app = createApp({ ...fast, tickMs: 50 });
  const port = await app.listen(0);
  try {
    const L = await Client.connect(port);
    L.send({ type: 'create', name: '  A very very long name that gets trimmed  ', color: 'not-a-color' });
    await until(() => L.code);
    const others = [] as Client[];
    for (let i = 0; i < 4; i++) {
      const c = await Client.connect(port);
      c.send({ type: 'join', code: L.code, name: 'P' + i });
      await until(() => c.id);
      others.push(c);
    }
    await until(() => L.state.roster.length === 5);
    assert.ok(L.state.roster[0].name.length <= 24);
    assert.equal(L.state.roster[0].color, '#3478F6');

    L.send({ type: 'assign_random', seekers: 2 });
    await until(() => L.state.roster.every((p: any) => p.role !== 'unassigned'));
    assert.equal(L.state.roster.filter((p: any) => p.role === 'seeker').length, 2);

    // players choose their own role once the leader allows it
    const [P1] = others;
    await P1.expectError(() => P1.send({ type: 'choose_role', role: 'hider' }), /leader assigns/);
    L.send({ type: 'update_settings', patch: { rolePick: true } });
    await until(() => P1.state?.settings.rolePick === true, 2000, 'rolePick on');
    P1.send({ type: 'choose_role', role: 'hider' });
    await until(() => L.state.roster.find((p: any) => p.id === P1.id)?.role === 'hider', 2000, 'choose_role');
    assert.equal(P1.state.role, 'hider');
    await P1.expectError(() => P1.send({ type: 'choose_role', role: 'referee' }), /hider or seeker/);
    L.send({ type: 'update_settings', patch: { rolePick: false } });

    const bad = await Client.connect(port);
    bad.send({ type: 'join', code: 'ZZZZZZ', name: 'x' });
    await until(() => bad.errorCount() > 0);
    assert.match(bad.msgs.find((m) => m.type === 'error').message, /not found/);
    bad.send({ type: 'rejoin', code: L.code, token: 'nope' });
    await until(() => bad.errorCount() > 1);
    assert.equal(bad.msgs.filter((m) => m.type === 'error')[1].fatal, true);

    // kick
    const kicked = others[0];
    L.send({ type: 'kick', playerId: kicked.id });
    await until(() => L.state.roster.length === 4, 2000, 'kick');
    await until(() => kicked.has((m) => m.type === 'error' && m.fatal), 2000, 'kicked notice');

    // start, then late join respects settings
    L.send({ type: 'update_settings', patch: { allowLateJoin: false, headStartMs: 0, durationMs: 60_000 } });
    L.send({ type: 'set_role', playerId: L.id, role: 'referee' });
    L.send({ type: 'assign_random', seekers: 1 });
    await sleep(100);
    L.send({ type: 'start' });
    await until(() => L.state.status === 'active', 2000, 'start');
    const late = await Client.connect(port);
    late.send({ type: 'join', code: L.code, name: 'late' });
    await until(() => late.errorCount() > 0);
    assert.match(late.msgs.find((m) => m.type === 'error').message, /already started/);
    L.send({ type: 'update_settings', patch: { allowLateJoin: true, lateJoinRole: 'hider' } });
    await sleep(100);
    late.send({ type: 'join', code: L.code, name: 'late' });
    await until(() => late.state?.role === 'hider', 2000, 'late join role');

    // referee sees every tracked player live; pause stops the game clock from advancing
    L.send({ type: 'pause' });
    await until(() => L.state.paused);
    L.send({ type: 'resume' });
    await until(() => !L.state.paused);

    // leader leaves -> someone else is promoted
    L.send({ type: 'leave' });
    await until(() => others[1].state.roster.some((p: any) => p.isLeader), 2000, 'promotion');
    assert.equal(others[1].state.roster.filter((p: any) => p.isLeader).length, 1);

    // garbage input doesn't crash anything
    others[1].ws.send('not json');
    others[1].send({ type: 'location', lat: 999, lng: 0 });
    others[1].send({ type: 'chat', channel: 'nope', kind: 'text', body: 'x' });
    others[1].send({ type: 'chat', channel: 'all', kind: 'gif', body: 'http://insecure' });
    await sleep(150);
    assert.ok(others[1].errorCount() >= 3);
    const health = await (await fetch(`http://localhost:${port}/health`)).json();
    assert.equal((health as any).ok, true);
  } finally {
    await app.close();
  }
});

test('restart recovery: phones hand back their encrypted snapshot and the game resumes; leader wins; tampering fails', async () => {
  const appA = createApp(fast);
  const portA = await appA.listen(0);
  let latest: any, stale: any, code!: string, tokens!: { L: string; P: string };
  let L!: Client, P!: Client;
  try {
    L = await Client.connect(portA);
    L.send({ type: 'create', name: 'Lead', color: '#ff0000' });
    await until(() => L.code);
    P = await Client.connect(portA);
    P.send({ type: 'join', code: L.code, name: 'Pat', color: '#00ff00' });
    await until(() => P.id);
    L.send({ type: 'set_role', playerId: L.id, role: 'seeker' });
    L.send({ type: 'set_role', playerId: P.id, role: 'hider' });
    L.send({ type: 'update_settings', patch: { headStartMs: 60_000, durationMs: 600_000 } });
    await until(() => P.state?.role === 'hider' && P.state.settings.headStartMs === 60_000);
    const status = (snap: any) => decryptSnapshot('test-secret', L.code, snap.blob)?.engine.status;
    // Make sure Pat holds a lobby-time snapshot before the game starts (snapshots are throttled to ~3 s).
    await until(() => P.snaps.some((sn) => status(sn) === 'lobby'), 10_000, 'a lobby snapshot');
    L.send({ type: 'start' });
    await until(() => P.state.status === 'active');
    // Wait for the leader to hold one taken AFTER the start.
    await until(() => L.snapshot && status(L.snapshot) === 'active', 10_000, 'a post-start snapshot');
    latest = L.snapshot;
    // Pat's copy is the stale lobby-time snapshot: older version AND older state.
    stale = P.snaps.find((sn) => status(sn) === 'lobby');
    assert.equal(status(stale), 'lobby');
    assert.ok(stale.version < latest.version);
    code = L.code;
    tokens = { L: L.token, P: P.token };
    L.ws.close();
    P.ws.close();
  } finally {
    await appA.close(); // "Render restarted": all memory is gone
  }

  const appB = createApp(fast);
  const portB = await appB.listen(0);
  try {
    assert.equal(appB.registry.rooms.size, 0);
    const L2 = await Client.connect(portB);
    const P2 = await Client.connect(portB);
    for (const [c, tok, snap] of [
      [L2, tokens.L, latest],
      [P2, tokens.P, stale],
    ] as [Client, string, any][]) {
      c.send({ type: 'rejoin', code, token: tok });
      await until(() => c.has((m) => m.type === 'need_restore'), 2000, 'need_restore');
      c.send({ type: 'restore', code, token: tok, version: snap.version, blob: snap.blob });
    }
    await until(() => L2.id && P2.id, 4000, 'restored');
    assert.equal(L2.id, L.id, 'same player id after restore');
    await until(() => P2.state?.role === 'hider' && L2.state?.status === 'active', 2000, 'restored state');
    assert.equal(L2.state.roster.find((p: any) => p.id === L.id).isLeader, true);
    assert.equal(L2.state.epoch, 1, 'epoch increments on restore');
    assert.equal(P2.state.settings.durationMs, 600_000);
    // tracks are re-uploadable from 0 after a restore
    P2.send({ type: 'track_batch', from: 0, points: [[Date.now(), 30, -97, 1, 5]] });
    await until(() => P2.has((m) => m.type === 'track_ack' && m.count === 1));

    // a tampered blob is rejected, and so is a blob for the wrong game
    const appC = createApp(fast);
    const portC = await appC.listen(0);
    try {
      const X = await Client.connect(portC);
      X.send({ type: 'rejoin', code, token: tokens.L });
      await until(() => X.has((m) => m.type === 'need_restore'));
      const tampered = Buffer.from(latest.blob, 'base64');
      tampered[tampered.length - 3] ^= 0xff;
      X.send({ type: 'restore', code, token: tokens.L, version: 99, blob: tampered.toString('base64') });
      await until(() => X.has((m) => m.type === 'error' && m.fatal), 3000, 'tamper rejected');
      assert.equal(appC.registry.rooms.size, 0);
    } finally {
      await appC.close();
    }

    const appD = createApp({ ...fast, secret: 'a-different-secret' });
    const portD = await appD.listen(0);
    try {
      const Y = await Client.connect(portD);
      Y.send({ type: 'rejoin', code, token: tokens.L });
      await until(() => Y.has((m) => m.type === 'need_restore'));
      Y.send({ type: 'restore', code, token: tokens.L, version: latest.version, blob: latest.blob });
      await until(() => Y.has((m) => m.type === 'error' && m.fatal), 3000, 'wrong key rejected');
    } finally {
      await appD.close();
    }
  } finally {
    await appB.close();
  }
});

test('power-ups: every use is announced to everyone; pulse pings and sense results stay with seekers', async () => {
  const app = createApp(fast);
  const port = await app.listen(0);
  try {
    const leader = await Client.connect(port);
    leader.send({ type: 'create', name: 'Leader' });
    await until(() => leader.code);
    const hider = await Client.connect(port);
    const seeker = await Client.connect(port);
    const seeker2 = await Client.connect(port);
    hider.send({ type: 'join', code: leader.code, name: 'Hider' });
    seeker.send({ type: 'join', code: leader.code, name: 'Seeker' });
    seeker2.send({ type: 'join', code: leader.code, name: 'Seeker2' });
    await until(() => hider.id && seeker.id && seeker2.id);
    leader.send({ type: 'set_role', playerId: leader.id, role: 'hider' });
    leader.send({ type: 'set_role', playerId: hider.id, role: 'hider' });
    leader.send({ type: 'set_role', playerId: seeker.id, role: 'seeker' });
    leader.send({ type: 'set_role', playerId: seeker2.id, role: 'seeker' });
    leader.send({ type: 'update_settings', patch: { headStartMs: 0, pingIntervalMs: 3_600_000, powerupsEnabled: true, powerupCharges: 2 } });
    leader.send({ type: 'start' });
    await until(() => hider.state?.status === 'active' && seeker.state?.powerups?.charges === 2);
    for (const c of [leader, hider, seeker, seeker2]) c.send({ type: 'location', lat: 30, lng: -97, acc: 5, speed: 0 });
    await until(() => seeker.state.live.some((p: any) => p.id === seeker.id));

    const used = (c: Client, power: string) => c.events.find((e) => e.type === 'powerup' && e.power === power);
    hider.send({ type: 'use_powerup', power: 'ghost' });
    await until(() => used(seeker, 'ghost') && used(leader, 'ghost'), 2000, 'everyone hears about ghost');
    seeker.send({ type: 'use_powerup', power: 'pulse' });
    await until(() => used(hider, 'pulse') && seeker.state.lastPing?.seekersOnly, 2000, 'pulse announced');
    await sleep(150);
    assert.equal(
      hider.events.some((e) => e.type === 'ping' && e.seekersOnly),
      false,
      'pulse locations stay with seekers',
    );
    assert.equal(hider.state.lastPing, null);
    assert.equal(
      seeker.state.lastPing.positions.some((p: any) => p.id === hider.id),
      false,
      'ghosted hider left out',
    );

    // Sense: everyone is told it was used, only seekers get the answer.
    seeker2.send({ type: 'use_powerup', power: 'sense' });
    await until(() => used(hider, 'sense') && used(seeker, 'sense'), 2000, 'sense announced');
    assert.equal(used(seeker, 'sense').near, true);
    assert.equal('near' in used(hider, 'sense'), false);
    await hider.expectError(() => hider.send({ type: 'use_powerup', power: 'pulse' }), /only seekers/);
  } finally {
    await app.close();
  }
});

test('play area: leader can set a rectangle or drawn boundary; bad shapes are rejected', async () => {
  const app = createApp(fast);
  const port = await app.listen(0);
  try {
    const leader = await Client.connect(port);
    leader.send({ type: 'create', name: 'Leader' });
    await until(() => leader.code && leader.state);
    const sq = (m: number) => m / 111_320;
    const rect = [
      { lat: 30, lng: -97 },
      { lat: 30, lng: -97 + sq(200) },
      { lat: 30 + sq(100), lng: -97 + sq(200) },
      { lat: 30 + sq(100), lng: -97 },
    ];
    leader.send({ type: 'set_geofence', shape: 'rectangle', points: rect });
    await until(() => leader.state.settings.shape === 'rectangle');
    assert.equal(leader.state.settings.polygon.length, 4);
    assert.ok(leader.state.settings.radiusM > 70 && leader.state.settings.radiusM < 90, 'radius of a circle with the same area');
    assert.ok(Math.abs(leader.state.settings.center.lat - (30 + sq(50))) < 1e-6, 'center is the centroid');

    const bowtie = [rect[0], rect[2], rect[1], rect[3]];
    await leader.expectError(() => leader.send({ type: 'set_geofence', shape: 'polygon', points: bowtie }), /crosses itself/);

    leader.send({ type: 'set_geofence', shape: 'circle', lat: 30, lng: -97, radius: 300 });
    await until(() => leader.state.settings.shape === 'circle');
    assert.equal(leader.state.settings.polygon, undefined);
    assert.equal(leader.state.settings.radiusM, 300);
  } finally {
    await app.close();
  }
});

test('state pushes: unchanged views are not resent, changed ones are, and a reconnecting phone always gets one', async () => {
  const app = createApp(fast);
  const port = await app.listen(0);
  const states = (c: Client) => c.msgs.filter((m) => m.type === 'state').length;
  try {
    const S = await Client.connect(port);
    S.send({ type: 'create', name: 'Seeker' });
    await until(() => S.code);
    const H = await Client.connect(port);
    H.send({ type: 'join', code: S.code, name: 'Hider' });
    await until(() => H.id);
    S.send({ type: 'set_role', playerId: S.id, role: 'seeker' });
    S.send({ type: 'set_role', playerId: H.id, role: 'hider' });
    S.send({ type: 'update_settings', patch: { headStartMs: 60_000, durationMs: 600_000 } });
    await until(() => H.state?.role === 'hider' && H.state.settings.headStartMs === 60_000);
    S.send({ type: 'start' });
    await until(() => S.state?.status === 'active' && H.state?.status === 'active');
    await sleep(200);

    // The hider moves: the hider's own view changes, the seeker's (no live hiders) does not.
    const seekerBefore = states(S);
    H.send({ type: 'location', lat: 30, lng: -97, acc: 5, speed: 1 });
    await until(() => H.state.live.some((p: any) => p.id === H.id && p.lat === 30), 2000, 'hider sees own move');
    await sleep(300); // several push periods
    assert.equal(states(S), seekerBefore, 'an unchanged state is not resent');

    // A later move is a changed state for the hider, so it is sent.
    const hiderBefore = states(H);
    await sleep(400); // the server ignores locations sent less than 400 ms apart
    H.send({ type: 'location', lat: 30.0001, lng: -97, acc: 5, speed: 1 });
    await until(() => H.state.live.some((p: any) => p.id === H.id && p.lat === 30.0001), 2000, 'changed state');
    assert.ok(states(H) > hiderBefore);

    // A new socket for the same player gets a state even though nothing changed.
    const S2 = await Client.connect(port);
    S2.send({ type: 'rejoin', code: S.code, token: S.token });
    await until(() => S2.state, 2000, 'state after rejoin');
    assert.equal(S2.state.status, 'active');
    assert.equal(S2.state.role, 'seeker');
  } finally {
    await app.close();
  }
});

test('cleanup: a game is deleted as soon as its last player leaves', async () => {
  const app = createApp(fast);
  const port = await app.listen(0);
  const games = async () => ((await (await fetch(`http://localhost:${port}/health`)).json()) as { games: number }).games;
  try {
    const leader = await Client.connect(port);
    leader.send({ type: 'create', name: 'Leader' });
    await until(() => leader.code && leader.state);
    const other = await Client.connect(port);
    other.send({ type: 'join', code: leader.code, name: 'Other' });
    await until(() => other.state);
    assert.equal(await games(), 1);

    leader.send({ type: 'leave' });
    await until(() => other.state.roster.some((p: any) => p.id === other.id && p.isLeader), 2000, 'leader hand-over');
    assert.equal(await games(), 1, 'a game with a player left is kept');

    other.send({ type: 'leave' });
    const deadline = Date.now() + 2000;
    while ((await games()) !== 0) {
      if (Date.now() > deadline) throw new Error('game was not deleted');
      await sleep(20);
    }
    const again = await Client.connect(port);
    await again.expectError(() => again.send({ type: 'join', code: leader.code, name: 'Late' }), /./);
  } finally {
    await app.close();
  }
});

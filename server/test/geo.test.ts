import test from 'node:test';
import assert from 'node:assert/strict';
import { cleanPolygon, equivalentRadiusM, polygonAreaM2, polygonCentroid, scalePolygon, selfIntersects, signedDistToPolygonM } from '../src/geo';
import { GameEngine, haversineM } from '../src/engine';

const O = { lat: 30.2849, lng: -97.7341 };
const M = 111_320;
const k = Math.cos((O.lat * Math.PI) / 180);
/** A point `x` m east and `y` m north of O. */
const P = (x: number, y: number) => ({ lat: O.lat + y / M, lng: O.lng + x / (M * k) });
// 200 m x 100 m rectangle centered on O
const RECT = [P(-100, -50), P(100, -50), P(100, 50), P(-100, 50)];
// An L shape: the top-right quarter of a 200 m square is cut out
const L = [P(0, 0), P(200, 0), P(200, 100), P(100, 100), P(100, 200), P(0, 200)];

test('geo: area, centroid and signed distance', () => {
  assert.ok(Math.abs(polygonAreaM2(RECT) - 20_000) < 20);
  const c = polygonCentroid(RECT);
  assert.ok(haversineM(c, O) < 0.5);
  assert.ok(Math.abs(signedDistToPolygonM(RECT, O) + 50) < 0.5, 'inside, 50 m from the long edge');
  assert.ok(Math.abs(signedDistToPolygonM(RECT, P(130, 0)) - 30) < 0.5, 'outside, 30 m east');
  assert.ok(signedDistToPolygonM(L, P(150, 150)) > 0, 'the cut-out corner of the L is outside');
  assert.ok(signedDistToPolygonM(L, P(50, 150)) < 0);
});

test('geo: scaling keeps the shape and shrinks toward the centroid', () => {
  const half = scalePolygon(RECT, O, 0.5);
  assert.ok(Math.abs(polygonAreaM2(half) - 5_000) < 10);
  assert.ok(signedDistToPolygonM(half, P(60, 0)) > 0);
  assert.ok(Math.abs(equivalentRadiusM(half) - equivalentRadiusM(RECT) / 2) < 0.5);
});

test('geo: boundaries are validated', () => {
  assert.equal(cleanPolygon([P(0, 0), P(100, 0)]), 'a boundary needs at least 3 points');
  assert.equal(cleanPolygon('nope'), 'bad boundary');
  assert.equal(cleanPolygon([P(0, 0), P(1, 0), P(1, 1)]), 'that boundary is too small');
  const bowtie = [P(0, 0), P(100, 100), P(100, 0), P(0, 100)];
  assert.ok(selfIntersects(bowtie));
  assert.equal(cleanPolygon(bowtie), 'the boundary crosses itself');
  assert.equal(selfIntersects(L), false);
  const closed = cleanPolygon([...RECT, RECT[0]]);
  assert.ok(Array.isArray(closed) && closed.length === 4, 'a repeated closing point is dropped');
});

function rectGame(opts: Record<string, unknown> = {}) {
  let t = 1_000_000;
  const clock = { now: () => t, advance: (ms: number) => (t += ms), set: (v: number) => (t = v) };
  let seed = 3;
  const rng = () => (seed = (seed * 16807) % 2147483647) / 2147483647;
  const g = new GameEngine(clock.now, rng, {
    shape: 'rectangle',
    polygon: RECT,
    center: polygonCentroid(RECT),
    radiusM: Math.round(equivalentRadiusM(RECT)),
    headStartMs: 0,
    durationMs: 30 * 60_000,
    pingIntervalMs: 60 * 60_000,
    darkHiderMs: 0,
    ...opts,
  } as any);
  g.addPlayer('H', 'H', '#0f0');
  g.addPlayer('S', 'S', '#f00');
  g.setRole('H', 'hider');
  g.setRole('S', 'seeker');
  g.start();
  return { g, clock };
}

test('drawn zones: out of bounds follows the shape, not a circle', () => {
  const { g } = rectGame();
  // 90 m east is inside the rectangle (but outside a circle of the same area, r ≈ 80 m).
  assert.deepEqual(g.onLocation('H', { ...P(90, 0), acc: 3 }), []);
  assert.deepEqual(g.onLocation('H', { ...P(90, 0), acc: 3 }), []);
  // 70 m north is outside the 50 m half-height.
  g.onLocation('H', { ...P(0, 70), acc: 3 });
  const ev = g.onLocation('H', { ...P(0, 70), acc: 3 });
  assert.ok(ev.some((e) => e.type === 'oob_start'));
  assert.ok(g.onLocation('H', { ...P(0, 0), acc: 3 }).some((e) => e.type === 'oob_return'));
});

test('drawn zones: shrinking scales the shape and reports its polygons', () => {
  const { g, clock } = rectGame({ shrinkEnabled: true, shrinkStartMs: 60_000, shrinkIntervalMs: 60_000, shrinkPct: 50, shrinkMinRadiusM: 10 });
  const z0 = g.zone();
  assert.equal(z0.polygon!.length, 4);
  assert.ok(Math.abs(polygonAreaM2(z0.nextPolygon!) - 5_000) < 10);
  clock.advance(60_000);
  const shrink = g.tick().find((e) => e.type === 'zone_shrink');
  assert.ok(shrink && shrink.type === 'zone_shrink' && shrink.pct === 50);
  g.onLocation('H', { ...P(70, 0), acc: 3 });
  assert.ok(
    g.onLocation('H', { ...P(70, 0), acc: 3 }).some((e) => e.type === 'oob_start'),
    '70 m east is outside the half-size rectangle',
  );
});

test('drawn zones: pickups spawn inside the shape', () => {
  const { g } = rectGame({
    powerupsEnabled: true,
    powerupMode: 'pickups',
    polygon: L,
    shape: 'polygon',
    center: polygonCentroid(L),
    radiusM: Math.round(equivalentRadiusM(L)),
  });
  g.tick();
  const spots = g.viewFor('H').powerups!.pickups;
  assert.ok(spots.length >= 2);
  for (const s of spots) assert.ok(signedDistToPolygonM(L, s) < 0, 'inside the L');
});

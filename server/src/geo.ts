/**
 * Small geometry helpers for play areas. Polygons are projected onto a flat local plane
 * (equirectangular, in meters), which is accurate to well under a meter at game scale.
 */

export interface LL {
  lat: number;
  lng: number;
}
interface XY {
  x: number;
  y: number;
}

const M_PER_DEG = 111_320;
export const MAX_POLYGON_POINTS = 50;

function projector(origin: LL) {
  const k = Math.cos((origin.lat * Math.PI) / 180);
  return {
    to: (p: LL): XY => ({ x: (p.lng - origin.lng) * M_PER_DEG * k, y: (p.lat - origin.lat) * M_PER_DEG }),
    from: (q: XY): LL => ({ lat: origin.lat + q.y / M_PER_DEG, lng: origin.lng + q.x / (M_PER_DEG * k) }),
  };
}

function signedArea(xy: XY[]): number {
  let a = 0;
  for (let i = 0; i < xy.length; i++) {
    const p = xy[i];
    const q = xy[(i + 1) % xy.length];
    a += p.x * q.y - q.x * p.y;
  }
  return a / 2;
}

export function polygonAreaM2(pts: LL[]): number {
  return Math.abs(signedArea(pts.map(projector(pts[0]).to)));
}

/** Area centroid (the shape's balance point), used as the center for shrinking. */
export function polygonCentroid(pts: LL[]): LL {
  const pr = projector(pts[0]);
  const xy = pts.map(pr.to);
  const a = signedArea(xy);
  if (Math.abs(a) < 1e-6) {
    const n = pts.length;
    return { lat: pts.reduce((s, p) => s + p.lat, 0) / n, lng: pts.reduce((s, p) => s + p.lng, 0) / n };
  }
  let cx = 0;
  let cy = 0;
  for (let i = 0; i < xy.length; i++) {
    const p = xy[i];
    const q = xy[(i + 1) % xy.length];
    const f = p.x * q.y - q.x * p.y;
    cx += (p.x + q.x) * f;
    cy += (p.y + q.y) * f;
  }
  return pr.from({ x: cx / (6 * a), y: cy / (6 * a) });
}

/** Radius of the circle with the same area: the polygon's "size" for shrinking and display. */
export function equivalentRadiusM(pts: LL[]): number {
  return Math.sqrt(polygonAreaM2(pts) / Math.PI);
}

/** Scale a polygon toward (f < 1) or away from `origin`. */
export function scalePolygon(pts: LL[], origin: LL, f: number): LL[] {
  const pr = projector(origin);
  return pts.map((p) => {
    const q = pr.to(p);
    return pr.from({ x: q.x * f, y: q.y * f });
  });
}

function segDist(p: XY, a: XY, b: XY): number {
  const dx = b.x - a.x;
  const dy = b.y - a.y;
  const len2 = dx * dx + dy * dy;
  const t = len2 ? Math.max(0, Math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2)) : 0;
  return Math.hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy));
}

/** Meters from the polygon's edge: negative inside, positive outside. */
export function signedDistToPolygonM(pts: LL[], p: LL): number {
  const pr = projector(p);
  const xy = pts.map(pr.to);
  const o = { x: 0, y: 0 };
  let inside = false;
  let d = Infinity;
  for (let i = 0, j = xy.length - 1; i < xy.length; j = i++) {
    const a = xy[i];
    const b = xy[j];
    if (a.y > 0 !== b.y > 0 && 0 < ((b.x - a.x) * (0 - a.y)) / (b.y - a.y) + a.x) inside = !inside;
    d = Math.min(d, segDist(o, a, b));
  }
  return inside ? -d : d;
}

function cross(o: XY, a: XY, b: XY) {
  return (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x);
}

/** True if any two non-adjacent edges cross. */
export function selfIntersects(pts: LL[]): boolean {
  const xy = pts.map(projector(pts[0]).to);
  const n = xy.length;
  for (let i = 0; i < n; i++) {
    const a = xy[i];
    const b = xy[(i + 1) % n];
    for (let j = i + 1; j < n; j++) {
      if (j === i || (j + 1) % n === i || (i + 1) % n === j) continue; // shared vertex
      const c = xy[j];
      const d = xy[(j + 1) % n];
      const d1 = cross(c, d, a);
      const d2 = cross(c, d, b);
      const d3 = cross(a, b, c);
      const d4 = cross(a, b, d);
      if (d1 * d2 < 0 && d3 * d4 < 0) return true;
    }
  }
  return false;
}

/** Bounding box of a polygon, for sampling random points inside it. */
export function bounds(pts: LL[]) {
  let minLat = Infinity,
    maxLat = -Infinity,
    minLng = Infinity,
    maxLng = -Infinity;
  for (const p of pts) {
    minLat = Math.min(minLat, p.lat);
    maxLat = Math.max(maxLat, p.lat);
    minLng = Math.min(minLng, p.lng);
    maxLng = Math.max(maxLng, p.lng);
  }
  return { minLat, maxLat, minLng, maxLng };
}

/**
 * Validate a client-drawn boundary. Returns the cleaned points, or an error message.
 * A closing point equal to the first is dropped.
 */
export function cleanPolygon(raw: unknown): LL[] | string {
  if (!Array.isArray(raw)) return 'bad boundary';
  const pts: LL[] = [];
  for (const p of raw) {
    if (!p || typeof p.lat !== 'number' || typeof p.lng !== 'number' || !Number.isFinite(p.lat) || !Number.isFinite(p.lng)) return 'bad boundary';
    if (Math.abs(p.lat) > 90 || Math.abs(p.lng) > 180) return 'bad boundary';
    pts.push({ lat: p.lat, lng: p.lng });
  }
  const last = pts[pts.length - 1];
  if (pts.length > 1 && last.lat === pts[0].lat && last.lng === pts[0].lng) pts.pop();
  if (pts.length < 3) return 'a boundary needs at least 3 points';
  if (pts.length > MAX_POLYGON_POINTS) return `a boundary can have at most ${MAX_POLYGON_POINTS} points`;
  if (selfIntersects(pts)) return 'the boundary crosses itself';
  const r = equivalentRadiusM(pts);
  if (r < 10) return 'that boundary is too small';
  if (r > 50_000) return 'that boundary is too big';
  return pts;
}

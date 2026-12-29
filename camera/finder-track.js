// Keeps the chosen box on the scene: direct alignment of the whole frame (shift, scale, roll) to a keyframe
// on a 160 px greyscale pyramid. Matching against a keyframe instead of the previous frame avoids drift.
// ponytail: assumes a mostly still, mostly flat scene; a large moving subject lowers confidence.

const LEVELS = 3, SIZE = 160;
let canvas, ctx;

function grab(view) {
  const k = SIZE / Math.max(view.width, view.height);
  const w = Math.round(view.width * k), h = Math.round(view.height * k);
  canvas ??= document.createElement('canvas');
  if (canvas.width !== w || canvas.height !== h) { canvas.width = w; canvas.height = h; ctx = null; }
  ctx ??= canvas.getContext('2d', { willReadFrequently: true });
  ctx.imageSmoothingQuality = 'high';
  ctx.drawImage(view, 0, 0, w, h);
  const rgba = ctx.getImageData(0, 0, w, h).data, data = new Float32Array(w * h);
  for (let i = 0; i < w * h; i++) data[i] = 0.299 * rgba[i * 4] + 0.587 * rgba[i * 4 + 1] + 0.114 * rgba[i * 4 + 2];
  const pyramid = [{ w, h, data }];
  for (let l = 1; l <= LEVELS; l++) {
    const p = pyramid[l - 1], W = p.w >> 1, H = p.h >> 1, d = new Float32Array(W * H);
    for (let y = 0; y < H; y++) for (let x = 0; x < W; x++) {
      const i = 2 * y * p.w + 2 * x;
      d[y * W + x] = (p.data[i] + p.data[i + 1] + p.data[i + p.w] + p.data[i + p.w + 1]) / 4;
    }
    pyramid.push({ w: W, h: H, data: d });
  }
  return pyramid;
}

// Strong-gradient pixels, spread over a grid; positions are level-0 pixels measured from the frame centre.
function keyframe(pyramid, box, map) {
  const { w, h } = pyramid[0];
  const levels = pyramid.map((img, l) => {
    const cells = new Map(), cell = Math.max(3, Math.round(Math.max(img.w, img.h) / 14));
    for (let y = 1; y < img.h - 1; y++) for (let x = 1; x < img.w - 1; x++) {
      const i = y * img.w + x, d = img.data;
      const g = Math.abs(d[i + 1] - d[i - 1]) + Math.abs(d[i + img.w] - d[i - img.w]);
      if (g < 8) continue;
      const key = Math.floor(y / cell) * 1000 + Math.floor(x / cell);
      const list = cells.get(key) || cells.set(key, []).get(key);
      list.push([g, (x + 0.5) * 2 ** l - 0.5 - w / 2, (y + 0.5) * 2 ** l - 0.5 - h / 2, d[i]]);
    }
    return [...cells.values()].flatMap(list => list.sort((a, b) => b[0] - a[0]).slice(0, l ? 5 : 8));
  });
  const inBox = box && [(box.x - 0.5) * w, (box.y - 0.5) * h, (box.x + box.w - 0.5) * w, (box.y + box.h - 0.5) * h];
  return { levels, map, inBox };
}

const sample = (img, x, y) => {
  const ix = x | 0, iy = y | 0, a = x - ix, b = y - iy, i = iy * img.w + ix, d = img.data;
  return d[i] * (1 - a) * (1 - b) + d[i + 1] * a * (1 - b) + d[i + img.w] * (1 - a) * b + d[i + img.w + 1] * a * b;
};

// T = [a, b, tx, ty]: q = (a*x - b*y + tx, b*x + a*y + ty)
const apply = ([a, b, tx, ty], x, y) => [a * x - b * y + tx, b * x + a * y + ty];
const compose = (T, M) => [T[0] * M[0] - T[1] * M[1], T[1] * M[0] + T[0] * M[1], ...apply(T, M[2], M[3])];

// Template level and image level with matching detail for a given zoom.
function levelsFor(T, l) {
  const s = Math.hypot(T[0], T[1]);
  return s > 1.45 ? [l, l + 1] : s < 0.69 ? [l + 1, l] : [l, l];
}

// Matched template / image values for every template point that lands inside the frame.
function match(key, pyramid, T, l) {
  const [lk, lc] = levelsFor(T, l).map(v => Math.min(v, LEVELS));
  const img = pyramid[lc], { w, h } = pyramid[0], f = 2 ** -lc, pts = [];
  for (const p of key.levels[lk]) {
    const [qx, qy] = apply(T, p[1], p[2]);
    const u = (qx + w / 2 + 0.5) * f - 0.5, v = (qy + h / 2 + 0.5) * f - 0.5;
    if (u < 1 || v < 1 || u > img.w - 3 || v > img.h - 3) continue;
    pts.push({ x: p[1], y: p[2], k: p[3], i: sample(img, u, v), u, v });
  }
  let mk = 0, mi = 0;
  for (const p of pts) { mk += p.k; mi += p.i; }
  mk /= pts.length || 1; mi /= pts.length || 1;
  let kk = 0, ii = 0, ki = 0;
  for (const p of pts) { kk += (p.k - mk) ** 2; ii += (p.i - mi) ** 2; ki += (p.k - mk) * (p.i - mi); }
  const sk = Math.sqrt(kk / (pts.length || 1)) || 1, si = Math.sqrt(ii / (pts.length || 1)) || 1;
  return { pts, img, f, mk, mi, sk, si, ncc: ki / (Math.sqrt(kk * ii) || 1), seen: pts.length / (key.levels[lk].length || 1) };
}

function solve(H, g) {     // 4x4 Gaussian elimination
  const M = H.map((r, i) => [...r, g[i]]);
  for (let c = 0; c < 4; c++) {
    let p = c;
    for (let r = c + 1; r < 4; r++) if (Math.abs(M[r][c]) > Math.abs(M[p][c])) p = r;
    [M[c], M[p]] = [M[p], M[c]];
    if (!M[c][c]) return null;
    for (let r = 0; r < 4; r++) if (r !== c) {
      const k = M[r][c] / M[c][c];
      for (let j = c; j < 5; j++) M[r][j] -= k * M[c][j];
    }
  }
  return M.map((r, i) => r[4] / r[i]);
}

// Gauss-Newton, coarse to fine.
function align(key, pyramid, T, from = 2) {
  for (let l = from; l >= 0; l--) for (let it = 0; it < (l ? 10 : 5); it++) {
    const m = match(key, pyramid, T, l);
    if (m.pts.length < 12) break;
    const H = [[0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0]], g = [0, 0, 0, 0], J = [0, 0, 0, 0];
    const box = key.inBox;
    for (const p of m.pts) {
      const r = (p.i - m.mi) / m.si - (p.k - m.mk) / m.sk;
      const inBox = box && p.x > box[0] && p.y > box[1] && p.x < box[2] && p.y < box[3];
      const weight = (inBox ? 2 : 1) * Math.min(1, 0.6 / (Math.abs(r) || 1));
      const gx = (sample(m.img, p.u + 0.5, p.v) - sample(m.img, p.u - 0.5, p.v)) * m.f / m.si;
      const gy = (sample(m.img, p.u, p.v + 0.5) - sample(m.img, p.u, p.v - 0.5)) * m.f / m.si;
      J[0] = gx * p.x + gy * p.y; J[1] = gy * p.x - gx * p.y; J[2] = gx; J[3] = gy;
      for (let a = 0; a < 4; a++) {
        g[a] -= weight * J[a] * r;
        for (let b = 0; b < 4; b++) H[a][b] += weight * J[a] * J[b];
      }
    }
    for (let a = 0; a < 4; a++) H[a][a] *= 1.01;
    const d = solve(H, g);
    if (!d) break;
    T = T.map((v, i) => v + d[i]);
    if (Math.abs(d[2]) + Math.abs(d[3]) < 0.05 && Math.abs(d[0]) + Math.abs(d[1]) < 0.001) break;
  }
  const m = match(key, pyramid, T, 0);
  return { T, ncc: m.ncc, count: m.pts.length, seen: m.seen };
}

const quality = r => r.count < 25 ? 0 : Math.max(0, r.ncc) * Math.min(1, r.count / 100);

// Fast motion or a sudden zoom: try other scales and a grid of shifts at the coarsest level.
function search(key, pyramid, T) {
  const { w } = pyramid[0], guesses = [];
  for (const k of [1, 1.25, 1.6, 2, 0.8, 0.625, 0.5]) {
    const scaled = [T[0] * k, T[1] * k, T[2] * k, T[3] * k];
    let best = null;
    for (let dx = -6; dx <= 6; dx++) for (let dy = -6; dy <= 6; dy++) {
      const t = [scaled[0], scaled[1], scaled[2] + dx * w / 20, scaled[3] + dy * w / 20];
      const m = match(key, pyramid, t, 2);
      const score = m.pts.length < 12 ? -1 : m.ncc * Math.min(1, m.pts.length / 40);
      if (!best || score > best.score) best = { t, score };
    }
    guesses.push(best);
  }
  return guesses.sort((a, b) => b.score - a.score).slice(0, 3)
    .map(g => align(key, pyramid, g.t)).sort((a, b) => quality(b) - quality(a))[0];
}

export function createTracker(view, box) {
  const first = keyframe(grab(view), box, [1, 0, 0, 0]);
  let key = first, pose = [1, 0, 0, 0], lost = 0;     // pose maps the first frame to the current one
  let last = { box: { ...box }, confidence: first.levels[0].length >= 40 ? 1 : 0 };

  return {
    update(view) {
      const pyramid = grab(view), { w, h } = pyramid[0];
      const relative = k => compose(pose, invert(k.map));     // keyframe -> current, predicted
      let used = key, fit = align(key, pyramid, relative(key), 2);
      // Back within reach of the first frame: use it again, which removes any accumulated error.
      if (key !== first) {
        const home = align(first, pyramid, compose(fit.T, key.map), 1);
        if (home.ncc > 0.8 && home.count > 60) { used = first; fit = home; }
      }
      // Retry from scratch when poor, but not on every frame while the scene stays lost.
      if (quality(fit) < 0.7 && (lost++ % 5 === 0)) {
        const again = search(first, pyramid, pose);
        if (quality(again) > quality(fit)) { used = first; fit = again; }
      }
      const confidence = Math.min(1, Math.max(0, (quality(fit) - 0.45) / 0.4));
      if (confidence > 0.3) {
        lost = 0;
        pose = compose(fit.T, used.map);
        key = used;
        const scale = Math.hypot(fit.T[0], fit.T[1]);
        if (fit.ncc > 0.85 && (fit.seen < 0.55 || scale > 1.7 || scale < 0.6)) key = keyframe(pyramid, null, pose);
        const [cx, cy] = apply(pose, (box.x + box.w / 2 - 0.5) * w, (box.y + box.h / 2 - 0.5) * h);
        const s = Math.hypot(pose[0], pose[1]);
        last = { box: { x: cx / w + 0.5 - box.w * s / 2, y: cy / h + 0.5 - box.h * s / 2, w: box.w * s, h: box.h * s }, confidence };
      } else last = { box: last.box, confidence };
      return last;
    },
  };
}

function invert([a, b, tx, ty]) {
  const d = a * a + b * b;
  return [a / d, -b / d, -(a * tx + b * ty) / d, (b * tx - a * ty) / d];
}

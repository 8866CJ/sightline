// Sightline shot finder: detect subjects, propose crops, rank them (GAIC model + composition rules),
// then guide the phone to the chosen one. Contract: ARCHITECTURE.md. All boxes are 0..1 of the view.
export { createTracker } from './finder-track.js';

const url = path => new URL(path, import.meta.url).href;
const clamp = (v, lo = 0, hi = 1) => Math.min(hi, Math.max(lo, v));
const bell = (v, width) => Math.exp(-((v / width) ** 2));
const tick = () => new Promise(r => setTimeout(r));

// ---------------------------------------------------------------- guidance

export function guidance(box, { canZoomIn = true, canZoomOut = true } = {}) {
  const dx = box.x + box.w / 2 - 0.5, dy = box.y + box.h / 2 - 0.5;
  const zoom = 1 / Math.max(box.w, box.h, 0.01);
  const aligned = Math.abs(dx) < 0.04 && Math.abs(dy) < 0.04 && Math.abs(Math.log(zoom)) < 0.09;
  let text = 'Hold still';
  if (!aligned) {
    const off = Math.max(Math.abs(dx), Math.abs(dy));
    const pan = Math.abs(dx) >= Math.abs(dy) ? (dx > 0 ? 'Move right' : 'Move left') : (dy > 0 ? 'Move down' : 'Move up');
    const both = Math.min(Math.abs(dx), Math.abs(dy)) > off * 0.5; // say what the arrow shows
    if (off >= 0.08) text = both ? `Move ${dy > 0 ? 'down' : 'up'} and ${dx > 0 ? 'right' : 'left'}` : pan;
    else if (zoom > 1.09) text = canZoomIn ? `Zoom in ${zoom.toFixed(1)}x` : 'Step closer';
    else if (zoom < 0.92) text = canZoomOut ? `Zoom out ${(1 / zoom).toFixed(1)}x` : 'Step back';
    else text = pan + ' a little';
  }
  return { dx, dy, zoom, aligned, text };
}

// ---------------------------------------------------------------- loading

const FILES = {     // [path, approx bytes] for the progress bar
  wasm: ['../vendor/aesthetic/ort-wasm-simd-threaded.wasm', 14.8e6],
  bb: ['../vendor/aesthetic/gaic-backbone.onnx', 3.6e6],
  hd: ['../vendor/aesthetic/gaic-head.onnx', 2.2e6],
  objects: ['../vendor/mediapipe/models/efficientdet_lite0.tflite', 4.6e6],
  faces: ['../vendor/mediapipe/models/blaze_face_short_range.tflite', 0.23e6],
};

let ready = null, worker = null, objectDetector = null, faceDetector = null;
const pending = new Map();
let calls = 0;

function ask(type, args, transfer = []) {
  return new Promise((resolve, reject) => {
    const id = ++calls;
    const timer = setTimeout(() => { pending.delete(id); reject(new Error('aesthetic model timed out')); }, 20000);
    pending.set(id, { resolve, reject, timer });
    worker.postMessage({ id, type, ...args }, transfer);
  });
}

async function fetchAll(onProgress) {
  const total = Object.values(FILES).reduce((n, f) => n + f[1], 0);
  let loaded = 0;
  return Object.fromEntries(await Promise.all(Object.entries(FILES).map(async ([key, [path]]) => {
    const res = await fetch(url(path));
    if (!res.ok) throw new Error(`${path}: ${res.status}`);
    const chunks = [], reader = res.body.getReader();
    for (let r; !(r = await reader.read()).done;) {
      chunks.push(r.value);
      loaded += r.value.length;
      onProgress(Math.min(0.9, 0.9 * loaded / total));
    }
    return [key, await new Blob(chunks).arrayBuffer()];
  })));
}

async function load(onProgress) {
  onProgress(0);
  const files = await fetchAll(onProgress);
  if (!objectDetector) try {
    const { FilesetResolver, ObjectDetector, FaceDetector } = await import('../vendor/mediapipe/vision_bundle.mjs');
    const fileset = await FilesetResolver.forVisionTasks(url('../vendor/mediapipe/wasm'));
    faceDetector = await FaceDetector.createFromOptions(fileset,
      { baseOptions: { modelAssetBuffer: new Uint8Array(files.faces) }, minDetectionConfidence: 0.5 });
    objectDetector = await ObjectDetector.createFromOptions(fileset,
      { baseOptions: { modelAssetBuffer: new Uint8Array(files.objects) }, scoreThreshold: 0.32, maxResults: 20 });
  } catch (e) { console.warn('finder: detectors unavailable, using saliency only', e); }
  onProgress(0.95);
  if (!worker) try {
    worker = new Worker(url('./finder-worker.js'), { type: 'module' });
    worker.onmessage = ({ data }) => {
      const p = pending.get(data.id);
      if (!p) return;
      pending.delete(data.id);
      clearTimeout(p.timer);
      data.error ? p.reject(new Error(data.error)) : p.resolve(data.result);
    };
    worker.onerror = e => { for (const p of pending.values()) p.reject(new Error(e.message || 'finder worker failed')); pending.clear(); };
    await ask('init', { wasm: files.wasm, bb: files.bb, hd: files.hd }, [files.wasm, files.bb, files.hd]);
  } catch (e) {
    console.warn('finder: aesthetic model unavailable, ranking by rules only', e);
    worker?.terminate();
    worker = null;
  }
  onProgress(1);
}

export function initFinder(onProgress = () => {}) {
  ready ??= load(onProgress).then(
    () => { if (!worker || !objectDetector) ready = null; },     // retry the missing part next time
    e => { ready = null; throw e; });
  return ready.then(() => onProgress(1));
}

// ---------------------------------------------------------------- image analysis

function shrink(view, w, h) {
  const c = Object.assign(document.createElement('canvas'), { width: Math.round(w), height: Math.round(h) });
  const ctx = c.getContext('2d', { willReadFrequently: true });
  ctx.imageSmoothingQuality = 'high';
  ctx.drawImage(view, 0, 0, c.width, c.height);
  return c;
}

const fit = (view, long) => shrink(view, view.width * long / Math.max(view.width, view.height), view.height * long / Math.max(view.width, view.height));

function integral(values, w, h) {
  const t = new Float64Array((w + 1) * (h + 1));
  for (let y = 0; y < h; y++) {
    let row = 0;
    for (let x = 0; x < w; x++) {
      row += values[y * w + x];
      t[(y + 1) * (w + 1) + x + 1] = t[y * (w + 1) + x + 1] + row;
    }
  }
  return box => {     // sum inside a 0..1 box
    const x0 = Math.round(clamp(box.x) * w), x1 = Math.round(clamp(box.x + box.w) * w);
    const y0 = Math.round(clamp(box.y) * h), y1 = Math.round(clamp(box.y + box.h) * h);
    return t[y1 * (w + 1) + x1] - t[y0 * (w + 1) + x1] - t[y1 * (w + 1) + x0] + t[y0 * (w + 1) + x0];
  };
}

// Longest near-horizontal line: angle (degrees, + = right end lower), length (fraction), height at the middle.
function longestLine(grad, w, h) {
  const found = [];
  for (let deg = -15; deg <= 15; deg += 0.5) {
    const t = Math.tan(deg * Math.PI / 180), bins = new Float32Array(h * 2);
    for (const [x, y, a] of grad) if (Math.abs(a - deg) < 6) bins[Math.round(y - (x - w / 2) * t + h / 2)]++;
    let n = 0, at = 0;
    for (let i = 0; i + 1 < bins.length; i++) if (bins[i] + bins[i + 1] > n) { n = bins[i] + bins[i + 1]; at = i + 0.5; }
    found.push({ deg, length: Math.min(1, n / w), y: (at - h / 2) / h });
  }
  // Neighbouring angles often tie on a clean edge: take the middle one, not the first.
  const top = Math.max(...found.map(f => f.length)), i = found.findIndex(f => f.length === top);
  let j = i;
  while (found[j + 1]?.length >= top * 0.98) j++;
  const best = found[(i + j) >> 1];
  return [best, ...found.filter(f => f !== best).sort((a, b) => b.length - a.length)];
}

// Edge pixels whose direction is within 20 degrees of horizontal (or of vertical, with x/y swapped).
function edges(grey, w, h, vertical, keep = () => true) {
  const list = [], at = vertical ? (x, y) => grey[x * h + y] : (x, y) => grey[y * w + x];
  const W = vertical ? h : w, H = vertical ? w : h;
  for (let y = 1; y < H - 1; y++) for (let x = 1; x < W - 1; x++) {
    const gx = at(x + 1, y - 1) + 2 * at(x + 1, y) + at(x + 1, y + 1) - at(x - 1, y - 1) - 2 * at(x - 1, y) - at(x - 1, y + 1);
    const gy = at(x - 1, y + 1) + 2 * at(x, y + 1) + at(x + 1, y + 1) - at(x - 1, y - 1) - 2 * at(x, y - 1) - at(x + 1, y - 1);
    if (Math.abs(gy) > 60 && Math.abs(gy) > 2.7 * Math.abs(gx) && keep(vertical ? y : x))
      list.push([x, y, Math.atan(-gx / gy) * 180 / Math.PI]);
  }
  return list;
}

// Tilt = degrees to rotate the phone, + = clockwise. 0 when unsure.
export function findTilt(grey, w, h) {
  const lines = longestLine(edges(grey, w, h, false), w, h), best = lines[0];
  const rival = lines.find(l => Math.abs(l.deg - best.deg) > 3);
  const sure = best.length > 0.45 && best.length > 1.25 * (rival?.length || 0);
  // Upright lines on both halves of the frame: averaging the two cancels perspective convergence.
  const [l, r] = [x => x < w / 2, x => x >= w / 2].map(side => longestLine(edges(grey, w, h, true, side), h, w)[0]);
  const upright = l.length > 0.4 && r.length > 0.4 && Math.abs(l.deg - r.deg) < 8 ? -(l.deg + r.deg) / 2 : null;
  // A road, floor or row of seats slopes without the phone being crooked. So a sloping line counts only when upright
  // lines agree with it, or when nothing contradicts it and it is long and only a little off, like a real horizon.
  if (sure && (upright === null ? Math.abs(best.deg) < 1 || (best.length > 0.6 && Math.abs(best.deg) <= 7) : Math.abs(upright - best.deg) < 2.5))
    return { tilt: Math.abs(best.deg) < 1 ? 0 : best.deg, horizon: best.length > 0.6 ? best.y + 0.5 : null };
  return { tilt: Math.abs(upright || 0) < 1.5 ? 0 : upright, horizon: null };
}

function analyse(view) {
  const c = fit(view, 256), w = c.width, h = c.height;
  const rgb = c.getContext('2d').getImageData(0, 0, w, h).data;
  const grey = new Float32Array(w * h), chroma = new Float32Array(w * h * 2), mean = [0, 0, 0];
  for (let i = 0; i < w * h; i++) {
    const r = rgb[i * 4], g = rgb[i * 4 + 1], b = rgb[i * 4 + 2];
    grey[i] = 0.299 * r + 0.587 * g + 0.114 * b;
    chroma[i * 2] = r - g;
    chroma[i * 2 + 1] = (r + g) / 2 - b;
    mean[0] += grey[i]; mean[1] += chroma[i * 2]; mean[2] += chroma[i * 2 + 1];
  }
  for (let k = 0; k < 3; k++) mean[k] /= w * h;
  const edge = new Float32Array(w * h);
  for (let y = 1; y < h - 1; y++) for (let x = 1; x < w - 1; x++) {
    const i = y * w + x;
    edge[i] = Math.abs(grey[i + 1] - grey[i - 1]) + Math.abs(grey[i + w] - grey[i - w]);
  }
  // Saliency: regions that differ from the average colour/brightness or are busy, blurred by the integral image.
  const raw = new Float32Array(w * h);
  for (let i = 0; i < w * h; i++)
    raw[i] = Math.abs(grey[i] - mean[0]) * 0.5 + Math.hypot(chroma[i * 2] - mean[1], chroma[i * 2 + 1] - mean[2]) + edge[i] * 0.6;
  const sum = integral(raw, w, h), sal = new Float32Array(w * h), r = 6;
  let peak = 0;
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const v = sum({ x: (x - r) / w, y: (y - r) / h, w: (2 * r + 1) / w, h: (2 * r + 1) / h }) / (2 * r + 1) ** 2;
    sal[y * w + x] = v;
    peak = Math.max(peak, v);
  }
  // Keep only what stands out.
  let avg = 0;
  for (const v of sal) avg += v / sal.length;
  for (let i = 0; i < sal.length; i++) sal[i] = Math.max(0, sal[i] - avg);
  let sx = 0, sy = 0, st = 0;
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const v = sal[y * w + x];
    st += v; sx += v * (x + 0.5) / w; sy += v * (y + 0.5) / h;
  }
  const centre = st ? { x: sx / st, y: sy / st } : { x: 0.5, y: 0.5 };
  let vx = 0, vy = 0;
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const v = sal[y * w + x];
    vx += v * ((x + 0.5) / w - centre.x) ** 2;
    vy += v * ((y + 0.5) / h - centre.y) ** 2;
  }
  const bw = st ? 3 * Math.sqrt(vx / st) : 1, bh = st ? 3 * Math.sqrt(vy / st) : 1;

  // Mirror symmetry around candidate vertical axes (correlation of the two sides).
  const axes = [];
  for (let axis = 0.3; axis <= 0.701; axis += 0.025) {
    const ax = Math.round(axis * w), half = Math.min(ax, w - ax) - 1;
    let ab = 0, aa = 0, bb = 0;
    for (let y = 0; y < h; y += 2) for (let d = 2; d < half; d++) {
      const i = y * w + ax - 1 - d, j = y * w + ax + d;
      const a = grey[i] - mean[0], b = grey[j] - mean[0];
      ab += a * b; aa += a * a; bb += b * b;
    }
    axes.push({ x: ax / w, value: ab / (Math.sqrt(aa * bb) || 1) });
  }
  const sym = axes.sort((a, b) => b.value - a.value)[0];

  return {
    w, h, grey, saliency: integral(sal, w, h), salTotal: st, centre,
    blob: { x: clamp(centre.x - bw / 2), y: clamp(centre.y - bh / 2), w: Math.min(bw, 1), h: Math.min(bh, 1) },
    edge: integral(edge, w, h), luma: integral(grey, w, h),
    bright: integral(grey.map(v => +(v > 245)), w, h), dark: integral(grey.map(v => +(v < 12)), w, h),
    symmetry: sym.value > 0.55 ? sym : null,
    ...findTilt(grey, w, h),
  };
}

// ---------------------------------------------------------------- detection

const inside = (a, b) => {     // fraction of box a that is inside box b
  const w = Math.min(a.x + a.w, b.x + b.w) - Math.max(a.x, b.x), h = Math.min(a.y + a.h, b.y + b.h) - Math.max(a.y, b.y);
  return w > 0 && h > 0 ? w * h / (a.w * a.h) : 0;
};
const union = boxes => {
  const x = Math.min(...boxes.map(b => b.x)), y = Math.min(...boxes.map(b => b.y));
  return { x, y, w: Math.max(...boxes.map(b => b.x + b.w)) - x, h: Math.max(...boxes.map(b => b.y + b.h)) - y };
};
const clip = b => {
  const x = clamp(b.x), y = clamp(b.y);
  return { ...b, x, y, w: clamp(b.x + b.w) - x, h: clamp(b.y + b.h) - y };
};

function faceFrom(d, cw, ch, place) {
  const b = d.boundingBox, k = d.keypoints;
  const box = place(b.originX / cw, b.originY / ch, b.width / cw, b.height / ch);
  // keypoints: 0 right eye, 1 left eye, 2 nose tip, 3 mouth, 4 right ear, 5 left ear
  const pt = i => { const p = place(k[i].x, k[i].y, 0, 0); return { x: p.x, y: p.y }; };
  const [e1, e2, nose, mouth, r, l] = [0, 1, 2, 3, 4, 5].map(pt);
  const eyes = { x: (e1.x + e2.x) / 2, y: (e1.y + e2.y) / 2 };
  const ears = { x: (r.x + l.x) / 2, y: (r.y + l.y) / 2 };
  const span = Math.abs(l.x - r.x) || box.w;
  const turn = (nose.x - ears.x) / span;                        // + = looking toward the right of the image
  const fromAbove = (nose.y - ears.y) / Math.max(mouth.y - eyes.y, 1e-3);
  return {
    ...clip(box), score: d.categories[0].score, eyes,
    look: Math.abs(turn) > 0.22 ? Math.sign(turn) : 0,
    above: Math.abs(turn) < 0.3 && fromAbove > 0.9,
  };
}

function detect(view) {
  if (!objectDetector) return { objects: [], faces: [] };
  const c = fit(view, Math.min(640, Math.max(view.width, view.height)));
  const objects = objectDetector.detect(c).detections.map(d => ({
    ...clip({ x: d.boundingBox.originX / c.width, y: d.boundingBox.originY / c.height, w: d.boundingBox.width / c.width, h: d.boundingBox.height / c.height }),
    name: d.categories[0].categoryName, score: d.categories[0].score,
  })).filter(o => o.w > 0.02 && o.h > 0.02);
  const faces = faceDetector.detect(c).detections.map(d => faceFrom(d, c.width, c.height, (x, y, w, h) => ({ x, y, w, h })));
  // The short-range face model misses small faces, so look again at the top of each person.
  for (const p of objects.filter(o => o.name === 'person').slice(0, 4)) {
    if (faces.some(f => inside(f, p) > 0.5)) continue;
    const W = view.width, H = view.height, side = Math.max(p.w * W, p.h * H * 0.35);
    const sx = (p.x + p.w / 2) * W - side / 2, sy = p.y * H - side * 0.15;
    const z = Object.assign(document.createElement('canvas'), { width: 256, height: 256 });
    z.getContext('2d').drawImage(view, sx, sy, side, side, 0, 0, 256, 256);
    const found = faceDetector.detect(z).detections[0];
    if (found) faces.push(faceFrom(found, 256, 256, (x, y, w, h) => ({ x: (sx + x * side) / W, y: (sy + y * side) / H, w: w * side / W, h: h * side / H })));
  }
  // Round things (bowls, cups, clocks) can pass for a face. Animal faces are kept: they frame well the same way.
  const real = f => objects.some(o => FACED.has(o.name) && inside(f, o) > 0.5) || !objects.some(o => !BACKDROP.has(o.name) && !FACED.has(o.name) && inside(f, o) > 0.6);
  return { objects, faces: faces.filter(real) };
}

// Things that are scenery or furniture rather than "the subject".
const BACKDROP = new Set(['dining table', 'bed', 'couch', 'tv', 'refrigerator', 'sink', 'toilet', 'oven', 'bench', 'chair']);

const FACED = new Set(['person', 'cat', 'dog', 'horse', 'bird', 'sheep', 'cow', 'bear', 'teddy bear']);

function pickSubject({ objects, faces }, a) {
  const weigh = o => o.score * Math.sqrt(o.w * o.h) * (1.3 - Math.hypot(o.x + o.w / 2 - 0.5, o.y + o.h / 2 - 0.5));
  const people = objects.filter(o => o.name === 'person' && o.score > 0.4 && o.w * o.h > 0.008);
  const main = people.filter(p => p.w * p.h > 0.3 * Math.max(...people.map(q => q.w * q.h)));
  const bigFaces = faces.filter(f => f.h > 0.35 * Math.max(...faces.map(g => g.h)));
  if (main.length || bigFaces.length) {
    const box = union([...main, ...bigFaces]);
    const body = main.length === 1 ? main[0] : null;
    const face = bigFaces.length ? union(bigFaces) : null;
    const heads = face ? face.y - 0.45 * Math.max(...bigFaces.map(f => f.h)) : box.y;
    return {
      // An animal's face frames like a portrait, but its ears reach well past what the face detector marks.
      animal: !main.length && objects.find(o => o.name !== 'person' && FACED.has(o.name) && inside(face, o) > 0.5),
      kind: 'person', box, face, body, faces: bigFaces, count: Math.max(main.length, bigFaces.length),
      anchor: bigFaces.length
        ? { x: bigFaces.reduce((s, f) => s + f.eyes.x, 0) / bigFaces.length, y: bigFaces.reduce((s, f) => s + f.eyes.y, 0) / bigFaces.length }
        : { x: box.x + box.w / 2, y: box.y + box.h * 0.12 },
      top: Math.min(heads, box.y),
      standing: !!body && body.h * a.h > 1.8 * body.w * a.w,
      look: bigFaces.length === 1 ? bigFaces[0].look : 0,
    };
  }
  const things = objects.filter(o => o.w * o.h > 0.012 && o.w * o.h < 0.8 && !BACKDROP.has(o.name) && o.score > 0.38)
    .sort((p, q) => weigh(q) - weigh(p));
  if (things.length) {
    // Several of the same kind close together (fruit, flowers, cups) form one subject.
    const first = things[0];
    const near = things.filter(o => o.name === first.name
      && Math.hypot(o.x + o.w / 2 - first.x - first.w / 2, o.y + o.h / 2 - first.y - first.h / 2) < Math.max(first.w, first.h) * 1.5);
    const box = union(near);
    return { kind: 'thing', name: first.name, box, top: box.y, anchor: { x: box.x + box.w / 2, y: box.y + box.h / 2 } };
  }
  if (a.salTotal && a.blob.w * a.blob.h < 0.3)
    return { kind: 'salient', box: a.blob, anchor: { ...a.centre } };
  return null;
}

// ---------------------------------------------------------------- candidates and rules

function candidates(view, aspect, subject) {
  const W = view.width, H = view.height;
  const max = aspect > W / H ? { w: 1, h: W / (aspect * H) } : { w: aspect * H / W, h: 1 };
  const out = new Map();
  const add = (s, x, y) => {
    const w = max.w * s, h = max.h * s;
    x = clamp(x, 0, 1 - w); y = clamp(y, 0, 1 - h);
    out.set(`${s}:${Math.round(x * 40)}:${Math.round(y * 40)}`, { x, y, w, h, s });
  };
  for (const s of [1, 0.9, 0.8, 0.7, 0.6, 0.5, 0.42]) {
    const sx = 1 - max.w * s, sy = 1 - max.h * s, nx = sx > 0.01 ? 4 : 0, ny = sy > 0.01 ? 4 : 0;
    add(s, sx / 2, sy / 2);
    for (let i = 0; i <= nx; i++) for (let j = 0; j <= ny; j++) add(s, nx ? sx * i / nx : 0, ny ? sy * j / ny : 0);
    if (subject) for (const tx of [1 / 3, 0.5, 2 / 3]) for (const ty of subject.kind === 'person' ? [0.3, 0.4] : [1 / 3, 0.5, 2 / 3])
      add(s, subject.anchor.x - tx * max.w * s, subject.anchor.y - ty * max.h * s);
  }
  return [...out.values()];
}

// Every term is a weighted score for one composition rule. The names are used to explain the pick.
export function rules(c, a, subject, found) {
  const t = {};
  const rx = x => (x - c.x) / c.w, ry = y => (y - c.y) / c.h;
  const area = c.w * c.h;

  if (subject) {
    const { box, anchor, kind } = subject;
    const ax = rx(anchor.x), ay = ry(anchor.y);
    const fill = Math.max(box.w / c.w, box.h / c.h);
    const middle = a.symmetry || fill > 0.55 || (subject.count > 1) ? 1 : 0.7;
    const px = Math.max(bell(ax - 1 / 3, 0.09), bell(ax - 2 / 3, 0.09), middle * bell(ax - 0.5, 0.09));
    const py = kind === 'person' ? bell(ay - (subject.standing && fill < 0.95 ? 0.25 : 0.34), 0.13)
      : Math.max(bell(ay - 0.5, 0.14), bell(ay - 1 / 3, 0.1), bell(ay - 0.62, 0.1));
    t.place = 0.9 * px + 0.6 * py;
    const kept = inside(box, c);
    if (kind === 'person') {
      const head = ry(subject.top);
      t.headroom = subject.top < 0.01 && c.y < 0.01 ? 0          // already cut by the camera: nothing to decide
        : head < -0.01 ? -1.5 : head < 0.025 ? -0.5 : head <= 0.16 ? 0.8 : Math.max(-0.6, 0.8 - (head - 0.16) * 5);
      for (const f of subject.faces) if (inside(f, c) < 0.98) t.cut = (t.cut || 0) - 2;
      const whole = subject.animal || box, sides = (Math.min(whole.x + whole.w, c.x + c.w) - Math.max(whole.x, c.x)) / whole.w;
      if (sides < 0.96) t.sides = -(subject.animal ? 5 : 2.5) * (1 - sides);
      const p = subject.body;
      if (subject.standing && p.y + p.h < 0.985) {              // feet visible, so we know where the joints are
        const cut = (c.y + c.h - p.y) / p.h;
        t.joints = cut >= 1.04 ? 0.9 : cut > 0.84 ? -1.4 : cut > 0.67 && cut < 0.8 ? -0.9 : cut > 0.44 && cut < 0.54 ? -0.5 : cut < 0.2 ? -0.6 : 0.2;
      }
    } else {
      if (kept < 0.97) t.cut = -3 * (1 - kept);
      const sides = (Math.min(box.x + box.w, c.x + c.w) - Math.max(box.x, c.x)) / box.w;
      if (FACED.has(subject.name) && sides < 0.98) t.sides = -0.4 - 5 * (1 - sides);        // an animal loses an ear or its tail
    }
    // How much of the frame the subject fills (linear, not area).
    const want = kind === 'person' ? (subject.standing ? 0.82 : 0.85) : 0.62;
    t.fill = 0.9 * bell(Math.log(Math.max(fill, 0.02) / want), 0.55);
    if (kind !== 'person' && fill > 0.93) t.fill -= 0.6;
    if (subject.look) t.look = clamp((0.5 - ax) * subject.look * 3, -0.6, 0.6);
  }

  // Other things the border slices through.
  let sliced = 0;
  for (const o of found.objects) {
    if (o.score < 0.4 || o.w * o.h < 0.01 || o.w * o.h > 0.5 || (subject && inside(o, subject.box) > 0.6)) continue;
    const f = inside(o, c);
    if (f > 0.12 && f < 0.85) sliced += 0.2;
  }
  if (sliced) t.sliced = -Math.min(sliced, 0.6);

  const ring = 0.07;
  const inner = { x: c.x + c.w * ring, y: c.y + c.h * ring, w: c.w * (1 - 2 * ring), h: c.h * (1 - 2 * ring) };
  const all = a.edge(c) / area, border = (a.edge(c) - a.edge(inner)) / (area - inner.w * inner.h);
  t.clutter = 0.7 * clamp(1 - border / (all + 2), -0.6, 0.6);

  if (a.salTotal) {
    const share = a.saliency(c) / a.salTotal;
    // Keeping the interesting part while dropping area is good; losing it is bad.
    t.interest = 0.9 * clamp(share - area, -0.5, 0.5) - 1.2 * Math.max(0, 0.75 - share);
    if (!subject || subject.kind === 'salient') {
      const bx = rx(a.centre.x);
      t.balance = 0.4 * bell(Math.abs(bx - 0.5) - 0.08, 0.14);
    }
  }
  if (a.horizon != null) {
    const hy = ry(a.horizon);
    if (hy > 0 && hy < 1) t.horizon = (subject?.kind === 'person' ? 0.3 : 1) * (0.9 * Math.max(bell(hy - 1 / 3, 0.07), bell(hy - 2 / 3, 0.07)) - 0.5 * bell(hy - 0.5, 0.07));
  }
  if (a.symmetry && (!subject || Math.abs(subject.anchor.x - a.symmetry.x) < 0.1))
    t.symmetry = 1.4 * (a.symmetry.value - 0.4) * bell(rx(a.symmetry.x) - 0.5, 0.05);

  // Digital zoom costs sharpness.
  t.zoom = -2.2 * (1 - c.s) ** 2;
  return t;
}

const total = t => Object.values(t).reduce((s, v) => s + v, 0);

function reasonFor(c, full, subject, a) {
  if (c.s === 1 && Math.abs(c.x - full.x) + Math.abs(c.y - full.y) < 0.03) return 'Already well framed';
  const ax = subject && (subject.anchor.x - c.x) / c.w, hy = a.horizon != null && (a.horizon - c.y) / c.h;
  const say = {
    place: () => Math.abs(ax - 1 / 3) < 0.08 ? 'Subject on the left third' : Math.abs(ax - 2 / 3) < 0.08 ? 'Subject on the right third'
      : Math.abs(ax - 0.5) < 0.07 ? 'Subject centred' : null,
    headroom: () => c.terms.headroom > 0.3 ? 'Comfortable headroom' : null,
    joints: () => c.terms.joints >= 0.9 ? 'Whole body in frame' : c.terms.joints > 0 ? 'Crops between the joints' : null,
    cut: () => 'Keeps the subject whole',
    sides: () => 'Keeps the subject whole',
    fill: () => c.s < full.s ? 'Tighter on the subject' : null,
    look: () => c.terms.look > 0.1 ? 'Room to look into' : null,
    sliced: () => 'Fewer things cut at the edges',
    clutter: () => c.terms.clutter > 0 ? 'Cleaner edges' : null,
    interest: () => c.s < full.s ? 'Less empty space' : null,
    balance: () => 'Balanced framing',
    horizon: () => Math.abs(hy - 1 / 3) < 0.07 ? 'Horizon on the upper third' : Math.abs(hy - 2 / 3) < 0.07 ? 'Horizon on the lower third' : null,
    symmetry: () => c.terms.symmetry > 0.2 ? 'Centred and symmetrical' : null,
    model: () => 'Strongest framing',
  };
  const gains = Object.keys(say).map(k => [k, (c.terms[k] || 0) - (full.terms[k] || 0)]).sort((p, q) => q[1] - p[1]);
  for (const [k, gain] of gains) {
    const text = gain > 0.1 && say[k]();
    if (text) return text === 'Strongest framing' && c.rank ? 'Another strong framing' : text;
  }
  return c.rank ? 'A different take' : 'Best overall balance';
}

// ---------------------------------------------------------------- light and tips

function exposureFor(box, a, subject) {
  const px = b => Math.max(1, b.w * a.w * b.h * a.h);
  const mean = a.luma(box) / px(box), high = a.bright(box) / px(box), low = a.dark(box) / px(box);
  const target = subject?.face || (subject?.kind !== 'salient' && subject?.box);
  const lit = target && a.luma(target) / px(target);
  const around = target && px(box) > px(target) * 1.2 ? (a.luma(box) - a.luma(target)) / (px(box) - px(target)) : null;
  let ev = 0, light = 'Good light';
  if (mean < 55) { ev = 0.7; light = 'Low light, hold steady'; }
  else if (around > 110 && lit < around * 0.65) { ev = clamp(Math.log2(110 / Math.max(lit, 1)) * 0.8, 0.3, 1.3); light = 'Backlit, brightening the subject'; }
  else if (subject?.face && lit > 205) { ev = -0.7; light = 'Face is very bright'; }
  else if (high > 0.08) { ev = -0.7; light = 'Bright highlights'; }
  else if (low > 0.2 && high > 0.02) light = 'Harsh contrast';
  else if (mean > 190) { ev = -0.3; light = 'Very bright'; }
  else if (mean < 80) { ev = 0.3; light = 'A bit dim'; }
  return { exposure: Math.round(ev * 10) / 10, light };
}

export const HEADLESS = 'Tilt up, the head is cut off'; // no crop can fix this one

function moveTip(box, subject) {
  if (!subject) return;
  if ((subject.kind === 'person' || FACED.has(subject.name)) && subject.top < 0.01 && !subject.faces?.some(f => f.y > 0.03)) return HEADLESS;
  if (subject.kind === 'person') {
    if (subject.faces.some(f => f.above)) return 'Lower the phone to eye level';
    const f = subject.faces[0];
    if (subject.body && subject.body.y < 0.01 && subject.body.y + subject.body.h > 0.99 && f && f.h < 0.15) return 'Step back to fit the whole body';
  }
  if (box.s <= 0.55) return 'Step closer instead of zooming';
}

// ---------------------------------------------------------------- scan

async function modelScores(view, list) {
  if (!worker) return null;
  const k = 256 / Math.min(view.width, view.height);
  const w = Math.round(view.width * k / 32) * 32, h = Math.round(view.height * k / 32) * 32;
  const rgba = shrink(view, w, h).getContext('2d').getImageData(0, 0, w, h).data;
  const boxes = Float32Array.from(list.flatMap(c => [c.x, c.y, c.w, c.h]));
  try { return await ask('score', { rgba, w, h, boxes }, [rgba.buffer, boxes.buffer]); }
  catch (e) { console.warn('finder: model scoring failed, ranking by rules only', e); return null; }
}

const iou = (a, b) => { const i = inside(a, b) * a.w * a.h; return i / (a.w * a.h + b.w * b.h - i); };

export async function scan(view, { aspect = view.width / view.height, weights = { model: 0.6, rules: 1 }, debug = false } = {}) {
  await initFinder();
  // Work from one frozen copy: the caller may keep drawing video into `view` while we await.
  const frame = shrink(view, view.width, view.height);
  const found = detect(frame);
  await tick();
  const a = analyse(frame);
  await tick();
  const subject = pickSubject(found, a);
  const list = candidates(frame, aspect, subject);
  const scores = await modelScores(frame, list);
  let mean = 0, sd = 1;
  if (scores) {
    mean = scores.reduce((s, v) => s + v, 0) / scores.length;
    sd = Math.sqrt(scores.reduce((s, v) => s + (v - mean) ** 2, 0) / scores.length) || 1;
  }
  list.forEach((c, i) => {
    c.terms = rules(c, a, subject, found);
    for (const k in c.terms) c.terms[k] *= weights.rules;
    if (scores) c.terms.model = weights.model * clamp((scores[i] - mean) / Math.max(sd, 0.1), -2.5, 2.5);
    c.total = total(c.terms);
  });
  const full = list[0];     // the whole view, centred: what the user gets without moving
  // Asking someone to move for a barely different picture isn't worth it: suggest a real change, or none.
  for (const c of list) if (c !== full && iou(c, full) > 0.7) { c.terms.nudge = -0.35; c.total -= 0.35; }
  const ranked = [...list].sort((p, q) => q.total - p.total);
  const picks = [ranked[0]];
  for (const c of ranked) {
    if (picks.length === 3) break;
    if (c.total > ranked[0].total - 1.9 && picks.every(p => iou(c, p) < 0.55)) picks.push(c);
  }
  const shots = picks.map((c, rank) => {
    c.rank = rank;
    const { exposure } = exposureFor(c, a, subject);
    const move = moveTip(c, subject);
    return {
      box: { x: c.x, y: c.y, w: c.w, h: c.h },
      score: Math.round(100 / (1 + Math.exp(-(c.total - 1.2)))) / 100,
      reason: reasonFor(c, full, subject, a),
      exposure, tilt: a.tilt,
      ...(move && { move }),
      ...(debug && { terms: c.terms }),
    };
  });
  const box = subject && { x: subject.box.x, y: subject.box.y, w: subject.box.w, h: subject.box.h };
  return {
    shots, light: exposureFor(shots[0].box, a, subject).light, subject: box,
    ...(debug && { found, kind: subject?.kind, horizon: a.horizon, symmetry: a.symmetry, model: !!scores }),
  };
}

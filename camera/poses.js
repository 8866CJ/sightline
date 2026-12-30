// Pose outlines, and a guide traced from any photo. Contract: ARCHITECTURE.md.
import DATA from './poses/data.js';
import FIGURES from './poses/figures.js';

export const POSES = DATA.map(([id, name, category, tip, d]) => ({ id, name, category, tip,
  svg: `<svg viewBox="0 0 300 400" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"><path d="${d}"/></svg>`,
  tile: ((b, [x, y, r, e]) => `<svg viewBox="${x} ${y} ${r - x} ${e - y}"><path class="b" fill-rule="evenodd" d="${b}"/><path class="l" d="${d}"/></svg>`)(...FIGURES[id]) }));

const url = (path) => new URL(path, import.meta.url).href;
let segmenter = null;
const load = () => segmenter ||= (async () => {
  const { FilesetResolver, ImageSegmenter } = await import('../vendor/mediapipe/vision_bundle.mjs');
  return ImageSegmenter.createFromOptions(await FilesetResolver.forVisionTasks(url('../vendor/mediapipe/wasm')), {
    baseOptions: { modelAssetPath: url('../vendor/mediapipe/models/selfie_segmenter.tflite') },
    runningMode: 'IMAGE', outputConfidenceMasks: true, outputCategoryMask: false });
})().catch((e) => { segmenter = null; throw e; });

const canvas = (width, height) => Object.assign(document.createElement('canvas'), { width: Math.round(width), height: Math.round(height) });

// Clears patches smaller than `share` of the largest one. Returns the box around the rest, or null if nothing is big enough.
export function dropSpecks(on, w, h, share) {
  const label = new Int32Array(w * h), parts = [null];
  for (let s = 0; s < w * h; s++) {
    if (!on[s] || label[s]) continue;
    const id = parts.length, p = { n: 0, x0: w, y0: h, x1: 0, y1: 0 }, todo = [s];
    parts.push(p); label[s] = id;
    while (todo.length) {
      const i = todo.pop(), x = i % w, y = (i - x) / w;
      p.n++; p.x0 = Math.min(p.x0, x); p.x1 = Math.max(p.x1, x); p.y0 = Math.min(p.y0, y); p.y1 = Math.max(p.y1, y);
      for (const [j, ok] of [[i - 1, x > 0], [i + 1, x < w - 1], [i - w, y > 0], [i + w, y < h - 1]])
        if (ok && on[j] && !label[j]) { label[j] = id; todo.push(j); }
    }
  }
  const most = Math.max(0, ...parts.slice(1).map((p) => p.n)), kept = parts.map((p) => !!p && p.n >= most * share);
  for (let i = 0; i < w * h; i++) on[i] = +kept[label[i]];
  const k = parts.filter((_, i) => kept[i]);
  return most < w * h * .01 ? null : { x0: Math.min(...k.map((p) => p.x0)), y0: Math.min(...k.map((p) => p.y0)), x1: Math.max(...k.map((p) => p.x1)), y1: Math.max(...k.map((p) => p.y1)) };
}

export async function poseFromPhoto(file) {
  const seg = await load(), bm = await createImageBitmap(file), k = 512 / Math.max(bm.width, bm.height);
  const img = canvas(bm.width * k, bm.height * k);
  img.getContext('2d').drawImage(bm, 0, 0, img.width, img.height); bm.close();
  const res = seg.segment(img), m = res.confidenceMasks[0], { width: w, height: h } = m, on = Uint8Array.from(m.getAsFloat32Array(), (v) => +(v > .5));
  res.close();
  const b = dropSpecks(on, w, h, .08);
  if (!b) throw new Error('no people found');
  const gaps = on.map((v) => 1 - v); // the same for tiny holes inside them
  dropSpecks(gaps, w, h, .004); gaps.forEach((v, i) => { on[i] = 1 - v; });

  const mask = canvas(w, h), mx = mask.getContext('2d'), px = mx.createImageData(w, h);
  on.forEach((v, i) => { px.data.fill(255, i * 4, i * 4 + 3); px.data[i * 4 + 3] = v * 255; });
  mx.putImageData(px, 0, 0);

  // The people fill the guide; enlarging the mask smooths its steps. Outline = the shape grown a little, minus the shape.
  const pw = b.x1 - b.x0 + 1, ph = b.y1 - b.y0 + 1, s = 1000 / Math.max(pw, ph), pad = 24, r = 6;
  const shape = canvas(pw * s + pad * 2, ph * s + pad * 2), out = canvas(shape.width, shape.height), x = shape.getContext('2d'), o = out.getContext('2d');
  x.imageSmoothingQuality = 'high';
  x.drawImage(mask, b.x0, b.y0, pw, ph, pad, pad, pw * s, ph * s);
  for (let i = 0; i < 24; i++) o.drawImage(shape, Math.cos(i * Math.PI / 12) * r, Math.sin(i * Math.PI / 12) * r);
  o.globalCompositeOperation = 'destination-out';
  o.drawImage(shape, 0, 0); o.drawImage(shape, 0, 0);
  return out;
}

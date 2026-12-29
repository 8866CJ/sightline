// Scores candidate crops with the GAIC aesthetic cropping model (MobileNetV2), off the UI thread.
// The backbone runs once per view; each crop then only needs a small pooled head.
import * as ort from '../vendor/aesthetic/ort.wasm.bundle.min.mjs';

let backbone, head;
const MEAN = [0.485, 0.456, 0.406], STD = [0.229, 0.224, 0.225];

async function init({ wasm, bb, hd }) {
  ort.env.wasm.numThreads = 1;          // no SharedArrayBuffer on GitHub Pages
  ort.env.wasm.wasmBinary = wasm;
  backbone = await ort.InferenceSession.create(new Uint8Array(bb));
  head = await ort.InferenceSession.create(new Uint8Array(hd));
}

// RoIAlign (inside the crop) + RoDAlign (everything outside it), 10x10 samples averaged to 9x9.
// Mirrors roi_align.cpp / rod_align.cpp of the GAIC repository, stride 16.
function pool(f, ch, fw, fh, x0, y0, x1, y1, out, at) {
  const sx = x0 / 16, sy = y0 / 16, ex = x1 / 16, ey = y1 / 16;
  const grid = new Float32Array(100);
  for (let rod = 0; rod < 2; rod++) {
    const stepX = rod ? (fw - 1.001) / 9 : (ex - sx + 1) / 9;
    const stepY = rod ? (fh - 1.001) / 9 : (ey - sy + 1) / 9;
    for (let c = 0; c < ch; c++) {
      for (let py = 0; py < 10; py++) for (let px = 0; px < 10; px++) {
        const u = px * stepX + (rod ? 0 : sx), v = py * stepY + (rod ? 0 : sy);
        const zero = rod ? (v >= sy && v <= ey && u >= sx && u <= ex) : (v < 0 || v >= fh || u < 0 || u >= fw);
        let value = 0;
        if (!zero) {
          const iu = Math.min(Math.floor(u), fw - 2), iv = Math.min(Math.floor(v), fh - 2);
          const a = u - iu, b = v - iv, i = (c * fh + iv) * fw + iu;
          value = f[i] * (1 - b) * (1 - a) + f[i + 1] * (1 - b) * a + f[i + fw] * b * (1 - a) + f[i + fw + 1] * b * a;
        }
        grid[py * 10 + px] = value;
      }
      const o = at + (rod * ch + c) * 81;
      for (let py = 0; py < 9; py++) for (let px = 0; px < 9; px++) {
        const i = py * 10 + px;
        out[o + py * 9 + px] = (grid[i] + grid[i + 1] + grid[i + 10] + grid[i + 11]) / 4;
      }
    }
  }
}

// rgba: the view resized so both sides are multiples of 32. boxes: n * [x,y,w,h] fractions.
async function score({ rgba, w, h, boxes }) {
  const img = new Float32Array(3 * w * h);
  for (let i = 0; i < w * h; i++)
    for (let c = 0; c < 3; c++) img[c * w * h + i] = (rgba[i * 4 + c] / 256 - MEAN[c]) / STD[c];
  const { feat } = await backbone.run({ image: new ort.Tensor('float32', img, [1, 3, h, w]) });
  const [, ch, fh, fw] = feat.dims;
  const n = boxes.length / 4, pooled = new Float32Array(n * 16 * 81);
  for (let k = 0; k < n; k++) {
    const [x, y, bw, bh] = boxes.subarray(k * 4, k * 4 + 4);
    pool(feat.data, ch, fw, fh, Math.floor(x * w), Math.floor(y * h), Math.ceil((x + bw) * w), Math.ceil((y + bh) * h), pooled, k * 16 * 81);
  }
  const out = await head.run({ pooled: new ort.Tensor('float32', pooled, [n, 16, 9, 9]) });
  return Float32Array.from(out.score.data);
}

self.onmessage = async ({ data: { id, type, ...args } }) => {
  try {
    self.postMessage({ id, result: await (type === 'init' ? init(args) : score(args)) });
  } catch (e) {
    self.postMessage({ id, error: String(e?.message || e) });
  }
};

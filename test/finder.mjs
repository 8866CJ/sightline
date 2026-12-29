// Shot finder check, with the real models. Run: PW_DIR=<folder with node_modules/playwright> node test/finder.mjs [photo.jpg ...]
// Moves a "phone" over a known picture by exact amounts, so the tracker's error is measured, not guessed.
import { createServer } from 'node:http'; import { readFile } from 'node:fs/promises'; import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url'; import path from 'node:path'; import assert from 'node:assert/strict';
const { chromium } = createRequire(path.join(process.env.PW_DIR || '.', 'x.js'))('playwright');
const root = path.dirname(path.dirname(fileURLToPath(import.meta.url))), photos = process.argv.slice(2);
const types = { '.js': 'text/javascript', '.mjs': 'text/javascript', '.wasm': 'application/wasm', '.jpg': 'image/jpeg' };
const srv = createServer(async (q, a) => {
  const u = decodeURIComponent(q.url.split('?')[0]);
  if (u === '/') return a.writeHead(200, { 'content-type': 'text/html' }).end('<!doctype html>');
  const f = u.startsWith('/photo/') ? photos[+u.slice(7)] : path.join(root, u);
  try { const d = await readFile(f); a.writeHead(200, { 'content-type': types[path.extname(f)] || 'application/octet-stream' }).end(d); } catch { a.writeHead(404).end(); }
}).listen(0, '127.0.0.1');
await new Promise((r) => srv.once('listening', r));
const b = await chromium.launch(); let bad;
try {
  const p = await b.newPage(); await p.goto(`http://127.0.0.1:${srv.address().port}/`);
  const out = await p.evaluate(async (n) => {
    const F = await import('/camera/finder.js'), canvas = (w, h) => Object.assign(document.createElement('canvas'), { width: w, height: h });
    let seed = 7; const rnd = () => (seed = seed * 16807 % 2147483647) / 2147483647;
    const drawn = canvas(1600, 1600); { // sky, ground, and scattered shapes
      const x = drawn.getContext('2d'); x.fillStyle = '#9cc4e8'; x.fillRect(0, 0, 1600, 1600); x.fillStyle = '#5a7a48'; x.fillRect(0, 900, 1600, 700);
      for (let i = 0; i < 160; i++) { x.fillStyle = `hsl(${rnd() * 360} 45% ${20 + rnd() * 60}%)`; x.fillRect(rnd() * 1600, rnd() * 1600, 20 + rnd() * 110, 20 + rnd() * 110); }
    }
    const scenes = [['drawn', drawn], ...await Promise.all(Array.from({ length: n }, async (_, i) => {
      const m = await createImageBitmap(await (await fetch('/photo/' + i)).blob()), c = canvas(1600, 1600), k = 1600 / Math.min(m.width, m.height);
      c.getContext('2d').drawImage(m, (1600 - m.width * k) / 2, (1600 - m.height * k) / 2, m.width * k, m.height * k); return ['photo ' + i, c];
    }))];
    const W = 240, H = 320, base = 600; // the view is 600 scene pixels wide at zoom 1
    const see = (src, { x, y, z, a }, gain = 1) => { const c = canvas(W, H), g = c.getContext('2d', { willReadFrequently: true }), k = W / base * z;
      if (gain !== 1) g.filter = `brightness(${gain})`; g.translate(W / 2, H / 2); g.rotate(a); g.scale(k, k); g.translate(-x, -y); g.drawImage(src, 0, 0); return c; };
    const start = { x: 720, y: 760, z: 1, a: 0 }, box = { x: .45, y: .2, w: .45, h: .45 };
    const truth = (q) => { const u = (box.x + box.w / 2 - .5) * W, v = (box.y + box.h / 2 - .5) * H, k = W / base; // where the chosen spot really is now
      const dx = (start.x + u / k - q.x) * k * q.z, dy = (start.y + v / k - q.y) * k * q.z, c = Math.cos(q.a), s = Math.sin(q.a);
      return { x: (dx * c - dy * s) / W + .5, y: (dx * s + dy * c) / H + .5, w: box.w * q.z }; };
    const moves = { pan: (t) => ({ ...start, x: 720 + 330 * t, y: 760 - 200 * t }), zoom: (t) => ({ ...start, x: 720 + 105 * t, y: 760 - 60 * t, z: 1 + 1.2 * t }),
      'zoom out': (t) => ({ ...start, z: 1 - .3 * t }), roll: (t) => ({ ...start, a: .2 * t }), 'there and back': (t) => ({ ...start, x: 720 + 400 * Math.sin(t * Math.PI) }) };
    const runs = [];
    for (const [name, src] of scenes) for (const [move, at] of Object.entries(moves)) {
      const T = F.createTracker(see(src, start), box); let worst = 0, low = 1, ms = 0, end;
      for (let i = 1; i <= 45; i++) {
        const q = at(i / 45); q.x += (rnd() - .5) * 8; q.y += (rnd() - .5) * 8; // a shaky hand, and the camera adjusting its brightness
        const img = see(src, q, 1 + .15 * Math.sin(i / 6)), t = performance.now(), r = T.update(img); ms += performance.now() - t;
        const e = truth(q); end = Math.max(Math.abs(r.box.x + r.box.w / 2 - e.x), Math.abs(r.box.y + r.box.h / 2 - e.y), Math.abs(r.box.w / e.w - 1) / 2);
        worst = Math.max(worst, end); low = Math.min(low, r.confidence);
      }
      runs.push({ name, move, worst: +worst.toFixed(3), end: +end.toFixed(3), confidence: +low.toFixed(2), ms: +(ms / 45).toFixed(1) });
    }
    const T = F.createTracker(see(drawn, start), box), blank = canvas(W, H); blank.getContext('2d').fillRect(0, 0, W, H); let gone; for (let i = 0; i < 4; i++) gone = T.update(blank).confidence;
    const back = T.update(see(drawn, start));

    // A plain wall with one lamp-like object low on the right: every shot must keep it whole and have the asked shape.
    const wall = canvas(900, 1200), w = wall.getContext('2d'); w.fillStyle = '#d8d2c6'; w.fillRect(0, 0, 900, 1200); w.fillStyle = '#b3402a'; w.fillRect(600, 700, 110, 210); w.fillStyle = '#28507a'; w.beginPath(); w.arc(655, 670, 75, 0, 7); w.fill();
    let progress = 0; await F.initFinder((v) => { progress = v; });
    const s = await F.scan(wall, { aspect: 3 / 4, debug: true });
    const slope = (deg) => { const c = canvas(256, 192), g = c.getContext('2d'); g.fillStyle = '#cde'; g.fillRect(0, 0, 256, 192); g.translate(128, 96); g.rotate(deg * Math.PI / 180); g.fillStyle = '#234'; g.fillRect(-300, 0, 600, 300);
      const d = g.getImageData(0, 0, 256, 192).data; return F.findTilt(Float32Array.from({ length: 256 * 192 }, (_, i) => d[i * 4]), 256, 192).tilt; };
    return { runs, gone, back: back.confidence, progress, model: s.model, shots: s.shots.map(({ box, reason }) => ({ box, reason })), tilt: [0, 4, -4, 12].map(slope),
      guide: [F.guidance({ x: .5, y: .3, w: .5, h: .5 }).text, F.guidance({ x: 0, y: 0, w: 1, h: 1 }).aligned, F.guidance({ x: .25, y: .25, w: .5, h: .5 }, { canZoomIn: false }).text] };
  }, photos.length);
  console.table(out.runs); console.log({ ...out, runs: undefined });
  for (const r of out.runs.filter((r) => r.name === 'drawn')) assert.ok(r.worst < .03 && r.confidence > .5, `tracker, ${r.move}: ${JSON.stringify(r)}`);
  assert.ok(out.gone < .2 && out.back > .8, 'loses a blank view and finds the spot again');
  assert.ok(out.model && out.progress === 1, 'AI model loaded'); assert.ok(out.shots.length >= 1 && out.shots.length <= 3);
  for (const { box: s, reason } of out.shots) {
    assert.ok(Math.abs(s.w - s.h) < .01, 'shot has the photo shape'); assert.ok(s.x >= -1e-6 && s.y >= -1e-6 && s.x + s.w <= 1.000001 && s.y + s.h <= 1.000001 && reason);
    assert.ok(s.x < .645 && s.x + s.w > .81 && s.y < .497 && s.y + s.h > .757, 'keeps the object whole: ' + JSON.stringify(s));
  }
  assert.deepEqual(out.tilt.map(Math.round), [0, 4, -4, 0], 'levels a horizon, ignores a steep slope');
  assert.deepEqual(out.guide, ['Move right', true, 'Step closer']);
  console.log('finder: ok');
} catch (e) { bad = e; } finally { await b.close(); srv.close(); }
if (bad) { console.error(bad); process.exit(1); }

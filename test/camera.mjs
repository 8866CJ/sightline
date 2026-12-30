// Camera screen check. Run: PW_DIR=<folder with node_modules/playwright> node test/camera.mjs
// The fake camera paints every pixel with its own position, so a saved photo proves exactly which part was kept.
import { createServer } from 'node:http'; import { readFile } from 'node:fs/promises'; import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url'; import path from 'node:path'; import assert from 'node:assert/strict';
const { chromium } = createRequire(path.join(process.env.PW_DIR || '.', 'x.js'))('playwright');
const root = path.dirname(path.dirname(fileURLToPath(import.meta.url))), W = 1200, H = 1600;
const types = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml' };
const srv = createServer(async (q, a) => {
  const u = decodeURIComponent(q.url.split('?')[0]).replace(/\/$/, '/index.html'), f = path.join(root, u);
  try { const d = await readFile(f); a.writeHead(200, { 'content-type': types[path.extname(f)] || 'application/octet-stream' }).end(d); } catch { a.writeHead(404).end(); }
}).listen(0, '127.0.0.1');
await new Promise((r) => srv.once('listening', r));
const FINDER = `export async function initFinder(p){p(1)}
export async function scan(){await new Promise(r=>setTimeout(r,window.T_scan||50));return{light:'',subject:null,shots:[{box:{x:.1,y:.1,w:.6,h:.6},reason:'One',tilt:0,exposure:0},{box:{x:.3,y:.3,w:.5,h:.5},reason:'Two',tilt:0,exposure:0}]}}
export const createTracker=(v,b)=>({update:()=>({box:window.T_box||b,confidence:window.T_conf??1})});
export function guidance(b){const dx=b.x+b.w/2-.5,dy=b.y+b.h/2-.5,zoom=1/b.w,aligned=window.T_al??(Math.hypot(dx,dy)<.04&&Math.abs(zoom-1)<.09);return{dx,dy,zoom,aligned,text:aligned?'Hold still':dx>0?'Move right':'Move left'}}`;
const b = await chromium.launch(); let bad;
try {
  const c = await b.newContext({ viewport: { width: 390, height: 844 }, hasTouch: true, serviceWorkers: 'block' }), p = await c.newPage(), errs = [];
  p.setDefaultTimeout(8000);
  p.on('pageerror', (e) => /addEventListener/.test(e.message) || errs.push(e.message)); // the blocked service worker's own complaint
  await p.route((u) => u.pathname.endsWith('/finder.js'), (r) => r.fulfill({ contentType: 'text/javascript', body: FINDER }));
  await p.route((u) => u.pathname.endsWith('/handoff.js'), (r) => r.fulfill({ contentType: 'text/javascript', body: 'export const EDITOR_URL="#x";export async function sendToEditor(){throw Error("full")}' }));
  await p.addInitScript(([W, H]) => {
    delete window.ImageCapture;
    navigator.mediaDevices.enumerateDevices = async () => [{ kind: 'videoinput' }, { kind: 'videoinput' }];
    navigator.mediaDevices.getUserMedia = async (q) => {
      if (window.T_deny) throw new DOMException('no', 'NotAllowedError');
      window.T_asked = q.video.facingMode.ideal;
      const c = document.createElement('canvas'); c.width = W; c.height = H; const x = c.getContext('2d'), d = x.createImageData(W, H);
      for (let i = 0; i < W * H; i++) d.data.set([(i % W) / W * 255, (i / W | 0) / H * 255, 60, 255], i * 4);
      x.putImageData(d, 0, 0); setInterval(() => x.putImageData(d, 0, 0), 60);
      return c.captureStream(20);
    };
  }, [W, H]);
  await p.goto(`http://127.0.0.1:${srv.address().port}/`);
  assert.equal(await p.locator('#gate').isVisible(), true, 'first run explains the camera');
  await p.evaluate(() => { window.T_deny = 1; }); await p.click('#gateGo');
  await p.getByText('The camera is turned off').waitFor();
  await p.evaluate(() => { window.T_deny = 0; }); await p.click('#gateGo');
  const live = () => p.waitForFunction(() => gate.hidden && v.videoWidth && !stage.classList.contains('wait'));
  await live();

  // Take a photo; read the corners of the saved file and of what was on screen.
  const shoot = async () => {
    await p.waitForTimeout(350);
    await p.addStyleTag({ content: '#stage>:not(#v){visibility:hidden}' }).then((s) => p.locator('#stage').screenshot({ path: undefined }).then(async (png) => { p.T = png.toString('base64'); await s.evaluate((n) => n.remove()); }));
    const n = await p.evaluate(() => new Promise((ok) => { const r = indexedDB.open('sightline-camera', 1); r.onsuccess = () => { r.result.transaction('shots').objectStore('shots').count().onsuccess = (e) => ok(e.target.result); }; }));
    const t = await p.evaluate(() => { const t = performance.now(); shutter.click(); return performance.now() - t; });
    assert.ok(t < 100, `shutter answered in ${t} ms`);
    return p.evaluate(async ([n, screen]) => {
      const all = () => new Promise((ok) => { const r = indexedDB.open('sightline-camera', 1); r.onsuccess = () => { r.result.transaction('shots').objectStore('shots').getAll().onsuccess = (e) => ok(e.target.result); }; });
      let a; do { await new Promise((r) => setTimeout(r, 60)); a = await all(); } while (a.length <= n);
      const read = async (blob) => { const m = await createImageBitmap(blob), c = document.createElement('canvas'); c.width = m.width; c.height = m.height; const x = c.getContext('2d'); x.drawImage(m, 0, 0);
        const at = (u, v) => [...x.getImageData(m.width * u | 0, m.height * v | 0, 1, 1).data].slice(0, 2).map((k) => k / 255); return { w: m.width, h: m.height, tl: at(.03, .03), br: at(.97, .97) }; };
      return { file: await read(new Blob([a.at(-1).bytes])), screen: await read(await (await fetch('data:image/png;base64,' + screen)).blob()) };
    }, [n, p.T]);
  };
  const near = (a, e, why, tol = .025) => a.forEach((x, i) => assert.ok(Math.abs(x - e[i]) < tol, `${why}: ${a} vs ${e}`));
  const expect = (a, z) => { const w = Math.min(W, H * a) / z, h = w / a; return (u, v) => [(W / 2 + (u - .5) * w) / W, (H / 2 + (v - .5) * h) / H]; };
  const check = async (a, z, selfie, mirrored, why) => {
    const r = await shoot(), at = expect(a, z), f = r.file, s = r.screen;
    assert.ok(Math.abs(f.w / f.h - a) < .004, `${why}: shape ${f.w}x${f.h}`);
    assert.ok(Math.abs(f.w - Math.min(W, H * a) / z) <= 1, `${why}: full resolution kept`);
    near(f.tl, at(mirrored ? .97 : .03, .03), why + ' file'); near(f.br, at(mirrored ? .03 : .97, .97), why + ' file');
    near(s.tl, at(selfie ? .97 : .03, .03), why + ' screen', .04); near(s.br, at(selfie ? .03 : .97, .97), why + ' screen', .04);
  };
  const shape = async (n) => { await p.click('[data-tray=aspect]'); await p.click(`#tray button:nth-child(${n})`); };
  await check(3 / 4, 1, false, false, '3:4');
  await shape(2); await check(4 / 5, 1, false, false, '4:5'); await shape(3); await check(1, 1, false, false, '1:1'); await shape(4); await check(9 / 16, 1, false, false, '9:16');
  await p.click('#zooms button:nth-child(2)'); await check(9 / 16, 2, false, false, '9:16 at 2x');
  await shape(1); await p.click('#flip'); await live(); assert.equal(await p.evaluate(() => T_asked), 'user');
  await check(3 / 4, 1, true, false, 'selfie, saved unmirrored');
  await p.click('#zooms button:nth-child(2)'); await check(3 / 4, 2, true, false, 'selfie at 2x');
  await p.click('#menu'); await p.click('#optMirror'); await p.click('#aboutX'); await check(3 / 4, 2, true, true, 'selfie, saved mirrored');

  // Double-tap switches camera; a drag draws a frame with the photo's shape.
  const box = await p.locator('#stage').boundingBox(), X = (f) => box.x + box.width * f, Y = (f) => box.y + box.height * f;
  await p.mouse.dblclick(X(.5), Y(.5)); await live(); assert.equal(await p.evaluate(() => T_asked), 'environment');
  await p.mouse.move(X(.2), Y(.3)); await p.mouse.down(); await p.mouse.move(X(.5), Y(.5)); await p.mouse.move(X(.7), Y(.6)); await p.mouse.up();
  const mode = (m) => p.waitForFunction((m) => document.body.dataset.mode === m, m);
  await mode('frame'); near(await p.evaluate(() => [frame.style.left, frame.style.width].map((x) => parseFloat(x) / 100)), [.2, .5], 'drawn frame');
  await p.click('#frameX'); await mode('live');

  // A cancelled scan stays cancelled; a finished one can be stepped through and lights the shutter without flicker.
  await p.evaluate(() => { window.T_scan = 2000; }); await p.click('#find'); await p.click('#scanX'); await p.waitForTimeout(2200); await mode('live'); await p.evaluate(() => { window.T_scan = 300; });
  await p.click('#find'); await mode('frame'); assert.equal(await p.textContent('#why'), 'One'); await p.click('#frameNext'); assert.equal(await p.textContent('#why'), 'Two');
  await p.waitForTimeout(300); assert.match(await p.textContent('#chip'), /Move right/);
  await p.evaluate(() => { window.T_box = { x: 0, y: 0, w: 1, h: 1 }; }); await p.waitForSelector('#shutter.lit');
  const flips = await p.evaluate(async () => { let n = 0; new MutationObserver((l) => { n += l.filter((m) => m.oldValue.includes('lit') !== shutter.classList.contains('lit')).length; }).observe(shutter, { attributeFilter: ['class'], attributeOldValue: true });
    const t = setInterval(() => { window.T_al = !window.T_al; }, 70); await new Promise((r) => setTimeout(r, 1200)); clearInterval(t); window.T_al = undefined; return n; });
  assert.equal(flips, 0, 'shutter light flickered');
  await p.evaluate(() => { window.T_conf = 0; }); await p.locator('#rescan').waitFor(); assert.equal(await p.locator('#shutter.lit').count(), 0);
  await p.click('#frameX');

  // The editor failing must not cost the photo, not even after a reload.
  await p.click('#thumb'); await p.click('#rEdit'); await p.getByText('Your photo is still here').waitFor();
  await p.reload(); await p.waitForSelector('#thumb.has'); await live();
  assert.deepEqual(errs, []);
  console.log('camera: ok');
} catch (e) { bad = e; } finally { await b.close(); srv.close(); }
if (bad) { console.error(bad); process.exit(1); }

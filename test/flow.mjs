// The whole app with its real modules, under a sub-path like GitHub Pages: scan, follow the guidance, shoot, edit, export, go offline.
// Run: PW_DIR=<folder with node_modules/playwright> node test/flow.mjs [WxH] [photo.jpg]   (SHOTS=<folder> saves screenshots)
import { createServer } from 'node:http'; import { readFile } from 'node:fs/promises'; import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url'; import path from 'node:path'; import assert from 'node:assert/strict';
const { chromium } = createRequire(path.join(path.resolve(process.env.PW_DIR || '.'), 'x.js'))('playwright');
const root = path.dirname(path.dirname(fileURLToPath(import.meta.url))), [width, height] = (process.argv[2] || '390x844').split('x').map(Number), photo = process.argv[3];
const types = { html: 'text/html', js: 'text/javascript', mjs: 'text/javascript', css: 'text/css', json: 'application/json', webmanifest: 'application/manifest+json', wasm: 'application/wasm', svg: 'image/svg+xml', png: 'image/png', webp: 'image/webp', jpg: 'image/jpeg' };
const missing = [], outside = new Set(), errs = [];
const srv = createServer(async (q, a) => {
  const u = decodeURIComponent(q.url.split('?')[0]), f = u === '/sightline/__photo' ? photo : u.startsWith('/sightline/') ? path.join(root, u.slice(11).replace(/(^|\/)$/, '$1index.html')) : null;
  try { const d = await readFile(f); a.writeHead(200, { 'content-type': types[path.extname(f).slice(1)] || 'application/octet-stream' }).end(d); } catch { missing.push(u); a.writeHead(404).end(); }
}).listen(0, '127.0.0.1');
await new Promise((r) => srv.once('listening', r));
const origin = `http://127.0.0.1:${srv.address().port}`, home = origin + '/sightline/';
const b = await chromium.launch({ args: ['--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist'] }); let bad;
try {
  const c = await b.newContext({ viewport: { width, height }, isMobile: true, hasTouch: true, deviceScaleFactor: 2 }), p = await c.newPage(); p.setDefaultTimeout(30000);
  c.on('request', (r) => { if (!/^(data|blob):/.test(r.url()) && !r.url().startsWith(origin)) outside.add(r.url()); });
  p.on('pageerror', (e) => errs.push(e.message));
  let n = 0; const snap = async (name) => { if (process.env.SHOTS) { await p.waitForTimeout(700); await p.screenshot({ path: `${process.env.SHOTS}/${width}-${++n}-${name}.png` }); } };
  await p.addInitScript((photo) => {
    window.CAM = { x: 0, y: 0 }; window.T_shared = [];
    navigator.canShare = () => true; navigator.share = async ({ files }) => { window.T_shared.push(...files); }; // stands in for the iPhone share sheet
    delete window.ImageCapture;
    navigator.mediaDevices.enumerateDevices = async () => [{ kind: 'videoinput' }, { kind: 'videoinput' }];
    navigator.mediaDevices.getUserMedia = async () => {
      const S = document.createElement('canvas'); S.width = 2400; S.height = 2800; const s = S.getContext('2d');
      if (photo) { const m = await createImageBitmap(await (await fetch('__photo')).blob()), k = Math.max(2400 / m.width, 2800 / m.height); s.drawImage(m, (2400 - m.width * k) / 2, (2800 - m.height * k) / 2, m.width * k, m.height * k); }
      else { // a wall, a floor, and one bright object off to the side
        s.fillStyle = '#cfc6b4'; s.fillRect(0, 0, 2400, 2800); s.fillStyle = '#7b5b41'; s.fillRect(0, 1900, 2400, 900);
        for (let i = 0; i < 90; i++) { s.fillStyle = `hsl(35 20% ${62 + i * 37 % 22}%)`; s.fillRect(i * 677 % 2400, i * 389 % 1850, 60 + i * 13 % 90, 40 + i * 29 % 70); s.fillStyle = '#6a4c35'; s.fillRect(i * 531 % 2400, 1920 + i * 211 % 850, 120, 8); }
        s.fillStyle = '#b3282a'; s.fillRect(1500, 1450, 190, 420); s.fillStyle = '#f2c230'; s.beginPath(); s.arc(1595, 1380, 150, 0, 7); s.fill();
      }
      const C = document.createElement('canvas'); C.width = 750; C.height = 1000; const x = C.getContext('2d'); let t = 0;
      const draw = () => { t++; x.drawImage(S, 600 + CAM.x + Math.sin(t / 3) * 3, 600 + CAM.y + Math.cos(t / 4) * 3, 1200, 1600, 0, 0, 750, 1000); }; // hand shake
      draw(); setInterval(draw, 60); return C.captureStream(16);
    };
  }, !!photo);
  await p.goto(home); await p.waitForTimeout(2500); // the first visit reloads once for the service worker
  await snap('first'); await p.click('#gateGo'); await p.waitForFunction(() => gate.hidden && v.videoWidth);
  await snap('live'); await p.click('#find');
  await p.waitForFunction(() => document.body.dataset.mode === 'frame', null, { timeout: 60000 }); await p.waitForTimeout(500); await snap('shot');
  const off = () => p.evaluate(() => parseFloat(frame.style.width) < 85); // take a shot that needs some moving
  for (let i = 0; i < 3 && !await off() && await p.locator('#frameNext').isVisible(); i++) { await p.click('#frameNext'); await p.waitForTimeout(300); }
  assert.ok(await p.evaluate(() => shutter.classList.contains('lit') === /Lined up/.test(chip.textContent)), 'the shutter and the hint agree');
  assert.ok(photo || await off(), 'offers something other than the view as it is'); await snap('next');
  const told = [];
  for (let i = 0; i < 60 && !await p.locator('#shutter.lit').count(); i++) {
    told.push(await p.textContent('#chip'));
    const zoom = p.locator('#zooms .assist', { hasText: 'Zoom' });
    if (await zoom.count()) await zoom.click({ delay: 120, timeout: 1500 }).catch(() => {});
    else await p.evaluate(() => { const f = frame.style, w = v.getBoundingClientRect().width / stage.clientWidth || 1; // pan like a person: part of the way to the frame each time
      CAM.x += (parseFloat(f.left) + parseFloat(f.width) / 2 - 50) / 100 * 1200 / w * .45; CAM.y += (parseFloat(f.top) + parseFloat(f.height) / 2 - 50) / 100 * 1600 / w * .45; });
    await p.waitForTimeout(260);
  }
  console.log('guidance:', [...new Set(told)].join(' > '));
  assert.ok(await p.locator('#shutter.lit').count(), 'following the guidance lights the shutter'); await snap('lined-up');
  await p.click('#shutter'); await p.waitForSelector('#thumb.has'); await p.click('#frameX');

  await p.click('#poses'); await p.locator('#poseList button').first().waitFor(); await snap('poses');
  assert.ok(await p.locator('#cats button').count() >= 5); await p.locator('#poseList button').nth(1).click(); await p.waitForTimeout(400); await snap('pose');
  assert.ok(await p.locator('#pose svg').isVisible()); await p.click('#poseOff');

  await p.click('#thumb'); await p.waitForFunction(() => rImg.src.startsWith('blob:')); await snap('review');
  await p.click('#rEdit'); await p.waitForURL(/chromasmith/);
  const ready = () => p.waitForFunction(() => window.MobileLibrary?.currentId && !MobileLibrary.isOpening && fxImages.length, null, { timeout: 60000 });
  await ready(); await p.waitForTimeout(1500); await snap('editor');
  assert.ok(await p.evaluate(() => [...document.querySelectorAll('#fx-actionbar button')].every((b) => !b.offsetWidth || b.getBoundingClientRect().right <= innerWidth + 1)), 'every button in the top bar is on the screen');
  await p.evaluate(async () => { fxSection('borders'); await slFrame('specs'); toggleFX('stamp'); }); await p.waitForTimeout(1200); await snap('framed');
  assert.ok(await p.evaluate(() => getFXParams().stamp && slDate(curItem())), 'the photo carries its own date');
  await p.locator('#fx-mobile-nav').getByText('Export').click(); await p.locator('button:has-text("Export photo")').last().click();
  await p.waitForFunction(() => T_shared.length, null, { timeout: 30000 });
  const file = await p.evaluate(async () => { const f = T_shared[0], m = await createImageBitmap(f); return { name: f.name, type: f.type, w: m.width, h: m.height }; });
  console.log('exported:', file); assert.ok(file.type === 'image/jpeg' && file.w >= 500 && file.h > file.w, 'a full-size JPEG comes out');
  await p.reload(); await ready(); assert.equal(await p.evaluate(async () => (await MobileLibrary.allPhotos()).length), 1, 'refresh does not duplicate the photo');

  // Offline: back to the camera, scan again, and use the editor, with the server gone.
  await p.goto(home); await p.waitForFunction(() => gate.hidden && v.videoWidth); await p.waitForTimeout(5000);
  await c.setOffline(true); srv.close(); srv.closeAllConnections();
  await p.reload(); await p.waitForFunction(() => gate.hidden && v.videoWidth); await p.click('#find');
  await p.waitForFunction(() => document.body.dataset.mode === 'frame', null, { timeout: 60000 });
  await p.goto(home + 'chromasmith-22.html'); await p.waitForFunction(() => window.MobileLibrary && typeof getFXParams === 'function');
  assert.deepEqual([missing, [...outside], errs], [[], [], []], 'nothing missing, nothing sent elsewhere, no errors');
  console.log('flow: ok');
} catch (e) { bad = e; console.log({ missing, outside: [...outside], errs }); } finally { await b.close(); srv.close(); }
if (bad) { console.error(bad); process.exit(1); }

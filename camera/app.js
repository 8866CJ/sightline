// Sightline camera screen. Contracts for finder.js, poses.js and handoff.js are in ARCHITECTURE.md.
// "view" below = the camera frame cropped to the chosen shape and zoom, never mirrored, boxes as 0..1 fractions of it.
const $ = (id) => document.getElementById(id), D = document, B = D.body;
const v = $('v'), stage = $('stage'), frameEl = $('frame'), shutter = $('shutter');
const clamp = (x, a, b) => Math.min(b, Math.max(a, x));
const icon = (n) => `<svg><use href="#i-${n}"/></svg>`;
const setIcon = (el, n) => el.querySelector('use').setAttribute('href', '#i-' + n);
const calm = matchMedia('(prefers-reduced-motion:reduce)'), wide = matchMedia('(orientation:landscape)');
const TRACK = 320; // long side of the picture the tracker follows

const S = { aspect: '3:4', grid: false, mirrorSave: false, started: false, hinted: false };
try { Object.assign(S, JSON.parse(localStorage.sightline || '{}')); } catch {}
const keep = () => { try { localStorage.sightline = JSON.stringify(S); } catch {} };

let facing = 'environment', timer = 0, ev = 0, z = 1, roll = null, levelOn = false;
let stream, track, caps = {}, adv = {}, gen = 0, mirrored = false;
let F = null;          // active frame: {shots, i, box, from, t(racker), hold, lit, ...}
let pose = null, posing = false, scanId = 0, scanning = false, counting = 0;

// ---- modules by other owners; a failed load can be retried -------------------------------------------------------
const mods = {}, tries = {};
const load = (n) => mods[n] ||= import(`./${n}.js${tries[n] ? '?r=' + tries[n] : ''}`)
  .catch((e) => { mods[n] = null; tries[n] = (tries[n] || 0) + 1; throw e; });

// ---- telling people things ----------------------------------------------------------------------------------------
let said = '', sayAt = 0, sayT, toastT;
function say(t, now) { // spoken updates: only when the words change, at most one every 1.5 s
  clearTimeout(sayT);
  if (t === said) return;
  const go = () => { said = t; sayAt = performance.now(); $('say').textContent = t; };
  const wait = 1500 - (performance.now() - sayAt);
  now || wait <= 0 ? go() : sayT = setTimeout(go, wait);
}
function toast(text, act, fn, ms = 4500) {
  const t = $('toast'), b = t.lastElementChild;
  t.firstElementChild.textContent = text; b.textContent = act || '';
  b.onclick = () => { t.hidden = true; fn && fn(); };
  t.hidden = false; clearTimeout(toastT); toastT = setTimeout(() => { t.hidden = true; }, ms);
}
function chip(ic, text, { deg = 0, lit = false } = {}) {
  const c = $('chip');
  c.hidden = !text || !$('tray').hidden;
  if (!text) return;
  setIcon(c, ic); c.firstElementChild.style.transform = deg ? `rotate(${deg}deg)` : '';
  c.lastElementChild.textContent = text; c.classList.toggle('lit', lit);
}
const app = window.webkit?.messageHandlers?.sightline; // set inside the iPhone app (ios/), which can tap back; Safari can't vibrate
const buzz = (ms, feel = 'tick') => app ? app.postMessage(feel) : navigator.vibrate?.(ms);

function render() {
  B.dataset.mode = posing ? 'pose' : scanning ? 'scan' : F ? 'frame' : 'live';
  $('poses').classList.toggle('on', !!pose);
  if (!F) { frameEl.hidden = true; light(false); }
  if (posing && pose) pose.told ? chip() : chip('pose', pose.tip || pose.name);
  else if (!F) S.hinted || scanning || !stream ? chip() : chip('find', 'Find a shot, or drag to frame your own');
  zooms();
}

// ---- camera ----------------------------------------------------------------------------------------------------------
async function start() {
  const id = ++gen;
  stop();
  if (!isSecureContext) return gate('insecure');
  if (!navigator.mediaDevices?.getUserMedia) return gate('none');
  stage.classList.add('wait');
  let s;
  try {
    s = await navigator.mediaDevices.getUserMedia({ audio: false, video: {
      facingMode: { ideal: facing }, width: { ideal: 4032 }, height: { ideal: 3024 }, frameRate: { ideal: 30 } } });
  } catch (e) {
    if (id === gen) gate({ NotAllowedError: 'denied', SecurityError: 'denied', NotFoundError: 'none', OverconstrainedError: 'none' }[e.name] || 'busy');
    return;
  }
  if (id !== gen || D.hidden) return s.getTracks().forEach((t) => t.stop());
  stream = s; track = s.getVideoTracks()[0]; adv = {};
  caps = track.getCapabilities?.() || {};
  const set = track.getSettings?.() || {};
  z = set.zoom || 1;
  mirrored = (set.facingMode || facing) === 'user';
  track.addEventListener('ended', () => { if (id === gen && !D.hidden) start(); }); // a call or another app took the camera
  v.srcObject = s;
  await v.play().catch(() => {});
  if (id !== gen) return;
  stage.classList.remove('wait');
  $('gate').hidden = true; $('cam').inert = false;
  S.started = true; keep();
  $('torch').hidden = !caps.torch; torch(false);
  setEv(ev); setZoom(z); render();
  navigator.wakeLock?.request('screen').catch(() => {});
  navigator.mediaDevices.enumerateDevices?.().then((d) => { $('flip').style.visibility = d.filter((x) => x.kind === 'videoinput').length === 1 ? 'hidden' : ''; });
  warm();
}
function stop() { stream?.getTracks().forEach((t) => t.stop()); stream = track = null; v.srcObject = null; }

// Constraints replace each other, so always send the whole set; one request in flight, the latest wins.
let applying = false, dirty = false;
async function apply(o) {
  Object.assign(adv, o); dirty = true;
  if (applying) return;
  applying = true;
  while (dirty && track) { dirty = false; try { await track.applyConstraints({ advanced: [adv] }); } catch {} }
  applying = false;
}
function flip() {
  if (counting) return;
  facing = facing === 'user' ? 'environment' : 'user';
  cancelFrame(); say(facing === 'user' ? 'Selfie camera' : 'Back camera', true); start();
}
function torch(on) { $('torch').setAttribute('aria-pressed', on); if (caps.torch) apply({ torch: on }); }

// ---- shape, zoom, brightness: one crop used by the preview, the scan, the tracker and the saved photo ----------------
const ratio = () => { const [a, b] = S.aspect.split(':'); return wide.matches ? b / a : a / b; };
const zoomLim = () => { const c = caps.zoom; return c ? { min: c.min, nat: c.max, max: Math.max(5, Math.min(c.max, 10)) } : { min: 1, nat: 1, max: 5 }; };
const digital = () => { const l = zoomLim(); return z / clamp(z, l.min, l.nat); }; // the part of the zoom done by cropping
function crop(w, h) {
  const a = ratio(), d = digital(), cw = Math.min(w, h * a) / d, ch = cw / a;
  return [(w - cw) / 2, (h - ch) / 2, cw, ch];
}
function view(max, { src = v, rect = crop(v.videoWidth, v.videoHeight), final = false } = {}) {
  const k = Math.min(1, max ? max / Math.max(rect[2], rect[3]) : Math.sqrt(16.7e6 / (rect[2] * rect[3]))); // iPhone canvas limit
  const c = D.createElement('canvas');
  c.width = Math.round(rect[2] * k); c.height = Math.round(rect[3] * k);
  const x = c.getContext('2d', max === TRACK ? { willReadFrequently: true } : undefined);
  if (final && mirrored && S.mirrorSave) { x.translate(c.width, 0); x.scale(-1, 1); }
  x.drawImage(src, ...rect, 0, 0, c.width, c.height);
  if (final && !caps.exposureCompensation && ev) { // same maths as CSS brightness(), which Safari's canvas lacks
    x.setTransform(1, 0, 0, 1, 0, 0);
    const g = gain();
    if (g > 1) { x.globalCompositeOperation = 'lighter'; x.globalAlpha = g - 1; x.drawImage(c, 0, 0); }
    else { x.globalAlpha = 1 - g; x.fillRect(0, 0, c.width, c.height); }
  }
  return c;
}
const gain = () => 2 ** (ev / 2.2);
function paintVideo() {
  v.style.transform = `scale(${digital() * (mirrored ? -1 : 1)},${digital()})`;
  v.style.filter = !caps.exposureCompensation && ev ? `brightness(${gain()})` : '';
}
function setAspect(a) {
  S.aspect = a; keep(); cancelFrame();
  D.documentElement.style.setProperty('--a', ratio());
  $('aspectN').textContent = a; D.querySelector('[data-tray=aspect]').setAttribute('aria-label', 'Photo shape ' + a);
}
function setEv(e) {
  ev = Math.abs(e) < 0.05 ? 0 : clamp(Math.round(e * 10) / 10, -2, 2);
  const c = caps.exposureCompensation;
  if (c) apply({ exposureMode: 'continuous', exposureCompensation: clamp(ev, c.min, c.max) });
  $('evN').textContent = ev ? evText() : '';
  D.querySelector('[data-tray=ev]').setAttribute('aria-label', 'Brightness ' + evText());
  paintVideo(); zooms();
}
const evText = (e = ev) => (e > 0 ? '+' : e < 0 ? '−' : '') + Math.abs(e).toFixed(1);
let anchorT;
function setZoom(n, live) {
  const l = zoomLim(), old = z;
  z = clamp(n, l.min, l.max);
  if (caps.zoom) apply({ zoom: clamp(z, l.min, l.nat) });
  paintVideo(); zooms();
  if (F && z !== old) { // the scene just grew by a known amount, so move the frame with it, then follow again
    const k = z / old, b = F.box;
    F.hold = true; F.box = { x: .5 + (b.x - .5) * k, y: .5 + (b.y - .5) * k, w: b.w * k, h: b.h * k };
    place(); clearTimeout(anchorT); anchorT = setTimeout(follow, live || caps.zoom ? 300 : 60);
  }
}
const zt = (n) => (n < 1 ? String(+n.toFixed(1)).slice(1) : +n.toFixed(1)) + '×';
let zoomSig = '';
function zooms() {
  const l = zoomLim(), box = $('zooms');
  const stops = [.5, 1, 2, 5].filter((s) => s >= l.min - .01 && s <= l.max);
  let near = 0; stops.forEach((s, i) => { if (s <= z + .05) near = i; });
  let list = stops.map((s, i) => ({ to: s, on: i === near, t: i === near ? zt(z) : zt(s), aria: 'Zoom ' + (i === near ? zt(z) : zt(s)) }));
  if (F && B.dataset.mode === 'frame') { // while lining up, offer the two adjustments the shot asks for
    const g = F.g, s = F.shots[F.i];
    list = [{ to: 1, t: zt(z), aria: `Zoom ${zt(z)}, back to 1×` }];
    if (g && !F.lit && !F.lost && Math.hypot(g.dx, g.dy) < .14 && Math.abs(g.zoom - 1) > .08) {
      const to = clamp(z * g.zoom, l.min, l.max);
      if (Math.abs(to / z - 1) > .05) list.push({ to, t: `Zoom to ${zt(to)}`, assist: 1 });
    }
    if (s.exposure && Math.abs(s.exposure - ev) >= .3) list.push({ ev: s.exposure, t: evText(s.exposure), ic: 'ev', aria: `Set brightness to ${evText(s.exposure)}`, assist: 1 });
  }
  const sig = JSON.stringify(list); if (sig === zoomSig) return; zoomSig = sig;
  while (box.children.length > list.length) box.lastChild.remove();
  while (box.children.length < list.length) box.append(D.createElement('button'));
  list.forEach((o, i) => { // changed in place: a button replaced under a finger loses the tap
    const b = box.children[i];
    b.innerHTML = '<span></span>'; b.firstChild.textContent = o.t; if (o.ic) b.firstChild.insertAdjacentHTML('afterbegin', icon(o.ic));
    o.aria ? b.setAttribute('aria-label', o.aria) : b.removeAttribute('aria-label');
    'on' in o ? b.setAttribute('aria-pressed', o.on) : b.removeAttribute('aria-pressed');
    b.className = o.assist ? 'assist' : '';
    b.onclick = () => { buzz(5); o.ev === undefined ? setZoom(o.to) : setEv(o.ev); };
  });
}

// ---- finding and following a shot --------------------------------------------------------------------------------------
const scanMsg = (t) => { $('scanMsg').textContent = t; say(t); };
let got = 0, finderJob = null; // one download, whether it was started early or by a tap on Find a shot
const progress = () => scanning && scanMsg(got ? `Getting ready, ${Math.round(got * 100)}%` : 'Getting ready');
const finder = () => finderJob ||= load('finder').then((f) => f.initFinder((p) => { got = p; if (p < 1) progress(); }).then(() => f))
  .finally(() => { finderJob = null; });
async function scan() {
  if (!v.videoWidth) return;
  hinted(); cancelFrame(true); closeAll();
  const id = ++scanId, off = () => id !== scanId;
  scanning = true; render(); progress();
  try {
    const f = await finder();
    if (off()) return;
    scanMsg('Hold still, looking for a shot');
    await new Promise((r) => requestAnimationFrame(() => setTimeout(r))); // let that show before the heavy work
    if (off()) return;
    const small = view(TRACK), r0 = roll, r = await f.scan(view(1024), { aspect: ratio() });
    if (off()) return;
    scanning = false;
    if (!r?.shots?.length) { render(); say('No clear shot here', true); return toast('No clear shot here. Try another angle.', 'Scan again', scan, 7000); }
    F = { shots: r.shots, light: r.light, roll: r0, i: 0 };
    pick(0, r.shots[0].box, small);
  } catch (e) {
    if (off()) return;
    console.error(e); scanning = false; render();
    toast('The shot finder didn’t load. Check your connection.', 'Try again', scan, 8000);
  }
}
function cancelFrame(quiet) { scanId++; scanning = false; F = null; clearTimeout(anchorT); chip(); if (!quiet) render(); }

function pick(i, box, small) {
  const s = F.shots[i];
  Object.assign(F, { i, box: { ...box }, from: { ...s.box }, lit: false, lost: false, g: null, hold: true });
  $('why').textContent = s.reason; light(false); // a new frame starts unlit, or the shutter stays lit for the last one
  $('dots').innerHTML = F.shots.length > 1 ? F.shots.map((_, k) => `<i class="${k === i ? 'on' : ''}"></i>`).join('') : '';
  $('frameNext').hidden = F.shots.length < 2;
  $('rescan').hidden = true;
  render(); place(); follow(small);
  if (!calm.matches) frameEl.animate([{ opacity: 0, scale: 1.12 }, { opacity: 1, scale: 1 }], { duration: 260, easing: 'cubic-bezier(.2,.8,.2,1)' });
  say(`${F.shots.length > 1 ? `Shot ${i + 1} of ${F.shots.length}. ` : ''}${s.reason}`, true);
}
function step(d) { // other shots were found in the same scene: carry over how the current one has moved since
  if (!F || F.shots.length < 2) return;
  const i = (F.i + d + F.shots.length) % F.shots.length, a = F.from, c = F.box, k = c.w / a.w, n = F.shots[i].box;
  pick(i, { x: c.x + (n.x - a.x) * k, y: c.y + (n.y - a.y) * k, w: n.w * k, h: n.h * k });
}
// Advice on getting there goes away on arrival: "Lined up" and "Tilt up" can't both be true.
function tips() { const s = F.shots[F.i]; $('tip').textContent = (F.lit ? [!s.own && F.light] : [s.move, tiltText(s.tilt), !s.own && F.light]).filter(Boolean).slice(0, 2).join(' · '); }
const tiltText = (t) => { const n = Math.round(Math.abs(t || 0)); return n < 2 ? '' : `Tilt ${n}° ${(t > 0) !== mirrored ? 'right' : 'left'}`; };

async function follow(small) { // (re)attach the tracker to the frame as it is now
  const f = F; if (!f) return;
  const img = small instanceof HTMLCanvasElement ? small : v.videoWidth ? view(TRACK) : null, box = { ...f.box };
  f.id = (f.id || 0) + 1; const id = f.id;
  try {
    const m = await load('finder');
    if (F !== f || f.id !== id || !img) return;
    f.m = m; f.t = m.createTracker(img, box); f.low = 0; f.hold = false; f.lost = false;
    $('rescan').hidden = true; $('frameNext').hidden = f.shots.length < 2;
  } catch (e) { console.error(e); if (F === f) toast('Guidance didn’t load. Your frame will stay still.', 'Try again', follow, 7000); }
}
function drawOwn(box) { hinted(); cancelFrame(true); closeAll(); F = { shots: [{ box, reason: 'Your frame', move: 'Drag to move, corners to resize', own: true }], i: 0 }; pick(0, box); }

const swapSides = (t) => t.replace(/\b(left|right)\b/gi, (w) => ({ left: 'right', right: 'left', Left: 'Right', Right: 'Left' })[w] || w);
let onAt = 0, offAt = 0;
function tick() {
  (v.requestVideoFrameCallback?.bind(v) || requestAnimationFrame)(tick);
  if (!F || F.hold || !F.t || !v.videoWidth || posing) return;
  const now = performance.now(), l = zoomLim();
  let r;
  try { r = F.t.update(view(TRACK)); } catch (e) { console.error(e); r = { box: F.box, confidence: 0 }; }
  if (r.confidence < .35) F.low ||= now; else F.low = 0;
  if (F.low && now - F.low > 700) return F.lost || lose();
  if (F.lost) { F.lost = false; frameEl.classList.remove('lost'); $('rescan').hidden = true; $('frameNext').hidden = F.shots.length < 2; }
  if (!F.low) for (const k of 'xywh') F.box[k] += (r.box[k] - F.box[k]) * .6; // takes the shake out
  const g = F.g = F.m.guidance(F.box, { canZoomIn: z < l.max - .01, canZoomOut: z > l.min + .01 });
  // Lights up after 120 ms lined up; goes out only after 350 ms clearly off, so it can't flicker.
  const headless = F.m.HEADLESS && F.shots[F.i].move === F.m.HEADLESS; // lining up can't bring back what the camera doesn't see
  const near = !headless && (g.aligned || F.lit && Math.hypot(g.dx, g.dy) < .09 && Math.abs(g.zoom - 1) < .2);
  if (near) { offAt = 0; onAt ||= now; if (!F.lit && now - onAt > 120) light(true); }
  else { onAt = 0; offAt ||= now; if (F.lit && now - offAt > 350) light(false); }
  place();
  if (headless) { const done = F.box.y - F.shots[F.i].box.y > .06; $('rescan').hidden = false; $('frameNext').hidden = true; $('why').textContent = done ? 'That’s better' : 'The head is cut off'; $('tip').textContent = 'Then look for a shot again'; if (done) chip('find', 'Now rescan'); else chip('arrow', 'Tilt up', { deg: -90 }); }
  else if (F.lit) { chip('check', 'Lined up', { lit: true }); say('Lined up. Take the photo.', true); }
  else {
    const far = !/zoom|step|closer|back/i.test(g.text), dx = mirrored ? -g.dx : g.dx, text = (mirrored ? swapSides(g.text) : g.text).replace(/(\d)x\b/, '$1×');
    chip(far ? 'arrow' : g.zoom > 1 ? 'in' : 'out', text, { deg: far ? Math.round(Math.atan2(g.dy, dx) * 57.3 / 15) * 15 : 0 }); say(text);
  }
  if (F.roll != null && roll != null && F.shots[F.i].tilt) { // live tilt, when the level is on
    const left = F.shots[F.i].tilt * (mirrored ? -1 : 1) - (roll - F.roll);
    $('tip').textContent = Math.abs(left) < 2 ? 'Level is right' : `Tilt ${Math.round(Math.abs(left))}° ${left > 0 ? 'right' : 'left'}`;
  }
  zooms();
}
function lose() {
  F.lost = true; light(false); frameEl.classList.add('lost'); chip('find', 'Lost track of that spot'); say('Lost track of that spot. Scan again or point back at it.', true);
  $('rescan').hidden = false; $('frameNext').hidden = true; $('rescan').textContent = F.shots[0].own ? 'Reset' : 'Rescan';
}
function light(on) {
  if (F) { F.lit = on; if (F.shots) tips(); }
  frameEl.classList.toggle('lit', on); shutter.classList.toggle('lit', on);
  if (on) { frameEl.classList.remove('lost'); shutter.classList.add('pop'); setTimeout(() => shutter.classList.remove('pop'), 400); buzz(12, 'done'); }
}
function place() {
  if (!F) return;
  const b = F.box, s = frameEl.style;
  frameEl.hidden = false;
  s.left = (mirrored ? 1 - b.x - b.w : b.x) * 100 + '%'; s.top = b.y * 100 + '%'; s.width = b.w * 100 + '%'; s.height = b.h * 100 + '%';
}

function edited(b) { // the person moved the frame: note where that spot is in the scan's own picture, so other shots still land right
  const a = F.from, k = b.w / a.w, n = F.box;
  F.from = { x: a.x + (n.x - b.x) / k, y: a.y + (n.y - b.y) / k, w: n.w / k, h: n.h / k };
}

// ---- touch: tap focuses, double-tap flips, one finger draws or moves a frame, two fingers zoom --------------------------
const pts = new Map(); let g = null, lastTap = { t: 0 };
const pos = (e) => { const r = stage.getBoundingClientRect(); return { x: (e.clientX - r.left) / r.width, y: (e.clientY - r.top) / r.height }; };
const spread = () => { const [a, b] = [...pts.values()]; return { d: Math.hypot(a.cx - b.cx, a.cy - b.cy) || 1, a: Math.atan2(b.cy - a.cy, b.cx - a.cx) }; };
stage.addEventListener('pointerdown', (e) => {
  if (e.target.closest('button,input,#tray') || (e.pointerType === 'mouse' && e.button)) return;
  try { stage.setPointerCapture(e.pointerId); } catch {}
  const p = { ...pos(e), cx: e.clientX, cy: e.clientY };
  pts.set(e.pointerId, p);
  if (pts.size === 2) {
    if (g?.kind === 'draw') place(), F || (frameEl.hidden = true);
    if (g?.kind === 'move' || g?.kind === 'size') follow();
    g = { kind: posing ? 'posepinch' : 'pinch', z, s: pose?.s, r: pose?.r, ...spread() };
  } else if (pts.size === 1) {
    const c = e.target.dataset?.c;
    g = { kind: 'tap', p0: { ...p }, corner: c, inside: !!e.target.closest('#frame'), b: F && { ...F.box }, px: pose?.x, py: pose?.y };
  }
});
stage.addEventListener('pointermove', (e) => {
  const p = pts.get(e.pointerId); if (!p || !g) return;
  const n = pos(e); Object.assign(p, { cx: e.clientX, cy: e.clientY, x: n.x, y: n.y });
  if (g.kind === 'pinch') return setZoom(g.z * spread().d / g.d, true);
  if (g.kind === 'posepinch') { const s = spread(); pose.s = clamp(g.s * s.d / g.d, .3, 4); return posePaint(); }
  const r = stage.getBoundingClientRect(), dx = n.x - g.p0.x, dy = n.y - g.p0.y;
  if (g.kind === 'tap') {
    if (Math.hypot(dx * r.width, dy * r.height) < 12) return;
    g.kind = posing ? 'pose' : g.corner ? 'size' : g.inside ? 'move' : scanning ? 'none' : 'draw';
    if (g.kind === 'move' || g.kind === 'size') F.hold = true;
    if (g.kind === 'draw') closeAll();
  }
  const m = mirrored ? -1 : 1;
  if (g.kind === 'pose') { pose.x = g.px + dx; pose.y = g.py + dy; posePaint(); }
  else if (g.kind === 'move') { F.box.x = g.b.x + dx * m; F.box.y = g.b.y + dy; light(false); place(); }
  else if (g.kind === 'size') { // the opposite corner stays put and the shape is kept
    const east = (g.corner[1] === 'e') !== mirrored, south = g.corner[0] === 's', b = g.b;
    const k = clamp(1 + ((east ? 1 : -1) * dx * m / b.w + (south ? 1 : -1) * dy / b.h) / 2, .15 / b.w, 1.2 / b.w), w = b.w * k, h = b.h * k;
    F.box = { w, h, x: east ? b.x : b.x + b.w - w, y: south ? b.y : b.y + b.h - h }; light(false); place();
  } else if (g.kind === 'draw') {
    // A frame has the photo's shape, since lining up means it fills the picture.
    const s = clamp(Math.max(Math.abs(dx), Math.abs(dy)), 0, Math.min(dx > 0 ? 1 - g.p0.x : g.p0.x, dy > 0 ? 1 - g.p0.y : g.p0.y));
    const x = dx > 0 ? g.p0.x : g.p0.x - s;
    g.box = { x: mirrored ? 1 - x - s : x, y: dy > 0 ? g.p0.y : g.p0.y - s, w: s, h: s };
    const old = F; if (old) old.hold = true;
    F = { box: g.box }; light(false); place(); F = old;
  }
});
function up(e) {
  if (!pts.delete(e.pointerId) || !g) return;
  if (pts.size) { g = { kind: 'none' }; return; } // the second finger lifting never starts a drag
  const k = g; g = null;
  if (k.kind === 'draw') {
    if (k.box?.w >= .18 && e.type === 'pointerup') return drawOwn(k.box);
    if (!F) { frameEl.hidden = true; toast('Drag a bigger frame'); } else follow(), place();
  } else if (k.kind === 'move' || k.kind === 'size') { if (F) edited(k.b); follow(); }
  else if (k.kind === 'tap' && e.type === 'pointerup' && !posing) {
    const now = performance.now();
    if (!$('tray').hidden || !$('picker').hidden) return closeAll();
    if (now - lastTap.t < 320 && Math.hypot(e.clientX - lastTap.x, e.clientY - lastTap.y) < 40) { lastTap = { t: 0 }; return flip(); }
    lastTap = { t: now, x: e.clientX, y: e.clientY }; focusAt(k.p0);
  }
}
stage.addEventListener('pointerup', up); stage.addEventListener('pointercancel', up);
stage.addEventListener('gesturestart', (e) => e.preventDefault());
stage.addEventListener('wheel', (e) => { e.preventDefault(); setZoom(z * 2 ** (-e.deltaY / 500), true); }, { passive: false });

function focusAt(p) {
  if (!navigator.mediaDevices?.getSupportedConstraints?.().pointsOfInterest || !caps.focusMode?.length) return; // no ring unless it does something
  const [x, y, w, h] = crop(v.videoWidth, v.videoHeight), px = mirrored ? 1 - p.x : p.x;
  apply({ pointsOfInterest: [{ x: (x + px * w) / v.videoWidth, y: (y + p.y * h) / v.videoHeight }], focusMode: caps.focusMode.includes('single-shot') ? 'single-shot' : 'continuous' });
  const r = $('reticle'); r.style.left = p.x * 100 + '%'; r.style.top = p.y * 100 + '%';
  r.animate([{ opacity: 1, scale: 1.4 }, { opacity: 1, scale: 1, offset: .25 }, { opacity: 1, scale: 1, offset: .75 }, { opacity: 0, scale: 1 }], 900);
}
frameEl.addEventListener('keydown', (e) => {
  if (!F) return;
  const m = mirrored ? -1 : 1, b = F.box, k = { '+': 1.05, '=': 1.05, '-': 1 / 1.05 }[e.key], d = { ArrowLeft: [-m, 0], ArrowRight: [m, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] }[e.key];
  if (!k && !d) return;
  e.preventDefault(); F.hold = true; const was = { ...b };
  if (d) { b.x += d[0] * .02; b.y += d[1] * .02; } else { const n = { w: b.w * k, h: b.h * k }; F.box = { x: b.x - (n.w - b.w) / 2, y: b.y - (n.h - b.h) / 2, ...n }; }
  edited(was); place(); clearTimeout(anchorT); anchorT = setTimeout(follow, 250);
});

// ---- the row of settings under the top bar ------------------------------------------------------------------------------
const trays = {
  timer: () => opts([['Off', 0], ['3 s', 3], ['10 s', 10]], timer, (n) => { timer = n; $('timerN').textContent = n || ''; timerLabel(); }),
  aspect: () => opts(['3:4', '4:5', '1:1', '9:16'].map((a) => [a, a]), S.aspect, setAspect),
  guides: () => {
    const mk = (t, on, fn) => { const b = D.createElement('button'); b.textContent = t; b.setAttribute('aria-pressed', on); b.onclick = async () => b.setAttribute('aria-pressed', await fn()); return b; };
    return [mk('Grid', S.grid, () => { S.grid = !S.grid; keep(); $('gridlines').hidden = !S.grid; return S.grid; }), mk('Level', levelOn, toggleLevel)];
  },
  ev: () => {
    const i = D.createElement('input'), o = D.createElement('output'), r = D.createElement('button');
    Object.assign(i, { type: 'range', min: -2, max: 2, step: .1, value: ev }); i.setAttribute('aria-label', 'Brightness');
    const sync = () => { o.textContent = evText(); };
    i.oninput = () => { setEv(+i.value); sync(); }; r.textContent = 'Reset'; r.onclick = () => { setEv(0); i.value = 0; sync(); };
    sync(); return [i, o, r];
  },
};
const timerLabel = () => D.querySelector('[data-tray=timer]').setAttribute('aria-label', timer ? `Timer ${timer} seconds` : 'Timer off');
function opts(list, cur, fn) {
  return list.map(([t, val]) => {
    const b = D.createElement('button'); b.textContent = t; b.setAttribute('aria-pressed', val === cur);
    b.onclick = () => { fn(val); closeTray(); };
    return b;
  });
}
let trayOf = null;
function closeTray() {
  if (!trayOf) return;
  const had = $('tray').contains(D.activeElement), o = trayOf; trayOf = null;
  $('tray').hidden = true; o.setAttribute('aria-expanded', false); if (had) o.focus({ preventScroll: true });
  render();
}
function closeAll() { closeTray(); $('picker').hidden = true; }
D.querySelectorAll('[data-tray]').forEach((b) => b.onclick = () => {
  const again = trayOf === b; closeAll(); if (again) return;
  trayOf = b; b.setAttribute('aria-expanded', true);
  $('tray').replaceChildren(...trays[b.dataset.tray]()); $('tray').hidden = false; $('chip').hidden = true;
});
async function toggleLevel() {
  if (levelOn) { levelOn = false; roll = null; removeEventListener('devicemotion', motion); $('level').hidden = true; return false; }
  const M = window.DeviceMotionEvent;
  try { if (M?.requestPermission && await M.requestPermission() !== 'granted') throw 0; } catch { toast('Motion access is off, so the level can’t work. Allow it in Safari’s settings for this site.'); return false; }
  levelOn = true; addEventListener('devicemotion', motion);
  setTimeout(() => { if (levelOn && roll === null && $('level').hidden) { toggleLevel(); toast('This device has no motion sensor for the level.'); } }, 1500);
  return true;
}
const upSign = window.DeviceMotionEvent?.requestPermission ? -1 : 1; // iPhone reports gravity the other way round
function motion(e) {
  const a = e.accelerationIncludingGravity; if (a?.x == null) return;
  const scr = (screen.orientation?.angle ?? window.orientation ?? 0), raw = Math.atan2(-a.x * upSign, a.y * upSign) * 57.2958 + scr;
  const deg = ((raw + 540) % 360) - 180, flat = Math.hypot(a.x, a.y) < 3;
  roll = roll === null || Math.abs(deg - roll) > 40 ? deg : roll + (deg - roll) * .2;
  $('level').hidden = flat || Math.abs(roll) > 30;
  $('level').style.transform = `rotate(${Math.abs(roll) < 1 ? 0 : -roll}deg)`; $('level').classList.toggle('flat', Math.abs(roll) < 1);
}

// ---- poses ------------------------------------------------------------------------------------------------------------------
let cat = null;
async function openPicker() {
  const was = !$('picker').hidden; closeAll(); if (was) return;
  let list; try { list = (await load('poses')).POSES; } catch (e) { console.error(e); return toast('Poses didn’t load. Check your connection.', 'Try again', openPicker, 7000); }
  const cats = [...new Set(list.map((p) => p.category))]; cat ||= cats[0];
  $('cats').replaceChildren(...cats.map((c) => { const b = D.createElement('button'); b.textContent = c[0].toUpperCase() + c.slice(1); b.setAttribute('aria-pressed', c === cat); b.onclick = () => { cat = c; $('picker').hidden = true; openPicker(); }; return b; }), $('catsX'));
  const mk = (pic, name, on, fn) => { const b = D.createElement('button'); b.innerHTML = `<span class="pic">${pic}</span><span></span>`; b.lastChild.textContent = name; b.setAttribute('aria-pressed', on); b.onclick = fn; return b; };
  $('poseList').replaceChildren(
    ...list.filter((p) => p.category === cat).map((p) => mk(p.tile || poseSvg(p.svg), p.name, pose?.id === p.id, () => usePose(p, poseSvg(p.svg)))),
    mk(icon('import'), 'From a photo', pose?.id === 'photo', () => $('poseFile').click()));
  $('picker').hidden = false;
}
const poseSvg = (s) => /^\s*<svg/i.test(s) ? s : `<svg viewBox="0 0 300 400" fill="none" stroke="currentColor" stroke-width="5" stroke-linecap="round" stroke-linejoin="round">${s}</svg>`;
function usePose(p, art) {
  pose = { id: p.id, name: p.name, tip: p.tip, x: 0, y: 0, s: 1, f: 1 };
  $('pose').replaceChildren(); typeof art === 'string' ? $('pose').innerHTML = art : $('pose').append(art);
  const me = pose; setTimeout(() => { me.told = true; if (posing && pose === me) chip(); }, 4500); // then stop covering the view
  $('pose').hidden = false; $('picker').hidden = true; posing = true; posePaint(); render(); say(`${p.name}. ${p.tip || ''}`, true);
}
function posePaint() { const s = $('pose').style; s.transform = `translate(${pose.x * 100}%,${pose.y * 100}%) scale(${pose.s * pose.f},${pose.s})`; s.opacity = $('poseOp').value; }
function dropPose() { pose = null; posing = false; $('pose').hidden = true; closeAll(); render(); }
$('catsX').onclick = closeAll;
$('poses').onclick = () => { if (pose) { posing = true; render(); } else openPicker(); };
$('poseOff').onclick = dropPose; $('poseMore').onclick = openPicker;
$('poseDone').onclick = () => { posing = false; closeAll(); render(); };
$('poseFlip').onclick = () => { pose.f *= -1; posePaint(); }; $('poseOp').oninput = posePaint;
$('poseFile').onchange = async (e) => {
  const f = e.target.files[0]; e.target.value = ''; if (!f) return;
  toast('Tracing the people in your photo', '', null, 60000);
  try { const c = await (await load('poses')).poseFromPhoto(f); $('toast').hidden = true; usePose({ id: 'photo', name: 'Your pose', tip: 'Drag it into place, pinch to resize' }, c); }
  catch (x) { console.error(x); toast('Couldn’t find anyone in that photo. Try one with a clear full figure.'); }
};

// ---- photos: every shot goes into this phone's storage straight away, so a closed tab or a failed handoff can't lose it --------
const db = new Promise((ok, no) => { const r = indexedDB.open('sightline-camera', 1); r.onupgradeneeded = () => r.result.createObjectStore('shots', { keyPath: 'id' }); r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error); });
db.catch(() => {});
const store = async (mode, fn) => { const d = await db; return new Promise((ok, no) => { const t = d.transaction('shots', mode), q = fn(t.objectStore('shots')); t.oncomplete = () => ok(q.result); t.onabort = t.onerror = () => no(t.error); }); };
let shots = [], cur = null, url = null;
const put = (s) => s.blob.arrayBuffer().then((bytes) => store('readwrite', (o) => o.put({ id: s.id, bytes, th: s.th, meta: s.meta, kept: s.kept, imported: s.imported }))) // bytes, because Safari can fail to store Blobs
  .catch(() => toast('Your phone couldn’t store that photo. Save it before you close this page.', 'Open', () => review(s), 12000));
store('readonly', (o) => o.getAll()).then((old) => { // leftovers from last time: forget the saved ones, bring back the rest
  old.filter((s) => s.kept).forEach((s) => store('readwrite', (o) => o.delete(s.id)));
  shots = [...old.filter((s) => !s.kept).map(({ bytes, ...s }) => ({ ...s, blob: new Blob([bytes], { type: 'image/jpeg' }) })), ...shots]; thumb();
}).catch(() => {});
const jpeg = (c, q = .93) => new Promise((ok, no) => c.toBlob((b) => b ? ok(b) : no(Error('encode')), 'image/jpeg', q));
function thumbOf(c) { const t = D.createElement('canvas'), k = 160 / Math.min(c.width, c.height); t.width = t.height = 160; t.getContext('2d').drawImage(c, (160 - c.width * k) / 2, (160 - c.height * k) / 2, c.width * k, c.height * k); return t.toDataURL('image/jpeg', .8); }
function thumb() {
  const s = shots.at(-1), t = $('thumb');
  t.classList.toggle('has', !!s); t.style.backgroundImage = s ? `url(${s.th})` : '';
  t.setAttribute('aria-label', s ? 'Review your last photo' : 'Import a photo');
}

let count = 0;
function press() {
  if (counting) return stopCount();
  closeAll();
  if (!timer) return capture();
  let n = timer; shutter.classList.add('busy'); shutter.setAttribute('aria-label', 'Cancel timer');
  const beat = () => {
    if (!n) { stopCount(); return capture(); }
    $('count').hidden = false; $('count').textContent = n; say(String(n), true);
    if (!calm.matches) $('count').animate([{ scale: 1.15, opacity: .4 }, { scale: 1, opacity: 1 }], 200);
    n--; counting = setTimeout(beat, 1000);
  };
  beat();
}
function stopCount() { clearTimeout(counting); counting = 0; $('count').hidden = true; shutter.classList.remove('busy'); shutter.setAttribute('aria-label', 'Take photo'); }
function capture() {
  if (!stream || !v.videoWidth || v.readyState < 2) return toast('The camera is still starting');
  const rect = crop(v.videoWidth, v.videoHeight), vw = v.videoWidth, vh = v.videoHeight;
  const c = view(0, { rect, final: true }), want = luma(v, rect);
  $('blink').animate(calm.matches ? [{ opacity: .35 }, { opacity: 0 }] : [{ opacity: .9 }, { opacity: 0 }], 130); buzz(8, 'shot');
  const s = { id: Date.now() + ++count / 1000, th: thumbOf(c), kept: false, meta: { takenAt: new Date(), lens: /^[\w ]{0,40}camera$/i.test(track.label) ? track.label : undefined, zoom: +z.toFixed(2), ev } };
  shots.push(s); fly(c); say('Photo taken', true);
  s.ready = jpeg(c).then((b) => { s.blob = b; return put(s); }).catch(() => { shots = shots.filter((x) => x !== s); thumb(); toast('That photo didn’t save. Please take it again.'); });
  sharper(s, rect, vw, vh, want);
}
function fly(c) { // the photo goes where you'll find it again
  const to = $('thumb').getBoundingClientRect(), r = stage.getBoundingClientRect();
  if (calm.matches) return thumb();
  const m = D.createElement('canvas'); m.width = 240; m.height = 240 * c.height / c.width; m.getContext('2d').drawImage(c, 0, 0, m.width, m.height);
  m.className = 'fly'; m.style.width = r.width + 'px'; m.style.height = r.height + 'px'; B.append(m);
  m.animate([{ transform: `translate(${r.left}px,${r.top}px)`, opacity: 1 }, { transform: `translate(${to.left}px,${to.top}px) scale(${to.width / r.width},${to.height / r.height})`, opacity: .9 }], { duration: 280, easing: 'cubic-bezier(.4,0,.2,1)' })
    .finished.finally(() => { m.remove(); thumb(); $('thumb').animate([{ scale: 1.12 }, { scale: 1 }], 160); });
}
// Where the browser can take a real still (iOS 18.4+, Android), swap it in if it is bigger AND shows the same framing.
let still = null, stillBusy = false;
async function sharper(s, rect, vw, vh, want) {
  if (!window.ImageCapture || stillBusy || caps.stillNo) return;
  stillBusy = true; const t = track, k = caps;
  try {
    if (still?.track !== t) still = new ImageCapture(t);
    const pc = await still.getPhotoCapabilities().catch(() => null), top = pc?.imageWidth?.max && Math.max(pc.imageWidth.max, pc.imageHeight?.max || 0);
    if (top && top < Math.max(vw, vh) * 1.15) { k.stillNo = true; return; }
    const blob = await Promise.race([still.takePhoto(), new Promise((_, no) => setTimeout(no, 4000, Error('slow')))]);
    const p = await createImageBitmap(blob);
    // The video is taken to be the centred, full-width (or full-height) part of the still; the picture check below proves it.
    const f = Math.min(p.width / vw, p.height / vh), big = [(p.width - vw * f) / 2 + rect[0] * f, (p.height - vh * f) / 2 + rect[1] * f, rect[2] * f, rect[3] * f];
    const same = (p.width > p.height) === (vw > vh) && alike(want, luma(p, big)) > .92;
    if (f > 1.15 && same && shots.includes(s) && cur !== s && !s.kept) {
      const b = await jpeg(view(0, { src: p, rect: big, final: true }));
      await s.ready; if (shots.includes(s) && cur !== s) { s.blob = b; await put(s); }
    }
    p.close();
  } catch { k.stillNo = true; } finally { stillBusy = false; }
}
function luma(src, r) { const c = D.createElement('canvas'); c.width = c.height = 32; const x = c.getContext('2d', { willReadFrequently: true }); x.drawImage(src, ...r, 0, 0, 32, 32); const d = x.getImageData(0, 0, 32, 32).data; return Array.from({ length: 1024 }, (_, i) => d[i * 4] * .3 + d[i * 4 + 1] * .6 + d[i * 4 + 2] * .1); }
function alike(a, b) { const m = (q) => q.reduce((x, y) => x + y) / q.length, ma = m(a), mb = m(b); let n = 0, p = 0, q = 0; a.forEach((x, i) => { const y = b[i] - mb; x -= ma; n += x * y; p += x * x; q += y * y; }); return n / Math.sqrt(p * q || 1); }

// ---- review -------------------------------------------------------------------------------------------------------------------
async function review(s) {
  if (!s) return;
  cur = s; closeAll();
  if (!$('review').open) $('review').showModal();
  $('rAgain').textContent = s.imported ? 'Remove' : s === shots.at(-1) ? 'Retake' : 'Delete';
  $('rImg').src = s.th;
  rState(s.kept ? s.kept : 'Kept here until you save it');
  $('rStrip').replaceChildren(...(shots.length > 1 ? shots.map((x, i) => { const b = D.createElement('button'); b.style.backgroundImage = `url(${x.th})`; b.setAttribute('aria-label', `Photo ${i + 1} of ${shots.length}`); b.setAttribute('aria-pressed', x === s); b.onclick = () => review(x); return b; }) : []));
  $('rStrip').querySelector('[aria-pressed=true]')?.scrollIntoView({ inline: 'nearest', block: 'nearest' });
  await s.ready;
  if (cur !== s || !s.blob) return;
  URL.revokeObjectURL(url); $('rImg').src = url = URL.createObjectURL(s.blob);
}
const rState = (t) => { $('rState').textContent = t; };
$('review').addEventListener('close', () => { cur = null; URL.revokeObjectURL(url); $('rImg').removeAttribute('src'); thumb(); });
$('rBack').onclick = () => $('review').close();
$('rAgain').onclick = () => {
  const s = cur, i = shots.indexOf(s); shots.splice(i, 1); store('readwrite', (o) => o.delete(s.id)).catch(() => {}); $('review').close(); thumb();
  toast('Photo removed', 'Undo', () => { shots.splice(i, 0, s); put(s); thumb(); }, 6000);
};
$('rSave').onclick = async () => {
  const s = cur; await s?.ready; if (!s?.blob) return;
  const d = new Date(s.meta.takenAt), p = (n) => String(n).padStart(2, '0');
  const file = new File([s.blob], `Sightline ${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(d.getHours())}.${p(d.getMinutes())}.${p(d.getSeconds())}.jpg`, { type: 'image/jpeg' });
  try {
    if (navigator.canShare?.({ files: [file] })) { await navigator.share({ files: [file] }); s.kept = 'Shared'; }
    else { const a = D.createElement('a'); a.href = URL.createObjectURL(file); a.download = file.name; a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 60000); s.kept = 'Downloaded'; }
    put(s); if (cur === s) rState(s.kept);
  } catch (e) { if (e.name !== 'AbortError') { console.error(e); rState('Sharing didn’t work. Your photo is still here.'); } }
};
$('rEdit').onclick = async () => {
  const s = cur, b = $('rEdit'); b.disabled = true; rState('Opening the editor');
  try {
    await s.ready; const h = await load('handoff');
    await h.sendToEditor(s.blob, { ...s.meta, takenAt: new Date(s.meta.takenAt) });
    s.kept = 'Sent to the editor'; await put(s); location.href = h.EDITOR_URL;
  } catch (e) { console.error(e); rState('The editor didn’t open. Your photo is still here.'); }
  b.disabled = false;
};
async function bring(f) {
  if (!f) return;
  try {
    const bm = await createImageBitmap(f), k = Math.min(1, Math.sqrt(16.7e6 / (bm.width * bm.height))), c = D.createElement('canvas');
    c.width = bm.width * k; c.height = bm.height * k; c.getContext('2d').drawImage(bm, 0, 0, c.width, c.height); bm.close();
    const s = { id: Date.now() + ++count / 1000, th: thumbOf(c), kept: false, imported: true, meta: { takenAt: new Date(f.lastModified || Date.now()) } };
    s.blob = f.type === 'image/jpeg' ? f.slice(0, f.size, f.type) : await jpeg(c); // a JPEG goes through untouched
    shots.push(s); put(s); $('about').close(); thumb(); review(s);
  } catch (e) { console.error(e); $('about').close(); $('gate').hidden ? toast('That file didn’t open here. For RAW photos, use Import in the library.', 'Library', () => $('library').click(), 9000) : $('gateP').textContent = 'That file didn’t open. Try a JPEG or HEIC photo.'; }
}
$('file').onchange = (e) => { const f = e.target.files[0]; e.target.value = ''; bring(f); };

// ---- first run and when the camera can't start ----------------------------------------------------------------------------------
const apple = /iPhone|iPad|Macintosh/.test(navigator.userAgent), home = navigator.standalone || matchMedia('(display-mode:standalone)').matches;
const GATES = {
  first: ['Find the shot, then line it up', 'Sightline looks through your camera and shows you the best framing. Next, your phone will ask to use the camera. Photos stay on your phone.', 'Continue'],
  denied: ['The camera is turned off for Sightline', 'You can turn it back on:', 'Try again', !apple ? ['Open the site settings next to the web address', 'Set Camera to Allow', 'Come back and tap Try again']
    : home ? ['Open the Settings app, then Apps, then Safari', 'Tap Camera and choose Ask or Allow', 'Close Sightline and open it again'] : ['Tap the page menu beside the web address', 'Open the website settings', 'Set Camera to Allow, then tap Try again']],
  none: ['No camera found', 'This device or browser isn’t offering a camera. You can still import a photo and edit it.', 'Try again'],
  busy: ['The camera is busy', 'Another app or tab may be using it. Close that, then try again.', 'Try again'],
  insecure: ['Open the secure link', 'Phones only allow the camera on addresses that start with https.', 'Open with https'],
};
function gate(k) {
  const [t, p, go, steps] = GATES[k];
  cancelFrame(); $('cam').inert = true; $('gate').hidden = false; $('gate').dataset.k = k;
  $('gateT').textContent = t; $('gateP').textContent = p; $('gateGo').textContent = go;
  $('gateL').hidden = !steps; $('gateL').replaceChildren(...(steps || []).map((s) => { const l = D.createElement('li'); l.textContent = s; return l; }));
  $('gateGo').onclick = () => { if (k === 'insecure') location.protocol = 'https:'; else start(); };
}

// ---- wiring ------------------------------------------------------------------------------------------------------------------------
const hinted = () => { if (!S.hinted) { S.hinted = true; keep(); } };
$('find').onclick = scan; $('rescan').onclick = () => F?.shots[0].own ? $('draw').click() : scan(); $('scanX').onclick = () => cancelFrame(); $('frameX').onclick = () => { cancelFrame(); say('Frame removed', true); };
$('draw').onclick = () => { drawOwn({ x: .2, y: .2, w: .6, h: .6 }); frameEl.focus({ preventScroll: true }); };
$('frameNext').onclick = () => step(1); $('flip').onclick = flip; $('torch').onclick = () => torch($('torch').getAttribute('aria-pressed') !== 'true');
let sx = null; const card = $('card');
card.addEventListener('pointerdown', (e) => { sx = e.clientX; card.setPointerCapture(e.pointerId); });
card.addEventListener('pointerup', (e) => { const d = e.clientX - sx; if (Math.abs(d) > 28) step(d < 0 ? 1 : -1); });
shutter.addEventListener('pointerdown', () => shutter.classList.add('down'));
for (const t of ['pointerup', 'pointercancel', 'pointerleave']) shutter.addEventListener(t, () => shutter.classList.remove('down'));
shutter.onclick = press;
$('thumb').onclick = () => shots.length ? review(shots.at(-1)) : $('file').click();
$('gateImport').onclick = $('aImport').onclick = () => $('file').click();
$('menu').onclick = () => { closeAll(); $('about').showModal(); }; $('aboutX').onclick = () => $('about').close();
$('about').onclick = (e) => { if (e.target === $('about')) $('about').close(); };
$('optMirror').checked = S.mirrorSave; $('optMirror').onchange = (e) => { S.mirrorSave = e.target.checked; keep(); };
D.addEventListener('keydown', (e) => { if (e.key === 'Escape' && !D.querySelector('dialog[open]')) counting ? stopCount() : trayOf || !$('picker').hidden ? closeAll() : posing ? $('poseDone').click() : (F || scanning) && cancelFrame(); });
wide.addEventListener('change', () => setAspect(S.aspect));
D.addEventListener('visibilitychange', () => {
  if (D.hidden) { gen++; stopCount(); cancelFrame(); stop(); }
  else if (S.started && ($('gate').hidden || $('gate').dataset.k !== 'first')) start();
});
// The app's 3D side needs the camera to itself while it is open.
if (app) { $('modes').hidden = false; $('go3d').onclick = () => app.postMessage('3d'); }
window.sightlineCamera = (on) => { if (on) { if (S.started && !stream) start(); } else { gen++; stopCount(); cancelFrame(); stop(); } };
addEventListener('pageshow', (e) => { if (e.persisted && !stream && S.started) start(); });

// Once the camera runs, quietly fetch what a first scan and offline use need.
let warmed = false;
async function warm() {
  if (warmed) return; warmed = true;
  await new Promise((r) => setTimeout(r, 1500));
  await Promise.race([navigator.serviceWorker?.ready, new Promise((r) => setTimeout(r, 3000))]).catch(() => {});
  for (const u of ['./', location.pathname, 'camera/app.js', 'camera/style.css', 'manifest.webmanifest', 'chromasmith-22.html']) fetch(u).then((r) => r.blob()).catch(() => {});
  for (const n of ['handoff', 'poses']) load(n).catch(() => {});
  finder().catch(() => {});
}

setAspect(S.aspect); timerLabel(); $('gridlines').hidden = !S.grid; tick(); render();
if (S.started && isSecureContext) start(); else gate(isSecureContext ? 'first' : 'insecure');

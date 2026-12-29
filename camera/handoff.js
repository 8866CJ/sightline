// Camera -> editor photo handoff. Shots wait in IndexedDB until the editor has stored them.
// Bytes are stored as ArrayBuffer: WebKit can fail to clone Blobs.
export const EDITOR_URL = 'chromasmith-22.html?from=camera';
const DB = 'sightline-handoff', STORE = 'shots';

function open() {
  return new Promise((res, rej) => {
    const r = indexedDB.open(DB, 1);
    r.onupgradeneeded = () => r.result.createObjectStore(STORE, { autoIncrement: true });
    r.onsuccess = () => res(r.result);
    r.onerror = () => rej(r.error);
  });
}
// One transaction; resolves with the request's result only once the data is committed.
async function tx(mode, fn) {
  const db = await open();
  try {
    return await new Promise((res, rej) => {
      const t = db.transaction(STORE, mode), r = fn(t.objectStore(STORE));
      t.oncomplete = () => res(r.result);
      t.onerror = t.onabort = () => rej(t.error || new Error('Photo storage failed'));
    });
  } finally { db.close(); }
}

export async function sendToEditor(jpegBlob, meta = {}) {
  const raw = new Uint8Array(await jpegBlob.arrayBuffer());
  const at = meta.takenAt instanceof Date && !isNaN(meta.takenAt) ? meta.takenAt : new Date();
  let bytes = raw;
  try { bytes = addExif(raw, { ...meta, takenAt: at }); } catch (e) { console.warn('EXIF not written:', e); } // never lose a shot over metadata
  const p = n => String(n).padStart(2, '0');
  const name = `Sightline ${at.getFullYear()}-${p(at.getMonth() + 1)}-${p(at.getDate())} ${p(at.getHours())}.${p(at.getMinutes())}.${p(at.getSeconds())}.jpg`;
  await tx('readwrite', s => s.add({ bytes: bytes.buffer, type: 'image/jpeg', name, takenAt: +at }));
}

// Oldest waiting shot as a File, or null. With `accept`, the shot is removed only after accept(file)
// resolves truthy; if it throws or returns falsy the shot stays queued.
export async function takeFromCamera(accept) {
  const [key] = await tx('readonly', s => s.getAllKeys(null, 1));
  if (key === undefined) return null;
  const r = await tx('readonly', s => s.get(key));
  if (!r) return null;
  const file = new File([r.bytes], r.name, { type: r.type, lastModified: r.takenAt });
  if (!accept || await accept(file)) await tx('readwrite', s => s.delete(key));
  return file;
}

// ---- EXIF. An existing block is kept byte for byte, so its offsets stay valid: the merged IFD0 and
// Exif IFD are appended after it and the header is pointed at the new IFD0. ICC (APP2) is not touched.
const SIZE = [0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8];

export function addExif(jpeg, meta) {
  if (jpeg[0] !== 0xFF || jpeg[1] !== 0xD8) throw new Error('Not a JPEG');
  // Find an existing Exif APP1, and where to put a new one (after SOI / JFIF APP0).
  let at = 2, len = 0, i = 2;
  while (i + 4 <= jpeg.length && jpeg[i] === 0xFF) {
    const m = jpeg[i + 1], n = 2 + (jpeg[i + 2] << 8 | jpeg[i + 3]);
    if (m === 0xDA || m === 0xD9) break;
    if (m === 0xE0 && i === 2) at = i + n;
    if (m === 0xE1 && String.fromCharCode(...jpeg.subarray(i + 4, i + 10)) === 'Exif\0\0') { at = i; len = n; break; }
    i += n;
  }
  const tiff = len ? jpeg.slice(at + 10, at + len) : new Uint8Array([0x49, 0x49, 42, 0, 0, 0, 0, 0]);
  const merged = mergeTiff(tiff, meta);
  const size = merged.length + 8;
  if (size > 0xFFFF) throw new Error('EXIF block is full');
  const out = new Uint8Array(jpeg.length - len + size + 2);
  out.set(jpeg.subarray(0, at));
  out.set([0xFF, 0xE1, size >> 8, size & 255, 0x45, 0x78, 0x69, 0x66, 0, 0], at);
  out.set(merged, at + 10);
  out.set(jpeg.subarray(at + len), at + 2 + size);
  return out;
}

function mergeTiff(old, { takenAt: d, lens, zoom, ev }) {
  const le = old[0] === 0x49;
  const view = new DataView(old.buffer, old.byteOffset, old.byteLength);
  const entries = off => { // -> {map: tag -> 12 raw bytes, next}
    const map = new Map();
    if (!off) return { map, next: 0 };
    const n = view.getUint16(off, le);
    for (let k = 0; k < n; k++) {
      const e = off + 2 + k * 12;
      map.set(view.getUint16(e, le), old.slice(e, e + 12));
    }
    return { map, next: view.getUint32(off + 2 + n * 12, le) };
  };
  const chunks = [old];
  let end = old.length;
  const push = bytes => { // append on an even offset, return where it landed
    if (end & 1) { chunks.push(new Uint8Array(1)); end++; }
    const off = end;
    chunks.push(bytes); end += bytes.length;
    return off;
  };
  const num = (v, n) => { const b = new Uint8Array(n); const w = new DataView(b.buffer); n === 2 ? w.setUint16(0, v, le) : w.setUint32(0, v, le); return b; };
  const entry = (map, tag, type, bytes) => {
    const e = new Uint8Array(12);
    e.set(num(tag, 2), 0); e.set(num(type, 2), 2); e.set(num(bytes.length / SIZE[type], 4), 4);
    e.set(bytes.length <= 4 ? bytes : num(push(bytes), 4), 8);
    map.set(tag, e);
  };
  const ascii = s => Uint8Array.from(s + '\0', c => (c.charCodeAt(0) < 128 ? c.charCodeAt(0) : 63));
  const rational = v => { const b = new Uint8Array(8); b.set(num(Math.round(v * 100) >>> 0, 4), 0); b.set(num(100, 4), 4); return b; };
  const ifd = (map, next) => {
    const tags = [...map.keys()].sort((a, b) => a - b);
    const b = new Uint8Array(2 + tags.length * 12 + 4);
    b.set(num(tags.length, 2), 0);
    tags.forEach((t, k) => b.set(map.get(t), 2 + k * 12));
    b.set(num(next, 4), b.length - 4);
    return push(b);
  };

  const ifd0 = entries(view.getUint32(4, le));
  const ptr = ifd0.map.get(0x8769);
  const exif = entries(ptr ? new DataView(ptr.buffer).getUint32(8, le) : 0);

  const p = n => String(n).padStart(2, '0');
  const local = `${d.getFullYear()}:${p(d.getMonth() + 1)}:${p(d.getDate())} ${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`;
  const mins = -d.getTimezoneOffset(), abs = Math.abs(mins);
  const offset = `${mins < 0 ? '-' : '+'}${p(Math.floor(abs / 60))}:${p(abs % 60)}`;

  if (!exif.map.has(0x9000)) entry(exif.map, 0x9000, 7, Uint8Array.from('0232', c => c.charCodeAt(0)));
  entry(exif.map, 0x9003, 2, ascii(local));  // DateTimeOriginal
  entry(exif.map, 0x9004, 2, ascii(local));  // DateTimeDigitized
  entry(exif.map, 0x9010, 2, ascii(offset)); // OffsetTime
  entry(exif.map, 0x9011, 2, ascii(offset)); // OffsetTimeOriginal
  if (typeof lens === 'string' && lens.trim()) entry(exif.map, 0xA434, 2, ascii(lens.trim().slice(0, 100)));
  if (Number.isFinite(zoom) && zoom > 0) entry(exif.map, 0xA404, 5, rational(zoom));   // DigitalZoomRatio
  if (Number.isFinite(ev)) entry(exif.map, 0x9204, 10, rational(ev));                  // ExposureBiasValue (signed)

  entry(ifd0.map, 0x0132, 2, ascii(local)); // DateTime
  if (!ifd0.map.has(0x0131)) entry(ifd0.map, 0x0131, 2, ascii('Sightline'));
  entry(ifd0.map, 0x8769, 4, num(ifd(exif.map, 0), 4));
  const first = ifd(ifd0.map, ifd0.next);

  const out = new Uint8Array(end);
  chunks.reduce((o, c) => (out.set(c, o), o + c.length), 0);
  out.set(num(first, 4), 4);
  return out;
}

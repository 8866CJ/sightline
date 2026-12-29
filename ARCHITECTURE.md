# Sightline

A free camera-coach web app for iPhone Safari (iOS 17+), installed from Safari to the Home Screen.
Static files only: no build step, no server, no accounts, no analytics. Photos never leave the phone.
Hosted on GitHub Pages under a sub-path (`/sightline/`), so **every URL must be relative**.
GPL-3.0. The editor is a modified copy of Chromasmith (https://github.com/TareqAmeer/Chroma-App,
commit 7b77a6a06d1036831c29552d704c5dff57fb74c6).

## Files and owners

| Path | Owner | What |
|---|---|---|
| `index.html`, `camera/app.js`, `camera/style.css`, `manifest.webmanifest`, `assets/icon*` | camera | The camera screen (start page) |
| `camera/finder.js`, `camera/finder-*.js`, `vendor/aesthetic/` | finder | Finds and ranks shots, tracks the frame, gives guidance |
| `camera/poses.js`, `camera/poses/` | poses | Pose outlines, and a guide made from any photo |
| `camera/handoff.js`, `chromasmith-22.html`, `mobile/`, `coi-serviceworker.min.js` | editor | Editor, library, photo handoff |
| `vendor/mediapipe/` | shared, read-only | `vision_bundle.mjs`, `wasm/`, `models/*.tflite` |
| `test/<owner>*` | each owner | One small runnable check per owner |

Edit only your own files. If a contract below is wrong, say so in your report; don't change another owner's file.

## Contracts (ES modules)

All boxes are `{x,y,w,h}` as 0..1 fractions of the **view**: the canvas or video frame passed in, already
cropped to the chosen aspect ratio and zoom, unmirrored.

```js
// camera/finder.js
export async function initFinder(onProgress /* (0..1) => void */)       // loads models; safe to call twice
export async function scan(view /* canvas */, {aspect /* w/h number */})
// -> {shots: Shot[] (best first, 1..3, clearly different from each other), light: string, subject: Box|null}
// Shot = {box, score /*0..1*/, reason /* short, plain, e.g. "Subject on the left third" */,
//         exposure /* EV -2..2 */, tilt /* degrees to rotate the phone, + = clockwise */, move /* optional tip, e.g. "Get lower" */}
export function createTracker(view, box)     // follows the scene content under the box as the phone moves
// -> {update(view) -> {box, confidence /*0..1*/}}   box may extend outside 0..1; under 10 ms on a phone
export function guidance(box, {canZoomIn, canZoomOut})
// -> {dx, dy /* which way to pan, view fractions */, zoom /* factor still needed */, aligned: boolean, text}
// Goal: the target box ends up filling the view. aligned = close enough to shoot (with hysteresis left to the caller).

// camera/poses.js
export const POSES   // [{id, name, category: 'solo'|'couple'|'group'|'sitting'|'selfie', tip, svg /* string, viewBox 0 0 300 400, stroke=currentColor, no fill */}]
export async function poseFromPhoto(file /* File|Blob */)   // -> canvas: transparent outline of the people in the photo

// camera/handoff.js
export async function sendToEditor(jpegBlob, meta)   // saves the shot, then the caller navigates
export async function takeFromCamera()               // -> File|null, removes it (used by the editor)
export const EDITOR_URL    // 'chromasmith-22.html?from=camera'
// meta = {takenAt: Date, lens?: string, zoom?: number, ev?: number}. sendToEditor writes takenAt etc. into the JPEG's EXIF.
```

The camera page may stub a module that doesn't exist yet with a dynamic `import()` and a fallback, but it must
work unchanged once the real one lands.

## Rules

- Plain JavaScript, no framework, few files, no unrequested features. Mark known shortcuts with a `ponytail:` comment.
- Safari facts to respect: no RAW, shutter or ISO control from a web page; `zoom`/`torch` constraints may be missing
  (feature-detect, fall back to digital crop); camera and motion permission need a tap; `<video>` needs `playsinline muted`.
- Name is Sightline. Do not use Framed's name, artwork, wording or pose drawings.
- Third-party code or weights: official source only, licence compatible with GPL-3.0 and redistribution; record it in `LICENSES-MODELS.md`

- Test dependencies go in your scratch folder, not the repo.

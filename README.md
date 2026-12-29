# Sightline

A free camera for your phone that finds a good shot, then guides you until it's lined up.

**Open it: https://8866cj.github.io/sightline/**

On an iPhone (iOS 17 or later), open the link in Safari, tap Share, then **Add to Home Screen**.

- **Find a shot:** looks at the scene, suggests up to three framings, and says why. Follow the arrows until the shutter lights up.
- **Poses:** 36 outlines to stand in, or trace one from any photo.
- **Editor:** film looks, grain, light leaks, frames and a date stamp.
- **Private:** the AI runs on the phone. No account, no analytics, and photos are never uploaded.
- **Offline:** works without a connection once it has fully loaded.

Safari doesn't give web pages RAW capture, manual shutter speed or ISO, so Sightline has a brightness slider instead. The editor can open RAW files.

## Run and test

There is no build step. Serve the folder with any static web server; phones need https for the camera.

The tests need [Playwright](https://playwright.dev) installed in some other folder, named by `PW_DIR`:

```
node test/camera.mjs   # shutter, shapes, zoom, saved photos
node test/finder.mjs   # shot finder and tracking accuracy
node test/flow.mjs     # the whole app: scan, shoot, edit, export, offline
```

`ARCHITECTURE.md` explains how the parts fit together.

## Licence

GPL-3.0. The editor is a modified copy of [Chromasmith](https://github.com/TareqAmeer/Chroma-App) by Tareq Ameer.
Everything else that is included is listed in `LICENSES-MODELS.md`.

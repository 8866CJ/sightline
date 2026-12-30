# Third-party parts and licences

Sightline is GPL-3.0 (see `LICENSE`). The editor is a modified copy of
[Chromasmith](https://github.com/TareqAmeer/Chroma-App) by Tareq Ameer, GPL-3.0, commit
`7b77a6a06d1036831c29552d704c5dff57fb74c6`, changed for Sightline in December 2026. Upstream's trial typeface,
Adobe camera profiles and desktop-only models are not included here. The parts below keep their own licences.

| Part | What it does | Licence |
|---|---|---|
| **GAIC MobileNetV2** (`vendor/aesthetic/gaic-*.onnx`), from [GAIC-Pytorch](https://github.com/bo-zhang-cs/GAIC-Pytorch), after Zeng et al., "Grid Anchor based Image Cropping" | Ranks framings. Converted to ONNX, 16-bit weights | MIT (`LICENSE-GAIC`). The weights are linked from that MIT repository, which states no separate terms for them |
| **ONNX Runtime Web** (`vendor/aesthetic/ort*`) | Runs the model above | MIT (`LICENSE-onnxruntime`) |
| **MediaPipe Tasks Vision** and its EfficientDet-Lite0, BlazeFace and Selfie Segmenter models (`vendor/mediapipe`) | Finds objects, faces and people | Apache-2.0 (`LICENSE`, `NOTICE`). Modified: usage logging to Google removed |
| **LibRaw-Wasm** (`vendor/libraw`) | Opens RAW files | ISC wrapper; LibRaw is LGPL-2.1 or CDDL-1.0 |
| **Mediabunny** (`vendor/mediabunny`) | Opens video | MPL-2.0 (`LICENSE`) |
| **fflate** (`vendor/fflate`) | Zip files | MIT (`LICENSE`) |
| **coi-serviceworker** | Offline use and page isolation | MIT |
| **Noto Kufi Arabic** (`vendor/fonts/noto-kufi-arabic`) | Typeface | OFL-1.1 |
| **First-screen photograph** (`assets/photos/welcome.jpg`), by Rosan Harmens on Unsplash, colour adjusted | Welcome picture | Unsplash License |
| **Sample scan** (iPhone app): furniture and materials from [Poly Haven](https://polyhaven.com), staged and rendered for Sightline (`ios/sample/room.py`) | Something to try before you record | CC0 |
| **Film frame scans** (`vendor/frames`) | Film borders | From Chromasmith; see the README there |

## Spektrafilm LUT presets (`vendor/luts/spektra_*.bin`)

20 built-in "Spektrafilm" look presets are baked from the
[spektrafilm](https://github.com/andreavolpato/spektrafilm) project's film/print profiles, by
Andrea Volpato. `tools/calib/spektrafilm/bake.py` runs a separate checkout of spektrafilm (GPLv3,
run, not vendored) and writes one 33³ table per stock (`<key>_v2.bin`), at native exposure
(sRGB mid-grey on the film's mid-grey). Colour negatives are printed on their profile's own
`target_print`; the 4 slide films are scanned directly, without a print.

The first bake (`<key>.bin`, 16 negatives) used the `spektrafilm-lut` CLI's "auto" exposure, about
1.5 stops over. Those files are kept only so that edits saved with them keep their look. The first
bake of the 4 slide films was a negative picture and has been removed; their old keys load `_v2`.

**Film exposure, development and paper.** `vendor/film/*.bin` hold the measured curves, inhibitor matrices and colour
tables of the same films and papers, written by `tools/calib/spektrafilm/film.py`, under the same CC BY-SA 4.0 terms and
attribution. The JavaScript that uses them (`filmDevelop`) is this app's own, checked against spektrafilm's output.

**Grain and halation.** The "Spektra" style of Grain and Halation is a GLSL rewrite of spektrafilm's
own model (`model/diffusion.py`, `model/grain.py`; GPL-3.0, like this app): `progs.spk*`,
`_spektraHalation`, `FXR.SPK`. Per-stock numbers (`SPEKTRA_STOCKS`,
`tools/calib/spektrafilm/stocks.json`) are measured from, or copied out of, the profiles, so they
carry the CC BY-SA 4.0 attribution below. The app shows the credit in Guide → Credits.

The **profiles and LUTs themselves** (not the CLI code) are licensed **CC BY-SA 4.0** under
[`SPEKTRAFILM_LICENSE.txt`](https://github.com/andreavolpato/spektrafilm/blob/main/SPEKTRAFILM_LICENSE.txt),
a separate licence from the GPLv3 tool. Quantizing a baked cube to this app's Uint8 `.bin` storage
format is a modification under that licence, so the required attribution is the licence's own
"modified" form:

    Derived from spektrafilm by Andrea Volpato
    https://github.com/andreavolpato/spektrafilm
    Licensed CC BY-SA 4.0
    Modified by Chromasmith: baked to a fixed 33³ LUT and quantized to 8-bit for
    vendor/luts/spektra_*.bin.

| Preset key | Film stock | Print/paper stock |
|---|---|---|
| `spektra_fuji_c200_ca` | Fujifilm C200 | Fujifilm Crystal Archive Type II |
| `spektra_fuji_pro_400h_ca` | Fujifilm Pro 400H | Fujifilm Crystal Archive Type II |
| `spektra_fuji_xtra_400_ca` | Fujifilm Xtra 400 | Fujifilm Crystal Archive Type II |
| `spektra_kodak_ektar_100_endura` | Kodak Ektar 100 | Kodak Portra Endura |
| `spektra_kodak_gold_200_endura` | Kodak Gold 200 | Kodak Portra Endura |
| `spektra_kodak_portra_160_endura` | Kodak Portra 160 | Kodak Portra Endura |
| `spektra_kodak_portra_400_endura` | Kodak Portra 400 | Kodak Portra Endura |
| `spektra_kodak_portra_800_endura` | Kodak Portra 800 | Kodak Portra Endura |
| `spektra_kodak_portra_800_push1_endura` | Kodak Portra 800 (push 1) | Kodak Portra Endura |
| `spektra_kodak_portra_800_push2_endura` | Kodak Portra 800 (push 2) | Kodak Portra Endura |
| `spektra_kodak_ultramax_400_endura` | Kodak Ultramax 400 | Kodak Portra Endura |
| `spektra_kodak_verita_200d_2383` | Kodak Vérité 200D | Kodak 2383 (cinema print) |
| `spektra_kodak_vision3_200t_2383` | Kodak Vision3 200T | Kodak 2383 (cinema print) |
| `spektra_kodak_vision3_250d_2383` | Kodak Vision3 250D | Kodak 2383 (cinema print) |
| `spektra_kodak_vision3_500t_2383` | Kodak Vision3 500T | Kodak 2383 (cinema print) |
| `spektra_kodak_vision3_50d_2383` | Kodak Vision3 50D | Kodak 2383 (cinema print) |
| `spektra_fuji_provia_100f` | Fujifilm Provia 100F (reversal) | none (scanned slide) |
| `spektra_fuji_velvia_100` | Fujifilm Velvia 100 (reversal) | none (scanned slide) |
| `spektra_kodak_ektachrome_100` | Kodak Ektachrome 100 (reversal) | none (scanned slide) |
| `spektra_kodak_kodachrome_64` | Kodak Kodachrome 64 (reversal) | none (scanned slide) |

### R4 addendum — native film-stock highlight shoulders (`vendor/luts/spektra_*_shoulder.bin`)

docs/ROADMAP.md's R4 extracts, for the 16 colour-negative stocks above (the 4 reversal stocks are
out of scope — see docs/ROADMAP.md), a real per-channel highlight roll-off shape from spektrafilm's
own density-curve model (not a curve fit or an invented shoulder): each stock's real
film+print pipeline (`spektrafilm.runtime.pipeline.SimulationPipeline`, the same code path
`spektrafilm-lut` itself drives) is run at synthetic exposures from -1 to +4.5 stops above the
model's own documented white anchor (`BundleSpec.stops_above_midgray`'s "auto" resolution for
encoded sRGB input, 4.0 stops — i.e. the same gain R3's `.cube` bake already used), resampled to
a 256-point table per channel, and quantized to 8-bit — the same "modification" this licence's
attribution text already covers for `spektra_*.bin`. The same attribution applies to
`vendor/luts/spektra_*_shoulder.bin`:

    Derived from spektrafilm by Andrea Volpato
    https://github.com/andreavolpato/spektrafilm
    Licensed CC BY-SA 4.0
    Modified by Chromasmith: real film+print highlight response sampled at synthetic exposures
    up to +4 stops above white via spektrafilm's own SimulationPipeline, resampled to a 256x1
    per-channel table and quantized to 8-bit for vendor/luts/spektra_*_shoulder.bin.

`<key>_v2_shoulder.bin` is the same table at the corrected native exposure.

The film/print pairing for each `_shoulder.bin` is identical to its `.bin` counterpart in the
table above (same key, same stock, same print).

## Instant looks (`vendor/luts/fp100c.bin`, `vendor/luts/instax_color.bin`)

Baked by `tools/calib/bake_instant.py` from a separate checkout of
[spectral_film_lut](https://github.com/JanLohse/spectral_film_lut) (MIT, Copyright (c) 2026 Jan Lohse;
run, not vendored). Both films are positives, viewed directly. The first bake printed them on Fujiflex
paper, a negative picture; it has been removed and the old keys load the corrected looks.

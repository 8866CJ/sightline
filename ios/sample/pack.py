"""Turns the rendered frames into a recording exactly like the app's own (see ios/Sources/Recording.swift).
  python pack.py <frames folder> <mesh folder> <out>"""
import json, pathlib, struct, subprocess, sys
import numpy as np, OpenEXR, Imath, liblzfse
frames, mesh, out = map(pathlib.Path, sys.argv[1:4]); out.mkdir(parents=True, exist_ok=True)
W, H, F, FPS = 1080, 1440, 1080.0, 30
pics = sorted(frames.rglob('c-*.png')); zs = sorted(frames.rglob('z-*.exr')); path = json.loads((mesh / 'path.json').read_text())
assert len(pics) == len(zs) == len(path), (len(pics), len(zs), len(path))
lst = out / 'list.txt'; lst.write_text(''.join(f"file '{p.resolve()}'\nduration {1 / FPS}\n" for p in pics))
# The sensor lies on its side, so the picture is stored turned a quarter anticlockwise.
subprocess.run(['ffmpeg', '-v', 'error', '-y', '-r', str(FPS), '-f', 'concat', '-safe', '0', '-i', str(lst), '-vf', 'transpose=2,scale=out_color_matrix=bt709:out_range=tv,format=yuv420p', '-c:v', 'libx264', '-preset', 'slow', '-crf', '19', '-bf', '0', '-g', '15',
                '-colorspace', 'bt709', '-color_primaries', 'bt709', '-color_trc', 'bt709', '-r', str(FPS), '-an', str(out / 'video.mov')], check=True); lst.unlink()
lay_inv = np.linalg.inv(np.array([[0, -1, 0, 0], [1, 0, 0, 0], [0, 0, 1, 0], [0, 0, 0, 1]], float)); depth = bytearray(); lines = []
for n, z in enumerate(zs):
    f = OpenEXR.InputFile(str(z)); dw = f.header()['dataWindow']; w, h = dw.max.x + 1, dw.max.y + 1; ch = [c for c in f.header()['channels']][0]
    d = np.frombuffer(f.channel(ch, Imath.PixelType(Imath.PixelType.FLOAT)), np.float32).reshape(h, w)
    y, x = ((np.arange(256) + 0.5) * h / 256).astype(int), ((np.arange(192) + 0.5) * w / 192).astype(int); d = np.rot90(d[np.ix_(y, x)], 1)     # 192 rows of 256, lying like the video
    d = d * (1 + np.random.default_rng(n).normal(0, 0.0012, d.shape)); mm = np.where((d > 0.1) & (d < 5.5), d * 1000, 0).astype('<u2'); conf = np.where(mm > 0, 2, 0).astype('u1')
    gx = np.abs(np.gradient(d.astype(float), axis=1)); gy = np.abs(np.gradient(d.astype(float), axis=0)); conf[(np.maximum(gx, gy) > 0.08 * np.maximum(d, 0.1)) & (mm > 0)] = 1
    p = liblzfse.compress(struct.pack('<ii', 256, 192) + mm.tobytes() + conf.tobytes())
    m = np.array(path[n]) @ lay_inv
    lines.append(json.dumps({'t': round(n / FPS, 5), 'k': [F, F, H / 2, W / 2], 'm': [float(round(v, 6)) for v in m.T.flatten()], 'ok': True, 'd': [len(depth), len(p)]})); depth += p
(out / 'frames.jsonl').write_text('\n'.join(lines) + '\n'); (out / 'depth.bin').write_bytes(depth)
g = json.loads((mesh / 'mesh.json').read_text()); v = np.array(g['v'], '<f4'); t = np.array(g['f'], '<i4')
ply = f"ply\nformat binary_little_endian 1.0\nelement vertex {len(v)}\nproperty float x\nproperty float y\nproperty float z\nelement face {len(t)}\nproperty list uchar int vertex_indices\nend_header\n".encode() + v.tobytes() + b''.join(b'\x03' + r.tobytes() for r in t)
(out / 'mesh.ply').write_bytes(ply)
(out / 'info.json').write_text(json.dumps({'created': 0, 'name': 'Sample room', 'front': False, 'w': H, 'h': W, 'turns': 1, 'fps': FPS, 'frames': len(pics), 'audio': False}))
print({p.name: p.stat().st_size for p in out.iterdir()})

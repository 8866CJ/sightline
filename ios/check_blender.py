# Opens an exported scene in Blender itself and checks that its camera sees every point where Sightline says it should.
import json, sys, pathlib, bpy
from bpy_extras.object_utils import world_to_camera_view
d = next(pathlib.Path(sys.argv[1]).rglob('scene.usda')).parent
track = json.loads((d / 'tracking.json').read_text())
W, H = track['width'], track['height']
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.wm.usd_import(filepath=str(d / 'scene.usda'))
s = bpy.context.scene
s.render.resolution_x, s.render.resolution_y = W, H
cam = next(o for o in bpy.data.objects if o.type == 'CAMERA'); mesh = next(o for o in bpy.data.objects if o.type == 'MESH')
worst = n = 0
for f in track['frames'][::7]:
    s.frame_set(f['frame']); m = f['camera_to_world']
    for i in range(0, len(mesh.data.vertices), 997):
        p = mesh.data.vertices[i].co; q = [p[a] - m[a][3] for a in range(3)]                        # scene file coordinates: metres, y up
        x, y, z = (sum(m[r][c] * q[r] for r in range(3)) for c in range(3))
        if z > -0.1: continue
        u, w = f['cx'] + f['fx'] * x / -z, f['cy'] - f['fy'] * y / -z
        b = world_to_camera_view(s, cam, mesh.matrix_world @ p)
        worst = max(worst, abs(b.x * W - u), abs((1 - b.y) * H - w)) if 0 < u < W and 0 < w < H else worst; n += 1
print(f'Blender {bpy.app.version_string}: {n} points, worst error {worst:.3f} px of {W}x{H}; objects', [(o.name, o.type) for o in bpy.data.objects], 'frames', s.frame_start, s.frame_end)
assert n > 100 and worst < 0.5

"""The sample scan and the app icon, ray traced in Blender (run by .github/workflows/sample.yml, never by the app).
Models and materials: Poly Haven, CC0. The room, light, camera walk and icon are Sightline's own.
  python room.py still <out> | frames <out> <first> <last> | mesh <out> | icon <out>"""
import bpy, json, math, os, pathlib, sys, urllib.request
from mathutils import Matrix, Vector, noise

MODE, OUT = sys.argv[1], pathlib.Path(sys.argv[2]); OUT.mkdir(parents=True, exist_ok=True)
CACHE = pathlib.Path('cache'); W, H, F, N, FPS = 1080, 1440, 1080.0, 120, 30     # an iPhone's main camera, held upright

def get(url, to):
    if not to.exists():
        to.parent.mkdir(parents=True, exist_ok=True)
        to.write_bytes(urllib.request.urlopen(urllib.request.Request(url, headers={'User-Agent': 'sightline-sample-render/1.0'}), timeout=120).read())
    return to
def files(a): return json.loads(get(f'https://api.polyhaven.com/files/{a}', CACHE / a / 'files.json').read_text())

bpy.ops.wm.read_factory_settings(use_empty=True)
S = bpy.context.scene; S.render.engine = 'CYCLES'; C = S.cycles
C.device = 'CPU'; C.use_denoising = True; C.denoiser = 'OPENIMAGEDENOISE'; C.use_adaptive_sampling = True; C.adaptive_threshold = 0.02
C.max_bounces = 8; C.diffuse_bounces = 5; C.caustics_reflective = C.caustics_refractive = False; C.sample_clamp_indirect = 6
S.view_settings.view_transform = 'AgX'; S.view_settings.look = 'AgX - Medium High Contrast'

def material(name, color=None, rough=0.6, metal=0.0, tex=None, scale=1.0, tint=None, bump=0.6):
    m = bpy.data.materials.new(name); m.use_nodes = True; n, l = m.node_tree.nodes, m.node_tree.links; b = n['Principled BSDF']
    b.inputs['Roughness'].default_value = rough; b.inputs['Metallic'].default_value = metal
    if color: b.inputs['Base Color'].default_value = (*color, 1)
    if tex:
        f = files(tex); co = n.new('ShaderNodeTexCoord'); mp = n.new('ShaderNodeMapping'); mp.inputs['Scale'].default_value = (scale,) * 3; l.new(co.outputs['Object'], mp.inputs[0])
        def img(key, data):
            i = n.new('ShaderNodeTexImage'); i.image = bpy.data.images.load(str(get(f[key]['2k']['jpg']['url'], CACHE / tex / f'{key}.jpg').resolve())); i.projection = 'BOX'; i.projection_blend = 0.2
            if data: i.image.colorspace_settings.name = 'Non-Color'
            l.new(mp.outputs[0], i.inputs[0]); return i
        src = None if color else img('Diffuse', False).outputs[0]      # a plain colour keeps only the texture's relief
        if tint and src:
            x = n.new('ShaderNodeMix'); x.data_type = 'RGBA'; x.blend_type = tint[3] if len(tint) > 3 else 'MULTIPLY'; x.inputs['Factor'].default_value = 1; l.new(src, x.inputs['A']); x.inputs['B'].default_value = (*tint[:3], 1); src = x.outputs['Result']
        if src: l.new(src, b.inputs['Base Color'])
        if 'Rough' in f: l.new(img('Rough', True).outputs[0], b.inputs['Roughness'])
        if 'nor_gl' in f: q = n.new('ShaderNodeNormalMap'); q.inputs['Strength'].default_value = bump; l.new(img('nor_gl', True).outputs[0], q.inputs['Color']); l.new(q.outputs[0], b.inputs['Normal'])
    return m
def box(name, lo, hi, mat, bevel=0.0):
    bpy.ops.mesh.primitive_cube_add(size=1); o = bpy.context.object; o.name = name
    o.scale = [b - a for a, b in zip(lo, hi)]; o.location = [(a + b) / 2 for a, b in zip(lo, hi)]
    bpy.ops.object.transform_apply(location=True, scale=True, rotation=False); o.data.materials.append(mat)
    if bevel: m = o.modifiers.new('b', 'BEVEL'); m.width = bevel; m.segments = 3
    return o
def model(a, at, turn=0.0, size=1.0, face=None):
    f = files(a)['gltf']['2k']['gltf']; d = CACHE / a; g = get(f['url'], d / os.path.basename(f['url']))
    for p, x in f['include'].items(): get(x['url'], d / p)
    before = set(bpy.data.objects); bpy.ops.import_scene.gltf(filepath=str(g.resolve())); new = [o for o in bpy.data.objects if o not in before]
    bpy.context.view_layer.update()
    pts = [o.matrix_world @ Vector(c) for o in new if o.type == 'MESH' for c in o.bound_box]
    lo = Vector([min(p[i] for p in pts) for i in range(3)]); hi = Vector([max(p[i] for p in pts) for i in range(3)]); foot = Vector(((lo.x + hi.x) / 2, (lo.y + hi.y) / 2, lo.z))
    move = Matrix.Translation(at) @ Matrix.Rotation(math.radians(turn), 4, 'Z') @ Matrix.Scale(size, 4) @ Matrix.Translation(-foot)
    for o in new:
        if o.parent is None: o.matrix_world = move @ o.matrix_world
    bpy.context.view_layer.update(); print(a, 'size', [round(v, 2) for v in (hi - lo) * size]); return (hi - lo) * size

def room():
    plaster = material('plaster', (0.70, 0.62, 0.51), tex='white_plaster_02', scale=0.45, bump=0.35); wood = material('floor', tex='herringbone_parquet', scale=0.5, tint=(0.92, 0.80, 0.68)); trim = material('trim', (0.74, 0.72, 0.67), 0.45)
    rug = material('rug', tex='hessian_230', scale=3.0, tint=(1.0, 0.93, 0.80), bump=1.0); fringe = material('rug edge', (0.10, 0.13, 0.12), tex='hessian_230', scale=4.5, bump=1.6)
    x0, x1, y0, y1, h = -2.3, 2.5, -2.7, 2.1, 2.7
    box('floor', (x0, y0, -0.1), (x1, y1, 0), wood); box('ceiling', (x0, y0, h), (x1, y1, h + 0.1), trim)
    box('back', (x0, y1, 0), (x1, y1 + 0.15, h), plaster); box('right', (x1, y0, 0), (x1 + 0.15, y1, h), plaster); box('front', (x0, y0 - 0.15, 0), (x1, y0, h), plaster)
    # Left wall with a tall window: the sun through its bars is the room's only strong light.
    a, b, s, t = -0.9, 1.35, 0.35, 2.35
    for lo, hi in [((y0, 0), (a, h)), ((b, 0), (y1, h)), ((a, 0), (b, s)), ((a, t), (b, h))]: box('left', (x0 - 0.22, lo[0], lo[1]), (x0, hi[0], hi[1]), plaster)
    for y in (a, (a * 2 + b) / 3, (a + b * 2) / 3, b): box('bar', (x0 - 0.13, y - 0.025, s), (x0 - 0.07, y + 0.025, t), trim, 0.006)
    for z in (s, s + 0.72, s + 1.38, t): box('bar', (x0 - 0.13, a, z - 0.025), (x0 - 0.07, b, z + 0.025), trim, 0.006)
    box('sill', (x0 - 0.05, a - 0.06, s - 0.04), (x0 + 0.13, b + 0.06, s), trim, 0.008)
    box('skirt', (x0, y1 - 0.018, 0), (x1, y1, 0.13), trim, 0.006); box('skirt', (x1 - 0.018, y0, 0), (x1, y1, 0.13), trim, 0.006); box('skirt', (x0, y0, 0), (x0 + 0.018, y1, 0.13), trim, 0.006)
    r = box('rug', (-0.75, -0.55, 0), (1.75, 1.25, 0.014), rug, 0.006); box('rug edge', (-0.80, -0.60, 0), (1.80, 1.30, 0.010), fringe, 0.004)
    model('mid_century_lounge_chair', (0.95, 0.98, 0.014), -28); t1 = model('side_table_01', (0.02, 1.42, 0), 4)
    model('potted_plant_01', (1.98, 1.55, 0), 40, 1.12)
    model('ceramic_vase_01', (-0.13, 1.47, t1.z), 20, 0.85); model('Camera_01', (0.14, 1.36, t1.z), 28, 1.0)
    fr = model('hanging_picture_frame_02', (0.28, y1 - 0.02, 1.38), 0, 1.15)
    # The first screen's photograph hangs in the frame.
    pm = bpy.data.materials.new('print'); pm.use_nodes = True; n = pm.node_tree.nodes; i = n.new('ShaderNodeTexImage'); i.image = bpy.data.images.load(str(pathlib.Path('assets/photos/welcome.jpg').resolve())); pm.node_tree.links.new(i.outputs[0], n['Principled BSDF'].inputs['Base Color']); n['Principled BSDF'].inputs['Roughness'].default_value = 0.5
    pw, ph, z = fr.x * 0.80, fr.z * 0.72, 1.38 + fr.z / 2; me = bpy.data.meshes.new('print'); me.from_pydata([(0.28 + a * pw / 2, y1 - 0.02 - fr.y * 0.52, z + b * ph / 2) for a, b in ((-1, -1), (1, -1), (1, 1), (-1, 1))], [], [(0, 1, 2, 3)]); uv = me.uv_layers.new(); v = 0.5 * ph / pw / 1.4
    for k, c in enumerate(((0, 0.47 - v), (1, 0.47 - v), (1, 0.47 + v), (0, 0.47 + v))): uv.data[k].uv = c
    me.materials.append(pm); S.collection.objects.link(bpy.data.objects.new('print', me))
    model('Ottoman_01', (-1.32, 1.42, 0), 12, 0.82)
    sun = bpy.data.objects.new('sun', bpy.data.lights.new('sun', 'SUN')); S.collection.objects.link(sun); sun.data.energy = 7.5; sun.data.angle = math.radians(0.9); sun.data.color = (1.0, 0.86, 0.68)
    sun.rotation_euler = Vector((0.80, 0.33, -0.50)).to_track_quat('-Z', 'Y').to_euler()
    sky = bpy.data.objects.new('sky', bpy.data.lights.new('sky', 'AREA')); S.collection.objects.link(sky); sky.data.shape = 'RECTANGLE'; sky.data.size = b - a; sky.data.size_y = t - s; sky.data.energy = 95; sky.data.color = (0.78, 0.88, 1.0)
    sky.location = (x0 - 0.3, (a + b) / 2, (s + t) / 2); sky.rotation_euler = Vector((1, 0, 0)).to_track_quat('-Z', 'Z').to_euler(); sky.visible_camera = False
    w = bpy.data.worlds.new('w'); S.world = w; w.use_nodes = True; w.node_tree.nodes['Background'].inputs[0].default_value = (0.80, 0.90, 1.0, 1); w.node_tree.nodes['Background'].inputs[1].default_value = 2.2
    S.view_settings.exposure = 0.6

def walk(n):
    """Somebody strolling round the chair: a slow arc, a step's bob, and a hand that is never quite still."""
    k = n / (N - 1); e = k * k * (3 - 2 * k); j = lambda s, f: noise.noise(Vector((n * f, s, 0.37)))
    p = Vector((-1.25 + 2.35 * e, -2.05 + 0.55 * math.sin(e * math.pi), 1.48 - 0.16 * e)) + Vector((j(1, .035) * .05, j(2, .035) * .04, j(3, .05) * .035 + 0.012 * math.sin(n * 0.36)))
    look = Vector((0.42 + 0.22 * e, 1.15, 0.80 - 0.05 * e)) + Vector((j(4, .04) * .10, 0, j(5, .04) * .08)); q = (look - p).to_track_quat('-Z', 'Y')
    return Matrix.Translation(p) @ q.to_matrix().to_4x4() @ Matrix.Rotation(j(6, .03) * 0.03, 4, 'Z')
def camera():
    c = bpy.data.objects.new('cam', bpy.data.cameras.new('cam')); S.collection.objects.link(c); S.camera = c
    c.data.sensor_fit = 'HORIZONTAL'; c.data.sensor_width = 36; c.data.lens = F * 36 / W; c.data.clip_start = 0.05; return c

if MODE in ('still', 'frames', 'mesh'):
    room(); cam = camera(); S.render.resolution_x, S.render.resolution_y = W, H; S.render.use_persistent_data = True
if MODE == 'still':
    S.render.resolution_percentage = 60; C.samples = 96
    for n in (0, 60, 119): cam.matrix_world = walk(n); S.render.filepath = str((OUT / f'still-{n:03}.png').resolve()); bpy.ops.render.render(write_still=True)
if MODE == 'frames':
    C.samples = 144; S.view_layers[0].use_pass_z = True; S.use_nodes = True; T = S.node_tree; T.nodes.clear()
    rl = T.nodes.new('CompositorNodeRLayers'); co = T.nodes.new('CompositorNodeComposite'); T.links.new(rl.outputs['Image'], co.inputs[0])
    fo = T.nodes.new('CompositorNodeOutputFile'); fo.base_path = str(OUT.resolve()); fo.format.file_format = 'OPEN_EXR'; fo.format.color_depth = '32'; fo.file_slots[0].path = 'z-'; T.links.new(rl.outputs['Depth'], fo.inputs[0])
    for n in range(int(sys.argv[3]), min(N, int(sys.argv[4]))): S.frame_set(n); cam.matrix_world = walk(n); S.render.filepath = str((OUT / f'c-{n:04}.png').resolve()); bpy.ops.render.render(write_still=True)
if MODE == 'mesh':
    # Like ARKit's own mesh: one skin over everything, a few centimetres coarse.
    ms = [o for o in bpy.data.objects if o.type == 'MESH' and o.name.split('.')[0] not in ('ceiling', 'front', 'bar', 'sill')]
    bpy.ops.object.select_all(action='DESELECT'); [o.select_set(True) for o in ms]; bpy.context.view_layer.objects.active = ms[0]; bpy.ops.object.convert(target='MESH'); bpy.ops.object.join(); o = bpy.context.object
    m = o.modifiers.new('r', 'REMESH'); m.mode = 'VOXEL'; m.voxel_size = 0.024; m.adaptivity = 0.0; bpy.ops.object.modifier_apply(modifier='r')
    d = o.modifiers.new('d', 'DECIMATE'); d.ratio = 0.35; bpy.ops.object.modifier_apply(modifier='d'); o.data.calc_loop_triangles(); M = o.matrix_world
    V = [M @ v.co for v in o.data.vertices]; T = [t.vertices[:] for t in o.data.loop_triangles]
    inside = lambda i: -2.32 < V[i].x < 2.52 and -2.72 < V[i].y < 2.12 and -0.02 < V[i].z < 2.6
    T = [t for t in T if all(inside(i) for i in t)]
    json.dump({'v': [[round(p.x, 4), round(p.z, 4), round(-p.y, 4)] for p in V], 'f': T}, open(OUT / 'mesh.json', 'w'))
    flip = Matrix(((1, 0, 0, 0), (0, 0, 1, 0), (0, -1, 0, 0), (0, 0, 0, 1)))        # Blender's z-up to the phone's y-up
    json.dump([[list(r) for r in flip @ walk(n)] for n in range(N)], open(OUT / 'path.json', 'w')); print('mesh', len(V), len(T))
if MODE == 'icon':
    # A line of viewfinder frames running straight to one point of light: a sightline.
    S.render.resolution_x = S.render.resolution_y = 1024; C.samples = 256; S.view_settings.exposure = 0; S.view_settings.view_transform = 'Khronos PBR Neutral'; S.view_settings.look = 'None'
    def frame(z, half, arm, r, mat):
        for sx in (-1, 1):
            for sy in (-1, 1):
                cu = bpy.data.curves.new('c', 'CURVE'); cu.dimensions = '3D'; cu.bevel_depth = r; cu.bevel_resolution = 10; cu.use_fill_caps = True; sp = cu.splines.new('POLY'); c = half * 0.30; pts = []
                pts.append((sx * (half - arm), sy * half, z)); pts += [(sx * (half - c + c * math.cos(a)), sy * (half - c + c * math.sin(a)), z) for a in [math.pi / 2 * (1 - i / 24) for i in range(25)]]; pts.append((sx * half, sy * (half - arm), z))
                sp.points.add(len(pts) - 1); [setattr(p, 'co', (*q, 1)) for p, q in zip(sp.points, pts)]
                o = bpy.data.objects.new('c', cu); S.collection.objects.link(o); cu.materials.append(mat)
                for e in (pts[0], pts[-1]):
                    bpy.ops.mesh.primitive_uv_sphere_add(radius=r, segments=48, ring_count=24, location=e); bpy.ops.object.shade_smooth(); bpy.context.object.data.materials.append(mat)
    for i, (z, r) in enumerate([(0, 0.088), (-2.5, 0.088), (-6.6, 0.088)]):
        k = i / 2; m = material(f'f{i}', (1.0, 0.60 - 0.18 * k, 0.17 - 0.09 * k), 0.26, 0.55); b = m.node_tree.nodes['Principled BSDF']; b.inputs['Coat Weight'].default_value = 0.7
        b.inputs['Emission Color'].default_value = (1.0, 0.52, 0.13, 1); b.inputs['Emission Strength'].default_value = 0.30 + 0.35 * k; frame(z, 1.0, 0.60, r, m)
    g = material('light', (1, 1, 1)); b = g.node_tree.nodes['Principled BSDF']; b.inputs['Emission Color'].default_value = (1, 0.80, 0.48, 1); b.inputs['Emission Strength'].default_value = 60
    bpy.ops.mesh.primitive_uv_sphere_add(radius=0.26, segments=64, ring_count=32, location=(0, 0, -9.5)); bpy.context.object.data.materials.append(g)
    back = material('back', (0.020, 0.030, 0.028), 0.5); bpy.ops.mesh.primitive_plane_add(size=80, location=(0, 0, -11.5)); bpy.context.object.data.materials.append(back)
    for at, size, power, col in [((-3.0, 4.5, 4.0), 3.0, 620, (1, 0.94, 0.84)), ((4.5, -2.0, 3.5), 2.5, 160, (0.55, 0.80, 1.0))]:
        l = bpy.data.objects.new('l', bpy.data.lights.new('l', 'AREA')); S.collection.objects.link(l); l.data.size = size; l.data.energy = power; l.data.color = col; l.location = at; l.rotation_euler = (Vector((0, 0, -1)) - Vector(at)).to_track_quat('-Z', 'Y').to_euler()
    w = bpy.data.worlds.new('w'); S.world = w; w.use_nodes = True; w.node_tree.nodes['Background'].inputs[0].default_value = (0.012, 0.018, 0.017, 1)
    c = bpy.data.objects.new('cam', bpy.data.cameras.new('cam')); S.collection.objects.link(c); S.camera = c; at, to = Vector((0.20, 0.16, 4.3)), Vector((0.0, 0.0, 0.0)); c.data.lens = 54
    zz = (at - to).normalized(); xx = Vector((0, 1, 0)).cross(zz).normalized(); yy = zz.cross(xx); c.matrix_world = Matrix.Translation(at) @ Matrix((xx, yy, zz)).transposed().to_4x4()
    S.use_nodes = True; T = S.node_tree; T.nodes.clear(); rl = T.nodes.new('CompositorNodeRLayers'); gl = T.nodes.new('CompositorNodeGlare'); gl.glare_type = 'FOG_GLOW'; gl.quality = 'HIGH'; gl.threshold = 1.2; gl.size = 8; co = T.nodes.new('CompositorNodeComposite'); T.links.new(rl.outputs[0], gl.inputs[0]); T.links.new(gl.outputs[0], co.inputs[0])
    S.render.filepath = str((OUT / 'icon.png').resolve()); bpy.ops.render.render(write_still=True)

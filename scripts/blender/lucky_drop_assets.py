"""Lucky Drop UI art (7 Dec 2026): gold + pearl 3D title, tool icons, trophy and rank medals.
Run headless:  blender -b --python scripts/blender/lucky_drop_assets.py
Writes transparent PNGs to lucky-drop/img/ui/ (then converted to WebP).
Gold recipe = the site's Blender gold 00 ball (#ffcf3a metallic), lit by the site's royal blue."""
import bpy, math, os

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.normpath(os.path.join(HERE, '..', '..', 'lucky-drop', 'img', 'ui'))
FONT = 'C:/Users/Bitco/Documents/Skills/Missing-Numbers-Side-Projects/Splash-Video/scripts/blender/fonts/Outfit-800.ttf'
os.makedirs(OUT, exist_ok=True)

bpy.ops.wm.read_factory_settings(use_empty=True)
sc = bpy.context.scene

def lin(h):
    h = h.lstrip('#'); c = [int(h[i:i + 2], 16) / 255 for i in (0, 2, 4)]
    return [(v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4) for v in c] + [1]

def principled(name, color, metal=0.0, rough=0.3, coat=0.0, tint=None):
    m = bpy.data.materials.new(name); m.use_nodes = True
    p = next(n for n in m.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')
    p.inputs['Base Color'].default_value = lin(color)
    p.inputs['Metallic'].default_value = metal
    p.inputs['Roughness'].default_value = rough
    for k in ('Coat Weight', 'Clearcoat'):
        if k in p.inputs: p.inputs[k].default_value = coat; break
    if tint and 'Specular Tint' in p.inputs:
        try: p.inputs['Specular Tint'].default_value = lin(tint)
        except TypeError: pass
    return m

GOLD = principled('Gold', '#ffd75a', 1.0, 0.24, tint='#fff0b8')
GOLD_DEEP = principled('GoldDeep', '#d9a72a', 1.0, 0.34)
PEARL = principled('Pearl', '#ffffff', 0.0, 0.3, coat=0.5)
_pp = next(n for n in PEARL.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')   # gentle glow keeps "Lucky" white under AgX
for k in ('Emission Color', 'Emission'):
    if k in _pp.inputs: _pp.inputs[k].default_value = lin('#ffffff'); break
if 'Emission Strength' in _pp.inputs: _pp.inputs['Emission Strength'].default_value = 0.55
SILVER = principled('Silver', '#dfe4ec', 1.0, 0.26)
BRONZE = principled('Bronze', '#c9824a', 1.0, 0.3)
NAVY = principled('Navy', '#0a2a63', 0.0, 0.45)

# ---------- world + lights: royal blue room so gold reflects the site ----------
w = bpy.data.worlds.new('Royal'); sc.world = w; w.use_nodes = True
bg = next(n for n in w.node_tree.nodes if n.type == 'BACKGROUND')
bg.inputs[1].default_value = 1.0
# studio gradient: warm white above, site blue below -> gold gets a bright top edge and blue-tinted underside
WN, WL = w.node_tree.nodes, w.node_tree.links
tc = WN.new('ShaderNodeTexCoord'); sep = WN.new('ShaderNodeSeparateXYZ'); mr = WN.new('ShaderNodeMapRange')
ramp = WN.new('ShaderNodeValToRGB')
mr.inputs['From Min'].default_value = -1; mr.inputs['From Max'].default_value = 1
cr = ramp.color_ramp
cr.elements[0].position = 0.25; cr.elements[0].color = lin('#1d4a9a')
cr.elements[1].position = 0.95; cr.elements[1].color = lin('#ffffff')
e = cr.elements.new(0.52); e.color = lin('#e8d6b0')
e = cr.elements.new(0.66); e.color = lin('#fff3d6')
WL.new(tc.outputs['Generated'], sep.inputs[0]); WL.new(sep.outputs['Y'], mr.inputs['Value'])
WL.new(mr.outputs['Result'], ramp.inputs['Fac']); WL.new(ramp.outputs['Color'], bg.inputs[0])

def light(name, loc, energy, size, color='#ffffff'):
    d = bpy.data.lights.new(name, 'AREA'); d.energy = energy; d.size = size; d.color = lin(color)[:3]
    o = bpy.data.objects.new(name, d); sc.collection.objects.link(o); o.location = loc
    c = o.constraints.new('TRACK_TO'); c.target = target; c.track_axis = 'TRACK_NEGATIVE_Z'; c.up_axis = 'UP_Y'
    return o

target = bpy.data.objects.new('Target', None); sc.collection.objects.link(target)
light('Key', (-30, 40, 60), 20000, 40, '#fff1d6')
light('Fill', (40, -10, 40), 6000, 50, '#e6eeff')
light('Rim', (0, 60, -10), 22000, 40, '#ffe7a8')

cam_d = bpy.data.cameras.new('Cam'); cam_d.type = 'ORTHO'
cam = bpy.data.objects.new('Cam', cam_d); sc.collection.objects.link(cam); sc.camera = cam

r = sc.render
try: r.engine = 'CYCLES'
except TypeError: pass
sc.cycles.samples = 96; sc.cycles.use_denoising = True
r.film_transparent = True
r.image_settings.file_format = 'PNG'; r.image_settings.color_mode = 'RGBA'
try: sc.view_settings.view_transform = 'AgX'
except TypeError: pass
try: sc.view_settings.look = 'AgX - Punchy'
except TypeError: pass
sc.view_settings.exposure = 0.45

# ---------- builders ----------
def tube(points, closed=False, radius=1.1, mat=GOLD, name='tube'):
    cu = bpy.data.curves.new(name, 'CURVE'); cu.dimensions = '3D'
    cu.bevel_depth = radius; cu.bevel_resolution = 6; cu.use_fill_caps = True
    sp = cu.splines.new('POLY'); sp.points.add(len(points) - 1)
    for p, (x, y) in zip(sp.points, points): p.co = (x, 24 - y, 0, 1)
    sp.use_cyclic_u = closed
    o = bpy.data.objects.new(name, cu); o.data.materials.append(mat); sc.collection.objects.link(o)
    return o

def arc(cx, cy, rr, a0, a1, n=48):
    return [(cx + rr * math.cos(math.radians(a0 + (a1 - a0) * i / n)),
             cy + rr * math.sin(math.radians(a0 + (a1 - a0) * i / n))) for i in range(n + 1)]

def slab(points, depth=1.2, mat=GOLD, name='slab'):
    """filled flat shape, extruded with a soft bevel"""
    cu = bpy.data.curves.new(name, 'CURVE'); cu.dimensions = '2D'; cu.fill_mode = 'BOTH'
    cu.extrude = depth / 2; cu.bevel_depth = 0.35; cu.bevel_resolution = 4
    sp = cu.splines.new('POLY'); sp.points.add(len(points) - 1)
    for p, (x, y) in zip(sp.points, points): p.co = (x, 24 - y, 0, 1)
    sp.use_cyclic_u = True
    o = bpy.data.objects.new(name, cu); o.data.materials.append(mat); sc.collection.objects.link(o)
    return o

def text(body, size, mat, loc=(0, 0, 0), extrude=0.09, bevel=0.03, align='CENTER'):
    cu = bpy.data.curves.new('T', 'FONT'); cu.body = body
    cu.font = bpy.data.fonts.load(FONT, check_existing=True)
    cu.size = size; cu.extrude = extrude; cu.bevel_depth = bevel; cu.bevel_resolution = 4
    cu.align_x = align; cu.align_y = 'CENTER'
    o = bpy.data.objects.new('T', cu); o.data.materials.append(mat); sc.collection.objects.link(o)
    o.location = loc
    return o

def bounds(objs):
    dg = bpy.context.evaluated_depsgraph_get(); xs, ys = [], []
    from mathutils import Vector
    for o in objs:
        e = o.evaluated_get(dg)
        for c in e.bound_box:
            v = e.matrix_world @ Vector(c); xs.append(v.x); ys.append(v.y)
    return min(xs), max(xs), min(ys), max(ys)

def render(objs, fname, height_px, square=False, margin=0.06):
    for o in sc.objects:
        if o.type in ('CURVE', 'FONT', 'MESH'): o.hide_render = o not in objs
    x0, x1, y0, y1 = bounds(objs)
    wdt, hgt = (x1 - x0), (y1 - y0)
    if square: wdt = hgt = max(wdt, hgt)
    wdt *= 1 + margin * 2; hgt *= 1 + margin * 2
    r.resolution_y = height_px; r.resolution_x = max(8, round(height_px * wdt / hgt)); r.resolution_percentage = 100
    cam_d.ortho_scale = max(wdt, hgt)
    cam.location = ((x0 + x1) / 2, (y0 + y1) / 2, 60); cam.rotation_euler = (0, 0, 0)
    target.location = cam.location[0], cam.location[1], 0
    r.filepath = os.path.join(OUT, fname)
    bpy.ops.render.render(write_still=True)
    print('wrote', fname, r.resolution_x, 'x', r.resolution_y)

def clear(objs):
    for o in objs: bpy.data.objects.remove(o, do_unlink=True)

# ---------- 1. title: pearl "Lucky" + gold "Drop" ----------
t1 = text('Lucky', 10, PEARL, (0, 0, 0), extrude=0.5, bevel=0.22, align='RIGHT')
t2 = text('Drop', 10, GOLD, (2.2, 0, 0), extrude=0.5, bevel=0.22, align='LEFT')
for t in (t1, t2): t.rotation_euler = (math.radians(8), 0, 0)
render([t1, t2], 'title.png', 160, margin=0.10)
clear([t1, t2])

# ---------- 2. tool icons (24-unit grid, tubes = 2.2 strokes) ----------
def chev(ax, ay, dx, dy, s=3.2):   # chevron arrowhead at (ax,ay) pointing (dx,dy)
    px, py = -dy, dx
    return [(ax - dx * s + px * s, ay - dy * s + py * s), (ax, ay), (ax - dx * s - px * s, ay - dy * s - py * s)]

icons = {
    'swap': lambda: [tube([(5, 8), (19, 8)]), tube(chev(19, 8, 1, 0)),
                     tube([(19, 16), (5, 16)]), tube(chev(5, 16, -1, 0))],
    'pop': lambda: [tube(arc(12, 12, 4.2, 0, 360), True)] +
                   [tube([(12 + 7 * math.cos(math.radians(a)), 12 + 7 * math.sin(math.radians(a))),
                          (12 + 10 * math.cos(math.radians(a)), 12 + 10 * math.sin(math.radians(a)))]) for a in range(0, 360, 45)],
    'sound': lambda: [slab([(3.5, 9.3), (7.5, 9.3), (12.2, 5.2), (12.2, 18.8), (7.5, 14.7), (3.5, 14.7)]),
                      tube(arc(14.6, 12, 3.6, -50, 50, 20)), tube(arc(14.6, 12, 7.2, -55, 55, 28))],
    'mute': lambda: [slab([(3.5, 9.3), (7.5, 9.3), (12.2, 5.2), (12.2, 18.8), (7.5, 14.7), (3.5, 14.7)]),
                     tube([(15.5, 9), (21, 15)]), tube([(21, 9), (15.5, 15)])],
    'help': lambda: [tube(arc(12, 12, 9.6, 0, 360, 64), True),
                     text('?', 19, GOLD, (12, 24 - 12.4, 0), extrude=0.7, bevel=0.3)],
    'new': lambda: [tube(arc(12, 12, 8, -35, 250, 56)), tube(chev(12 + 8 * math.cos(math.radians(-35)), 12 + 8 * math.sin(math.radians(-35)), 0.45, -0.89, 3.0))],
    'trophy': lambda: trophy(),
}

def trophy():
    cup = slab([(6, 3.5), (18, 3.5), (18, 9), (16.6, 12.6), (14, 14.6), (13, 15.2), (13, 17.5), (11, 17.5), (11, 15.2), (10, 14.6), (7.4, 12.6), (6, 9)], depth=2.2)
    base = slab([(7.5, 18.2), (16.5, 18.2), (17.5, 21), (6.5, 21)], depth=2.2, mat=GOLD_DEEP)
    hl = tube(arc(6, 7.3, 2.9, 90, 270, 24), radius=0.95)
    hr = tube(arc(18, 7.3, 2.9, -90, 90, 24), radius=0.95)
    pts = [(12 + (2.9 if k % 2 == 0 else 1.25) * math.sin(math.radians(k * 36)), 8.4 - (2.9 if k % 2 == 0 else 1.25) * math.cos(math.radians(k * 36))) for k in range(10)]
    star = slab(pts, depth=1.0, mat=PEARL); star.location.z = 1.6
    return [cup, base, hl, hr, star]

for name, build in icons.items():
    objs = build()
    if name == 'help':  # the "?" sits with the icon's y-flip already applied
        pass
    render(objs, f'ic-{name}.png', 96, square=True, margin=0.04)
    clear(objs)

# ---------- 3. rank medals 1-3 (coin + navy number) ----------
for n, mat in ((1, GOLD), (2, SILVER), (3, BRONZE)):
    bpy.ops.mesh.primitive_cylinder_add(vertices=96, radius=10, depth=2.4, location=(12, 12, 0))
    coin = bpy.context.active_object; coin.data.materials.append(mat)
    bv = coin.modifiers.new('b', 'BEVEL'); bv.width = 0.9; bv.segments = 6
    bpy.ops.object.shade_smooth()
    bpy.ops.mesh.primitive_torus_add(major_radius=8.2, minor_radius=0.45, location=(12, 12, 1.25))
    ring = bpy.context.active_object; ring.data.materials.append(mat); bpy.ops.object.shade_smooth()
    num = text(str(n), 11, NAVY, (12, 11.4, 1.2), extrude=0.35, bevel=0.12)
    render([coin, ring, num], f'medal-{n}.png', 96, square=True, margin=0.03)
    clear([coin, ring, num])
print('DONE', OUT)

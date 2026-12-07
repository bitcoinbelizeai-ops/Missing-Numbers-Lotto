"""Lucky Drop merge sparkle (7 Dec 2026): a gold 8-point glint, rendered in Blender for the merge burst.
Run: blender -b --factory-startup --python scripts/blender/lucky_drop_sparkle.py
Writes lucky-drop/img/ui/sparkle-raw.png (the glow + WebP pass is done after, with Pillow)."""
import bpy, math, os

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.normpath(os.path.join(HERE, '..', '..', 'lucky-drop', 'img', 'ui'))
os.makedirs(OUT, exist_ok=True)
bpy.ops.wm.read_factory_settings(use_empty=True)
sc = bpy.context.scene
r = sc.render
r.engine = 'CYCLES'; sc.cycles.samples = 64
r.film_transparent = True
r.resolution_x = r.resolution_y = 256; r.resolution_percentage = 100
try: sc.view_settings.view_transform = 'AgX'
except TypeError: pass

def emit(name, hexcol, strength):
    m = bpy.data.materials.new(name); m.use_nodes = True
    nt = m.node_tree; nt.nodes.clear()
    e = nt.nodes.new('ShaderNodeEmission'); o = nt.nodes.new('ShaderNodeOutputMaterial')
    h = hexcol.lstrip('#'); c = [int(h[i:i + 2], 16) / 255 for i in (0, 2, 4)]
    c = [(v / 12.92) if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4 for v in c]
    e.inputs['Color'].default_value = (*c, 1); e.inputs['Strength'].default_value = strength
    nt.links.new(e.outputs[0], o.inputs[0]); return m

def star(points, outer, inner, rot, z, mat, name):
    """flat star with gently curved (concave) sides, so the points look like light rays, not a cartoon star"""
    verts, n = [(0, 0, z)], points * 2
    steps = 6
    ring = []
    for k in range(points):
        a0 = rot + k * 2 * math.pi / points
        a1 = a0 + math.pi / points
        tip = (outer * math.cos(a0), outer * math.sin(a0))
        mid = (inner * math.cos(a1), inner * math.sin(a1))
        ring.append(tip)
        # concave edge from tip to the valley, bowed toward the centre
        for s in range(1, steps):
            t = s / steps
            x = tip[0] * (1 - t) + mid[0] * t; y = tip[1] * (1 - t) + mid[1] * t
            pull = 1 - 0.35 * math.sin(math.pi * t)
            ring.append((x * pull, y * pull))
        ring.append(mid)
        a2 = a0 + 2 * math.pi / points
        tip2 = (outer * math.cos(a2), outer * math.sin(a2))
        for s in range(1, steps):
            t = s / steps
            x = mid[0] * (1 - t) + tip2[0] * t; y = mid[1] * (1 - t) + tip2[1] * t
            pull = 1 - 0.35 * math.sin(math.pi * t)
            ring.append((x * pull, y * pull))
    verts += [(x, y, z) for x, y in ring]
    faces = [(0, i + 1, (i + 1) % len(ring) + 1) for i in range(len(ring))]
    me = bpy.data.meshes.new(name); me.from_pydata(verts, [], faces); me.update()
    ob = bpy.data.objects.new(name, me); ob.data.materials.append(mat)
    sc.collection.objects.link(ob); return ob

gold = emit('gold', '#ffcf3a', 3.0)
white = emit('white', '#fff7dc', 6.0)
star(4, 1.0, 0.13, math.pi / 2, 0.0, gold, 'rays')          # long up/down/left/right rays
star(4, 0.55, 0.10, math.pi / 4, 0.01, gold, 'diag')        # short diagonal rays
star(4, 0.42, 0.11, math.pi / 2, 0.02, white, 'core')       # white-hot centre
bpy.ops.mesh.primitive_circle_add(vertices=48, radius=0.12, fill_type='TRIFAN', location=(0, 0, 0.03))
bpy.context.active_object.data.materials.append(white)

cd = bpy.data.cameras.new('cam'); cd.type = 'ORTHO'; cd.ortho_scale = 2.2
cam = bpy.data.objects.new('cam', cd); cam.location = (0, 0, 10); sc.collection.objects.link(cam); sc.camera = cam
r.filepath = os.path.join(OUT, 'sparkle-raw.png')
bpy.ops.render.render(write_still=True)
print('DONE', r.filepath)

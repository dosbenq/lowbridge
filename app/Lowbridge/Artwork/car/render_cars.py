"""The car markers (NAV-26): a generic sedan and SUV, modelled here from scratch and rendered with Blender. No third-party model or
texture and no maker's badge, so the pictures are the project's own.

  Blender --background --factory-startup --python render_cars.py -- OUT_DIR [--size PX (default: the size the app uses)] [--samples N] [--only sedan,suv] [--views chase,top] [--colors Blue,Red]

Views: `chase` is seen from behind at the guidance camera's tilt (55 to 60 degrees of pitch); `top` is straight down, for the flat map.
Axes: x right, y forward, z up, metres.
"""
import bpy, math, sys
from mathutils import Vector

argv = sys.argv[sys.argv.index("--") + 1:]
OUT = argv[0]
def opt(name, default):
    return argv[argv.index(name) + 1] if name in argv else default
SIZE, SAMPLES = int(opt("--size", "0")), int(opt("--samples", "64"))
ONLY, VIEWS = opt("--only", "sedan,suv").split(","), opt("--views", "chase,top").split(",")
COLORS = {"Blue": 0x2F6BFF, "Red": 0xE5383B, "Green": 0x1FA055, "Orange": 0xF08A24, "Purple": 0x7C4DFF, "Black": 0x1B1F27, "White": 0xF4F6FA}
WANT = opt("--colors", ",".join(COLORS)).split(",")

def lin(h):
    c = [(h >> s & 255) / 255 for s in (16, 8, 0)]
    return tuple(x / 12.92 if x <= 0.04045 else ((x + 0.055) / 1.055) ** 2.4 for x in c) + (1,)

def mat(name, color, rough=0.4, metal=0.0, coat=0.0, emit=0.0):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    b = next(n for n in m.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
    b.inputs["Base Color"].default_value = color
    b.inputs["Roughness"].default_value = rough
    b.inputs["Metallic"].default_value = metal
    b.inputs["Coat Weight"].default_value = coat
    b.inputs["Coat Roughness"].default_value = 0.05
    if emit:
        b.inputs["Emission Color"].default_value = color
        b.inputs["Emission Strength"].default_value = emit
    return m

def layered(name, base, layers):
    """`base` with other materials painted over it where a signed distance stored on the vertices (attribute `d<i>`) is above zero. The
    distance is interpolated across each face, so the edges are smooth however coarse the mesh is."""
    m = bpy.data.materials.new(name); m.use_nodes = True
    t = m.node_tree; t.nodes.clear()
    def shader(src):
        b = t.nodes.new("ShaderNodeBsdfPrincipled"); a = next(n for n in src.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
        for i in a.inputs:
            if i.name in b.inputs and hasattr(i, "default_value"): b.inputs[i.name].default_value = i.default_value
        return b
    first = shader(base); first.name = "base"; out = first.outputs[0]
    for i, l in enumerate(layers):
        at = t.nodes.new("ShaderNodeAttribute"); at.attribute_name = f"d{i}"
        gt = t.nodes.new("ShaderNodeMath"); gt.operation = "GREATER_THAN"; gt.inputs[1].default_value = 0
        t.links.new(at.outputs["Fac"], gt.inputs[0])
        mx = t.nodes.new("ShaderNodeMixShader"); t.links.new(gt.outputs[0], mx.inputs[0]); t.links.new(out, mx.inputs[1]); t.links.new(shader(l).outputs[0], mx.inputs[2])
        out = mx.outputs[0]
    o = t.nodes.new("ShaderNodeOutputMaterial"); t.links.new(out, o.inputs[0])
    return m

def distances(o, fns):
    for i, fn in enumerate(fns):
        a = o.data.attributes.new(f"d{i}", "FLOAT", "POINT")
        for v in o.data.vertices: a.data[v.index].value = fn(*v.co)

def box(v, lo, hi): return min(v - lo, hi - v)

def mesh(name, verts, faces, mats, levels=0, smooth=True):
    me = bpy.data.meshes.new(name)
    me.from_pydata(verts, [], faces)
    me.validate(); me.update()
    o = bpy.data.objects.new(name, me)
    bpy.context.collection.objects.link(o)
    for m in mats: me.materials.append(m)
    bpy.context.view_layer.objects.active = o
    for x in bpy.context.selected_objects: x.select_set(False)
    o.select_set(True)
    bpy.ops.object.mode_set(mode="EDIT"); bpy.ops.mesh.select_all(action="SELECT"); bpy.ops.mesh.normals_make_consistent(inside=False); bpy.ops.object.mode_set(mode="OBJECT")
    if levels:
        s = o.modifiers.new("s", "SUBSURF"); s.levels = s.render_levels = levels
        bpy.ops.object.modifier_apply(modifier="s")
    for p in me.polygons: p.use_smooth = smooth
    return o

def loft(name, sections, mats, levels):
    """Closed rings of the same length, joined in order and capped."""
    n = len(sections[0]); v = [p for s in sections for p in s]; f = []
    for i in range(len(sections) - 1):
        for j in range(n):
            f.append((i * n + j, i * n + (j + 1) % n, (i + 1) * n + (j + 1) % n, (i + 1) * n + j))
    f.append(tuple(range(n))); f.append(tuple((len(sections) - 1) * n + j for j in range(n)))
    return mesh(name, v, f, mats, levels)

def ring(y, half):
    """A symmetric cross-section from its right half, listed from the top centre down to the bottom centre."""
    r = [(x, y, z) for x, z in half]
    return r + [(-x, y, z) for x, z in reversed(half) if x > 1e-6]

def tube(name, pts, r, m):
    c = bpy.data.curves.new(name, "CURVE"); c.dimensions = "3D"; c.bevel_depth = r; c.bevel_resolution = 4; c.use_fill_caps = True
    s = c.splines.new("POLY"); s.points.add(len(pts) - 1)
    for p, q in zip(s.points, pts): p.co = (*q, 1)
    o = bpy.data.objects.new(name, c); bpy.context.collection.objects.link(o); c.materials.append(m)
    return o

def cylinder(name, x, y, z, r, w, m, bevel=0.0, verts=64):
    bpy.ops.mesh.primitive_cylinder_add(vertices=verts, radius=r, depth=w, location=(x, y, z), rotation=(0, math.pi / 2, 0))
    o = bpy.context.object; o.name = name; o.data.materials.append(m)
    if bevel:
        b = o.modifiers.new("b", "BEVEL"); b.width = bevel; b.segments = 4; b.limit_method = "ANGLE"
    for p in o.data.polygons: p.use_smooth = len(p.vertices) == 4
    return o

SPEC = {
    # y, half width, height of the bonnet / belt / boot
    "sedan": dict(
        body=[(2.34, .60, .60), (2.27, .78, .68), (1.95, .87, .78), (1.35, .915, .87), (.85, .925, .93), (0, .93, .95), (-1.1, .93, .98), (-1.6, .92, 1.01), (-2.1, .89, 1.02), (-2.30, .82, .99), (-2.36, .68, .88)],
        glass=dict(front=1.05, roof_f=.22, roof_r=-.92, rear=-1.78, base_f=.90, base_r=.98, top=1.44, wb=.80, wt=.585),
        wheel=.335, axles=(1.42, -1.38), low=.24, rails=False),
    "suv": dict(
        body=[(2.32, .64, .74), (2.25, .82, .86), (1.95, .90, .97), (1.40, .945, 1.04), (.95, .955, 1.08), (0, .96, 1.10), (-1.1, .96, 1.11), (-1.7, .95, 1.12), (-2.1, .93, 1.12), (-2.28, .88, 1.10), (-2.34, .78, .98)],
        glass=dict(front=1.12, roof_f=.42, roof_r=-1.82, rear=-2.22, base_f=1.05, base_r=1.10, top=1.74, wb=.84, wt=.665),
        wheel=.385, axles=(1.45, -1.40), low=.33, rails=True),
}

def build(kind, paint):
    s = SPEC[kind]; g = s["glass"]
    tyre = mat("tyre", (.012, .012, .014, 1), .75)
    rim = mat("rim", (.62, .64, .68, 1), .25, 1.0)
    trim = mat("trim", (.015, .016, .02, 1), .55)
    glass = mat("glass", (.010, .016, .028, 1), .06, 0, 1.0)
    red = mat("tail", (.75, .004, .008, 1), .25, 0, 1.0, .9)
    white = mat("head", (.95, .96, 1, 1), .15, 0, 1.0, .6)
    plate = mat("plate", (.55, .56, .58, 1), .5)

    low = s["low"]
    rings = []
    for y, w, t in s["body"]:
        mid = low + (t - low) * .60
        rings.append(ring(y, [(0, t + .015), (w * .52, t + .010), (w * .86, t - .035), (w * .985, t - .13), (w, mid), (w * .985, low + .14), (w * .90, low), (0, low)]))
    back, front = s["body"][-1][0], s["body"][0][0]
    tb, tf = s["body"][-2][2], s["body"][1][2]
    body = loft("body", rings, [layered("bodypaint", paint, [trim, red, white, plate, trim])], 5)
    suv = kind == "suv"
    rear_lamp = lambda x, y, z: min(back + .24 - y, box(z, tb - .40, tb - .07) if suv else box(z, tb - .24, tb - .10), abs(x) - (.62 if suv else .40))
    head_lamp = lambda x, y, z: min(y - front + .30, box(z, tf - .20, tf - .06), abs(x) - .42)
    grille = lambda x, y, z: min(y - front + .16, box(z, low + .08, tf - .24), .46 - abs(x))
    fns = [lambda x, y, z: low + (.13 if suv else .08) - z, rear_lamp, head_lamp,
           lambda x, y, z: min(back + .16 - y, box(z, low + .19, low + .33), .27 - abs(x)), grille]
    for y in s["axles"]:  # wheel arches
        cut = cylinder("cut", 0, y, s["wheel"], s["wheel"] + .055, 3, trim)
        b = body.modifiers.new("arch", "BOOLEAN"); b.operation = "DIFFERENCE"; b.object = cut; b.solver = "EXACT"
        bpy.context.view_layer.objects.active = body
        bpy.ops.object.modifier_apply(modifier="arch")
        bpy.data.objects.remove(cut)
        cylinder("axle", 0, y, s["wheel"] + .05, s["wheel"] + .04, s["body"][5][1] * 1.44, trim)
        for sx in (-1, 1):
            x = sx * (s["body"][5][1] - .115)
            cylinder("tyre", x, y, s["wheel"], s["wheel"], .235, tyre, .04)
            cylinder("rim", x + sx * .014, y, s["wheel"], s["wheel"] * .66, .235, rim, .02)
            cylinder("hub", x + sx * .02, y, s["wheel"], s["wheel"] * .16, .24, trim)
            for k in range(5):
                a = k * math.tau / 5 + .3
                bpy.ops.mesh.primitive_cube_add(size=1, location=(x + sx * .116, y + math.cos(a) * s["wheel"] * .38, s["wheel"] + math.sin(a) * s["wheel"] * .38))
                o = bpy.context.object; o.scale = (.03, s["wheel"] * .34, .035); o.rotation_euler = (a, 0, 0); o.data.materials.append(trim)

    distances(body, fns)

    # the cabin: dark glass, with the roof and the pillars in the body colour
    def cabin(grow):
        def rg(y, z, w, zb, wb): return ring(y, [(0, z + grow), (w * .7, z + grow - .006), (w + grow, z - .035 + grow), ((w + wb) / 2 + grow, (z + zb) / 2), (wb + grow, zb), (0, zb)])
        z0, z1, t = g["base_f"] - .06, g["base_r"] - .06, g["top"]
        def lerp(a, b, k): return a + (b - a) * k
        out = []
        for k in (0, .5): out.append(rg(lerp(g["front"], g["roof_f"], k), lerp(z0 + .06, t - .03, k), lerp(g["wb"] * .90, g["wt"], k), z0, g["wb"] * .96))
        out += [rg(g["roof_f"], t - .03, g["wt"], z0, g["wb"]), rg((g["roof_f"] + g["roof_r"]) / 2, t, g["wt"] + .01, z0, g["wb"] + .015), rg(g["roof_r"], t - .035, g["wt"] - .01, z1, g["wb"])]
        for k in (.5, 1): out.append(rg(lerp(g["roof_r"], g["rear"], k), lerp(t - .035, z1 + .06, k), lerp(g["wt"], g["wb"] * .86, k), z1, g["wb"] * .93))
        return out
    cab = loft("cabin", cabin(0), [layered("cabinpaint", glass, [paint])], 5)
    mid = (g["roof_f"] + g["roof_r"]) / 2 - .02
    def half(z): return g["wt"] + (g["wb"] - g["wt"]) * max(0, min(1, (g["top"] - z) / (g["top"] - g["base_f"])))
    def painted(x, y, z):
        ax = abs(x); t = g["top"]
        roof = min(z - t + .10, box(y, g["roof_r"] - .06, g["roof_f"] + .10))
        front_pillar = min(y - g["roof_f"], ax - half(z) + .085)
        rear_pillar = min(g["roof_r"] - y + .02, ax - half(z) + (.10 if suv else .13))
        post = .035 - abs(y - mid)
        side = ax - half(z) + .16
        d = max(roof, front_pillar, rear_pillar, min(post, side))
        return max(d, min(.05 - abs(y - g["roof_r"] - .45), side)) if suv else d
    distances(cab, [painted])

    for sx in (-1, 1):  # mirrors
        bpy.ops.mesh.primitive_uv_sphere_add(radius=1, location=(sx * (g["wb"] + .185), g["front"] - .34, g["base_f"] + .09))
        o = bpy.context.object; o.scale = (.125, .065, .075); o.data.materials.append(paint); bpy.ops.object.shade_smooth()
        if s["rails"]:
            x = sx * (g["wt"] - .03); z = g["top"] + .045
            tube("rail", [(x, g["roof_f"] - .15, z - .07), (x, g["roof_f"] - .28, z), (x, g["roof_r"] + .3, z), (x, g["roof_r"] + .15, z - .07)], .021, rim)

def scene():
    sc = bpy.context.scene
    sc.render.engine = "CYCLES"
    try:
        pr = bpy.context.preferences.addons["cycles"].preferences; pr.compute_device_type = "METAL"; pr.get_devices()
        for d in pr.devices: d.use = True
        sc.cycles.device = "GPU"
    except Exception as e: print("CPU:", e)
    sc.cycles.samples = SAMPLES; sc.cycles.use_denoising = True
    sc.render.film_transparent = True
    sc.render.use_persistent_data = True
    sc.render.image_settings.file_format = "PNG"; sc.render.image_settings.color_mode = "RGBA"
    sc.view_settings.view_transform = "Standard"
    w = bpy.data.worlds.new("w"); sc.world = w; w.use_nodes = True
    bg = next(n for n in w.node_tree.nodes if n.type == "BACKGROUND"); bg.inputs[0].default_value = (.80, .88, 1, 1); bg.inputs[1].default_value = .42
    def area(loc, size, power, target=(0, 0, .6)):
        l = bpy.data.lights.new("a", "AREA"); l.energy = power; l.size = size
        o = bpy.data.objects.new("a", l); bpy.context.collection.objects.link(o); o.location = loc
        o.rotation_euler = (Vector(target) - Vector(loc)).to_track_quat("-Z", "Y").to_euler()
    area((-2.2, 1.0, 9), 5, 620); area((5, -7, 6), 3, 130); area((-1, 7, 7), 4, 160)
    bpy.ops.mesh.primitive_plane_add(size=40); bpy.context.object.is_shadow_catcher = True; bpy.context.object.name = "ground"

def camera(view):
    c = bpy.data.cameras.new(view); o = bpy.data.objects.new(view, c); bpy.context.collection.objects.link(o)
    target = Vector((0, 0, .45)); pitch = math.radians(57 if view == "chase" else 0); dist = 26
    o.location = target + Vector((0, -math.sin(pitch) * dist, math.cos(pitch) * dist))
    o.rotation_euler = (pitch, 0, 0)
    c.sensor_width = 36; c.lens = 36 * dist / 5.9
    bpy.context.scene.camera = o

for kind in ONLY:
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene()
    paint = mat("paint", (.5, 0, .25, 1), .32, .25, 1.0)
    build(kind, paint)
    marker = tuple(next(n for n in paint.node_tree.nodes if n.type == "BSDF_PRINCIPLED").inputs["Base Color"].default_value)
    coats = [n.inputs["Base Color"] for m in bpy.data.materials for n in m.node_tree.nodes if n.type == "BSDF_PRINCIPLED" and tuple(n.inputs["Base Color"].default_value) == marker]
    for v in VIEWS:
        camera(v)
        sc = bpy.context.scene
        sc.render.resolution_x = sc.render.resolution_y = SIZE or {"chase": 420, "top": 240}[v]
        ground = bpy.data.objects["ground"]
        ground.hide_render = True; sc.cycles.samples = 16  # the car alone, for the light rim round it (pack_cars.py)
        sc.render.filepath = f"{OUT}/{kind}-{v}-mask.png"
        bpy.ops.render.render(write_still=True)
        ground.hide_render = False; sc.cycles.samples = SAMPLES
        for name in WANT:
            for c in coats: c.default_value = lin(COLORS[name])
            bpy.context.scene.render.filepath = f"{OUT}/{kind}-{v}-{name}.png"
            bpy.ops.render.render(write_still=True)

"""The markers on the map (NAV-26), rendered with Blender: an arrow, a generic sedan and a generic SUV modelled here, and a sports car from
"Car Concept" (Eric Chadwick, (c) 2024 Darmstadt Graphics Group GmbH, CC BY 4.0, after a public domain model by Unity Fan), which is not kept in
this repository: https://github.com/KhronosGroup/glTF-Sample-Assets/tree/main/Models/CarConcept (CarConcept.glb, for `--model`).
No car maker's badge or design is shown, and the model's own logos are left out.

  Blender --background --factory-startup --python cars.py -- OUT_DIR --model CarConcept.glb [--size PX] [--samples N] [--kinds arrow,sport,sedan,suv] [--views chase,top] [--colors Blue,Red] [--modes day,night]

The body is one surface: a cross-section (roof, roof edge, shoulder, flank, sill) swept along the car, each of its points following a smooth
curve, so there are no flat facets or joins. Windows, lamps and shut lines are painted where a signed distance on that surface is positive.
Axes: x right, y forward, z up, metres.
"""
import bpy, math, sys
import numpy as np
from mathutils import Vector

argv = sys.argv[sys.argv.index("--") + 1:]
OUT = argv[0]
def opt(name, default): return argv[argv.index(name) + 1] if name in argv else default
SIZE, SAMPLES = int(opt("--size", "0")), int(opt("--samples", "96"))
BASE = []  # the arrow's base: dark under a white arrow, white under the others
PAINT = []  # the sockets that hold the body colour
COLORS = {"Blue": 0x1F5BFF, "Red": 0xD81F26, "Green": 0x12874A, "Orange": 0xF07A12, "Purple": 0x6A3DF0, "Black": 0x15181E, "White": 0xEFF2F6}

def lin(h):
    c = [(h >> s & 255) / 255 for s in (16, 8, 0)]
    return tuple(x / 12.92 if x <= 0.04045 else ((x + 0.055) / 1.055) ** 2.4 for x in c) + (1,)

# ---- curves

def smooth(xs, ys, at, blur=.10, mirror=0):
    """A monotone cubic through the points, then blurred a little so that the curvature has no jumps.
    `mirror`: the curve goes on past both ends as its reflection (1 for a height, -1 for a half width), so the middle has no ridge."""
    xs, ys = np.array(xs, float), np.array(ys, float)
    h = np.diff(xs); d = np.diff(ys) / h
    m = np.zeros(len(xs)); m[0], m[-1] = d[0], d[-1]
    for i in range(1, len(xs) - 1):
        if d[i - 1] * d[i] > 0:
            a, b = 2 * h[i] + h[i - 1], h[i] + 2 * h[i - 1]
            m[i] = (a + b) / (a / d[i - 1] + b / d[i])
    if mirror == 1: m[0] = m[-1] = 0
    def f(q):
        if mirror:
            lo, hi = xs[0], xs[-1]; sg = np.where((q < lo) | (q > hi), mirror, 1); q = np.where(q < lo, 2 * lo - q, np.where(q > hi, 2 * hi - q, q))
            return sg * g(q)
        return g(q)
    def g(q):
        q = np.clip(q, xs[0], xs[-1]); i = np.clip(np.searchsorted(xs, q) - 1, 0, len(h) - 1); t = (q - xs[i]) / h[i]
        return (2*t**3 - 3*t**2 + 1) * ys[i] + (t**3 - 2*t**2 + t) * h[i] * m[i] + (-2*t**3 + 3*t**2) * ys[i + 1] + (t**3 - t**2) * h[i] * m[i + 1]
    k = np.linspace(-2, 2, 17); w = np.exp(-k * k / 2 * 1.6); w /= w.sum()
    return sum(wi * f(at + ki * blur) for wi, ki in zip(w, k))

# y stations from tail to nose; each row is a control curve
SPEC = {
    "sedan": dict(L=2.36, n=5.2, zc=.60,
        y=[-2.36, -2.05, -1.70, -1.15, -.55, 0, .45, 1.05, 1.55, 2.0, 2.36],
        roof=[1.03, 1.07, 1.10, 1.32, 1.44, 1.455, 1.40, 1.03, .955, .88, .78],      # centre line
        edge=[.60, .64, .66, .60, .575, .58, .585, .64, .62, .58, .52],              # half width where the roof or the bonnet turns down
        drop=[.03, .03, .035, .045, .05, .05, .05, .03, .035, .04, .05],              # how far the edge is below the centre
        belt=[.93, .97, .985, .975, .955, .94, .93, .91, .87, .80, .70],              # shoulder height
        shoulder=[.84, .88, .895, .885, .875, .875, .88, .885, .875, .85, .80],
        flank=[.89, .935, .95, .94, .925, .92, .925, .935, .94, .925, .88],
        sill=.20, wheel=.345, axles=(-1.42, 1.42), glass=dict(rear=(-1.70, -1.0), front=(.42, 1.06), side=(-1.34, .78))),
    "suv": dict(L=2.34, n=6.0, zc=.72,
        y=[-2.34, -2.10, -1.85, -1.35, -.60, 0, .45, 1.05, 1.55, 2.0, 2.34],
        roof=[1.28, 1.46, 1.63, 1.725, 1.76, 1.755, 1.70, 1.22, 1.14, 1.07, .96],
        edge=[.62, .62, .63, .645, .65, .65, .65, .69, .67, .63, .57],
        drop=[.04, .045, .05, .055, .055, .055, .055, .03, .035, .045, .06],
        belt=[1.10, 1.11, 1.11, 1.10, 1.09, 1.08, 1.07, 1.06, 1.03, .97, .86],
        shoulder=[.87, .895, .905, .905, .90, .90, .905, .91, .905, .885, .84],
        flank=[.93, .96, .97, .965, .955, .95, .955, .965, .97, .96, .92],
        sill=.27, wheel=.395, axles=(-1.42, 1.44), glass=dict(rear=(-2.26, -1.86), front=(.42, 1.07), side=(-1.96, .80))),
}

def surface(s, ny=420, nv=360):
    """Vertices of the right and left halves as one grid [ny, nv, 3], and the section parameter of each (0 roof centre .. 4 sill, 5 middle of the underside)."""
    L = s["L"]; f = np.linspace(0, .97, 130); end = L * (1 - f ** s["n"]) ** (1 / s["n"])  # close rows where the ends round off
    y = np.unique(np.concatenate([np.linspace(-end.min(), end.min(), ny), end, -end])); ny = len(y)
    c = {k: smooth(s["y"], s[k], y) for k in ("roof", "edge", "drop", "belt", "shoulder", "flank")}
    zl = s["sill"]
    k = np.linspace(-5, 5, nv); a = np.abs(k)
    out = np.zeros((ny, nv, 3)); par = np.zeros((ny, nv))
    for i in range(ny):
        zr, w1, dr, zb, w2, w3 = (c[n][i] for n in ("roof", "edge", "drop", "belt", "shoulder", "flank"))
        mid = zl + (zb - zl) * .56
        ze = max(zr - dr, zb + .012)
        # section points: roof centre, roof edge, shoulder, flank, sill
        px, pz = [0, w1, w2, w3, w3 * .93, 0], [zr, ze, zb, mid, zl, zl - .02]
        x, z = smooth([0, 1, 2, 3, 4, 5], px, a, .13, -1), smooth([0, 1, 2, 3, 4, 5], pz, a, .13, 1)
        # the ends close as a superellipse, so nose and tail are rounded in plan and in side view
        q = min(1, abs(y[i]) / L); f = (1 - q ** s["n"]) ** (1 / s["n"])
        fx, fz = f, f ** .72
        zc = s["zc"]
        out[i, :, 0] = np.sign(k) * x * fx
        out[i, :, 1] = y[i]
        out[i, :, 2] = zc + (z - zc) * fz
        par[i] = a
    # the arches: a lip that swells round each wheel
    for ya in s["axles"]:
        d = np.hypot(out[..., 1] - ya, out[..., 2] - s["wheel"]) - (s["wheel"] + .07)
        side = np.clip((par - 1.9) / .7, 0, 1)
        out[..., 0] += np.sign(out[..., 0]) * side * .030 * np.exp(-(d / .11) ** 2)
    return out, par

# ---- signed distances (positive inside)

def rbox(u, v, u0, u1, v0, v1, r):
    qx, qy = np.abs(u - (u0 + u1) / 2) - (u1 - u0) / 2 + r, np.abs(v - (v0 + v1) / 2) - (v1 - v0) / 2 + r
    return -(np.hypot(np.maximum(qx, 0), np.maximum(qy, 0)) + np.minimum(np.maximum(qx, qy), 0) - r)

def masks(s, P, par, kind):
    x, y, z = np.abs(P[..., 0]), P[..., 1], P[..., 2]
    g, L, suv = s["glass"], s["L"], kind == "suv"
    # windscreen and rear window: on the roof strip, trapezoids that follow the roof edge
    edge_in = (1.02 - par) * .62                       # metres from the roof edge, about
    def pane(lo, hi, m): return np.minimum(rbox(y, np.zeros_like(y), lo, hi, -9, 9, .0), edge_in - m)
    def soft(a, b, r):  # rounded corner between two half planes
        q = np.stack([r - a, r - b]); return r - np.hypot(np.maximum(q[0], 0), np.maximum(q[1], 0)) - np.maximum(np.minimum(np.maximum(-a, -b) + r, 0), -9) * 1.0
    def panel(lo, hi, m, r=.09):
        a, b = np.minimum(y - lo, hi - y), edge_in - m
        return r - np.hypot(np.maximum(r - a, 0), np.maximum(r - b, 0)) + np.minimum(np.minimum(a, b) - r, 0) * 0 + np.where(np.minimum(a, b) > r, np.minimum(a, b) - r, 0)
    rear, front = panel(*g["rear"], .045), panel(*g["front"], .035)
    # side windows: between the roof edge and the shoulder
    lo, hi = g["side"]
    up, dn = (par - 1.17) * .42, (1.84 - par) * .42
    slope_f, slope_r = (hi - y) - np.maximum(0, 1.84 - par) * .52, (y - lo) - np.maximum(0, 1.84 - par) * (.16 if suv else .46)
    a, b = np.minimum(up, dn), np.minimum(slope_f, slope_r)
    r = .05
    side = r - np.hypot(np.maximum(r - a, 0), np.maximum(r - b, 0)) + np.where(np.minimum(a, b) > r, np.minimum(a, b) - r, 0)
    posts = [(-.30, .045)] + ([(-1.22, .05)] if suv else [])
    for c, w in posts: side = np.minimum(side, np.abs(y - c) - w)
    glass = np.maximum(np.maximum(rear, front), side)
    # lamps
    tail = y < -L * .5
    zt = 1.0 if suv else .885
    if suv:
        lamp = np.maximum(np.minimum(rbox(x, z, .60, 1.2, zt - .20, zt + .07, .05), -L + .36 - y), np.minimum(rbox(x, z, -.7, .7, zt - .035, zt + .005, .015), -L + .30 - y))
    else:
        lamp = np.maximum(np.minimum(rbox(x, z, .42, 1.2, zt - .085, zt + .035, .035), -L + .42 - y), np.minimum(rbox(x, z, -.6, .6, zt - .012, zt + .022, .012), -L + .3 - y))
    lamp = np.where(tail, lamp, -1)
    zh = .86 if suv else .70
    head = np.where(~tail, np.minimum(rbox(x, z, .44, 1.2, zh - .055, zh + .045, .03), y - L + .42), -1)
    # dark trim: sills, the lower rear bumper, the grille
    low = s["sill"] + (.13 if suv else .07)
    trim = np.maximum(low - z, np.where(tail, np.minimum(rbox(x, z, -.72, .72, .1, low + .10, .05), -L + .3 - y), np.minimum(rbox(x, z, -.52, .52, .1, zh - .13, .06), y - L + .3)))
    plate = np.where(tail, np.minimum(rbox(x, z, -.26, .26, (.62 if suv else .56), (.73 if suv else .67), .015), -L + .3 - y), -1)
    # shut lines: boot, bonnet, doors
    w = .0075
    def line(d): return w - np.abs(d)
    def rounded(a, b, r): return r - np.hypot(np.maximum(r - a, 0), np.maximum(r - b, 0)) + np.where(np.minimum(a, b) > r, np.minimum(a, b) - r, 0)
    bootd = rounded(np.minimum(g["rear"][0] - .045 - y, 9), (.98 - par) * .62, .08)
    lines = np.where((y < -L * .4) & (z > zt - .3), line(bootd), -1)
    if suv: lines = np.where(tail & (par < 2.2), line(rbox(x, z, -.80, .80, .60, 3, .1)), -1)
    bonnet = rounded(y - g["front"][1] - .05, (1.10 - par) * .62, .08)
    lines = np.maximum(lines, np.where(y > g["front"][1] - .1, line(bonnet), -1))
    doors = np.where((par > 1.85) & (par < 3.7) & (y > -1.02) & (y < .84), np.maximum(line(y - .83), np.maximum(line(y + .30), line(y + 1.0))), -1)
    lines = np.maximum(lines, doors)
    arch = np.full_like(y, -1.0)
    for ya in s["axles"]: arch = np.maximum(arch, np.where(par > 1.9, s["wheel"] + .045 - np.hypot(y - ya, z - s["wheel"]), -1))
    return dict(lines=lines, trim=trim, plate=plate, glass=glass, lamp=lamp, head=head, arch=arch)

# ---- Blender

def mat(name, color, rough=.4, metal=0., coat=0., emit=0., emitc=None):
    m = bpy.data.materials.new(name); m.use_nodes = True
    b = next(n for n in m.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
    for k, v in {"Base Color": color, "Roughness": rough, "Metallic": metal, "Coat Weight": coat, "Coat Roughness": .03, "Emission Color": emitc or color, "Emission Strength": emit}.items(): b.inputs[k].default_value = v
    return m

def layered(name, base, layers, hole):
    """One paint shader whose colour, gloss and glow switch to those of another material where that material's signed distance is above zero."""
    m = bpy.data.materials.new(name); m.use_nodes = True; t = m.node_tree; t.nodes.clear()
    b = t.nodes.new("ShaderNodeBsdfPrincipled")
    def of(src): return next(n for n in src.node_tree.nodes if n.type == "BSDF_PRINCIPLED").inputs
    def mask(attr):
        at = t.nodes.new("ShaderNodeAttribute"); at.attribute_name = attr
        g = t.nodes.new("ShaderNodeMath"); g.operation = "GREATER_THAN"; g.inputs[1].default_value = 0; t.links.new(at.outputs["Fac"], g.inputs[0])
        return g.outputs[0]
    ms = [(mask(a), of(l)) for a, l in layers]
    for k in ("Base Color", "Emission Color", "Roughness", "Metallic", "Coat Weight", "Emission Strength"):
        colour = "Color" in k; prev = None
        for i, (fac, l) in enumerate(ms):
            n = t.nodes.new("ShaderNodeMix"); n.data_type = "RGBA" if colour else "FLOAT"
            socks = [q for q in n.inputs if q.enabled]; f, A, B = socks[0], socks[1], socks[2]
            t.links.new(fac, f)
            if prev: t.links.new(prev, A)
            else:
                A.default_value = of(base)[k].default_value
                if k == "Base Color": PAINT.append(A)
            B.default_value = l[k].default_value
            prev = next(q for q in n.outputs if q.enabled)
        t.links.new(prev, b.inputs[k])
    b.inputs["Coat Roughness"].default_value = .03
    mx = t.nodes.new("ShaderNodeMixShader"); t.links.new(mask(hole), mx.inputs[0]); t.links.new(b.outputs[0], mx.inputs[1]); t.links.new(t.nodes.new("ShaderNodeBsdfTransparent").outputs[0], mx.inputs[2])
    o = t.nodes.new("ShaderNodeOutputMaterial"); t.links.new(mx.outputs[0], o.inputs[0])
    return m

def grid(name, P, m, attrs):
    ny, nv, _ = P.shape
    idx = np.arange(ny * nv).reshape(ny, nv)
    f = np.stack([idx[:-1, :-1], idx[:-1, 1:], idx[1:, 1:], idx[1:, :-1]], -1).reshape(-1, 4)
    me = bpy.data.meshes.new(name); me.from_pydata(P.reshape(-1, 3).tolist(), [], f.tolist()); me.update()
    for p in me.polygons: p.use_smooth = True
    for k, v in attrs.items():
        a = me.attributes.new(k, "FLOAT", "POINT"); a.data.foreach_set("value", v.reshape(-1).astype(np.float32))
    me.materials.append(m)
    o = bpy.data.objects.new(name, me); bpy.context.collection.objects.link(o)
    return o

def cyl(x, y, z, r, w, m, bevel=0., verts=72):
    bpy.ops.mesh.primitive_cylinder_add(vertices=verts, radius=r, depth=w, location=(x, y, z), rotation=(0, math.pi / 2, 0))
    o = bpy.context.object; o.data.materials.append(m)
    if bevel:
        b = o.modifiers.new("b", "BEVEL"); b.width = bevel; b.segments = 5; b.limit_method = "ANGLE"
    bpy.ops.object.shade_auto_smooth()
    return o

def build(kind, night):
    s = SPEC[kind]
    paint = mat("paint", (.5, 0, .25, 1), .30, .35, 1.)
    PAINT.append(next(n for n in paint.node_tree.nodes if n.type == "BSDF_PRINCIPLED").inputs["Base Color"])
    glass = mat("glass", (.006, .009, .014, 1), .04, 0, 1.)
    trim = mat("trim", (.012, .013, .016, 1), .5)
    gap = mat("gap", (.004, .004, .005, 1), .8)
    lamp = mat("lamp", (.55, .002, .006, 1), .15, 0, 1., 6. if night else .55, (1, .015, .02, 1))
    head = mat("head", (.9, .93, 1, 1), .1, 0, 1., 5. if night else .5)
    plate = mat("plate", (.42, .43, .45, 1), .5)
    P, par = surface(s)
    grid("body", P, layered("body", paint, [("lines", gap), ("trim", trim), ("plate", plate), ("glass", glass), ("lamp", lamp), ("head", head)], "arch"), masks(s, P, par, kind))
    tyre, rim, dark = mat("tyre", (.010, .010, .011, 1), .7), mat("rim", (.55, .57, .60, 1), .22, 1.), mat("well", (.003, .003, .003, 1), .9)
    r = s["wheel"]; w = s["flank"][5]
    for ya in s["axles"]:
        cyl(0, ya, r + .03, r + .04, w * 1.62, dark)
        for sx in (-1, 1):
            x = sx * (w - .105)
            cyl(x, ya, r, r, .235, tyre, .045); cyl(x + sx * .012, ya, r, r * .68, .235, rim, .02); cyl(x + sx * .016, ya, r, r * .60, .235, dark)
            cyl(x + sx * .022, ya, r, r * .17, .235, rim, .01)
            for k in range(10):
                a = k * math.tau / 10
                bpy.ops.mesh.primitive_cube_add(size=1, location=(x + sx * .128, ya + math.cos(a) * r * .38, r + math.sin(a) * r * .38), rotation=(a, 0, 0))
                o = bpy.context.object; o.scale = (.02, r * .48, .034); o.data.materials.append(rim)
    # mirrors: a small housing on a stalk at the foot of the windscreen
    zb = np.interp(.72, s["y"], s["belt"]) + .085; xb = np.interp(.72, s["y"], s["shoulder"])
    for sx in (-1, 1):
        bpy.ops.mesh.primitive_uv_sphere_add(segments=48, ring_count=24, radius=1, location=(sx * (xb + .115), .70, zb))
        o = bpy.context.object; o.scale = (.115, .062, .072); o.rotation_euler = (0, 0, sx * -.18); o.data.materials.append(paint); bpy.ops.object.shade_smooth()
        bpy.ops.mesh.primitive_uv_sphere_add(radius=1, location=(sx * (xb + .01), .71, zb - .045)); o = bpy.context.object; o.scale = (.07, .035, .025); o.data.materials.append(trim)
        if kind == "suv":
            c = bpy.data.curves.new("rail", "CURVE"); c.dimensions = "3D"; c.bevel_depth = .019; c.bevel_resolution = 5; c.use_fill_caps = True
            sp = c.splines.new("BEZIER"); pts = [(-1.62, 1.665), (-1.45, 1.755), (-.5, 1.80), (.18, 1.775), (.36, 1.69)]
            sp.bezier_points.add(len(pts) - 1)
            for b, (yy, zz) in zip(sp.bezier_points, pts): b.co = (sx * .60, yy, zz); b.handle_left_type = b.handle_right_type = "AUTO"
            o = bpy.data.objects.new("rail", c); bpy.context.collection.objects.link(o); c.materials.append(mat("rail", (.25, .26, .28, 1), .3, 1.))

def sport(night):
    """The Khronos "Car Concept" model (CC BY 4.0), without its logos, plate and interior, in this script's own materials."""
    bpy.ops.import_scene.gltf(filepath=opt("--model", ""))
    paint = mat("paint", (.5, 0, .25, 1), .28, .30, 1.)
    PAINT.append(next(n for n in paint.node_tree.nodes if n.type == "BSDF_PRINCIPLED").inputs["Base Color"])
    black = mat("black", (.010, .011, .014, 1), .22, 0, 1.)
    trim, dark = mat("trim", (.010, .010, .012, 1), .5), mat("dark", (.004, .004, .005, 1), .8)
    use = {"Paint 1": paint, "Paint 2": black, "Glass": mat("glass", (.004, .006, .010, 1), .10, 0, .35), "Rim1": mat("rim", (.50, .52, .55, 1), .22, 1.),
           "Rim2": trim, "Tireside": trim, "Tiretread": dark, "Brakelight": mat("lamp", (.8, .004, .010, 1), .2, 0, 1., 7. if night else 1.6, (1, .015, .02, 1)),
           "Headlight": mat("head", (.9, .93, 1, 1), .1, 0, 1., 5. if night else .8), "Signallight": mat("signal", (.8, .004, .010, 1), .2, 0, 1., 4. if night else 1., (1, .015, .02, 1)), "Mirror": trim, "Disc": dark, "Brake": dark}
    turn = bpy.data.objects.new("turn", None); bpy.context.collection.objects.link(turn)
    for o in list(bpy.data.objects):
        if o.type == "MESH" and (o.name.startswith("Interior") or o.name in ("License Plate", "Engine")): bpy.data.objects.remove(o); continue
        if o.type == "MESH":
            if o.name == "BodyTaillightsPanels": o.material_slots[0].material = use["Signallight"]; continue
            if o.name == "BodyRoofPanel": o.material_slots[0].material = paint; continue
            for sl in o.material_slots: sl.material = next((m for k, m in use.items() if sl.material and sl.material.name.startswith(k)), trim)
    bpy.context.view_layer.update()
    def middle(o): return sum((o.matrix_world @ Vector(v) for v in o.bound_box), Vector()) / 8
    wheels = [o for o in bpy.data.objects if o.type == "MESH" and (o.name.startswith("Wheel") or any(sl.material is dark for sl in o.material_slots))]
    front = [o for o in wheels if middle(o).y < 0]; rear = [o for o in wheels if middle(o).y > 0]
    for o in front: bpy.data.objects.remove(o)  # they are steered to one side: straight copies of the rear wheels instead
    for o in rear:
        c = o.copy(); bpy.context.collection.objects.link(c); mw = o.matrix_world.copy(); mw.translation.y -= 2.80; c.parent = None; c.matrix_world = mw
    for o in bpy.data.objects:  # the nose points forward (+y), the car's middle at the origin
        if o.parent is None and o is not turn: o.parent = turn
    turn.rotation_euler = (0, 0, math.pi); turn.location = (0, -.24, 0); turn.scale = (1.06,) * 3

def arrow(night):
    """A folded arrow: two sloping faces that meet in a ridge, on a pale base that keeps it apart from the map."""
    import bmesh
    paint = mat("paint", (.5, 0, .25, 1), .26, .15, 1.); PAINT.append(next(n for n in paint.node_tree.nodes if n.type == "BSDF_PRINCIPLED").inputs["Base Color"])
    white = mat("base", (.92, .94, .97, 1), .35, 0, .5, .25)
    BASE.append(next(n for n in white.node_tree.nodes if n.type == "BSDF_PRINCIPLED").inputs)
    def solid(k, z0, z1, ridge, m, bevel):
        tip, side, notch = (0, 2.55 * k), (1.38 * k, -1.95 * k), (0, -1.10 * k)
        o2 = [tip, side, notch, (-side[0], side[1])]
        v = [(x, y, z0) for x, y in o2] + [(tip[0], tip[1], z1), (side[0], side[1], z1), (notch[0], notch[1], z1 + ridge), (-side[0], side[1], z1)]
        f = [(0, 1, 2), (0, 2, 3), (4, 6, 5), (4, 7, 6)] + [(i, (i + 1) % 4, 4 + (i + 1) % 4, 4 + i) for i in range(4)]
        me = bpy.data.meshes.new("a"); me.from_pydata(v, [], f); bm = bmesh.new(); bm.from_mesh(me); bmesh.ops.recalc_face_normals(bm, faces=bm.faces); bm.to_mesh(me); bm.free()
        o = bpy.data.objects.new("a", me); bpy.context.collection.objects.link(o); me.materials.append(m)
        b = o.modifiers.new("b", "BEVEL"); b.width = bevel; b.segments = 6; b.limit_method = "ANGLE"; b.angle_limit = math.radians(12)
        for q in me.polygons: q.use_smooth = True
        o.modifiers.new("n", "WEIGHTED_NORMAL")
    solid(.70, .25, .38, 0, white, .07); solid(.56, .38, .47, .44, paint, .05)

def scene(night):
    sc = bpy.context.scene; sc.render.engine = "CYCLES"
    try:
        pr = bpy.context.preferences.addons["cycles"].preferences; pr.compute_device_type = "METAL"; pr.get_devices()
        for d in pr.devices: d.use = d.type == "METAL"
        sc.cycles.device = "GPU"
    except Exception as e: print("CPU:", e)
    sc.cycles.samples = SAMPLES; sc.cycles.max_bounces = 5; sc.cycles.adaptive_threshold = .03; sc.cycles.use_denoising = True; sc.cycles.transparent_max_bounces = 12
    sc.render.film_transparent = True; sc.render.use_persistent_data = True
    sc.render.image_settings.file_format = "PNG"; sc.render.image_settings.color_mode = "RGBA"
    sc.view_settings.view_transform = "Standard"
    w = bpy.data.worlds.new("w"); sc.world = w; w.use_nodes = True; t = w.node_tree
    bg = next(n for n in t.nodes if n.type == "BACKGROUND")
    # a studio: dark, with one big soft window on the left, a glow ahead and a rim on the right, which is what draws the paint and the glass
    co, sep = t.nodes.new("ShaderNodeTexCoord"), t.nodes.new("ShaderNodeSeparateXYZ"); t.links.new(co.outputs["Generated"], sep.inputs[0])
    def step(axis, a, b):
        n = t.nodes.new("ShaderNodeMapRange"); n.interpolation_type = "SMOOTHSTEP"; n.inputs["From Min"].default_value = min(a, b); n.inputs["From Max"].default_value = max(a, b)
        n.inputs["To Min"].default_value, n.inputs["To Max"].default_value = (0, 1) if a < b else (1, 0)
        t.links.new(sep.outputs[axis], n.inputs["Value"]); return n.outputs[0]
    def m2(op, a, b):
        n = t.nodes.new("ShaderNodeMath"); n.operation = op
        for q, v in zip(n.inputs, (a, b)):
            if isinstance(v, (int, float)): q.default_value = v
            else: t.links.new(v, q)
        return n.outputs[0]
    window = m2("MULTIPLY", m2("MULTIPLY", step("X", -.02, -.30), step("Z", .15, .55)), 5.5)
    ahead = m2("MULTIPLY", m2("MULTIPLY", step("Y", .1, .7), step("Z", .30, .75)), 1.3)
    edge = m2("MULTIPLY", m2("MULTIPLY", step("X", .45, .8), step("Z", .1, .4)), 2.2)
    total = m2("ADD", m2("ADD", window, ahead), m2("ADD", edge, .07))
    col = t.nodes.new("ShaderNodeVectorMath"); col.operation = "SCALE"; col.inputs[0].default_value = (.94, .97, 1.04); t.links.new(total, col.inputs["Scale"])
    t.links.new(col.outputs[0], bg.inputs[0]); bg.inputs[1].default_value = .75 if night else 1.
    def area(loc, sx, sy, power, target=(0, 0, .8), color=(1, 1, 1), seen=False):
        l = bpy.data.lights.new("a", "AREA"); l.energy = power; l.shape = "RECTANGLE"; l.size = sx; l.size_y = sy; l.color = color
        o = bpy.data.objects.new("a", l); bpy.context.collection.objects.link(o); o.location = loc; o.visible_glossy = seen
        o.rotation_euler = (Vector(target) - Vector(loc)).to_track_quat("-Z", "Y").to_euler()
    k = .7 if night else 1
    area((-2.6, -.6, 8), 3, 5, 560 * k, color=(1, .98, .95)); area((.5, -8, 4.5), 5, 2, 260 * k)
    bpy.ops.mesh.primitive_plane_add(size=60); g = bpy.context.object; g.is_shadow_catcher = True; g.data.materials.append(mat("road", (.03, .03, .035, 1), .9)); g.name = "ground"

def camera(view):
    c = bpy.data.cameras.new(view); o = bpy.data.objects.new(view, c); bpy.context.collection.objects.link(o)
    pitch = math.radians(57 if view == "chase" else 0); target = Vector((0, 0, .55)); dist = 17
    o.location = target + Vector((0, -math.sin(pitch) * dist, math.cos(pitch) * dist)); o.rotation_euler = (pitch, 0, 0)
    c.sensor_width = 36; c.lens = 36 * dist / 5.9
    bpy.context.scene.camera = o

def main():
    for mode in opt("--modes", "day").split(","):
        for kind in opt("--kinds", "arrow,sport,sedan,suv").split(","):
            bpy.ops.wm.read_factory_settings(use_empty=True); PAINT.clear(); BASE.clear()
            scene(mode == "night"); {"sport": sport, "arrow": arrow}[kind](mode == "night") if kind in ("sport", "arrow") else build(kind, mode == "night")
            sc = bpy.context.scene
            for v in opt("--views", "chase,top").split(","):
                camera(v); sc.render.resolution_x = sc.render.resolution_y = SIZE or {"chase": 480, "top": 264}[v]
                ground = bpy.data.objects["ground"]; ground.hide_render = True; sc.cycles.samples = 8  # the marker alone, to tell it from its shadow (pack_cars.py)
                sc.render.filepath = f"{OUT}/{kind}-{v}-mask.png"; bpy.ops.render.render(write_still=True)
                ground.hide_render = False; sc.cycles.samples = SAMPLES
                for name in opt("--colors", ",".join(COLORS)).split(","):
                    for c in PAINT: c.default_value = lin(COLORS[name])
                    for b in BASE: b["Base Color"].default_value = b["Emission Color"].default_value = lin(0x1B2A4A) if name == "White" else (.92, .94, .97, 1)
                    sc.render.filepath = f"{OUT}/{kind}-{v}-{name}-{mode}.png"; bpy.ops.render.render(write_still=True)
main()

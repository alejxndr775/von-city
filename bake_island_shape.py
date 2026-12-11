#!/usr/bin/env python
"""Bake res://assets/island_shape.svg into island_shape.gd.

The game never loads the SVG at runtime: IslandShape returns the baked
polygon(s) so the 2D gameplay tests, the 3D ground mesh, the minimaps and
the generator tools all share one shoreline. This script keeps the bake
reproducible.

The SVG may contain several subpaths (an archipelago). Every closed subpath
becomes one island ring; the largest ring is the main island. The rings are
translated so the main island's bounding-box centre lands on (0, 0), then
scaled uniformly so its bounding box is --width base units wide (the legacy
single-island frame, 72000 base px = 576000 world px after MAP_SCALE). That
keeps the existing large_city.json street grid aligned with the coast.

Usage:
    python bake_island_shape.py [--svg assets/island_shape.svg]
                                [--out island_shape.gd] [--width 72000]
"""
import argparse
import math
import os
import re
import sys

ROOT = os.path.dirname(os.path.abspath(__file__))
MAP_SCALE = 8.0


# --------------------------------------------------------------- path parsing
_NUM = r"[-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?"
_TOKEN = re.compile(r"[MmZzLlHhVvCcSsQqTtAa]|" + _NUM)


def _tokens(d):
    return _TOKEN.findall(d)


def _ring_from_subpath(tokens):
    """Parse one absolute M ... Z subpath into a list of (x, y) points.

    Supports the command subset used by the island artwork (M/L/H/V/C/S/Q/T/Z,
    absolute and relative). Cubic/quadratic curves are split into CURVE_STEPS
    straight segments so the baked outline keeps the drawn curve.
    """
    pts = []
    i = 0
    cmd = None
    cur = (0.0, 0.0)
    start = (0.0, 0.0)
    prev_ctrl = None
    curve_steps = 8

    def num():
        nonlocal i
        v = float(tokens[i])
        i += 1
        return v

    while i < len(tokens):
        t = tokens[i]
        if re.match(r"[A-Za-z]", t):
            cmd = t
            i += 1
            if cmd in "Zz":
                if pts and (abs(pts[-1][0] - start[0]) > 1e-9
                            or abs(pts[-1][1] - start[1]) > 1e-9):
                    pts.append(start)
                cmd = None
            continue
        if cmd is None:
            raise ValueError("number outside a drawing command")
        rel = cmd.islower()
        c = cmd.upper()
        ox, oy = cur if rel else (0.0, 0.0)
        if c == "M":
            cur = (num() + ox, num() + oy)
            start = cur
            pts.append(cur)
            cmd = "l" if rel else "L"
            prev_ctrl = None
        elif c == "L":
            cur = (num() + ox, num() + oy)
            pts.append(cur)
            prev_ctrl = None
        elif c == "H":
            cur = (num() + ox, cur[1])
            pts.append(cur)
            prev_ctrl = None
        elif c == "V":
            cur = (cur[0], num() + oy)
            pts.append(cur)
            prev_ctrl = None
        elif c in ("C", "S"):
            if c == "C":
                x1, y1 = num() + ox, num() + oy
                prev_ctrl = (x1, y1)
            else:
                if prev_ctrl is None:
                    x1, y1 = cur
                else:
                    x1, y1 = (2 * cur[0] - prev_ctrl[0],
                              2 * cur[1] - prev_ctrl[1])
                prev_ctrl = (x1, y1)
            x2, y2 = num() + ox, num() + oy
            x, y = num() + ox, num() + oy
            for k in range(1, curve_steps + 1):
                u = k / curve_steps
                v = 1.0 - u
                bx = (v ** 3) * cur[0] + 3 * v * v * u * x1 \
                    + 3 * v * u * u * x2 + (u ** 3) * x
                by = (v ** 3) * cur[1] + 3 * v * v * u * y1 \
                    + 3 * v * u * u * y2 + (u ** 3) * y
                pts.append((bx, by))
            prev_ctrl = (x2, y2)
            cur = (x, y)
        elif c in ("Q", "T"):
            if c == "Q":
                x1, y1 = num() + ox, num() + oy
                prev_ctrl = (x1, y1)
            else:
                if prev_ctrl is None:
                    x1, y1 = cur
                else:
                    x1, y1 = (2 * cur[0] - prev_ctrl[0],
                              2 * cur[1] - prev_ctrl[1])
                prev_ctrl = (x1, y1)
            x, y = num() + ox, num() + oy
            for k in range(1, curve_steps + 1):
                u = k / curve_steps
                v = 1.0 - u
                qx = v * v * cur[0] + 2 * v * u * x1 + u * u * x
                qy = v * v * cur[1] + 2 * v * u * y1 + u * u * y
                pts.append((qx, qy))
            cur = (x, y)
        else:
            raise ValueError("unsupported path command %r" % cmd)

    # Drop a duplicated closing point (the ring is implicitly closed).
    if len(pts) > 3 and math.dist(pts[0], pts[-1]) < 1e-9:
        pts.pop()
    return pts


def parse_svg(text):
    d = "".join(re.findall(r'd="([^"]*)"', text))
    subpaths = re.split(r"(?=[Mm])", d)
    rings = []
    for sub in subpaths:
        sub = sub.strip()
        if not sub:
            continue
        ring = _ring_from_subpath(_tokens(sub))
        if len(ring) >= 3:
            rings.append(ring)
    return rings


# -------------------------------------------------------------------- baking
def signed_area(ring):
    s = 0.0
    n = len(ring)
    for i in range(n):
        x1, y1 = ring[i]
        x2, y2 = ring[(i + 1) % n]
        s += x1 * y2 - x2 * y1
    return s * 0.5


def bake(rings, width):
    if not rings:
        raise SystemExit("no closed subpaths found in the SVG")
    # Largest ring by absolute area is the main island.
    main = max(rings, key=lambda r: abs(signed_area(r)))
    xs = [p[0] for p in main]
    ys = [p[1] for p in main]
    cx = (min(xs) + max(xs)) * 0.5
    cy = (min(ys) + max(ys)) * 0.5
    scale = width / max(max(xs) - min(xs), 1e-9)
    ordered = [main] + [r for r in rings if r is not main]
    out = []
    for ring in ordered:
        out.append([((x - cx) * scale, (y - cy) * scale) for x, y in ring])
    return out


def emit_gdscript(rings):
    lines = []
    lines.append("class_name IslandShape")
    lines.append("extends RefCounted")
    lines.append("## Island outline baked from res://assets/island_shape.svg")
    lines.append("## by bake_island_shape.py. Every closed SVG subpath is one")
    lines.append("## landmass ring (main island first), centered on origin (0,0),")
    lines.append("## Y-down (2D x -> 3D x, 2D y -> 3D z). The main island's bbox is")
    lines.append("## ~72000 base px wide (x MAP_SCALE) so the shipped map data keeps")
    lines.append("## its authored world frame. Do not hand-edit: re-run the baker.")
    lines.append('const MAP_SCALE := 8.0 # linear world upscale (8x size; 2x the old 4x island)')
    lines.append("")
    lines.append("static var _polys: Array = []")
    lines.append("")
    lines.append("")
    lines.append("## Every landmass outline, main island first (largest ring by area).")
    lines.append("static func polygons() -> Array:")
    lines.append("\tif _polys.is_empty():")
    names = ["main"]
    for i in range(1, len(rings)):
        names.append("ring_%d" % i)
    for name, ring in zip(names, rings):
        lines.append("\t\tvar %s := _scaled(PackedVector2Array([" % name)
        for x, y in ring:
            lines.append("\t\t\tVector2(%.1f, %.1f)," % (x, y))
        lines.append("\t\t]))")
    lines.append("\t\t_polys = [%s]" % ", ".join(names))
    lines.append("\treturn _polys")
    lines.append("")
    lines.append("")
    lines.append("## The main island ring. Kept for callers that only need one outline;")
    lines.append("## gameplay/visual coastline code should use polygons() instead.")
    lines.append("static func polygon() -> PackedVector2Array:")
    lines.append("\tvar all := polygons()")
    lines.append("\treturn all[0] if not all.is_empty() else PackedVector2Array()")
    lines.append("")
    lines.append("")
    lines.append("static func _scaled(ring: PackedVector2Array) -> PackedVector2Array:")
    lines.append("\tfor i in range(ring.size()):")
    lines.append("\t\tring[i] = ring[i] * MAP_SCALE")
    lines.append("\treturn ring")
    lines.append("")
    return "\n".join(lines)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--svg", default=os.path.join(ROOT, "assets",
                                                  "island_shape.svg"))
    ap.add_argument("--out", default=os.path.join(ROOT, "island_shape.gd"))
    ap.add_argument("--width", type=float, default=72000.0,
                    help="base-unit width of the main island's bbox")
    args = ap.parse_args()
    rings = parse_svg(open(args.svg, encoding="utf-8").read())
    baked = bake(rings, args.width)
    with open(args.out, "w", encoding="utf-8", newline="\n") as f:
        f.write(emit_gdscript(baked))
    print("baked %d ring(s), %d points -> %s" %
          (len(baked), sum(len(r) for r in baked), args.out))
    for i, ring in enumerate(baked):
        xs = [p[0] for p in ring]
        ys = [p[1] for p in ring]
        print("  ring %d: %d pts, x %.1f..%.1f y %.1f..%.1f" %
              (i, len(ring), min(xs), max(xs), min(ys), max(ys)))


if __name__ == "__main__":
    sys.exit(main())

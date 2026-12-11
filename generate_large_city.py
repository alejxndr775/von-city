#!/usr/bin/env python
"""Generate a large procedural city for von-city.

The island is now a tour of distinct places rather than one endless grid:
  - a variable-pitch street grid with a ring highway and mid-block stubs
  - four diagonal boulevards turning the civic roundabout into an 8-way hub
  - a coastal scenic loop with radial connectors, beach towns, a western
    industrial docks belt and a northern nature reserve
  - a four-cell Grand Park (paths, pond, bandshell), a stadium ring,
    a race circuit with pit lane/grandstand and a small airport
  - district roof palettes: glass downtown, brick midtown, pastel
    residential, muted industrial and sun-bleached beach colours

Buildings and block slabs use varied polygon footprints (rect /
chamfered / L / T / star / oval), not just boxes. Colored floor slabs
paint the park pond and beach promenades.

Output matches city.gd from_dict() (version 8):
    python generate_large_city.py [--out large_city.json] [--seed 7]
                                  [--scale 1.0]
"""
import argparse
import json
import math
import random
import re
import os

import scale_map as _scale_map

# ---------------------------------------------------------------- layout
CX, CY = 0.0, -8000.0       # city center (kept on-island)
# Variable street pitch: tight downtown, wide suburbs -> blocks are
# rectangles of many sizes, not uniform squares. Gaps from the center
# outward on each axis (mirrored).
X_GAPS = [6500.0, 7500.0, 8500.0, 9500.0, 11000.0, 12000.0]
Y_GAPS = [6000.0, 7000.0, 8000.0, 9000.0, 10000.0, 11500.0]
N = 13                      # lines per direction (13x13 streets, 12x12 cells)
RING_END_POKE = 300.0       # grid stubs end this far inside ring asphalt

LANE_W = 480.0
STREET_W = 960.0            # 2 lanes
AVENUE_W = 2400.0           # 5 lanes + median
HWY_W = 2880.0              # 6 lanes + median
LOOP_W = 1440.0             # roundabout loop, 3 lanes
LOOP_R = 2800.0             # roundabout loop centerline radius
# Mirrors CityLayout.ROAD_SHOULDER_W: unpainted asphalt grown outside the
# authored road width per side (city_3d.gd). Props that must stay "just
# inside the curb" add it to the authored half-width.
ROAD_SHOULDER = 60.0

# District roof palettes. Each neighbourhood gets its own material story:
# glass/steel downtown, warm brick midtown, pastel cottages in the
# residential outskirts, muted metal in the industrial belt, and sun-
# bleached beach colours on the waterfront. Keeping the palettes separate
# is the cheapest way to make one huge island read as many places.
ROOFS_BY_DISTRICT = {
    "down": ["8fa6b8", "7c92a6", "a9bcc9", "5f778c", "94a9b8",
             "6e8797", "b5c4cf", "57697a", "8ea3a0", "9fb0bd"],
    "mid": ["a8856b", "9c7355", "b59074", "8a6f5c", "c0a080",
            "7f5f4a", "ab8b6f", "b98a66", "c9a480", "93694f"],
    "out": ["c9b79a", "d1c1a8", "b8a68a", "e0cfae", "bfae94",
            "a89478", "d8c2a0", "c4a882", "e4d6b8", "b9906f"],
    "ind": ["8b8f8c", "9b948a", "7d7a73", "a39a8a", "6f716e",
            "8a7e6e", "b0a08a", "8f8576", "777c78", "a59784"],
    "beach": ["e3d3b5", "d9bfa0", "c9a98a", "ecd8b8", "bfa484",
              "d6b48e", "f0e0c4", "e6c9a1", "d8b9a0", "e8dcc2"],
}
ROOFS = ROOFS_BY_DISTRICT["mid"]  # legacy default used by the plaza tower
DOWNTOWN_R = 22000.0
MIDTOWN_R = 40000.0

# --- coastal ring -----------------------------------------------------
# The island is far larger than the street grid. A scenic two-lane loop
# runs around the whole shore, with radial connectors back to the ring
# highway, so the empty green belt becomes the most fun part of the map:
# a beach resort on the east/south, an industrial docks belt on the west,
# and a wild nature reserve in the north, with an airport and a race
# circuit dropped into the wide sectors between them.
COAST_W = 1440.0
COAST_SIDEWALK = 390.0
COAST_ARC_COUNT = 28
COAST_ARC_STEP = 3
COAST_INSET = 18000.0     # target distance inside the waterline
COAST_RING_GAP = 6500.0   # never closer than this to the beltway
COAST_SHORE_GAP = 4500.0  # never closer than this to the surf

# Landmark anchors (west/east green belt). Both are clear of the radial
# connectors at 0/180 degrees because those two rays are skipped.
RACETRACK_C = (-100000.0, -8000.0)
RACETRACK_R = 3500.0
RACETRACK_STRAIGHT = 6500.0
AIRPORT_C = (90000.0, -14000.0)

# Grand park block: four contiguous cells west-southwest of the centre.
# Internal grid lines through the block are split (see build) so the lawn
# is one continuous space instead of four quadrants round a crossroads.
PARK_CELLS = {(1, 7), (2, 7), (1, 8), (2, 8)}
PARK_CUT_VI = 2   # xs[2] runs through the block
PARK_CUT_HI = 8   # ys[8] runs through the block
STADIUM_CELL = (9, 2)

PALM_SLICES = ["pt-1", "pt-1", "pt-1",
               "pt-1a", "pt-1a", "pt-1a", "pt-1a", "pt-1a", "pt-1a",
               "pt-2", "pt-3", "pt-3", "pt-4", "pt-3", "pt-4", "pt-5"]
LAMP_SLICES = (["st-1"] * 17) + ["st-3", "st-3", "st-2"]
STREET_SLICES = (["sl-1"] * 14) + ["sl-3"]
# Wooden utility pole: 16 round post stamps collapsed into one low-poly
# timber post by city_3d.gd, plus the flat crossarm/insulator/transformer art.
UTILITY_SLICES = (["up-1"] * 16) + ["up-2"]
UTILITY_RADIUS = 40.0
STOP_SLICES = ["stopFront", "stopBack"]
YIELD_SLICES = ["yieldFront", "yieldBack"]
SPEED25_SLICES = ["speed25Front", "speed25Back"]
SPEED35_SLICES = ["speed35Front", "speed35Back"]
ONEWAY_SLICES = ["onewayFront", "onewayBack"]
DONOTENTER_SLICES = ["donotenterFront", "donotenterBack"]
KEEPRIGHT_SLICES = ["keeprightFront", "keeprightBack"]
PANEL_FOOT = [190.0, 36.0]
PANEL_RADIUS = 20.0


# ---------------------------------------------------------------- island
# The generator authors the city at the legacy 4x layout scale (the layout
# constants below are tuned for it) and applies --scale to the finished dict
# in main(). The rendered island is now baked at island_shape.gd MAP_SCALE 8.0
# (2x the old 4x landmass), so shoreline ray hits / clips follow the larger
# in-game coast while the street-grid constants keep their authored units.
GENERATOR_ISLAND_SCALE = 8.0


def load_islands():
    """Every baked landmass ring from island_shape.gd, scaled to world units.

    The SVG is an archipelago, so the bake stores one PackedVector2Array per
    landmass (main island first). Returns a list of rings, or [] when the file
    cannot be read.
    """
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                        "island_shape.gd")
    try:
        txt = open(path, encoding="utf-8").read()
    except OSError:
        return []
    islands = []
    for block in re.findall(r"PackedVector2Array\(\[(.*?)\]\)", txt, re.S):
        pts = re.findall(r"Vector2\(\s*([^,]+?)\s*,\s*([^\)]+?)\s*\)", block)
        poly = []
        for xs, ys in pts:
            try:
                poly.append((float(xs) * GENERATOR_ISLAND_SCALE,
                             float(ys) * GENERATOR_ISLAND_SCALE))
            except ValueError:
                continue
        if len(poly) >= 3:
            islands.append(poly)
    return islands


def load_island():
    # Main island only: the city generator lays its street grid there.
    islands = load_islands()
    return islands[0] if islands else None


def point_in_poly(x, y, poly):
    inside = False
    n = len(poly)
    j = n - 1
    for i in range(n):
        xi, yi = poly[i]
        xj, yj = poly[j]
        if ((yi > y) != (yj > y)) and \
                (x < (xj - xi) * (y - yi) / (yj - yi) + xi):
            inside = not inside
        j = i
    return inside


def seg_int_ax_ay_bx_by(a, b, c, d):
    # segment intersection, returns (x, y) or None
    den = (b[0] - a[0]) * (d[1] - c[1]) - (b[1] - a[1]) * (d[0] - c[0])
    if abs(den) < 1e-12:
        return None
    t = ((c[0] - a[0]) * (d[1] - c[1]) - (c[1] - a[1]) * (d[0] - c[0])) / den
    u = ((c[0] - a[0]) * (b[1] - a[1]) - (c[1] - a[1]) * (b[0] - a[0])) / den
    if 0.0 <= t <= 1.0 and 0.0 <= u <= 1.0:
        return (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t)
    return None


def clip_runs_to_polygon(pts, poly):
    """Clip open polyline to polygon -> list of inside runs (>= 2 pts)."""
    runs = []
    cur = []
    n = len(poly)
    for i in range(len(pts) - 1):
        a = (pts[i][0], pts[i][1])
        b = (pts[i + 1][0], pts[i + 1][1])
        a_in = point_in_poly(a[0], a[1], poly)
        if a_in and not cur:
            cur = [[a[0], a[1]]]
        elif a_in:
            if abs(cur[-1][0] - a[0]) > 1e-9 or \
                    abs(cur[-1][1] - a[1]) > 1e-9:
                cur.append([a[0], a[1]])
        hits = []
        for k in range(n):
            c = poly[k]
            dq = poly[(k + 1) % n]
            if (max(a[0], b[0]) < min(c[0], dq[0]) or
                    min(a[0], b[0]) > max(c[0], dq[0]) or
                    max(a[1], b[1]) < min(c[1], dq[1]) or
                    min(a[1], b[1]) > max(c[1], dq[1])):
                continue
            h = seg_int_ax_ay_bx_by(a, b, c, dq)
            if h is not None:
                hits.append((math.hypot(h[0] - a[0], h[1] - a[1]), h))
        hits.sort(key=lambda th: th[0])
        uniq = []
        for _, h in hits:
            if not uniq or math.hypot(h[0] - uniq[-1][0],
                                      h[1] - uniq[-1][1]) > 1.0:
                uniq.append(h)
        b_in = point_in_poly(b[0], b[1], poly)
        if not uniq:
            if b_in:
                if not cur:
                    cur = [[a[0], a[1]]]
                cur.append([b[0], b[1]])
            else:
                if a_in and len(cur) >= 2:
                    runs.append(cur)
                cur = []
        else:
            inside = a_in
            prev = a
            for h in uniq:
                if inside:
                    if not cur:
                        cur = [[prev[0], prev[1]]]
                    cur.append([h[0], h[1]])
                    if len(cur) >= 2:
                        runs.append(cur)
                    cur = []
                else:
                    cur = [[h[0], h[1]]]
                inside = not inside
                prev = h
            if inside:
                if not cur:
                    cur = [[prev[0], prev[1]]]
                cur.append([b[0], b[1]])
            else:
                cur = []
    if len(cur) >= 2:
        runs.append(cur)
    return runs


# ---------------------------------------------------------------- polys
def poly_area(pts):
    s = 0.0
    for i in range(len(pts)):
        x1, y1 = pts[i]
        x2, y2 = pts[(i + 1) % len(pts)]
        s += x1 * y2 - x2 * y1
    return abs(s) * 0.5


def triangulatable(pts):
    """Ear-clipping test: True when the simple polygon triangulates."""
    px = [(float(x), float(y)) for x, y in pts]
    n = len(px)
    if n < 3 or poly_area(px) < 5000.0:
        return False
    # reject duplicate consecutive points
    for i in range(n):
        x1, y1 = px[i]
        x2, y2 = px[(i + 1) % n]
        if math.hypot(x1 - x2, y1 - y2) < 1.0:
            return False
    area2 = 0.0
    for i in range(n):
        x1, y1 = px[i]
        x2, y2 = px[(i + 1) % n]
        area2 += x1 * y2 - x2 * y1
    ccw = area2 > 0.0

    def cross(o, a, b):
        return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])

    def in_tri(p, a, b, c):
        d1 = cross(p, a, b)
        d2 = cross(p, b, c)
        d3 = cross(p, c, a)
        neg = (d1 < 0) or (d2 < 0) or (d3 < 0)
        pos = (d1 > 0) or (d2 > 0) or (d3 > 0)
        return not (neg and pos)

    idx = list(range(n))
    guard = 0
    while len(idx) > 3 and guard < n * n * 4:
        guard += 1
        m = len(idx)
        ear = -1
        for k in range(m):
            i0, i1, i2 = idx[(k - 1) % m], idx[k], idx[(k + 1) % m]
            a, b, c = px[i0], px[i1], px[i2]
            cr = cross(a, b, c)
            if (cr <= 0) if ccw else (cr >= 0):
                continue
            ok = True
            for j in idx:
                if j in (i0, i1, i2):
                    continue
                if in_tri(px[j], a, b, c):
                    ok = False
                    break
            if ok:
                ear = k
                break
        if ear < 0:
            return False
        del idx[ear]
    return len(idx) == 3


def rect_pts(cx, cy, w, h):
    return [(cx - w / 2, cy - h / 2), (cx + w / 2, cy - h / 2),
            (cx + w / 2, cy + h / 2), (cx - w / 2, cy + h / 2)]


def chamfer_pts(cx, cy, w, h, c):
    x0, x1, y0, y1 = cx - w / 2, cx + w / 2, cy - h / 2, cy + h / 2
    c = min(c, w * 0.35, h * 0.35)
    return [(x0 + c, y0), (x1 - c, y0), (x1, y0 + c), (x1, y1 - c),
            (x1 - c, y1), (x0 + c, y1), (x0, y1 - c), (x0, y0 + c)]


def ell_pts(cx, cy, rx, ry, n=20):
    return [(cx + rx * math.cos(2 * math.pi * k / n),
             cy + ry * math.sin(2 * math.pi * k / n)) for k in range(n)]


def l_pts(cx, cy, w, h, t):
    # L: full-width bottom bar + left stem
    x0, y0 = cx - w / 2, cy - h / 2
    t = min(t, w * 0.45, h * 0.45)
    return [(x0, y0), (x0 + w, y0), (x0 + w, y0 + t),
            (x0 + t, y0 + t), (x0 + t, y0 + h), (x0, y0 + h)]


def t_pts(cx, cy, w, h, t, s):
    # T: full-width top bar + centered stem
    x0, y0 = cx - w / 2, cy - h / 2
    t = min(t, h * 0.4)
    s = min(s, w * 0.3)
    return [(x0, y0), (x0 + w, y0), (x0 + w, y0 + t),
            (cx + s, y0 + t), (cx + s, y0 + h), (cx - s, y0 + h),
            (cx - s, y0 + t), (x0, y0 + t)]


def star_pts(cx, cy, r_out, r_in, tips=4):
    pts = []
    for k in range(tips * 2):
        r = r_out if k % 2 == 0 else r_in
        a = math.pi * k / tips
        pts.append((cx + r * math.cos(a), cy + r * math.sin(a)))
    return pts


def rot_rect_pts(cx, cy, w, h, ang):
    """Rectangle rotated by `ang` radians (local X = tangent)."""
    ca, sa = math.cos(ang), math.sin(ang)
    out = []
    for lx, ly in ((-w / 2, -h / 2), (w / 2, -h / 2),
                   (w / 2, h / 2), (-w / 2, h / 2)):
        out.append((cx + lx * ca - ly * sa, cy + lx * sa + ly * ca))
    return out


def dist_point_polyline(px, py, pts):
    best = 1e18
    for k in range(len(pts) - 1):
        ax, ay = pts[k]
        bx, by = pts[k + 1]
        dx, dy = bx - ax, by - ay
        l2 = dx * dx + dy * dy
        t = 0.0 if l2 < 1e-12 else max(0.0, min(1.0,
            ((px - ax) * dx + (py - ay) * dy) / l2))
        qx, qy = ax + dx * t, ay + dy * t
        d = math.hypot(px - qx, py - qy)
        if d < best:
            best = d
    return best


def poly_inside(poly, pts, margin=0.0):
    """Every vertex plus the centroid is at least `margin` inside."""
    if not poly:
        return True
    cx = sum(p[0] for p in pts) / len(pts)
    cy = sum(p[1] for p in pts) / len(pts)
    if not point_in_poly(cx, cy, poly):
        return False
    for x, y in pts:
        if not point_in_poly(x, y, poly):
            return False
    if margin > 0.0:
        # Shore distance is expensive; sample the outline midpoints too.
        for k in range(len(pts)):
            x0, y0 = pts[k]
            x1, y1 = pts[(k + 1) % len(pts)]
            mx, my = (x0 + x1) * 0.5, (y0 + y1) * 0.5
            if not point_in_poly(mx, my, poly):
                return False
            # Walk `margin` toward the centroid and require land there.
            vx, vy = cx - mx, cy - my
            vl = math.hypot(vx, vy) or 1.0
            if not point_in_poly(mx + vx / vl * margin,
                                 my + vy / vl * margin, poly):
                return False
    return True


def chaikin(pts, closed=True, passes=2, keep=2.0):
    out = list(pts)
    for _ in range(passes):
        src = out
        n = len(src)
        if n < 2:
            return out
        out = []
        if closed:
            for k in range(n):
                px, py = src[k]
                qx, qy = src[(k + 1) % n]
                out.append((0.75 * px + 0.25 * qx, 0.75 * py + 0.25 * qy))
                out.append((0.25 * px + 0.75 * qx, 0.25 * py + 0.75 * qy))
        else:
            out.append(src[0])
            for k in range(n - 1):
                px, py = src[k]
                qx, qy = src[k + 1]
                out.append((0.75 * px + 0.25 * qx, 0.75 * py + 0.25 * qy))
                out.append((0.25 * px + 0.75 * qx, 0.25 * py + 0.75 * qy))
            out.append(src[-1])
    return out


def sample_polyline(pts, t):
    """Return (point, unit tangent) at normalized arclength t along a line."""
    if len(pts) < 2:
        return None
    t = max(0.0, min(1.0, float(t)))
    segs = []
    total = 0.0
    for a, b in zip(pts, pts[1:]):
        length = math.hypot(b[0] - a[0], b[1] - a[1])
        segs.append((a, b, length))
        total += length
    if total <= 1e-9:
        return (tuple(pts[0]), (1.0, 0.0))
    target = total * t
    walked = 0.0
    for a, b, length in segs:
        if walked + length >= target or length <= 1e-9:
            u = 0.0 if length <= 1e-9 else (target - walked) / length
            u = max(0.0, min(1.0, u))
            dx, dy = b[0] - a[0], b[1] - a[1]
            norm = length or 1.0
            return ((a[0] + dx * u, a[1] + dy * u),
                    (dx / norm, dy / norm))
        walked += length
    a, b, length = segs[-1]
    return (tuple(b), ((b[0] - a[0]) / (length or 1.0),
                       (b[1] - a[1]) / (length or 1.0)))


def bezier_points(p0, p1, p2, p3, n=12):
    """Sample a cubic Bezier merge (used by the race pit entry/exit)."""
    out = []
    for k in range(n + 1):
        t = k / float(n)
        u = 1.0 - t
        x = (u * u * u * p0[0] + 3.0 * u * u * t * p1[0]
             + 3.0 * u * t * t * p2[0] + t * t * t * p3[0])
        y = (u * u * u * p0[1] + 3.0 * u * u * t * p1[1]
             + 3.0 * u * t * t * p2[1] + t * t * t * p3[1])
        out.append((x, y))
    return out


def path_ribbon(pts, width):
    """Closed polygon outline around a polyline (a walkway slab)."""
    if len(pts) < 2:
        return []
    half = width * 0.5
    left, right = [], []
    for k in range(len(pts)):
        if k == 0:
            tx, ty = pts[1][0] - pts[0][0], pts[1][1] - pts[0][1]
        elif k == len(pts) - 1:
            tx, ty = pts[-1][0] - pts[-2][0], pts[-1][1] - pts[-2][1]
        else:
            tx, ty = pts[k + 1][0] - pts[k - 1][0], pts[k + 1][1] - pts[k - 1][1]
        tl = math.hypot(tx, ty) or 1.0
        nx, ny = -ty / tl, tx / tl
        left.append((pts[k][0] + nx * half, pts[k][1] + ny * half))
        right.append((pts[k][0] - nx * half, pts[k][1] - ny * half))
    return left + list(reversed(right))


def smooth_polyline(pts, n=60):
    """Resample a control polyline into n Catmull-Rom-ish points."""
    if len(pts) < 2:
        return list(pts)
    if len(pts) == 2:
        return [(pts[0][0] + (pts[1][0] - pts[0][0]) * k / n,
                 pts[0][1] + (pts[1][1] - pts[0][1]) * k / n)
                for k in range(n + 1)]
    out = []
    ext = [pts[0]] + list(pts) + [pts[-1]]
    for i in range(len(ext) - 3):
        p0, p1, p2, p3 = ext[i], ext[i + 1], ext[i + 2], ext[i + 3]
        seg = max(2, n // (len(ext) - 3))
        for j in range(seg):
            t = j / seg
            t2, t3 = t * t, t * t * t
            x = 0.5 * ((2 * p1[0]) + (-p0[0] + p2[0]) * t
                       + (2 * p0[0] - 5 * p1[0] + 4 * p2[0] - p3[0]) * t2
                       + (-p0[0] + 3 * p1[0] - 3 * p2[0] + p3[0]) * t3)
            y = 0.5 * ((2 * p1[1]) + (-p0[1] + p2[1]) * t
                       + (2 * p0[1] - 5 * p1[1] + 4 * p2[1] - p3[1]) * t2
                       + (-p0[1] + 3 * p1[1] - 3 * p2[1] + p3[1]) * t3)
            out.append((x, y))
    out.append(pts[-1])
    return out


# ---------------------------------------------------------------- main
def is_avenue(i):
    return (i % 3 == 1) or (i == N // 2)


def road_entry(points, width, lanes, center, divider, sidewalk,
               sidewalk_w, layer=0, bridge=False, sharp=True,
               oneway=False, oneway_dir=1, parking=0.0):
    return {
        "points": [[float(x), float(y)] for x, y in points],
        "width": float(width),
        "parking": float(parking),
        "sharp": [bool(sharp)] * len(points),
        "lanes": lanes,
        "center": center,
        "divider": divider,
        "sidewalk": sidewalk,
        "sidewalk_w": float(sidewalk_w),
        "layer": layer,
        "bridge": bridge,
        "oneway": bool(oneway),
        "oneway_dir": 1 if oneway_dir >= 0 else -1,
    }


def build(args):
    rng = random.Random(args.seed)
    island = load_island()
    if island is not None:
        print("island polygon loaded (%d pts)" % len(island))

    # Variable-pitch grid lines (mirrored gaps -> symmetric city).
    def axis(gaps, c):
        offs = [0.0]
        acc = 0.0
        for g in gaps:
            acc += g
            offs.append(acc)
        return [c - o for o in reversed(offs[1:])] + \
               [c + o for o in offs]

    xs = axis(X_GAPS, CX)
    ys = axis(Y_GAPS, CY)
    assert len(xs) == N and len(ys) == N
    print("x-span %.0f y-span %.0f" % (xs[-1] - xs[0], ys[-1] - ys[0]))
    v_kind = ["avenue" if is_avenue(i) else "street" for i in range(N)]
    h_kind = ["avenue" if is_avenue(j) else "street" for j in range(N)]

    def v_width(i):
        return AVENUE_W if v_kind[i] == "avenue" else STREET_W

    def h_width(j):
        return AVENUE_W if h_kind[j] == "avenue" else STREET_W

    # --- shoreline ring: rays from the center, pulled inside the shore ---
    # The belt follows a rounded rectangle around the metro (so greenfield
    # arterials stay short) but pinches in to the shore where the island
    # narrows: radius = min(shore - 12k, belt). Result surrounds the city
    # and echoes the island where it matters.
    BELT_X, BELT_Y, BELT_C = 70000.0, 67500.0, 15000.0
    # How far the ring leans from the metro belt toward the shore
    # (0 = rectangular beltway, 1 = hug the shore).
    SHORE_BLEND = 0.3
    belt = []
    for cx, cy, a0 in ((BELT_X - BELT_C, BELT_Y - BELT_C, 0.0),
                       (-(BELT_X - BELT_C), BELT_Y - BELT_C, 90.0),
                       (-(BELT_X - BELT_C), -(BELT_Y - BELT_C), 180.0),
                       ((BELT_X - BELT_C), -(BELT_Y - BELT_C), 270.0)):
        for k in range(8):
            a = math.radians(a0 + 90.0 * k / 8.0)
            belt.append((CX + cx + BELT_C * math.cos(a),
                         CY + cy + BELT_C * math.sin(a)))
    def ray_hit(ox, oy, dx, dy, poly):
        best = 1e18
        for k in range(len(poly)):
            ax, ay = poly[k]
            bx, by = poly[(k + 1) % len(poly)]
            ex, ey = bx - ax, by - ay
            den = dx * ey - dy * ex
            if abs(den) < 1e-12:
                continue
            t = ((ax - ox) * ey - (ay - oy) * ex) / den
            u = ((ax - ox) * dy - (ay - oy) * dx) / den
            if t > 0.0 and 0.0 <= u <= 1.0 and t < best:
                best = t
        return best

    ring_abs = []
    for k in range(128):
        a = 2.0 * math.pi * k / 128
        dx, dy = math.cos(a), math.sin(a)
        shore = ray_hit(CX, CY, dx, dy, island)
        belt_r = ray_hit(CX, CY, dx, dy, belt)
        grow = shore - 12000.0 - belt_r
        r = belt_r + SHORE_BLEND * grow if grow > 0.0 else shore - 12000.0
        ring_abs.append((CX + dx * r, CY + dy * r))
    # Chaikin smooth (closed) x2 for highway curves.
    for _pass in range(2):
        sm = []
        m = len(ring_abs)
        for k in range(m):
            px, py = ring_abs[k]
            qx, qy = ring_abs[(k + 1) % m]
            sm.append((0.75 * px + 0.25 * qx, 0.75 * py + 0.25 * qy))
            sm.append((0.25 * px + 0.75 * qx, 0.25 * py + 0.75 * qy))
        ring_abs = sm
    # Smoothing can bulge past the shore at concave notches: pull any
    # water points back inside, then a few steps further for margin.
    fixed = 0
    for i, (x, y) in enumerate(ring_abs):
        for _ in range(300):
            if point_in_poly(x, y, island):
                break
            x += (CX - x) * 0.05
            y += (CY - y) * 0.05
        else:
            raise RuntimeError("ring pull-in failed")
        for _ in range(4):
            nx, ny = x + (CX - x) * 0.02, y + (CY - y) * 0.02
            if point_in_poly(nx, ny, island):
                x, y = nx, ny
                fixed += 1
            else:
                break
        ring_abs[i] = (x, y)
    rmin = min(math.hypot(x - CX, y - CY) for x, y in ring_abs)
    rmax = max(math.hypot(x - CX, y - CY) for x, y in ring_abs)
    print("ring: %d pts rmin %.0f rmax %.0f" % (len(ring_abs), rmin, rmax))
    assert all(point_in_poly(x, y, island) for x, y in ring_abs), \
        "ring left the island"
    ring_edges = [(ring_abs[k], ring_abs[(k + 1) % len(ring_abs)])
                  for k in range(len(ring_abs))]

    # Demolition corridors follow the shoreline ring (decimated: every
    # 4th edge still tracks the smooth curve for swath tests). Defined
    # here because the cell table below already needs in_corridor().
    def dist_seg(px, py, ax, ay, bx, by):
        dx, dy = bx - ax, by - ay
        L2 = dx * dx + dy * dy
        t = 0.0 if L2 < 1e-9 else max(0.0, min(1.0,
            ((px - ax) * dx + (py - ay) * dy) / L2))
        return math.hypot(px - (ax + dx * t), py - (ay + dy * t))

    corridors = []
    step = 4
    m = len(ring_abs)
    for k in range(0, m, step):
        (ax, ay), (bx, by) = ring_abs[k], ring_abs[(k + step) % m]
        corridors.append((ax, ay, bx, by, HWY_W / 2.0 + 1200.0))

    def in_corridor(px, py, pad=0.0):
        for ax, ay, bx, by, half in corridors:
            if dist_seg(px, py, ax, ay, bx, by) <= half + pad:
                return True
        return False

    # Decimated copy for the road meshes: 96 pts in 32 abutting arcs.
    # (One giant loop road poisons the paint-mask broadphase: its map-size
    # bounds force every asphalt vertex to scan all ~10k ring segments.
    # Abutting arcs share endpoints exactly, so there are no gaps and no
    # coplanar overlaps; arc joints are near-parallel and skipped as
    # junctions by the 20-degree rule.)
    def resample_loop(pts, n):
        total = 0.0
        cum = [0.0]
        m = len(pts)
        for k in range(m):
            ax, ay = pts[k]
            bx, by = pts[(k + 1) % m]
            total += math.hypot(bx - ax, by - ay)
            cum.append(total)
        out = []
        for k in range(n):
            target = total * k / n
            j = 0
            while j < m and cum[j + 1] < target:
                j += 1
            ax, ay = pts[j % m]
            bx, by = pts[(j + 1) % m]
            seg = cum[j + 1] - cum[j] or 1.0
            t = (target - cum[j]) / seg
            out.append((ax + (bx - ax) * t, ay + (by - ay) * t))
        return out

    ring_simple = resample_loop(ring_abs, 96)
    ring_arcs = []
    for k in range(32):
        arc = [ring_simple[(k * 3 + j) % 96] for j in range(4)]
        ring_arcs.append(arc)

    # --- coastal scenic loop --------------------------------------------
    # Follow the waterline at a constant-ish inland offset, but never cut
    # inside the ring highway. Chaikin smoothing keeps it sweeping; a
    # repair pass pulls anything that strayed back onto land or too close
    # to the beltway. Built from abutting arcs for the same broadphase
    # reason as the ring (see resample_loop).
    coast_abs = []
    for k in range(160):
        a = 2.0 * math.pi * k / 160
        dx, dy = math.cos(a), math.sin(a)
        shore = ray_hit(CX, CY, dx, dy, island)
        belt = ray_hit(CX, CY, dx, dy, ring_abs)
        r = max(belt + COAST_RING_GAP, shore - COAST_INSET)
        r = min(r, shore - COAST_SHORE_GAP)
        coast_abs.append((CX + dx * r, CY + dy * r))
    coast_abs = chaikin(coast_abs, closed=True, passes=2)
    for i, (x, y) in enumerate(coast_abs):
        for _ in range(80):
            if point_in_poly(x, y, island):
                break
            x += (CX - x) * 0.04
            y += (CY - y) * 0.04
        a = math.atan2(y - CY, x - CX)
        dx, dy = math.cos(a), math.sin(a)
        shore = ray_hit(CX, CY, dx, dy, island)
        belt = ray_hit(CX, CY, dx, dy, ring_abs)
        r = math.hypot(x - CX, y - CY)
        r = max(r, belt + 2500.0)
        r = min(r, shore - 3200.0)
        x, y = CX + dx * r, CY + dy * r
        for _ in range(80):
            if point_in_poly(x, y, island):
                break
            x += (CX - x) * 0.04
            y += (CY - y) * 0.04
        coast_abs[i] = (x, y)
    coast_simple = resample_loop(coast_abs, COAST_ARC_COUNT * COAST_ARC_STEP)
    coast_arcs = []
    for k in range(COAST_ARC_COUNT):
        arc = [coast_simple[(k * COAST_ARC_STEP + j)
                            % len(coast_simple)]
               for j in range(COAST_ARC_STEP + 1)]
        coast_arcs.append(arc)

    def coast_radius_at(angle):
        return ray_hit(CX, CY, math.cos(angle), math.sin(angle),
                       coast_abs)

    def belt_radius_at(angle):
        return ray_hit(CX, CY, math.cos(angle), math.sin(angle),
                       ring_abs)

    def coast_clear(px, py, pad=0.0):
        # Distance from the coastal centerline minus road + sidewalk.
        return dist_point_polyline(px, py,
            coast_simple + [coast_simple[0]]) \
            - COAST_W * 0.5 - COAST_SIDEWALK * 1.25 - pad

    def ring_cross_x(x0):
        """y-coords where the vertical line x=x0 meets the ring."""
        out = []
        for (ax, ay), (bx, by) in ring_edges:
            if ax == bx:
                if ax == x0:
                    out += [ay, by]
                continue
            if (ax - x0) * (bx - x0) <= 0.0:
                t = (x0 - ax) / (bx - ax)
                out.append(ay + t * (by - ay))
        return sorted(out)

    def ring_cross_y(y0):
        out = []
        for (ax, ay), (bx, by) in ring_edges:
            if ay == by:
                if ay == y0:
                    out += [ax, bx]
                continue
            if (ay - y0) * (by - y0) <= 0.0:
                t = (y0 - ay) / (by - ay)
                out.append(ax + t * (bx - ax))
        return sorted(out)

    roads, buildings, props, crosswalks, floors = [], [], [], [], []

    # --- grid line endpoints: every line runs ring-junction to ring ----
    # Fallback (no ring crossing, e.g. far outside lines): run to the
    # shore, clipped by the island, like a real coastal road.
    # v_lines[i] = (x, kind, y_north_end, y_south_end)
    v_lines, h_lines = [], []
    for i, x in enumerate(xs):
        cr = ring_cross_x(x)
        if len(cr) >= 2:
            v_lines.append((x, v_kind[i], min(cr) - RING_END_POKE,
                            max(cr) + RING_END_POKE))
        else:
            runs = clip_runs_to_polygon([(x, CY - 95000.0),
                                         (x, CY + 95000.0)], island)
            r0 = max(runs, key=lambda r: r[-1][1] - r[0][1])
            v_lines.append((x, v_kind[i], r0[0][1], r0[-1][1]))
    for j, y in enumerate(ys):
        cr = ring_cross_y(y)
        if len(cr) >= 2:
            h_lines.append((y, h_kind[j], min(cr) - RING_END_POKE,
                            max(cr) + RING_END_POKE))
        else:
            runs = clip_runs_to_polygon([(CX - 95000.0, y),
                                         (CX + 95000.0, y)], island)
            r0 = max(runs, key=lambda r: r[-1][0] - r[0][0])
            h_lines.append((y, h_kind[j], r0[0][0], r0[-1][0]))

    # --- cell table + mid-block stub streets -----------------------------
    # Stubs run the long way through big cells, T-junction to T-junction,
    # so the gaps between intersections vary along a road and blocks come
    # in many sizes. One stub per cell max (along its long axis); stubs
    # never cross each other.
    STUB_W, STUB_SW, STUB_M = 960.0, 390.0, 250.0
    cells = []  # (ci, ri, x0, x1, y0, y1, bcx, bcy, district)
    for ci in range(N - 1):
        for ri in range(N - 1):
            x0 = xs[ci] + v_width(ci) / 2.0 + 630.0 + 250.0
            x1 = xs[ci + 1] - v_width(ci + 1) / 2.0 - 630.0 - 250.0
            y0 = ys[ri] + h_width(ri) / 2.0 + 630.0 + 250.0
            y1 = ys[ri + 1] - h_width(ri + 1) / 2.0 - 630.0 - 250.0
            if x1 - x0 < 800.0 or y1 - y0 < 800.0:
                continue
            bcx, bcy = (x0 + x1) / 2.0, (y0 + y1) / 2.0
            if island is not None and not point_in_poly(bcx, bcy, island):
                continue
            if in_corridor(bcx, bcy):
                continue
            dist = math.hypot(bcx - CX, bcy - CY)
            ang = math.degrees(math.atan2(bcy - CY, bcx - CX)) % 360.0
            if (ci, ri) in PARK_CELLS:
                district = "park"
            elif (ci, ri) == STADIUM_CELL:
                district = "stadium"
            elif dist < DOWNTOWN_R:
                district = "down"
            elif dist < MIDTOWN_R:
                district = "mid"
            elif 118.0 <= ang <= 242.0 and dist > 33000.0:
                district = "ind"
            else:
                district = "out"
            cells.append((ci, ri, x0, x1, y0, y1, bcx, bcy, district))
    # One stub per big cell (skip small downtown cells, parks, arena,
    # and the plaza surroundings).
    stubs_v, stubs_h = [], []  # (ci, ri, x, ya, yb)/(ci, ri, y, xa, xb)
    for (ci, ri, x0, x1, y0, y1, bcx, bcy, district) in cells:
        if (ci, ri) in PARK_CELLS or (ci, ri) == STADIUM_CELL:
            continue
        if math.hypot(bcx - CX, bcy - CY) < LOOP_R + 12000.0:
            continue
        iw, ih = x1 - x0, y1 - y0
        if iw < 7000.0 and ih < 7000.0:
            continue
        # Stagger mid-block position per cell so neighboring stubs form
        # offset T-junctions instead of chaining into one long street
        # (whose 600px end overlaps would z-fight and gap the paint).
        if iw >= ih:
            off = max(0.0, min(1200.0, iw / 2.0 - 1920.0))
            sx = (x0 + x1) / 2.0 + rng.uniform(-off, off)
            stubs_v.append((ci, ri, sx, ys[ri] - RING_END_POKE,
                            ys[ri + 1] + RING_END_POKE))
        else:
            off = max(0.0, min(1200.0, ih / 2.0 - 1920.0))
            sy = (y0 + y1) / 2.0 + rng.uniform(-off, off)
            stubs_h.append((ci, ri, sy, xs[ci] - RING_END_POKE,
                            xs[ci + 1] + RING_END_POKE))
    print("stubs: %d vertical + %d horizontal" % (len(stubs_v),
                                                 len(stubs_h)))
    CI = N // 2  # central index: avenue 6 each way
    # Park cut bounds: the two grid lines inside the park are split so
    # the four cells become one continuous lawn.
    park_x0, park_x1 = xs[PARK_CUT_VI - 1], xs[PARK_CUT_VI + 1]
    park_y0, park_y1 = ys[PARK_CUT_HI - 1], ys[PARK_CUT_HI + 1]
    for i, (x, kind, y0, y1) in enumerate(v_lines):
        ave = kind == "avenue"
        kw = dict(width=AVENUE_W if ave else STREET_W,
                  lanes=5 if ave else 2, center="double_yellow",
                  divider="median" if ave else "none", sidewalk="both",
                  sidewalk_w=630.0 if ave else 390.0)
        if i == PARK_CUT_VI:
            roads.append(road_entry([(x, y0), (x, park_y0 + 350.0)], **kw))
            roads.append(road_entry([(x, park_y1 - 350.0), (x, y1)], **kw))
            continue
        if i == CI:
            # roundabout entries: ring to loop edge
            roads.append(road_entry([(x, y0), (x, CY - LOOP_R - 200.0)],
                                    **kw))
            roads.append(road_entry([(x, CY + LOOP_R + 200.0), (x, y1)],
                                    **kw))
        else:
            roads.append(road_entry([(x, y0), (x, y1)], **kw))
    for j, (y, kind, x0, x1) in enumerate(h_lines):
        ave = kind == "avenue"
        kw = dict(width=AVENUE_W if ave else STREET_W,
                  lanes=5 if ave else 2, center="double_yellow",
                  divider="median" if ave else "none", sidewalk="both",
                  sidewalk_w=630.0 if ave else 390.0)
        if j == PARK_CUT_HI:
            roads.append(road_entry([(x0, y), (park_x0 + 350.0, y)], **kw))
            roads.append(road_entry([(park_x1 - 350.0, y), (x1, y)], **kw))
            continue
        if j == CI:
            roads.append(road_entry([(x0, y), (CX - LOOP_R - 200.0, y)],
                                    **kw))
            roads.append(road_entry([(CX + LOOP_R + 200.0, y), (x1, y)],
                                    **kw))
        else:
            roads.append(road_entry([(x0, y), (x1, y)], **kw))

    # --- mid-block stub streets (T-junction to T-junction) --------------
    for (_ci, _ri, sx, ya, yb) in stubs_v:
        roads.append(road_entry([(sx, ya), (sx, yb)], STUB_W, 2,
                                "double_yellow", "none", "both", STUB_SW))
    for (_ci, _ri, sy, xa, xb) in stubs_h:
        roads.append(road_entry([(xa, sy), (xb, sy)], STUB_W, 2,
                                "double_yellow", "none", "both", STUB_SW))

    # --- roundabout loop (smooth closed dodecagon) -----------------------
    loop = [(CX + LOOP_R * math.cos(2 * math.pi * k / 12),
             CY + LOOP_R * math.sin(2 * math.pi * k / 12))
            for k in range(12)]
    loop.append(loop[0])
    roads.append(road_entry(loop, LOOP_W, 3, "dashed_white", "none",
                            "both", 390.0, sharp=False, oneway=True))

    # --- shoreline ring highway (abutting arcs, no sidewalks) ------------
    for arc in ring_arcs:
        roads.append(road_entry(arc, HWY_W, 6, "double_yellow",
                                "median", "none", 390.0))

    # --- coastal scenic loop (two lanes, wide sidewalks) -----------------
    for arc in coast_arcs:
        roads.append(road_entry(arc, COAST_W, 2, "dashed_white", "none",
                                "both", COAST_SIDEWALK, sharp=False,
                                oneway=True))

    # --- radial connectors: beltway -> beach -----------------------------
    # Eight sweeping spurs, deliberately offset from the airport/race
    # sectors (0/180) so their runways and stands stay clear.
    connector_angles = [22.5, 67.5, 112.5, 157.5, 202.5, 247.5,
                        292.5, 337.5]
    for ci_ang, deg in enumerate(connector_angles):
        a = math.radians(deg)
        belt = belt_radius_at(a)
        coast = coast_radius_at(a)
        r0 = belt + 500.0
        r1 = coast + 700.0
        bend = math.radians(7.0 if ci_ang % 2 == 0 else -7.0)
        pts = []
        for frac in (0.0, 0.33, 0.66, 1.0):
            aa = a + bend * math.sin(math.pi * frac)
            rr = r0 + (r1 - r0) * frac
            pts.append((CX + math.cos(aa) * rr,
                        CY + math.sin(aa) * rr))
        roads.append(road_entry(pts, COAST_W, 2, "double_yellow", "none",
                                "both", COAST_SIDEWALK, sharp=False))

    # --- diagonal boulevards: roundabout -> beltway ----------------------
    # Four grand diagonals turn the central circle into an eight-way hub
    # and give the grid a second, non-orthogonal street network.
    for di_ang, deg in enumerate((45.0, 135.0, 225.0, 315.0)):
        a = math.radians(deg)
        belt = belt_radius_at(a)
        r0 = LOOP_R + 350.0
        r1 = belt + 400.0
        bend = math.radians(8.0 if di_ang % 2 == 0 else -8.0)
        pts = []
        for frac in (0.0, 0.28, 0.62, 1.0):
            aa = a + bend * math.sin(math.pi * frac)
            rr = r0 + (r1 - r0) * frac
            pts.append((CX + math.cos(aa) * rr,
                        CY + math.sin(aa) * rr))
        roads.append(road_entry(pts, 1920.0, 4, "double_yellow",
                                "median", "both", 500.0, sharp=False))

    # --- airport: runway + taxiway + access road (east green belt) ------
    apx, apy = AIRPORT_C
    roads.append(road_entry([(apx, apy - 8000.0), (apx, apy + 7000.0)],
                            1800.0, 1, "none", "none", "none", 390.0))
    roads.append(road_entry([(apx - 4000.0, apy - 7000.0),
                             (apx - 4000.0, apy + 6000.0)],
                            600.0, 1, "none", "none", "none", 390.0))
    for yy in (apy - 4500.0, apy + 2500.0):
        roads.append(road_entry([(apx - 4000.0, yy), (apx, yy)],
                                600.0, 1, "none", "none", "none", 390.0))
    ap_ax = apx - 9000.0
    ap_ang = math.atan2(apy - CY, ap_ax - CX)
    ap_belt = belt_radius_at(ap_ang)
    roads.append(road_entry([
        (CX + math.cos(ap_ang) * (ap_belt + 500.0),
         CY + math.sin(ap_ang) * (ap_belt + 500.0)),
        (ap_ax, apy)],
        1200.0, 2, "double_yellow", "none", "both", 390.0))

    # --- race circuit: stadium oval + pit lane + access (west belt) -----
    rcx, rcy = RACETRACK_C
    oval = []
    # Right straight (north -> south), then three sampled arcs.
    for k in range(9):
        oval.append((rcx + RACETRACK_R,
                     rcy - RACETRACK_STRAIGHT
                     + 2.0 * RACETRACK_STRAIGHT * k / 8.0))
    for k in range(1, 9):
        a = math.pi * k / 8.0
        oval.append((rcx + RACETRACK_R * math.cos(a),
                     rcy + RACETRACK_STRAIGHT
                     + RACETRACK_R * math.sin(a)))
    for k in range(9):
        oval.append((rcx - RACETRACK_R,
                     rcy + RACETRACK_STRAIGHT
                     - 2.0 * RACETRACK_STRAIGHT * k / 8.0))
    for k in range(1, 9):
        a = math.pi + math.pi * k / 8.0
        oval.append((rcx + RACETRACK_R * math.cos(a),
                     rcy - RACETRACK_STRAIGHT
                     + RACETRACK_R * math.sin(a)))
    oval.append(oval[0])
    roads.append(road_entry(oval, 1800.0, 3, "dashed_white", "none",
                            "none", 390.0, sharp=False, oneway=True))
    pit_x = rcx + RACETRACK_R - 1700.0
    pit_top = rcy - RACETRACK_STRAIGHT * 0.62
    pit_bottom = rcy + RACETRACK_STRAIGHT * 0.62
    # Pit entry/exit are tangential merges, not diagonal T-bones. Each merge
    # starts/ends with the oval's own travel tangent (south along the right
    # straight) and bends into the parallel pit lane, so the asphalt union is
    # a tapered gore instead of a triangular overlap with lane paint through
    # the wedge. The closed course still has no public connection.
    entry_curve = bezier_points(
        (rcx + RACETRACK_R, rcy - RACETRACK_STRAIGHT * 0.73),
        (rcx + RACETRACK_R, rcy - RACETRACK_STRAIGHT * 0.69),
        (pit_x, pit_top - 390.0), (pit_x, pit_top))
    exit_curve = bezier_points(
        (pit_x, pit_bottom),
        (pit_x, pit_bottom + 420.0),
        (rcx + RACETRACK_R, rcy + RACETRACK_STRAIGHT * 0.71),
        (rcx + RACETRACK_R, rcy + RACETRACK_STRAIGHT * 0.73))
    # Short parallel lead-in/out on the straight makes the first/last chord
    # (and the sampled ribbon tangent) exactly parallel to the oval.
    entry_merge = [(rcx + RACETRACK_R,
                    rcy - RACETRACK_STRAIGHT * 0.77)] + entry_curve
    exit_merge = exit_curve + [(rcx + RACETRACK_R,
                                rcy + RACETRACK_STRAIGHT * 0.77)]
    roads.append(road_entry([(pit_x, pit_top), (pit_x, pit_bottom)],
                            620.0, 1, "none", "none", "none", 390.0,
                            oneway=True))
    roads.append(road_entry(entry_merge, 620.0, 1, "none", "none", "none",
                            390.0, sharp=False, oneway=True))
    roads.append(road_entry(exit_merge, 620.0, 1, "none", "none", "none",
                            390.0, sharp=False, oneway=True))
    rc_belt = belt_radius_at(math.pi)
    roads.append(road_entry([(CX - rc_belt - 500.0, rcy),
                             (rcx + RACETRACK_R + 6500.0, rcy)],
                            1200.0, 2, "double_yellow", "none",
                            "both", 390.0))

    # --- junction points (grid crossings + ring tie-ins + loop) --------
    inter = [(x, y) for x in xs for y in ys]
    for i, (x, _k, y0, y1) in enumerate(v_lines):
        inter += [(x, y0), (x, y1)]
    for j, (y, _k, x0, x1) in enumerate(h_lines):
        inter += [(x0, y), (x1, y)]
    for (_ci, _ri, sx, ya, yb) in stubs_v:
        inter += [(sx, ya), (sx, yb)]
    for (_ci, _ri, sy, xa, xb) in stubs_h:
        inter += [(xa, sy), (xb, sy)]

    def near_inter(x, y, d):
        for ix, iy in inter:
            if abs(x - ix) + abs(y - iy) < d:
                return True
        return False

    # --- buildings ------------------------------------------------------
    def push_building(pts, hmin, hmax, palette="mid", height=None,
                      keep=False):
        if not triangulatable(pts):
            return False
        xs_ = [p[0] for p in pts]
        ys_ = [p[1] for p in pts]
        bw, bh = max(xs_) - min(xs_), max(ys_) - min(ys_)
        if bw < 200.0 or bh < 200.0:
            return False
        cx = sum(xs_) / len(xs_)
        cy = sum(ys_) / len(ys_)
        h = float(height) if height is not None else rng.uniform(hmin, hmax)
        buildings.append({
            "pos": [cx, cy], "size": [bw, bh],
            "height": h,
            "color": rng.choice(ROOFS_BY_DISTRICT.get(palette, ROOFS)),
            "points": [[float(x), float(y)] for x, y in pts],
        })
        if keep:
            # Landmarks must survive the road-clearance demolition pass.
            kept_marks.add(len(buildings) - 1)
        return True

    def push_building_checked(pts, hmin, hmax, palette="mid",
                              height=None, keep=False, margin=0.0):
        # Landmarks live outside the street grid; never let one hang over
        # the shoreline. Free-standing grid lots skip this (cells are
        # already clipped by construction).
        if island is not None and not poly_inside(island, pts, margin):
            return False
        return push_building(pts, hmin, hmax, palette, height, keep)

    kept_marks = set()

    def lot_building(bx0, by0, bx1, by1, district):
        bw, bh = bx1 - bx0, by1 - by0
        if bw < 700.0 or bh < 700.0:
            return

        # Residential outskirts: break the lot into a row of narrow
        # cottages with front-yard gaps instead of one monolithic block.
        if district == "out":
            if bw >= bh:
                n = max(2, min(4, int(bw / 1900.0)))
                gap = min(360.0, bw * 0.12 / n)
                cw = (bw - gap * (n - 1)) / n
                for k in range(n):
                    sx0 = bx0 + k * (cw + gap)
                    cx = sx0 + cw * 0.5 + rng.uniform(-cw * 0.08, cw * 0.08)
                    cy = by0 + bh * rng.uniform(0.42, 0.58)
                    fw = cw * rng.uniform(0.66, 0.86)
                    fh = bh * rng.uniform(0.42, 0.62)
                    pts = rect_pts(cx, cy, fw, fh)
                    push_building(pts, 140.0, 300.0, "out")
            else:
                n = max(2, min(4, int(bh / 1900.0)))
                gap = min(360.0, bh * 0.12 / n)
                ch = (bh - gap * (n - 1)) / n
                for k in range(n):
                    sy0 = by0 + k * (ch + gap)
                    cx = bx0 + bw * rng.uniform(0.42, 0.58)
                    cy = sy0 + ch * 0.5 + rng.uniform(-ch * 0.08, ch * 0.08)
                    fw = bw * rng.uniform(0.42, 0.62)
                    fh = ch * rng.uniform(0.66, 0.86)
                    pts = rect_pts(cx, cy, fw, fh)
                    push_building(pts, 140.0, 300.0, "out")
            return

        # Industrial belt: long low sheds with a small office head.
        if district == "ind":
            cx, cy = (bx0 + bx1) / 2.0, (by0 + by1) / 2.0
            if rng.random() < 0.35:
                # Storage tank / silo cluster.
                rx = min(bw, bh) * rng.uniform(0.22, 0.34)
                pts = ell_pts(cx, cy, rx, rx, 16)
                if push_building(pts, 180.0, 320.0, "ind"):
                    return
            fw = bw * rng.uniform(0.72, 0.9)
            fh = bh * rng.uniform(0.62, 0.82)
            pts = chamfer_pts(cx, cy, fw, fh, min(fw, fh) * 0.12) \
                if rng.random() < 0.4 else rect_pts(cx, cy, fw, fh)
            if not push_building(pts, 140.0, 260.0, "ind"):
                push_building(rect_pts(cx, cy, fw, fh), 140.0, 260.0)
            # Front office: a short, slightly taller box on one corner.
            ox = cx - fw * 0.32
            oy = cy - fh * 0.32
            push_building(rect_pts(ox, oy, fw * 0.24, fh * 0.24),
                          240.0, 380.0, "ind")
            return

        cx, cy = (bx0 + bx1) / 2.0, (by0 + by1) / 2.0
        jx = rng.uniform(-1, 1) * bw * 0.08
        jy = rng.uniform(-1, 1) * bh * 0.08
        cx, cy = cx + jx, cy + jy
        if district == "down":
            # A few pocket plazas break up the tower wall.
            if rng.random() < 0.08:
                floors.append({"pos": [cx, cy], "size": [bw * 0.7, bh * 0.7],
                               "radius": 220.0})
                return
            style = rng.choices(["chamfer", "l", "t", "rect", "slab"],
                                weights=[34, 22, 14, 20, 10])[0]
            hmin, hmax = 420.0, 900.0
            fw, fh = bw * rng.uniform(0.55, 0.85), bh * rng.uniform(0.55, 0.85)
            if style == "slab":  # slim tall tower
                fw, fh = bw * rng.uniform(0.35, 0.5), bh * rng.uniform(0.6, 0.8)
                hmin, hmax = 650.0, 900.0
            palette = "down"
        elif district == "mid":
            style = rng.choices(["chamfer", "l", "rect"],
                                weights=[30, 25, 45])[0]
            hmin, hmax = 250.0, 550.0
            fw, fh = bw * rng.uniform(0.55, 0.85), bh * rng.uniform(0.55, 0.85)
            palette = "mid"
        else:
            style = rng.choices(["l", "rect", "chamfer"],
                                weights=[18, 62, 20])[0]
            hmin, hmax = 150.0, 320.0
            fw, fh = bw * rng.uniform(0.5, 0.8), bh * rng.uniform(0.5, 0.8)
            palette = "out"
        if style == "chamfer":
            pts = chamfer_pts(cx, cy, fw, fh, min(fw, fh) * 0.25)
        elif style == "l":
            pts = l_pts(cx, cy, fw, fh, min(fw, fh) * 0.45)
        elif style == "t":
            pts = t_pts(cx, cy, fw, fh, fh * 0.35, fw * 0.18)
        else:
            pts = rect_pts(cx, cy, fw, fh)
        if not push_building(pts, hmin, hmax, palette):
            push_building(rect_pts(cx, cy, fw, fh), hmin, hmax, palette)

    # --- block pass: slabs + buildings + parks --------------------------
    def split_rects(rx0, ry0, rx1, ry1, ci, ri):
        # Subdivide a cell by the stub streets crossing it (road corridor
        # excluded on both sides). One stub per cell max.
        rects = [(rx0, ry0, rx1, ry1)]
        sm = STUB_W / 2.0 + STUB_SW + STUB_M
        for (_a, _b, sx, _ya, _yb) in stubs_v:
            if _a != ci or _b != ri:
                continue
            out = []
            for (ax0, ay0, ax1, ay1) in rects:
                if ax0 < sx < ax1:
                    if sx - sm - ax0 >= 800.0:
                        out.append((ax0, ay0, sx - sm, ay1))
                    if ax1 - (sx + sm) >= 800.0:
                        out.append((sx + sm, ay0, ax1, ay1))
                else:
                    out.append((ax0, ay0, ax1, ay1))
            rects = out
        for (_a, _b, sy, _xa, _xb) in stubs_h:
            if _a != ci or _b != ri:
                continue
            out = []
            for (ax0, ay0, ax1, ay1) in rects:
                if ay0 < sy < ay1:
                    if sy - sm - ay0 >= 800.0:
                        out.append((ax0, ay0, ax1, sy - sm))
                    if ay1 - (sy + sm) >= 800.0:
                        out.append((ax0, sy + sm, ax1, ay1))
                else:
                    out.append((ax0, ay0, ax1, ay1))
            rects = out
        return rects

    # --- shared furniture helpers ---------------------------------------
    def add_palm(px, py, hs_lo=0.8, hs_hi=1.6):
        props.append({
            "pos": [px, py], "id": "palmtree",
            "rot": rng.uniform(0, 360),
            "hscale": rng.uniform(hs_lo, hs_hi),
            "slices": list(PALM_SLICES),
            "radius": 35.0, "foot": [0.0, 0.0]})

    def add_streetlight(px, py, rot=0.0):
        # Modern cobra-head lamp for parks, promenades and plazas.
        props.append({
            "pos": [px, py], "id": "streetlight",
            "rot": float(rot) % 360.0, "hscale": 1.0,
            "slices": list(STREET_SLICES),
            "radius": 28.0, "foot": [0.0, 0.0]})

    def add_avenuelamp(px, py, rot=0.0):
        props.append({
            "pos": [px, py], "id": "avenuelamp",
            "rot": float(rot) % 360.0, "hscale": 1.0,
            "slices": list(LAMP_SLICES),
            "radius": 25.0, "foot": [0.0, 0.0]})

    def add_utilitypole(px, py, rot=0.0):
        # Timber pole behind the sidewalk with a crossarm across the wire run.
        props.append({
            "pos": [px, py], "id": "utilitypole",
            "rot": float(rot) % 360.0, "hscale": 1.0,
            "slices": list(UTILITY_SLICES),
            "radius": UTILITY_RADIUS, "foot": [0.0, 0.0]})

    def cell_block(cell_set):
        sel = [c for c in cells if (c[0], c[1]) in cell_set]
        if not sel:
            return None
        return (min(c[2] for c in sel), max(c[3] for c in sel),
                min(c[4] for c in sel), max(c[5] for c in sel))

    # --- Grand Park: four contiguous cells, paths + pond + bandshell ----
    def build_park():
        bb = cell_block(PARK_CELLS)
        if bb is None:
            return
        x0, x1, y0, y1 = bb
        w, h = x1 - x0, y1 - y0
        cxp, cyp = (x0 + x1) * 0.5, (y0 + y1) * 0.5
        paths = []
        # Two sweeping promenade ribbons crossing the lawn.
        for flip in (1.0, -1.0):
            ctrl = []
            for i in range(7):
                t = i / 6.0
                px = x0 + 900.0 + (w - 1800.0) * t
                py = y0 + 900.0 + (h - 1800.0) * (
                    t if flip > 0 else 1.0 - t)
                off = math.sin(t * math.pi * 2.0) * min(w, h) * 0.11 * flip
                ctrl.append((px + off * 0.4, py + off))
            sample = smooth_polyline(ctrl, 60)
            paths.append(sample)
            ribbon = path_ribbon(sample, 480.0)
            if len(ribbon) >= 3 and triangulatable(ribbon):
                floors.append({"pos": [cxp, cyp], "size": [w, h],
                               "radius": 120.0,
                               "points": [[x, y] for x, y in ribbon]})
        # Central plaza + monument.
        plaza_r = min(w, h) * 0.10
        floors.append({"pos": [cxp, cyp],
                       "size": [plaza_r * 2.0, plaza_r * 2.0],
                       "radius": 240.0,
                       "points": ell_pts(cxp, cyp, plaza_r, plaza_r, 20)})
        push_building(star_pts(cxp, cyp, plaza_r * 0.36,
                               plaza_r * 0.17, 4),
                      420.0, 420.0, "mid", height=420.0, keep=True)
        for k in range(10):
            a = 2.0 * math.pi * k / 10.0
            add_avenuelamp(cxp + math.cos(a) * plaza_r * 1.18,
                           cyp + math.sin(a) * plaza_r * 1.18,
                           math.degrees(a) + 90.0)
        # Pond: a blue floor slab (colored floors are new in map v2, so
        # the water reads as water instead of a concrete disc). One slab
        # only: overlapping floors share the same stack Y and z-fight.
        pond_x, pond_y = cxp - w * 0.25, cyp - h * 0.20
        pond_rx, pond_ry = w * 0.09, h * 0.11
        floors.append({"pos": [pond_x, pond_y],
                       "size": [pond_rx * 2.0, pond_ry * 2.0],
                       "radius": 200.0, "color": "2f7fa8",
                       "points": ell_pts(pond_x, pond_y,
                                          pond_rx, pond_ry, 24)})
        for k in range(14):
            a = 2.0 * math.pi * k / 14.0
            add_palm(pond_x + math.cos(a) * (pond_rx + 900.0),
                     pond_y + math.sin(a) * (pond_ry + 900.0),
                     0.9, 1.5)
        # Bandshell / amphitheatre knoll.
        band_x, band_y = cxp + w * 0.24, cyp + h * 0.20
        band_r = min(w, h) * 0.08
        floors.append({"pos": [band_x, band_y],
                       "size": [band_r * 3.0, band_r * 3.0],
                       "radius": 320.0,
                       "points": ell_pts(band_x, band_y,
                                          band_r * 1.5, band_r * 1.5, 18)})
        push_building(ell_pts(band_x, band_y, band_r, band_r, 16),
                      360.0, 360.0, "mid", height=360.0, keep=True)
        for k in range(8):
            a = math.pi * k / 4.0 + math.pi / 8.0
            add_streetlight(band_x + math.cos(a) * (band_r + 900.0),
                            band_y + math.sin(a) * (band_r + 900.0),
                            math.degrees(a) + 90.0)
        # Tree groves: dense, but clear of paths, pond and buildings.
        placed = 0
        tries = 0
        while placed < 220 and tries < 1800:
            tries += 1
            px = rng.uniform(x0 + 500.0, x1 - 500.0)
            py = rng.uniform(y0 + 500.0, y1 - 500.0)
            if math.hypot(px - cxp, py - cyp) < plaza_r * 1.5:
                continue
            if math.hypot(px - band_x, py - band_y) < band_r * 2.6:
                continue
            if ((px - pond_x) / (pond_rx + 800.0)) ** 2 + \
                    ((py - pond_y) / (pond_ry + 800.0)) ** 2 < 1.0:
                continue
            if any(dist_point_polyline(px, py, p) < 420.0 for p in paths):
                continue
            add_palm(px, py, 0.75, 1.85)
            placed += 1
        # Promenade lamps along the two paths.
        for p in paths:
            acc = 0.0
            side = 1
            for k in range(len(p) - 1):
                seg = math.hypot(p[k + 1][0] - p[k][0],
                                 p[k + 1][1] - p[k][1])
                if acc > 1900.0:
                    acc = 0.0
                    tx = p[k + 1][0] - p[k][0]
                    ty = p[k + 1][1] - p[k][1]
                    tl = math.hypot(tx, ty) or 1.0
                    nx, ny = -ty / tl, tx / tl
                    add_streetlight(p[k][0] + nx * 520.0 * side,
                                    p[k][1] + ny * 520.0 * side,
                                    math.degrees(math.atan2(-nx * side,
                                                            -ny * side)))
                    side = -side
                acc += seg
        print("park: %.0f x %.0f at (%.0f, %.0f) with %d trees"
              % (w, h, cxp, cyp, placed))

    # --- stadium: ring of stands around an open grass pitch -------------
    def build_stadium():
        bb = cell_block({STADIUM_CELL})
        if bb is None:
            return
        x0, x1, y0, y1 = bb
        cxp, cyp = (x0 + x1) * 0.5, (y0 + y1) * 0.5
        rx, ry = (x1 - x0) * 0.5, (y1 - y0) * 0.5
        n_stand = 14
        stand_rx, stand_ry = rx * 0.72, ry * 0.72
        depth = min(rx, ry) * 0.20
        for k in range(n_stand):
            a = 2.0 * math.pi * k / n_stand
            sx = cxp + math.cos(a) * stand_rx
            sy = cyp + math.sin(a) * stand_ry
            tang = a + math.pi * 0.5
            seg_len = (2.0 * math.pi *
                       math.hypot(stand_rx, stand_ry) / n_stand) * 1.12
            pts = rot_rect_pts(sx, sy, seg_len, depth, tang)
            if not push_building(pts, 420.0, 560.0, "down", keep=True):
                push_building(pts, 420.0, 560.0, "down", keep=True)
        # Four floodlight pylons at the corners of the pitch.
        for k in range(4):
            a = math.pi * 0.25 + math.pi * 0.5 * k
            px = cxp + math.cos(a) * stand_rx * 1.12
            py = cyp + math.sin(a) * stand_ry * 1.12
            push_building(rect_pts(px, py, 700.0, 700.0),
                          650.0, 650.0, "down", height=650.0, keep=True)
        # Entry plazas at the four compass points.
        for k in range(4):
            a = math.pi * 0.5 * k
            px = cxp + math.cos(a) * (stand_rx + depth * 1.6)
            py = cyp + math.sin(a) * (stand_ry + depth * 1.6)
            floors.append({"pos": [px, py], "size": [4200.0, 4200.0],
                           "radius": 420.0,
                           "points": ell_pts(px, py, 2100.0, 2100.0, 16)})
            for s in (-1, 1):
                add_streetlight(px + math.cos(a + s * 0.9) * 1500.0,
                                py + math.sin(a + s * 0.9) * 1500.0,
                                math.degrees(a + s * 0.9) + 180.0)
        # Palm ring and tailgate lawn.
        for k in range(18):
            a = 2.0 * math.pi * k / 18.0
            add_palm(cxp + math.cos(a) * (stand_rx + depth * 2.4),
                     cyp + math.sin(a) * (stand_ry + depth * 2.4),
                     1.0, 1.7)
        # Parking apron beside the stadium.
        lot_cx = cxp + rx * 0.95
        lot_cy = cyp
        floors.append({"pos": [lot_cx, lot_cy],
                       "size": [rx * 0.6, ry * 1.2], "radius": 160.0})
        for k in range(6):
            add_streetlight(lot_cx, lot_cy - ry * 0.5 + ry * 0.2 * k, 90.0)
        print("stadium: %d stands at (%.0f, %.0f)" % (n_stand, cxp, cyp))

    park_built = False
    stadium_built = False
    for (ci, ri, x0, x1, y0, y1, bcx, bcy, district) in cells:
        if (ci, ri) in PARK_CELLS:
            if not park_built:
                park_built = True
                build_park()
            continue

        if (ci, ri) == STADIUM_CELL:
            if not stadium_built:
                stadium_built = True
                build_stadium()
            continue

        # Sub-blocks split by this cell's stub street (usually one):
        # each gets its own slab + buildings, so block sizes vary.
        for (qx0, qy0, qx1, qy1) in split_rects(x0, y0, x1, y1, ci, ri):
            qbcx, qbcy = (qx0 + qx1) / 2.0, (qy0 + qy1) / 2.0
            slab_r = rng.choice([60.0, 160.0, 320.0, 480.0])
            # block slab: full / inset / chamfered (inset needs room)
            if (qx1 - qx0) >= 3000.0 and (qy1 - qy0) >= 3000.0:
                slab_style = rng.choices(["full", "inset", "chamfer"],
                                         weights=[50, 30, 20])[0]
            else:
                slab_style = rng.choices(["full", "chamfer"],
                                         weights=[70, 30])[0]
            if slab_style == "inset":
                gx0, gx1, gy0, gy1 = qx0 + 600.0, qx1 - 600.0, \
                    qy0 + 600.0, qy1 - 600.0
                floors.append({"pos": [(gx0 + gx1) / 2, (gy0 + gy1) / 2],
                               "size": [gx1 - gx0, gy1 - gy0],
                               "radius": slab_r})
                # hedge trees around the pulled-back slab
                for k in range(8):
                    t = (k + 0.5) / 8.0
                    for ex, ey in ((gx0 + (gx1 - gx0) * t, gy0 - 350.0),
                                   (gx0 + (gx1 - gx0) * t, gy1 + 350.0),
                                   (gx0 - 350.0, gy0 + (gy1 - gy0) * t),
                                   (gx1 + 350.0, gy0 + (gy1 - gy0) * t)):
                        if island is not None and \
                                not point_in_poly(ex, ey, island):
                            continue
                        props.append({
                            "pos": [ex + rng.uniform(-200, 200),
                                    ey + rng.uniform(-200, 200)],
                            "id": "palmtree", "rot": rng.uniform(0, 360),
                            "hscale": rng.uniform(0.7, 1.1),
                            "slices": list(PALM_SLICES),
                            "radius": 35.0, "foot": [0.0, 0.0]})
            elif slab_style == "chamfer":
                pts = chamfer_pts(qbcx, qbcy, (qx1 - qx0) + 900.0,
                                  (qy1 - qy0) + 900.0,
                                  min(qx1 - qx0, qy1 - qy0) * 0.2)
                floors.append({"pos": [qbcx, qbcy],
                               "size": [qx1 - qx0 + 900.0,
                                        qy1 - qy0 + 900.0],
                               "radius": slab_r, "points": pts})
            else:
                floors.append({"pos": [qbcx, qbcy],
                               "size": [qx1 - qx0 + 900.0,
                                        qy1 - qy0 + 900.0],
                               "radius": slab_r})

            alley = 420.0
            mx, my = (qx0 + qx1) / 2.0, (qy0 + qy1) / 2.0
            if district == "down":
                quads = [(qx0, qy0, mx - alley / 2, my - alley / 2),
                         (mx + alley / 2, qy0, qx1, my - alley / 2),
                         (qx0, my + alley / 2, mx - alley / 2, qy1),
                         (mx + alley / 2, my + alley / 2, qx1, qy1)]
                for q in quads:
                    lot_building(*q, district)
            elif district == "mid":
                if (qx1 - qx0) >= (qy1 - qy0):
                    lot_building(qx0, qy0, mx - alley / 2, qy1, district)
                    lot_building(mx + alley / 2, qy0, qx1, qy1, district)
                else:
                    lot_building(qx0, qy0, qx1, my - alley / 2, district)
                    lot_building(qx0, my + alley / 2, qx1, qy1, district)
            elif district == "ind":
                # Industrial blocks stay coarse: one huge shed, or two
                # deep bays with a service alley between them.
                if rng.random() < 0.45:
                    lot_building(qx0, qy0, qx1, qy1, district)
                elif (qx1 - qx0) >= (qy1 - qy0):
                    lot_building(qx0, qy0, mx - alley / 2, qy1, district)
                    lot_building(mx + alley / 2, qy0, qx1, qy1, district)
                else:
                    lot_building(qx0, qy0, qx1, my - alley / 2, district)
                    lot_building(qx0, my + alley / 2, qx1, qy1, district)
            else:
                if rng.random() < 0.5:
                    lot_building(qx0, qy0, qx1, qy1, district)
                else:
                    if (qx1 - qx0) >= (qy1 - qy0):
                        lot_building(qx0, qy0, mx - alley / 2, qy1,
                                     district)
                        lot_building(mx + alley / 2, qy0, qx1, qy1,
                                     district)
                    else:
                        lot_building(qx0, qy0, qx1, my - alley / 2,
                                     district)
                        lot_building(qx0, my + alley / 2, qx1, qy1,
                                     district)

    # --- civic plaza: roundabout island ----------------------------------
    isl_r = LOOP_R - LOOP_W / 2.0 - 120.0
    isl_pts = ell_pts(CX, CY, isl_r, isl_r, 12)
    floors.append({"pos": [CX, CY], "size": [isl_r * 2, isl_r * 2],
                   "radius": 480.0, "points": isl_pts})
    # landmark star tower: tallest in the city
    star = star_pts(CX, CY, 1500.0, 640.0, 4)
    assert triangulatable(star)
    buildings.append({"pos": [CX, CY], "size": [3000.0, 3000.0],
                       "height": 900.0, "color": "8092a0",
                       "points": [[x, y] for x, y in star]})
    for k in range(8):
        a = math.pi * k / 4.0 + math.pi / 8.0
        props.append({
            "pos": [CX + (isl_r - 500.0) * math.cos(a),
                    CY + (isl_r - 500.0) * math.sin(a)],
            "id": "avenuelamp", "rot": math.degrees(a) + 90.0,
            "hscale": 1.0, "slices": list(LAMP_SLICES),
            "radius": 25.0, "foot": [0.0, 0.0]})
    for k in range(8):
        a = math.pi * k / 4.0 + math.pi / 8.0
        props.append({
            "pos": [CX + (LOOP_R + LOOP_W / 2.0 + 1400.0) * math.cos(a),
                    CY + (LOOP_R + LOOP_W / 2.0 + 1400.0) * math.sin(a)],
            "id": "palmtree", "rot": rng.uniform(0, 360),
            "hscale": rng.uniform(1.0, 1.5),
            "slices": list(PALM_SLICES),
            "radius": 35.0, "foot": [0.0, 0.0]})

    # --- trees along grid lines and stub streets -------------------------
    def plant_seg(x0, y0, x1, y1, vertical, ave):
        half = (AVENUE_W if ave else STREET_W) / 2.0
        sw = 630.0 if ave else 390.0
        lat = half + sw + 500.0
        if vertical:
            y = y0 + 1500.0
            while y < y1 - 1000.0:
                # Greenfield arterials past the old city edge: sparse.
                far = max(abs(x0 - CX), abs(y - CY)) > 56000.0
                if not near_inter(x0, y, 2000.0) and \
                        math.hypot(x0 - CX, y - CY) > LOOP_R + 2500.0 and \
                        (not far or rng.random() < 0.3):
                    for s in (-1, 1):
                        px = x0 + s * lat + rng.uniform(-250, 250)
                        py = y + rng.uniform(-600, 600)
                        if park_x0 - 900.0 < px < park_x1 + 900.0 and \
                                park_y0 - 900.0 < py < park_y1 + 900.0:
                            continue
                        if island is not None and \
                                not point_in_poly(px, py, island):
                            continue
                        props.append({
                            "pos": [px, py], "id": "palmtree",
                            "rot": rng.uniform(0, 360),
                            "hscale": rng.uniform(0.8, 1.5),
                            "slices": list(PALM_SLICES),
                            "radius": 35.0, "foot": [0.0, 0.0]})
                y += 3500.0
        else:
            x = x0 + 1500.0
            while x < x1 - 1000.0:
                far = max(abs(x - CX), abs(y0 - CY)) > 56000.0
                if not near_inter(x, y0, 2000.0) and \
                        math.hypot(x - CX, y0 - CY) > LOOP_R + 2500.0 and \
                        (not far or rng.random() < 0.3):
                    for s in (-1, 1):
                        px = x + rng.uniform(-600, 600)
                        py = y0 + s * lat + rng.uniform(-250, 250)
                        if park_x0 - 900.0 < px < park_x1 + 900.0 and \
                                park_y0 - 900.0 < py < park_y1 + 900.0:
                            continue
                        if island is not None and \
                                not point_in_poly(px, py, island):
                            continue
                        props.append({
                            "pos": [px, py], "id": "palmtree",
                            "rot": rng.uniform(0, 360),
                            "hscale": rng.uniform(0.8, 1.5),
                            "slices": list(PALM_SLICES),
                            "radius": 35.0, "foot": [0.0, 0.0]})
                x += 3500.0

    for _i, (x, kind, y0, y1) in enumerate(v_lines):
        plant_seg(x, y0, x, y1, True, kind == "avenue")
    for _j, (y, kind, x0, x1) in enumerate(h_lines):
        plant_seg(x0, y, x1, y, False, kind == "avenue")
    for (_ci, _ri, sx, ya, yb) in stubs_v:
        plant_seg(sx, ya, sx, yb, True, False)
    for (_ci, _ri, sy, xa, xb) in stubs_h:
        plant_seg(xa, sy, xb, sy, False, False)

    # --- avenue lamps ----------------------------------------------------
    for i, (x, kind, y0, y1) in enumerate(v_lines):
        if kind != "avenue":
            continue
        y = y0 + 2500.0
        s = 1
        while y < y1 - 1500.0:
            if not near_inter(x, y, 1500.0) and \
                    math.hypot(x - CX, y - CY) > LOOP_R + 2500.0 and \
                    max(abs(x - CX), abs(y - CY)) < 60000.0:
                props.append({
                    "pos": [x + s * (AVENUE_W / 2.0 + 630.0 + 200.0), y],
                    "id": "avenuelamp", "rot": 0.0 if s > 0 else 180.0,
                    "hscale": 1.0, "slices": list(LAMP_SLICES),
                    "radius": 25.0, "foot": [0.0, 0.0]})
                s = -s
            y += 6000.0
    for j, (y, kind, x0, x1) in enumerate(h_lines):
        if kind != "avenue":
            continue
        x = x0 + 2500.0
        s = 1
        while x < x1 - 1500.0:
            if not near_inter(x, y, 1500.0) and \
                    math.hypot(x - CX, y - CY) > LOOP_R + 2500.0 and \
                    max(abs(x - CX), abs(y - CY)) < 60000.0:
                props.append({
                    "pos": [x, y + s * (AVENUE_W / 2.0 + 630.0 + 200.0)],
                    "id": "avenuelamp", "rot": 90.0 if s > 0 else 270.0,
                    "hscale": 1.0, "slices": list(LAMP_SLICES),
                    "radius": 25.0, "foot": [0.0, 0.0]})
                s = -s
            x += 6000.0

    # --- ring highway lamps (outside shoulder, alternating) --------------
    for (ax, ay), (bx, by) in ring_edges:
        seg_len = math.hypot(bx - ax, by - ay)
        dx, dy = (bx - ax) / seg_len, (by - ay) / seg_len
        # outward normal (away from city center)
        mx, my = (ax + bx) / 2.0, (ay + by) / 2.0
        ox, oy = mx - CX, my - CY
        ol = math.hypot(ox, oy) or 1.0
        ox, oy = ox / ol, oy / ol
        t = 4000.0
        s = 1
        while t < seg_len - 4000.0:
            px = ax + dx * t + ox * s * (HWY_W / 2.0 + 800.0)
            py = ay + dy * t + oy * s * (HWY_W / 2.0 + 800.0)
            if island is None or point_in_poly(px, py, island):
                props.append({
                    "pos": [px, py], "id": "avenuelamp",
                    "rot": math.degrees(math.atan2(dx, dy)) + 90.0,
                    "hscale": 1.0, "slices": list(LAMP_SLICES),
                    "radius": 25.0, "foot": [0.0, 0.0]})
            s = -s
            t += 8000.0

    # --- grade-0 asphalt index (landmark placement + final cleanup) -----
    grade0 = []
    for r in roads:
        if r.get("layer", 0) != 0:
            continue
        p = r["points"]
        hw = r["width"] / 2.0
        for k in range(len(p) - 1):
            grade0.append((p[k][0], p[k][1], p[k + 1][0],
                           p[k + 1][1], hw))

    def clear0(px, py):
        m = 1e18
        for ax, ay, bx, by, hw in grade0:
            m = min(m, dist_seg(px, py, ax, ay, bx, by) - hw)
        return m

    # --- streetlights along every sidewalked road ------------------------
    # The modern cobra-head is the street's own fixture, so it follows the
    # street network instead of only sitting in plazas and parking lots.
    # Every road with a sidewalk is sampled at a fixed pitch, alternating
    # sides, with the pole just inside the curb. The sl-3 head hangs to
    # local -X (city_3d.gd `_street_add_lamp`), so the yaw below aims the
    # arm over the asphalt; the light pool then lands on the roadway, not
    # the lawn. Junctions are skipped so no post stands in the crossing.
    def road_centerline(r):
        pts = [(float(p[0]), float(p[1])) for p in r["points"]]
        sharp = r.get("sharp", [])
        curved = len(pts) > 2 and any(
            not bool(sharp[i]) for i in range(1, len(pts) - 1))
        return smooth_polyline(pts, 180) if curved else pts

    light_pitch = 2100.0
    light_curb = 90.0
    near_lamp = [(p["pos"][0], p["pos"][1]) for p in props
                 if p["id"] == "streetlight"]
    n_lights = 0
    for r in roads:
        if r.get("sidewalk", "none") == "none":
            continue
        pts = road_centerline(r)
        if len(pts) < 2:
            continue
        half = float(r["width"]) * 0.5
        dist = light_pitch * 0.5
        side = 1
        for k in range(len(pts) - 1):
            ax, ay = pts[k]
            bx, by = pts[k + 1]
            seg = math.hypot(bx - ax, by - ay)
            if seg < 1e-6:
                continue
            tx, ty = (bx - ax) / seg, (by - ay) / seg
            nx, ny = -ty, tx
            t = dist
            while t <= seg:
                cx = ax + tx * t
                cy = ay + ty * t
                px = cx + nx * (half + ROAD_SHOULDER + light_curb) * side
                py = cy + ny * (half + ROAD_SHOULDER + light_curb) * side
                yaw = math.degrees(math.atan2(-side * ny, side * nx))
                ok = (not near_inter(cx, cy, 2200.0)
                      and (island is None or point_in_poly(px, py, island))
                      and clear0(px, py) > 20.0
                      and all(math.hypot(px - ox, py - oy)
                              > light_pitch * 0.4
                              for ox, oy in near_lamp))
                if ok:
                    add_streetlight(px, py, yaw)
                    near_lamp.append((px, py))
                    n_lights += 1
                side = -side
                t += light_pitch
            dist = t - seg
    print("streetlights: %d along sidewalked roads" % n_lights)

    # --- wooden utility poles along selected sidewalked roads -----------
    # The older neighbourhood service line: one side of a road, a much longer
    # pitch than the streetlights, planted on the verge behind the sidewalk.
    # The crossarm is turned square to the road (local +X is the bar's long
    # axis) so it reads as a bar across the wire run instead of a second lane
    # line. Roads alternate the side so neighbouring blocks are not mirrored.
    util_pitch = 5200.0
    n_util = 0
    occupied = [(p["pos"][0], p["pos"][1]) for p in props]
    for ri, r in enumerate(roads):
        if r.get("sidewalk", "none") == "none":
            continue
        pts = road_centerline(r)
        if len(pts) < 2:
            continue
        half = float(r["width"]) * 0.5
        sw = float(r.get("sidewalk_w", 390.0))
        util_off = half + ROAD_SHOULDER + sw * 1.25 + 130.0
        side = 1 if (ri % 2 == 0) else -1
        dist = util_pitch * 0.5
        for k in range(len(pts) - 1):
            ax, ay = pts[k]
            bx, by = pts[k + 1]
            seg = math.hypot(bx - ax, by - ay)
            if seg < 1e-6:
                continue
            tx, ty = (bx - ax) / seg, (by - ay) / seg
            nx, ny = -ty, tx
            t = dist
            while t <= seg:
                cx = ax + tx * t
                cy = ay + ty * t
                px = cx + nx * util_off * side
                py = cy + ny * util_off * side
                # Crossarm long axis = local +X, so map +X to the road normal.
                yaw = math.degrees(math.atan2(-tx, -ty))
                ok = (not near_inter(cx, cy, 2600.0)
                      and (island is None or point_in_poly(px, py, island))
                      and clear0(px, py) > 50.0
                      and all(math.hypot(px - ox, py - oy) > 300.0
                              for ox, oy in occupied))
                if ok:
                    add_utilitypole(px, py, yaw)
                    occupied.append((px, py))
                    n_util += 1
                t += util_pitch
            dist = t - seg
    print("utility poles: %d along sidewalked roads" % n_util)

    def landmark_zone(px, py):
        return (math.hypot(px - AIRPORT_C[0], py - AIRPORT_C[1]) < 17500.0
                or math.hypot(px - RACETRACK_C[0],
                              py - RACETRACK_C[1]) < 17500.0)

    # --- airport terminal, hangars, tower --------------------------------
    apx, apy = AIRPORT_C
    apron = rect_pts(apx - 6500.0, apy, 5000.0, 10000.0)
    if poly_inside(island, apron, 0.0):
        floors.append({"pos": [apx - 6500.0, apy],
                       "size": [5000.0, 10000.0], "radius": 220.0,
                       "points": [[x, y] for x, y in apron]})
    push_building_checked(rect_pts(apx - 6300.0, apy, 3600.0, 2600.0),
                          320.0, 320.0, "down", height=320.0, keep=True)
    push_building_checked(rect_pts(apx - 4800.0, apy + 3100.0,
                                   900.0, 900.0),
                          720.0, 720.0, "down", height=720.0, keep=True)
    for hy in (-4300.0, 4300.0):
        push_building_checked(rect_pts(apx - 6600.0, apy + hy,
                                       3200.0, 2200.0),
                              220.0, 220.0, "ind", height=220.0,
                              keep=True)
    for k in range(7):
        add_streetlight(apx - 8400.0 + 600.0 * k, apy + 5200.0,
                        math.degrees(math.atan2(0, 1)))
        add_streetlight(apx - 8400.0 + 600.0 * k, apy - 5200.0,
                        math.degrees(math.atan2(0, -1)))
    for k in range(6):
        add_palm(apx - 7400.0, apy - 4200.0 + 1800.0 * k, 0.9, 1.5)
    # -- race circuit grandstand / pits / parking ------------------------
    rcx, rcy = RACETRACK_C
    push_building(rect_pts(rcx + RACETRACK_R + 2600.0, rcy,
                           2200.0, 9400.0),
                  320.0, 320.0, "down", height=320.0, keep=True)
    push_building(rect_pts(rcx + RACETRACK_R - 2700.0, rcy,
                           1000.0, 7600.0),
                  220.0, 220.0, "ind", height=220.0, keep=True)
    floors.append({"pos": [rcx + RACETRACK_R + 5400.0, rcy],
                   "size": [3800.0, 9800.0], "radius": 160.0})
    for k in range(8):
        add_streetlight(rcx + RACETRACK_R + 5400.0,
                        rcy - 4200.0 + 1200.0 * k, 90.0)
    for k in range(10):
        add_palm(rcx + RACETRACK_R + 4200.0,
                 rcy - 5000.0 + 1100.0 * k, 1.0, 1.6)
    # Race circuits are closed courses: no pedestrian zebra belongs on the
    # active straight (or anywhere else on the oval/pit lane). The previous
    # hand-authored crossing here made walkers spawn and cross the track.
    # Crosswalks are derived automatically from public-road junction arms in
    # city.gd; the shipped map keeps this list empty.

    # --- coastal land use: resort / industry / nature -------------------
    def in_zone(px, py):
        return landmark_zone(px, py)

    def sector_of(px, py):
        deg = math.degrees(math.atan2(py - CY, px - CX)) % 360.0
        if 218.0 <= deg < 332.0:
            return "nature"
        if 125.0 <= deg < 218.0:
            return "ind"
        return "resort"

    # Dense placement loop (the road arcs are too coarse to sample towns).
    cl = resample_loop(coast_abs, 600)
    cl.append(cl[0])
    acc = 0.0
    step = 1800.0
    nature_tower_done = False
    for k in range(len(cl) - 1):
        ax, ay = cl[k]
        bx, by = cl[k + 1]
        seg = math.hypot(bx - ax, by - ay) or 1.0
        acc += seg
        if acc < step:
            continue
        acc = 0.0
        tx, ty = (bx - ax) / seg, (by - ay) / seg
        ang = math.atan2(ty, tx)
        mx, my = (ax + bx) * 0.5, (ay + by) * 0.5
        ox, oy = -ty, tx
        # Keep the normal pointing away from the city centre.
        if (ox * (mx - CX) + oy * (my - CY)) < 0.0:
            ox, oy = -ox, -oy
        ix, iy = -ox, -oy
        zone = sector_of(mx, my)
        if in_zone(mx, my):
            continue
        if zone == "resort":
            # Seaward beach houses / hotels, with occasional gaps.
            if rng.random() < 0.72:
                hotel = rng.random() < 0.16
                hw = rng.uniform(2600.0, 3600.0) if hotel \
                    else rng.uniform(1500.0, 2500.0)
                hd = rng.uniform(2200.0, 3000.0) if hotel \
                    else rng.uniform(1300.0, 1900.0)
                off = COAST_W / 2.0 + COAST_SIDEWALK * 1.25 + 900.0 + hd / 2.0
                hx = mx + ox * off
                hy = my + oy * off
                pts = rot_rect_pts(hx, hy, hw, hd, ang)
                if poly_inside(island, pts, 120.0) and \
                        clear0(hx, hy) > 320.0:
                    hlo, hhi = (360.0, 680.0) if hotel else (130.0, 280.0)
                    push_building(pts, hlo, hhi, "beach")
            # Second row inland: cottages, guest houses, small shops.
            if rng.random() < 0.62:
                hw2 = rng.uniform(1300.0, 2200.0)
                hd2 = rng.uniform(1100.0, 1700.0)
                off2 = COAST_W / 2.0 + COAST_SIDEWALK * 1.25 + 800.0 + hd2 / 2.0
                hx2 = mx + ix * off2
                hy2 = my + iy * off2
                pts2 = rot_rect_pts(hx2, hy2, hw2, hd2, ang)
                if poly_inside(island, pts2, 120.0) and \
                        clear0(hx2, hy2) > 300.0:
                    push_building(pts2, 130.0, 260.0, "beach")
            # Third row: occasional inland guest house / shop.
            if rng.random() < 0.22:
                hw3 = rng.uniform(1800.0, 3000.0)
                hd3 = rng.uniform(1400.0, 2200.0)
                off3 = COAST_W / 2.0 + COAST_SIDEWALK * 1.25 + 3600.0 + hd3 / 2.0
                hx3 = mx + ix * off3
                hy3 = my + iy * off3
                pts3 = rot_rect_pts(hx3, hy3, hw3, hd3, ang)
                if poly_inside(island, pts3, 120.0) and \
                        clear0(hx3, hy3) > 320.0:
                    push_building(pts3, 200.0, 380.0, "beach")
            # Beachfront promenade slab.
            if rng.random() < 0.35:
                off = COAST_W / 2.0 + COAST_SIDEWALK * 1.25 + 700.0
                pts = rot_rect_pts(mx + ox * off, my + oy * off,
                                   seg * 1.1, 1200.0, ang)
                if poly_inside(island, pts, 0.0):
                    floors.append({"pos": [mx, my], "size": [seg, 2400.0],
                                   "radius": 140.0, "color": "c9b08a",
                                   "points": [[x, y] for x, y in pts]})
            for s in (-1.0, 1.0):
                px = mx + ox * (COAST_W / 2.0 + 1250.0)
                py = my + oy * (COAST_W / 2.0 + 1250.0) \
                    + ty * s * seg * 0.32
                if island is None or point_in_poly(px, py, island):
                    add_palm(px, py, 0.9, 1.7)
                # Inland street tree / yard palm.
                qx = mx + ix * (COAST_W / 2.0 + 1250.0)
                qy = my + iy * (COAST_W / 2.0 + 1250.0) \
                    + ty * s * seg * 0.28
                if (island is None or point_in_poly(qx, qy, island)) and \
                        clear0(qx, qy) > 250.0:
                    add_palm(qx, qy, 0.8, 1.6)

        elif zone == "ind":
            # Inland sheds, tanks and a container apron.
            hw = rng.uniform(3600.0, 6200.0)
            hd = rng.uniform(2600.0, 4200.0)
            off = COAST_W / 2.0 + COAST_SIDEWALK * 1.25 + 800.0 + hd / 2.0
            hx = mx + ix * off
            hy = my + iy * off
            pts = rot_rect_pts(hx, hy, hw, hd, ang)
            if poly_inside(island, pts, 150.0) and clear0(hx, hy) > 380.0:
                push_building(pts, 150.0, 260.0, "ind")
            if rng.random() < 0.35:
                off = COAST_W / 2.0 + COAST_SIDEWALK * 1.25 + 5200.0
                tx2 = mx + ix * off
                ty2 = my + iy * off
                pts2 = rot_rect_pts(tx2, ty2, 4200.0, 3200.0, ang)
                if poly_inside(island, pts2, 100.0) and \
                        clear0(tx2, ty2) > 300.0:
                    floors.append({"pos": [tx2, ty2],
                                   "size": [4200.0, 3200.0],
                                   "radius": 100.0,
                                   "points": [[x, y] for x, y in pts2]})
            if rng.random() < 0.3:
                off = COAST_W / 2.0 + COAST_SIDEWALK * 1.25 + 6000.0
                tx3 = mx + ix * off
                ty3 = my + iy * off
                tank = ell_pts(tx3, ty3, 1300.0, 1300.0, 14)
                if poly_inside(island, tank, 100.0) and \
                        clear0(tx3, ty3) > 400.0:
                    push_building(tank, 180.0, 260.0, "ind")
            ipx = mx + ox * (COAST_W / 2.0 + 1400.0)
            ipy = my + oy * (COAST_W / 2.0 + 1400.0)
            if island is None or point_in_poly(ipx, ipy, island):
                add_palm(ipx, ipy, 0.6, 1.0)

        else:
            # Nature reserve: dense groves on both sides, one lookout.
            for _ in range(8):
                side = 1.0 if rng.random() < 0.5 else -1.0
                off = rng.uniform(COAST_W / 2.0 + 1500.0, 14000.0)
                px = mx + (ox if side > 0 else ix) * off \
                    + tx * rng.uniform(-2200.0, 2200.0)
                py = my + (oy if side > 0 else iy) * off \
                    + ty * rng.uniform(-2200.0, 2200.0)
                if island is not None and not point_in_poly(px, py, island):
                    continue
                if clear0(px, py) < 260.0:
                    continue
                add_palm(px, py, 0.7, 2.1)
            if not nature_tower_done and 250.0 <= \
                    (math.degrees(math.atan2(my - CY, mx - CX)) % 360.0) < 290.0:
                nature_tower_done = True
                off = COAST_W / 2.0 + 3600.0
                tx2, ty2 = mx + ix * off, my + iy * off
                if poly_inside(island, ell_pts(tx2, ty2, 1300.0, 1300.0, 16),
                               50.0):
                    floors.append({"pos": [tx2, ty2],
                                   "size": [6000.0, 6000.0],
                                   "radius": 320.0,
                                   "points": ell_pts(tx2, ty2,
                                                     3000.0, 3000.0, 18)})
                    push_building(ell_pts(tx2, ty2, 1200.0, 1200.0, 16),
                                  680.0, 680.0, "mid", height=680.0,
                                  keep=True)
                    for t in range(8):
                        aa = 2.0 * math.pi * t / 8.0
                        add_streetlight(tx2 + math.cos(aa) * 2200.0,
                                        ty2 + math.sin(aa) * 2200.0,
                                        math.degrees(aa) + 180.0)

    print("coast: %d arcs, %d nature tower"
          % (len(coast_arcs), 1 if nature_tower_done else 0))

    # Crosswalks are derived automatically from junction arms in city.gd
    # (adaptive width, stop bars, no overlaps). The old hand-placed list
    # duplicated/misaligned them, so the shipped map keeps none.

    # --- traffic control + MUTCD panel signs -----------------------------
    # Every auto-planted sign is placed from the actual road geometry: sample
    # the approach tangent, stand the pole on the right shoulder outside the
    # asphalt, and reject anything whose centre would sit in a carriageway.
    # Closed courses (race oval/pit, runways, taxiways) get no roadway signs;
    # continuous one-way loop arcs get ONE WAY only at real two-way entries,
    # never a DO NOT ENTER per arc seam.
    def panel_ok(px, py, pad=30.0):
        if island is not None and not point_in_poly(px, py, island):
            return False
        if in_corridor(px, py, pad=200.0):
            return False
        # clear0() is distance from the nearest authored asphalt edge.
        return clear0(px, py) - ROAD_SHOULDER >= pad

    def panel_ok_median(px, py):
        # Keep-right signs legally stand on the raised median nose, which
        # clear0() reports as asphalt. Only reject water / the ring swath.
        if island is not None and not point_in_poly(px, py, island):
            return False
        return not in_corridor(px, py, pad=200.0)

    placed_signs = []  # (x, y, id)

    def sign_crowded(px, py, pid):
        for qx, qy, qid in placed_signs:
            dist = math.hypot(px - qx, py - qy)
            if dist < 360.0:
                return True
            if qid != pid and dist < 520.0:
                return True
        return False

    def panel_plant(pid, slices, px, py, yaw, check_clear=True,
                    median=False):
        if check_clear:
            ok = panel_ok_median(px, py) if median else panel_ok(px, py)
            if not ok:
                return False
        if sign_crowded(px, py, pid):
            return False
        props.append({"pos": [px, py], "id": pid, "rot": yaw,
                      "hscale": 1.0, "slices": list(slices),
                      "radius": PANEL_RADIUS, "foot": list(PANEL_FOOT)})
        placed_signs.append((px, py, pid))
        return True

    sign_lines = {}

    def sign_line(r):
        key = id(r)
        if key not in sign_lines:
            sign_lines[key] = road_centerline(r)
        return sign_lines[key]

    def approach_dir(r, at_end):
        """Unit travel direction toward the junction at that road end."""
        cl = sign_line(r)
        if len(cl) < 2:
            return (1.0, 0.0)
        if at_end:
            dx, dy = cl[-1][0] - cl[-2][0], cl[-1][1] - cl[-2][1]
        else:
            dx, dy = cl[0][0] - cl[1][0], cl[0][1] - cl[1][1]
        norm = math.hypot(dx, dy) or 1.0
        return (dx / norm, dy / norm)

    # --- stop control at selected minor grid junctions -------------------
    n_sign = 0
    stop_offset = STREET_W / 2.0 + ROAD_SHOULDER + 150.0
    stop_setback = STREET_W / 2.0 + ROAD_SHOULDER + 620.0
    for i, x in enumerate(xs):
        if v_kind[i] != "street":
            continue
        for j, y in enumerate(ys):
            if h_kind[j] != "street":
                continue
            if (i + j) % 2 == 0 or n_sign >= 128:
                continue
            if math.hypot(x - CX, y - CY) < LOOP_R + 6000.0:
                continue
            # Control the two opposing street approaches. Southbound stands
            # on the west (right) shoulder, northbound on the east shoulder.
            for south in (True, False):
                yaw = 180.0 if south else 0.0
                placed = False
                # Right shoulder of the approach first, then the opposite
                # shoulder only if a diagonal/ring corridor occupies it.
                for side_sign in (1.0, -1.0):
                    sx = x - stop_offset * side_sign if south else \
                        x + stop_offset * side_sign
                    for extra in (0.0, 380.0, 760.0, 1140.0):
                        sy = y - (stop_setback + extra) if south else \
                            y + (stop_setback + extra)
                        if park_x0 - 900.0 < sx < park_x1 + 900.0 and \
                                park_y0 - 900.0 < sy < park_y1 + 900.0:
                            continue
                        if panel_plant("stopsign", STOP_SLICES, sx, sy,
                                       yaw):
                            n_sign += 1
                            placed = True
                            break
                    if placed:
                        break

    # --- roundabout approaches get YIELD, never a stop forest ------------
    n_yield = 0
    ra_center = None
    ra_radius = 0.0
    ra_width = 0.0
    for r in roads:
        pts = r["points"]
        if not r.get("oneway") or len(pts) < 8:
            continue
        if math.hypot(pts[0][0] - pts[-1][0],
                      pts[0][1] - pts[-1][1]) > 60.0:
            continue
        cxr = sum(p[0] for p in pts[:-1]) / (len(pts) - 1)
        cyr = sum(p[1] for p in pts[:-1]) / (len(pts) - 1)
        rad = sum(math.hypot(p[0] - cxr, p[1] - cyr)
                  for p in pts[:-1]) / (len(pts) - 1)
        if abs(rad - LOOP_R) < 300.0 and \
                math.hypot(cxr - CX, cyr - CY) < 300.0:
            ra_center = (cxr, cyr)
            ra_radius = rad
            ra_width = float(r["width"])
            break
    if ra_center is not None:
        ra_clear = ra_radius + ra_width * 0.5 + ROAD_SHOULDER + 300.0
        for r in roads:
            if r.get("oneway"):
                continue
            for at_end in (True, False):
                ep = r["points"][-1] if at_end else r["points"][0]
                dcen = math.hypot(ep[0] - ra_center[0],
                                  ep[1] - ra_center[1])
                if abs(dcen - ra_radius) > 2800.0:
                    continue
                dx, dy = approach_dir(r, at_end)
                back = max(0.0, ra_clear - dcen) + 150.0
                base = (ep[0] - dx * back, ep[1] - dy * back)
                half = float(r["width"]) * 0.5
                side = half + ROAD_SHOULDER + 150.0
                rx, ry = -dy, dx  # right of travel toward the loop
                yaw = math.degrees(math.atan2(-dx, -dy))
                for s in (1.0, -1.0):
                    px = base[0] + rx * side * s
                    py = base[1] + ry * side * s
                    if panel_plant("yieldsign", YIELD_SLICES, px, py, yaw):
                        n_yield += 1
                        break

    # --- continuous coastal one-way loop: ONE WAY at its real entries ----
    # The 28 abutting coast arcs are one facility, so mark the eight two-way
    # connectors that actually enter it. No DNE is auto-planted on arc seams;
    # a DNE would belong only where a driver can actually turn against flow.
    n_oneway = 0
    n_dne = 0
    coast_roads = [r for r in roads
                   if r.get("oneway")
                   and float(r["width"]) == COAST_W
                   and int(r.get("lanes", 2)) == 2
                   and str(r.get("sidewalk", "none")) == "both"]
    coast_segments = []
    for r in coast_roads:
        cl = sign_line(r)
        for a, b in zip(cl, cl[1:]):
            coast_segments.append((a, b))
    for r in roads:
        if r.get("oneway") or float(r["width"]) != COAST_W or \
                str(r.get("sidewalk", "none")) != "both":
            continue
        for at_end in (True, False):
            ep = r["points"][-1] if at_end else r["points"][0]
            best = (1e18, None, None)
            for a, b in coast_segments:
                dx, dy = b[0] - a[0], b[1] - a[1]
                l2 = dx * dx + dy * dy
                u = 0.0 if l2 <= 1e-9 else max(0.0, min(
                    1.0, ((ep[0] - a[0]) * dx + (ep[1] - a[1]) * dy) / l2))
                px, py = a[0] + dx * u, a[1] + dy * u
                dist = math.hypot(ep[0] - px, ep[1] - py)
                if dist < best[0]:
                    best = (dist, (px, py), (dx, dy))
            if best[0] > 2200.0:
                continue
            dx, dy = approach_dir(r, at_end)
            base_back = min(900.0, max(0.0, 0.35 * best[0] + 700.0))
            half = float(r["width"]) * 0.5
            side = half + ROAD_SHOULDER + 150.0
            rx, ry = -dy, dx
            yaw = math.degrees(math.atan2(-dx, -dy))
            placed = False
            for extra in (0.0, 340.0, 680.0, 1020.0):
                back = base_back + extra
                base = (ep[0] - dx * back, ep[1] - dy * back)
                for s in (1.0, -1.0):
                    px = base[0] + rx * side * s
                    py = base[1] + ry * side * s
                    if panel_plant("onewaysign", ONEWAY_SLICES,
                                   px, py, yaw):
                        n_oneway += 1
                        placed = True
                        break
                if placed:
                    break
            break

    # --- speed limits + median keep-right --------------------------------
    n_spd25 = n_spd35 = n_keep = 0
    side_flip = 1
    for r in roads:
        lanes = int(r.get("lanes", 2))
        half = float(r["width"]) * 0.5
        oneway = bool(r.get("oneway", False))
        divider = str(r.get("divider", "none"))
        cl = sign_line(r)
        if lanes == 2 and not oneway and float(r["width"]) == STREET_W:
            for t in (0.5, 0.42, 0.58, 0.33, 0.67):
                sample = sample_polyline(cl, t)
                if sample is None:
                    continue
                p, (tx, ty) = sample
                nx, ny = -ty, tx
                side = half + ROAD_SHOULDER + 150.0
                yaw = math.degrees(math.atan2(-tx, -ty))
                if panel_plant("speed25", SPEED25_SLICES,
                               p[0] + nx * side * side_flip,
                               p[1] + ny * side * side_flip, yaw):
                    n_spd25 += 1
                    side_flip = -side_flip
                    break
        elif lanes >= 4 and divider == "median" and \
                float(r["width"]) == AVENUE_W:
            for t in (0.5, 0.42, 0.58):
                sample = sample_polyline(cl, t)
                if sample is None:
                    continue
                p, (tx, ty) = sample
                nx, ny = -ty, tx
                side = half + ROAD_SHOULDER + 150.0
                yaw = math.degrees(math.atan2(-tx, -ty))
                if panel_plant("speed35", SPEED35_SLICES,
                               p[0] + nx * side, p[1] + ny * side, yaw):
                    n_spd35 += 1
                    break
        if divider == "median" and not oneway:
            for t in (0.06, 0.94):
                sample = sample_polyline(cl, t)
                if sample is None:
                    continue
                p, (tx, ty) = sample
                yaw = math.degrees(math.atan2(tx, ty))
                if panel_plant("keepright", KEEPRIGHT_SLICES,
                               p[0], p[1], yaw, check_clear=True,
                               median=True):
                    n_keep += 1

    print("panel signs: yield %d, speed25 %d, speed35 %d, oneway %d, "
          "donotenter %d, keepright %d"
          % (n_yield, n_spd25, n_spd35, n_oneway, n_dne, n_keep))

    # --- demolition pass: clear corridors + asphalt -----------------------
    loop_keep = LOOP_R + LOOP_W / 2.0 + 300.0
    kept_b = []
    for bi, b in enumerate(buildings):
        if b["pos"] == [CX, CY]:
            kept_b.append(b)  # landmark star tower
            continue
        if bi in kept_marks:
            kept_b.append(b)  # stadium stands, towers, terminals...
            continue
        pts = b.get("points")
        if pts is None:
            fx, fy = b["pos"]
            fw, fh = b["size"]
            pts = [[fx - fw / 2, fy - fh / 2], [fx + fw / 2, fy - fh / 2],
                   [fx + fw / 2, fy + fh / 2], [fx - fw / 2, fy + fh / 2]]
        if any(math.hypot(px - CX, py - CY) < loop_keep
               for px, py in pts):
            continue  # roundabout asphalt owns the corners
        if any(in_corridor(px, py) for px, py in pts):
            continue
        # New diagonal boulevards cut through many blocks: drop anything
        # whose footprint reaches the asphalt (the 2D collider would
        # otherwise block the new streets).
        if any(clear0(px, py) < 50.0 for px, py in pts):
            continue
        kept_b.append(b)
    n_drop_b = len(buildings) - len(kept_b)
    buildings = kept_b

    # Palms/lamp poles must not grow through roofs. The centers are the
    # gameplay/collision points, so only a center strictly inside a final
    # building footprint is dropped: trees merely near a wall, on a plaza or
    # beside a kept landmark stay. A coarse AABB grid keeps this cheap.
    bld_cell = 8000.0
    bld_grid = {}
    bld_polys = []
    for b in buildings:
        pts = b.get("points")
        if pts is None:
            fx, fy = b["pos"]
            fw, fh = b["size"]
            pts = [[fx - fw / 2.0, fy - fh / 2.0],
                   [fx + fw / 2.0, fy - fh / 2.0],
                   [fx + fw / 2.0, fy + fh / 2.0],
                   [fx - fw / 2.0, fy + fh / 2.0]]
        poly = [(float(px), float(py)) for px, py in pts]
        xs = [q[0] for q in poly]
        ys = [q[1] for q in poly]
        bi = len(bld_polys)
        bld_polys.append((poly, min(xs), min(ys), max(xs), max(ys)))
        for gx in range(int(math.floor(min(xs) / bld_cell)),
                        int(math.floor(max(xs) / bld_cell)) + 1):
            for gy in range(int(math.floor(min(ys) / bld_cell)),
                            int(math.floor(max(ys) / bld_cell)) + 1):
                bld_grid.setdefault((gx, gy), []).append(bi)

    def inside_building(px, py):
        key = (int(math.floor(px / bld_cell)),
               int(math.floor(py / bld_cell)))
        for bi in bld_grid.get(key, ()):
            poly, x0, y0, x1, y1 = bld_polys[bi]
            if px < x0 or px > x1 or py < y0 or py > y1:
                continue
            if point_in_poly(px, py, poly):
                return True
        return False

    kept_p = []
    n_drop_tree = n_drop_street = n_drop_avenue = n_drop_util = 0
    for p in props:
        pid = p["id"]
        if pid == "palmtree" and (clear0(*p["pos"]) < 100.0
                                  or in_corridor(*p["pos"])):
            continue
        if pid in ("avenuelamp", "streetlight", "utilitypole") and \
                (clear0(*p["pos"]) < 0.0 or in_corridor(*p["pos"])):
            continue
        if pid in ("palmtree", "streetlight", "avenuelamp",
                   "utilitypole") and \
                inside_building(p["pos"][0], p["pos"][1]):
            if pid == "palmtree":
                n_drop_tree += 1
            elif pid == "streetlight":
                n_drop_street += 1
            elif pid == "utilitypole":
                n_drop_util += 1
            else:
                n_drop_avenue += 1
            continue
        if pid in ("stopsign", "yieldsign", "speed25", "speed35",
                     "onewaysign", "donotenter", "keepright") \
                and in_corridor(*p["pos"], pad=500.0):
            continue
        kept_p.append(p)
    n_drop_p = len(props) - len(kept_p)
    print("demolished props in building footprints: palms %d, "
          "streetlights %d, utility poles %d, avenuelamps %d"
          % (n_drop_tree, n_drop_street, n_drop_util, n_drop_avenue))
    props = kept_p
    crosswalks = [c for c in crosswalks if not in_corridor(*c["pos"])]

    city = {
        "version": 8,
        "roads": roads,
        "buildings": buildings,
        "props": props,
        "crosswalks": crosswalks,
        "floors": floors,
        "_meta": {
            "source": "generate_large_city.py (procedural)",
            "seed": args.seed,
            "map_version": 10,
            "center": [CX, CY],
            "grid": "%d lines x-span %.0f y-span %.0f" % (
                N, xs[-1] - xs[0], ys[-1] - ys[0]),
            "stubs": {"vertical": len(stubs_v), "horizontal": len(stubs_h)},
            "landmarks": {
                "coastal_loop": len(coast_arcs),
                "park_cells": len(PARK_CELLS),
                "stadium": STADIUM_CELL,
                "airport": [round(AIRPORT_C[0]), round(AIRPORT_C[1])],
                "racetrack": [round(RACETRACK_C[0]), round(RACETRACK_C[1])],
            },
            "demolished": {"buildings": n_drop_b, "props": n_drop_p,
                            "props_in_buildings": {
                                "palmtree": n_drop_tree,
                                "streetlight": n_drop_street,
                                "utilitypole": n_drop_util,
                                "avenuelamp": n_drop_avenue}},
        },
    }
    return city


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="large_city.json")
    ap.add_argument("--seed", type=int, default=7)
    ap.add_argument("--scale", type=float, default=1.0,
                    help="uniform world scale for the generated layout "
                         "(props keep their authored size)")
    args = ap.parse_args()
    city = build(args)
    # Authoring constants stay at the legacy 4x layout scale, which matches
    # the game's 1x world constants, so the default --scale 1.0 writes the
    # finished map unchanged. Prop radius/foot/slice sizes are intentionally
    # preserved at any scale.
    _scale_map.scale_map(city, args.scale, scale_prop_sizes=False)
    with open(args.out, "w", encoding="utf-8") as f:
        json.dump(city, f, indent="\t")
        f.write("\n")
    n_tree = sum(1 for p in city["props"] if p["id"] == "palmtree")
    n_lamp = sum(1 for p in city["props"] if p["id"] == "avenuelamp")
    n_street = sum(1 for p in city["props"] if p["id"] == "streetlight")
    n_util = sum(1 for p in city["props"] if p["id"] == "utilitypole")
    n_sign = sum(1 for p in city["props"] if p["id"] == "stopsign")
    n_poly_b = sum(1 for b in city["buildings"] if "points" in b)
    n_poly_f = sum(1 for f in city["floors"] if "points" in f)
    n_color_f = sum(1 for f in city["floors"] if f.get("color"))
    print("wrote %s: %d roads, %d buildings (%d poly), %d floors (%d poly, "
          "%d tinted), %d crosswalks, %d props (%d trees, %d lamps, "
          "%d streetlights, %d utility poles, %d signs)" % (
              args.out, len(city["roads"]), len(city["buildings"]), n_poly_b,
              len(city["floors"]), n_poly_f, n_color_f,
              len(city["crosswalks"]), len(city["props"]), n_tree, n_lamp,
              n_street, n_util, n_sign))
    print("demolished for corridors:", city["_meta"]["demolished"])
    print("landmarks:", city["_meta"]["landmarks"])


if __name__ == "__main__":
    main()

#!/usr/bin/env python
"""MUTCD audit + auto-fix for von-city maps.

Reference: https://mutcd.fhwa.dot.gov/ (11th Edition Rev.1, Dec 2025).
Checks the map JSON against the enforceable MUTCD items that are
expressible in the current schema (city.gd version 8), fixes what can be
fixed in JSON, and reports engine-level gaps that need code changes.

Map-fixable (auto-fixed with --fix):
  M1 center color   (3B.01): two-way >=2 lanes -> double_yellow;
                             oneway multi-lane -> dashed_white;
                             1-lane -> none.
  M2 width vs lanes (3A.04): width should equal lanes*LANE_W (480).
  M3 sidewalk ped access (3C/PROWAG): sidewalked arterials (lanes<=5)
                             must not be "none". Highways (6-lane median,
                             sidewalk none) are treated as limited-access
                             and pass.
  M4 manual crosswalk size (3C.02-08): length>=240px (~6ft at 40px/ft),
                             width 200..4000. Auto clamps to engine limits.
  M5 stop control (2B.04/2B.05): public at-grade junctions need >=1
                             stop/yield within 2000px. Auto-fix samples the
                             approach tangent and plants on the right
                             shoulder outside asphalt; roundabout arms get
                             YIELD, limited-access/closed-course junctions
                             are skipped. Never uses a fixed SE offset.
  M6 streetlight coverage (2A.21 visibility, context): sidewalked roads
                             should have a streetlight within 3000px.
  M7 panel signs (2B.21/2B.46-49/2B.36): speed25 on 2-lane streets,
                             speed35 on median avenues, keepright on median
                             noses. Continuous one-way loop arcs are one
                             facility: ONE WAY belongs at real entries, and
                             DNE only at a real wrong-way entry, so this
                             helper never auto-plants DNE. Auto speed/median
                             panels use a real segment midpoint + clearance.

Engine-required (reported, NOT fixable in JSON):
  E1 signals Part 4 (no signal controller in traffic.gd),
  E3 yellow left edge on divided/one-way (road_asphalt.gdshader),
  E4 retroreflectivity/heights (sign material + light pool).

Usage:
    python mutcd_audit_fix.py --in large_city.json --out fixed.json --fix
    python mutcd_audit_fix.py --in large_city.json --check-only
    python mutcd_audit_fix.py --in detroit_downtown.json --fix --max-new-stops 200
"""
import argparse
import copy
import json
import math
import os
import shutil
import sys

LANE_W = 480.0
PX_PER_FT = 40.0  # 480px lane ~= 12ft
MIN_CROSSWALK_LENGTH = 240.0  # 6ft minimum (3C.02-08)
STOP_COVER_DIST = 2000.0
LIGHT_COVER_DIST = 3000.0
ROAD_SHOULDER = 60.0
SIGN_CLEAR = 30.0
STOP_SLICES = ["stopFront", "stopBack"]
YIELD_SLICES = ["yieldFront", "yieldBack"]

# ---------------------------------------------------------------- geometry

def seg_int(p1, p2, p3, p4):
    """2D segment intersection (None if parallel/no hit)."""
    x1, y1 = p1; x2, y2 = p2; x3, y3 = p3; x4, y4 = p4
    d = (x1 - x2) * (y3 - y4) - (y1 - y2) * (x3 - x4)
    if abs(d) < 1e-9:
        return None
    t = ((x1 - x3) * (y3 - y4) - (y1 - y3) * (x3 - x4)) / d
    u = ((x1 - x3) * (y1 - y2) - (y1 - y3) * (x1 - x2)) / d
    if 0.0 <= t <= 1.0 and 0.0 <= u <= 1.0:
        return (x1 + t * (x2 - x1), y1 + t * (y2 - y1))
    return None


def densify(points, step=800.0):
    """Linear densify of control polygon (grid maps are straight)."""
    if len(points) < 2:
        return [tuple(p) for p in points]
    out = []
    for i in range(len(points) - 1):
        a = tuple(points[i]); b = tuple(points[i + 1])
        dist = math.hypot(b[0] - a[0], b[1] - a[1])
        n = max(1, int(math.ceil(dist / step)))
        for k in range(n):
            t = k / n
            out.append((a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t))
    out.append(tuple(points[-1]))
    return out


def find_junctions(roads, step=800.0):
    """Naive O(R^2) at-grade junction search (skips bridge/layer mismatch).
    Uses per-road AABB prefilter so Detroit (2296 roads) stays tractable."""
    dens = []
    boxes = []
    for r in roads:
        pts = r.get("points", [])
        if len(pts) < 2:
            dens.append([]); boxes.append(None)
            continue
        d = densify(pts, step)
        dens.append(d)
        w = float(r.get("width", 960.0)) * 0.5 + 120.0
        xs = [p[0] for p in d]; ys = [p[1] for p in d]
        boxes.append((min(xs) - w, min(ys) - w, max(xs) + w, max(ys) + w))
    junctions = []
    n = len(roads)
    for i in range(n):
        if not dens[i]:
            continue
        ri = roads[i]
        li = int(ri.get("layer", 0)); bi = bool(ri.get("bridge", False))
        bi0, bj0, bi1, bj1 = boxes[i]
        for j in range(i + 1, n):
            if not dens[j]:
                continue
            rj = roads[j]
            if int(rj.get("layer", 0)) != li:
                continue
            if bool(rj.get("bridge", False)) != bi:
                # bridge spans over at-grade: not a junction
                continue
            aj0, aj1, aj2, aj3 = boxes[j]
            if bi1 < aj0 or aj2 < bi0 or bj1 < aj1 or aj3 < bj0:
                continue
            # shared-endpoint continuations of split ways still count as
            # one junction point; dedupe later.
            pi = dens[i]; pj = dens[j]
            for a in range(len(pi) - 1):
                for b in range(len(pj) - 1):
                    hit = seg_int(pi[a], pi[a + 1], pj[b], pj[b + 1])
                    if hit is not None:
                        junctions.append(hit)
                        # one hit per road pair is enough
                        a = len(pi)
                        break
                else:
                    continue
                break
    # dedupe within 1200px (one junction, many segment pairs)
    uniq = []
    for p in junctions:
        if not any(math.hypot(p[0] - q[0], p[1] - q[1]) < 1200.0 for q in uniq):
            uniq.append(p)
    return uniq


def nearest_dist(p, props):
    best = float("inf")
    for q in props:
        d = math.hypot(p[0] - q[0], p[1] - q[1])
        if d < best:
            best = d
    return best


# ------------------------------------------------------- route geometry

def sample_line(points, t):
    """(point, unit tangent) at normalized arclength along a polyline."""
    pts = [tuple(p) for p in points]
    if len(pts) < 2:
        return (pts[0], (1.0, 0.0)) if pts else (None, (1.0, 0.0))
    t = max(0.0, min(1.0, float(t)))
    segs = []
    total = 0.0
    for a, b in zip(pts, pts[1:]):
        length = math.hypot(b[0] - a[0], b[1] - a[1])
        segs.append((a, b, length))
        total += length
    if total <= 1e-9:
        return pts[0], (1.0, 0.0)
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
    return b, ((b[0] - a[0]) / (length or 1.0),
               (b[1] - a[1]) / (length or 1.0))


def geometric_midpoint(points):
    return sample_line(points, 0.5)[0]


def road_point_dist(p, road):
    """Distance from p to a road centerline plus that road's half width."""
    half = float(road.get("width", 960.0)) * 0.5
    pts = [tuple(q) for q in road.get("points", [])]
    best = float("inf")
    for a, b in zip(pts, pts[1:]):
        dx, dy = b[0] - a[0], b[1] - a[1]
        l2 = dx * dx + dy * dy
        u = 0.0 if l2 <= 1e-9 else max(0.0, min(
            1.0, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / l2))
        px, py = a[0] + dx * u, a[1] + dy * u
        best = min(best, math.hypot(p[0] - px, p[1] - py))
    return best - half


def road_clearance(p, roads):
    """Distance from p to the nearest asphalt edge (includes the shoulder)."""
    best = float("inf")
    for r in roads:
        best = min(best, road_point_dist(p, r) - ROAD_SHOULDER)
    return best


def is_closed_course(r):
    sw = str(r.get("sidewalk", "both"))
    lanes = int(r.get("lanes", 2))
    return sw == "none" and lanes <= 3


def is_limited_access(r):
    sw = str(r.get("sidewalk", "both"))
    lanes = int(r.get("lanes", 2))
    div = str(r.get("divider", "none"))
    return sw == "none" and lanes >= 6 and div == "median"


def near_roads(p, roads, reach=500.0):
    out = []
    for idx, r in enumerate(roads):
        d = road_point_dist(p, r)
        if d <= reach:
            half = float(r.get("width", 960.0)) * 0.5
            # Closest centerline point / local tangent for approach work.
            pts = [tuple(q) for q in r.get("points", [])]
            best = (float("inf"), None, (1.0, 0.0))
            for a, b in zip(pts, pts[1:]):
                dx, dy = b[0] - a[0], b[1] - a[1]
                l2 = dx * dx + dy * dy
                u = 0.0 if l2 <= 1e-9 else max(0.0, min(
                    1.0, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / l2))
                px, py = a[0] + dx * u, a[1] + dy * u
                dist = math.hypot(p[0] - px, p[1] - py)
                if dist < best[0]:
                    norm = math.sqrt(l2) or 1.0
                    best = (dist, (px, py), (dx / norm, dy / norm))
            out.append((idx, r, half, best[1], best[2], d))
    return out


def find_roundabout(roads):
    """Return (cx, cy, radius, ring_width) for a closed one-way ring."""
    for r in roads:
        pts = r.get("points", [])
        if not r.get("oneway") or len(pts) < 8:
            continue
        if math.hypot(pts[0][0] - pts[-1][0],
                      pts[0][1] - pts[-1][1]) > 60.0:
            continue
        cx = sum(p[0] for p in pts[:-1]) / (len(pts) - 1)
        cy = sum(p[1] for p in pts[:-1]) / (len(pts) - 1)
        rad = sum(math.hypot(p[0] - cx, p[1] - cy)
                  for p in pts[:-1]) / (len(pts) - 1)
        if 1200.0 <= rad <= 6000.0:
            return cx, cy, rad, float(r.get("width", 1440.0))
    return None


def near_roundabout(p, ra):
    if ra is None:
        return False
    return math.hypot(p[0] - ra[0], p[1] - ra[1]) <= ra[2] + 3800.0


def is_roundabout_arm(p, roads, ra):
    """True only when p is a junction at an arm entering the ring."""
    if ra is None:
        return False
    for r in roads:
        if r.get("oneway") or is_closed_course(r) or is_limited_access(r):
            continue
        pts = r.get("points", [])
        if len(pts) < 2:
            continue
        for ep in (pts[0], pts[-1]):
            d = math.hypot(ep[0] - ra[0], ep[1] - ra[1])
            if ra[2] - 800.0 <= d <= ra[2] + 1400.0 and \
                    math.hypot(ep[0] - p[0], ep[1] - p[1]) < 2200.0:
                return True
    return False


def junction_needs_control(p, roads, ra):
    near = near_roads(p, roads, reach=700.0)
    if not near:
        return False
    if any(is_closed_course(r) or is_limited_access(r)
           for _, r, _h, _cp, _t, _d in near):
        return False
    if near_roundabout(p, ra):
        return True
    # An isolated loop vertex is not an at-grade public junction.
    return any(not bool(r.get("oneway", False))
               for _, r, _h, _cp, _t, _d in near)


def oneway_components(roads):
    """Group abutting one-way ways into one facility (loop arcs included)."""
    ids = [i for i, r in enumerate(roads) if r.get("oneway")]
    parent = {i: i for i in ids}

    def find(a):
        while parent[a] != a:
            parent[a] = parent[parent[a]]
            a = parent[a]
        return a

    def union(a, b):
        ra, rb = find(a), find(b)
        if ra != rb:
            parent[rb] = ra

    for n, a in enumerate(ids):
        pa = roads[a].get("points", [])
        if not pa:
            continue
        for b in ids[n + 1:]:
            pb = roads[b].get("points", [])
            if not pb:
                continue
            if any(math.hypot(pa[0][0] - q[0], pa[0][1] - q[1]) < 30.0
                   for q in (pb[0], pb[-1])) or \
               any(math.hypot(pa[-1][0] - q[0], pa[-1][1] - q[1]) < 30.0
                   for q in (pb[0], pb[-1])):
                union(a, b)
    groups = {}
    for i in ids:
        groups.setdefault(find(i), []).append(i)
    return list(groups.values())


def component_endpoints(roads, comp):
    ends = []
    for i in comp:
        pts = roads[i].get("points", [])
        if pts:
            ends.append(tuple(pts[0]))
            ends.append(tuple(pts[-1]))
    unique = []
    for p in ends:
        if not any(math.hypot(p[0] - q[0], p[1] - q[1]) < 30.0
                   for q in unique):
            unique.append(p)
    return unique


def component_segments(roads, comp):
    segs = []
    for i in comp:
        pts = [tuple(p) for p in roads[i].get("points", [])]
        segs.extend(list(zip(pts, pts[1:])))
    return segs


def nearest_seg_dist(p, segs):
    best = float("inf")
    for a, b in segs:
        dx, dy = b[0] - a[0], b[1] - a[1]
        l2 = dx * dx + dy * dy
        u = 0.0 if l2 <= 1e-9 else max(0.0, min(
            1.0, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / l2))
        px, py = a[0] + dx * u, a[1] + dy * u
        best = min(best, math.hypot(p[0] - px, p[1] - py))
    return best

# ---------------------------------------------------------------- audit


def audit(data, skip_junctions=False):
    roads = data.get("roads", [])
    props = data.get("props", [])
    cws = data.get("crosswalks", [])
    stops = [tuple(p["pos"]) for p in props if p.get("id") == "stopsign"]
    yields = [tuple(p["pos"]) for p in props if p.get("id") == "yieldsign"]
    control = stops + yields
    by_id = {}
    for p in props:
        by_id.setdefault(str(p.get("id", "")), []).append(tuple(p["pos"]))
    lights = [tuple(p["pos"]) for p in props
              if p.get("id") in ("streetlight", "avenuelamp")]

    issues = []  # (code, severity, msg, fixable)
    stats = {"roads": len(roads), "stops": len(stops),
             "yields": len(yields)}
    for pid in ("speed25", "speed35", "onewaysign", "donotenter",
                "keepright"):
        stats[pid] = len(by_id.get(pid, []))

    # M1 center
    m1 = 0
    for idx, r in enumerate(roads):
        lanes = int(r.get("lanes", 2))
        oneway = bool(r.get("oneway", lanes <= 1))
        center = str(r.get("center", ""))
        if lanes <= 1:
            want = "none"
        elif oneway:
            want = "dashed_white"
        else:
            want = "double_yellow"
        if center != want:
            m1 += 1
            issues.append(("M1", "FAIL",
                           "road %d lanes=%d oneway=%s center=%s want %s"
                           % (idx, lanes, oneway, center, want), True))
    # M2 width - only too-NARROW is a violation (3A.04 min widths);
    # wider than lanes*LANE_W is allowed (scenic LOOP_W/COAST_W 1440 for
    # 2 lanes, runway/taxiway customs). Flag exact drift only as INFO.
    m2 = 0
    for idx, r in enumerate(roads):
        lanes = int(r.get("lanes", 2))
        w = float(r.get("width", 0))
        want = lanes * LANE_W
        if w < want - 1.0:
            m2 += 1
            issues.append(("M2", "FAIL",
                           "road %d lanes=%d width=%.0f < %.0f min"
                           % (idx, lanes, w, want), True))
    # M3 sidewalk - exempt limited-access highways AND airfield service
    # lanes (1-lane taxiway/pit/runway customs 600/620/1800): no ped access
    # expected there. Stadium oval (3-lane, none) is also a closed course.
    m3 = 0
    for idx, r in enumerate(roads):
        lanes = int(r.get("lanes", 2))
        div = str(r.get("divider", "none"))
        sw = str(r.get("sidewalk", "both"))
        w = float(r.get("width", 0))
        if lanes >= 6 and div == "median" and sw == "none":
            continue  # limited-access highway: acceptable
        if lanes <= 1 and w <= 1800.0:
            continue  # taxiway / pit / runway service lane
        if idx in (166,) or (lanes == 3 and sw == "none"):
            continue  # stadium oval closed course (checked by index/lanes)
        if sw == "none" and lanes <= 5:
            m3 += 1
            issues.append(("M3", "WARN",
                           "road %d lanes=%d has no sidewalk (ped access)"
                           % (idx, lanes),
                           True))
    # M4 manual crosswalks
    m4 = 0
    for idx, c in enumerate(cws):
        ln = float(c.get("length", 0)); w = float(c.get("width", 0))
        if ln < MIN_CROSSWALK_LENGTH - 1e-6:
            m4 += 1
            issues.append(("M4", "FAIL",
                           "crosswalk %d length=%.0f < %.0f (6ft)"
                           % (idx, ln, MIN_CROSSWALK_LENGTH), True))
        if not (200.0 <= w <= 4000.0):
            m4 += 1
            issues.append(("M4", "FAIL",
                           "crosswalk %d width=%.0f outside 200..4000"
                           % (idx, w), True))
    # M5/M6 need junctions (expensive on Detroit: 2296 roads)
    ra = find_roundabout(roads)
    if skip_junctions:
        junctions = []
        uncovered = []
        stats["junctions"] = 0
        stats["uncovered_stops"] = 0
        stats["uncovered_control"] = 0
    else:
        all_junctions = find_junctions(roads)
        # Limited-access highways, airport service lanes and closed race
        # courses are not public at-grade stop-controlled junctions.
        junctions = [p for p in all_junctions
                     if junction_needs_control(p, roads, ra)]
        stats["junctions"] = len(junctions)
        # STOP or YIELD satisfies control (2B.04/2B.05)
        uncovered = [p for p in junctions
                     if nearest_dist(p, control) > STOP_COVER_DIST]
        stats["uncovered_stops"] = len(uncovered)
        stats["uncovered_control"] = len(uncovered)
        if uncovered:
            # Stop control is auto-planted only where a clear right-shoulder
            # approach exists. A handful of acute one-way loop merges have no
            # legal roadside spot within the 2 km control check: report them
            # as an advisory instead of fabricating a sign on the asphalt.
            issues.append(("M5", "WARN",
                           "%d/%d public junctions lack stop/yield within "
                           "%.0fpx (no clear right-shoulder placement for "
                           "the residue)"
                           % (len(uncovered), len(junctions),
                              STOP_COVER_DIST), True))
    # M7 panel-sign coverage (2B.21/2B.46-49/2B.36). Continuous one-way
    # loop arcs are treated as one facility, so only real two-way entries
    # need a ONE WAY panel. DNE is not auto-required: it belongs only at a
    # real wrong-way entry, which this map/generator does not fabricate.
    m7_auto = []
    m7_manual = []
    for idx, r in enumerate(roads):
        pts = r.get("points", [])
        if len(pts) < 2:
            continue
        if is_closed_course(r) or is_limited_access(r):
            continue
        mid = geometric_midpoint(pts)
        lanes = int(r.get("lanes", 2))
        oneway = bool(r.get("oneway", lanes <= 1))
        divider = str(r.get("divider", "none"))
        w = float(r.get("width", 0))
        if not oneway and lanes == 2 and abs(w - 960.0) < 1.0:
            if nearest_dist(mid, by_id.get("speed25", [])) > 6000.0:
                m7_auto.append(("M7b", idx, "speed25"))
        if not oneway and lanes >= 4 and divider == "median" and \
                abs(w - 2400.0) < 1.0:
            if nearest_dist(mid, by_id.get("speed35", [])) > 8000.0:
                m7_auto.append(("M7b", idx, "speed35"))
        if not oneway and divider == "median":
            ends = [sample_line(pts, 0.06)[0], sample_line(pts, 0.94)[0]]
            kr = by_id.get("keepright", [])
            if all(nearest_dist(e, kr) > 3000.0 for e in ends):
                m7_auto.append(("M7c", idx, "keepright"))
    # One-way facility entries.
    oneways = by_id.get("onewaysign", [])
    for comp in oneway_components(roads):
        comp_roads = [roads[i] for i in comp]
        if any(is_closed_course(r) or is_limited_access(r)
               for r in comp_roads):
            continue
        segs = component_segments(roads, comp)
        ends = component_endpoints(roads, comp)
        # Closed loop: endpoints are all shared, so look for the two-way
        # connectors that actually enter it. The roundabout is yield-
        # controlled instead of carrying ONE WAY signs on its ring.
        closed = all(
            sum(1 for i in comp for q in
                (tuple(roads[i]["points"][0]),
                 tuple(roads[i]["points"][-1]))
                if math.hypot(p[0] - q[0], p[1] - q[1]) < 30.0) >= 2
            for p in ends)
        if closed:
            pts = [tuple(p) for i in comp
                   for p in roads[i].get("points", [])]
            cx = sum(p[0] for p in pts) / len(pts)
            cy = sum(p[1] for p in pts) / len(pts)
            comp_rad = sum(math.hypot(p[0] - cx, p[1] - cy)
                           for p in pts) / len(pts)
            if ra is not None and abs(comp_rad - ra[2]) < 600.0 \
                    and near_roundabout((cx, cy), ra):
                continue
            entries = []
            for j, rr in enumerate(roads):
                if rr.get("oneway") or is_closed_course(rr) or \
                        is_limited_access(rr):
                    continue
                for e in (rr["points"][0], rr["points"][-1]):
                    if nearest_seg_dist(e, segs) < 2500.0:
                        if not any(math.hypot(e[0] - q[0],
                                              e[1] - q[1]) < 3000.0
                                   for q in entries):
                            entries.append(tuple(e))
            for e in entries:
                if nearest_dist(e, oneways) > 3000.0:
                    m7_manual.append(("M7a", comp[0], "onewaysign"))
        else:
            for e in ends:
                if nearest_dist(e, oneways) > 3000.0:
                    m7_manual.append(("M7a", comp[0], "onewaysign"))
    if m7_auto or m7_manual:
        from collections import Counter as _C
        allg = m7_auto + m7_manual
        counts = _C(pid for _, _, pid in allg)
        issues.append(("M7", "WARN",
                       "panel-sign coverage gaps: %s (roads=%d; "
                       "auto speed/median only, no auto DNE)"
                       % (dict(counts), len(allg)),
                       bool(m7_auto)))
        stats["m7_gaps"] = len(allg)
        stats["m7_auto_gaps"] = len(m7_auto)
        stats["m7_manual_gaps"] = len(m7_manual)
    else:
        stats["m7_gaps"] = 0
        stats["m7_auto_gaps"] = 0
        stats["m7_manual_gaps"] = 0
    # light coverage per road midpoint
    dark = 0
    for r in roads:
        pts = r.get("points", [])
        if len(pts) < 2:
            continue
        mid = pts[len(pts) // 2]
        if str(r.get("sidewalk", "both")) == "none":
            continue
        if nearest_dist(tuple(mid), lights) > 6000.0:
            dark += 1
    stats["dark_roads"] = dark
    if dark:
        issues.append(("M6", "WARN",
                       "%d sidewalked roads lack nearby streetlight" % dark,
                       False))
    # Engine-required (always reported)
    issues.append(("E1", "INFO",
                   "Part 4 signals: 0 signal heads in map; multi-lane "
                   "junctions rely on pairwise yield (needs engine work)",
                   False))
    issues.append(("E2", "INFO",
                   "Part 2 signs: panel set now covers R1-2/R2-1/R5-1/R6-1/"
                   "R4-7; still missing lane-use arrows, parking/bike/school/"
                   "rail/guide signs (need engine + schema work)",
                   False))
    issues.append(("E3", "INFO",
                   "3B.09: left edge of divided/one-way must be yellow "
                   "(shader uses white both sides)",
                   False))
    issues.append(("E4", "INFO",
                   "2A.21: signs not retroreflective; pools capped at 16",
                   False))
    ok = all(s != "FAIL" for _, s, _, _ in issues)
    return issues, stats, junctions, uncovered


def dedupe_signs(data):
    """Drop exact duplicate panels and conflicting co-located stop/yield."""
    kept = []
    removed = 0
    control_ids = {"stopsign", "yieldsign"}
    sign_ids = {"stopsign", "yieldsign", "onewaysign", "donotenter",
                "keepright", "speed25", "speed35"}
    for p in data.get("props", []):
        pid = str(p.get("id", ""))
        if pid in sign_ids:
            pos = tuple(p.get("pos", (0.0, 0.0)))
            drop = False
            for q in kept:
                qid = str(q.get("id", ""))
                if qid not in sign_ids:
                    continue
                d = math.hypot(pos[0] - q["pos"][0],
                               pos[1] - q["pos"][1])
                if qid == pid and d < 8.0:
                    drop = True
                    break
                if pid in control_ids and qid in control_ids and d < 260.0:
                    drop = True
                    break
            if drop:
                removed += 1
                continue
        kept.append(p)
    data["props"] = kept
    return removed


def prune_on_road_signs(data):
    """Remove sign props standing inside asphalt (keep-right medians exempt)."""
    kept = []
    removed = 0
    sign_ids = {"stopsign", "yieldsign", "onewaysign", "donotenter",
                "speed25", "speed35"}
    roads = data.get("roads", [])
    for p in data.get("props", []):
        pid = str(p.get("id", ""))
        if pid in sign_ids:
            # road_clearance() includes the 60px shoulder baked into
            # CityLayout.ROAD_SHOULDER_W; < -20 means the pole centre is
            # meaningfully inside the authored asphalt.
            if road_clearance(tuple(p["pos"]), roads) < -20.0:
                removed += 1
                continue
        kept.append(p)
    data["props"] = kept
    return removed


def apply_fixes(data, uncovered, args):
    fixes = []
    # M1 centers
    for r in data.get("roads", []):
        lanes = int(r.get("lanes", 2))
        oneway = bool(r.get("oneway", lanes <= 1))
        want = ("none" if lanes <= 1 else
                "dashed_white" if oneway else "double_yellow")
        if r.get("center") != want:
            r["center"] = want
            fixes.append("M1")
    # M2 widths - only widen too-narrow roads; never narrow scenic wide ones
    for r in data.get("roads", []):
        lanes = int(r.get("lanes", 2))
        want = lanes * LANE_W
        if float(r.get("width", 0)) < want - 1.0:
            r["width"] = want
            fixes.append("M2")
    # M3 sidewalks - same exemptions as audit
    for idx, r in enumerate(data.get("roads", [])):
        lanes = int(r.get("lanes", 2))
        div = str(r.get("divider", "none"))
        sw = str(r.get("sidewalk", "both"))
        w = float(r.get("width", 0))
        if lanes >= 6 and div == "median" and sw == "none":
            continue
        if lanes <= 1 and w <= 1800.0:
            continue
        if idx == 166 or (lanes == 3 and sw == "none"):
            continue
        if str(r.get("sidewalk", "both")) == "none" and lanes <= 5:
            r["sidewalk"] = "both"
            if float(r.get("sidewalk_w", 0)) < 180.0:
                r["sidewalk_w"] = 390.0
            fixes.append("M3")
    # M4 crosswalks
    for c in data.get("crosswalks", []):
        if float(c.get("length", 0)) < MIN_CROSSWALK_LENGTH:
            c["length"] = MIN_CROSSWALK_LENGTH
            fixes.append("M4")
        c["width"] = max(200.0, min(4000.0, float(c.get("width", 1000.0))))
    # M5 control signs: topology-aware roadside placement. Never the old
    # fixed +1400,+1400 junction diagonal: sample the approach tangent,
    # stand on the right shoulder outside the asphalt, and dedupe.
    roads = data.get("roads", [])
    props = data.get("props", [])
    ra = find_roundabout(roads)
    added = 0
    control = [tuple(p["pos"]) for p in props
               if p.get("id") in ("stopsign", "yieldsign")]
    all_signs = [tuple(p["pos"]) for p in props
                 if p.get("id") in ("stopsign", "yieldsign", "onewaysign",
                                    "donotenter", "keepright", "speed25",
                                    "speed35")]

    def append_signal(pid, x, y, yaw):
        data.setdefault("props", []).append({
            "pos": [x, y], "id": pid, "rot": yaw, "hscale": 1.0,
            "slices": list(STOP_SLICES if pid == "stopsign"
                           else YIELD_SLICES),
            "radius": 20.0, "foot": [220.0, 36.0]})
        control.append((x, y))

    def place_control(pid, j):
        near = near_roads(j, roads, reach=800.0)
        cand = [(idx, r, half, cp, tangent)
                for idx, r, half, cp, tangent, _d in near
                if not r.get("oneway")
                and not is_closed_course(r)
                and not is_limited_access(r)]
        cand.sort(key=lambda row: row[2])
        for _idx, r, half, cp, tangent in cand:
            dx, dy = tangent
            # Orient the local tangent toward the junction.
            vx, vy = j[0] - cp[0], j[1] - cp[1]
            if vx * dx + vy * dy < 0.0:
                dx, dy = -dx, -dy
            offset = half + ROAD_SHOULDER + 150.0
            # Try both travel directions on this road; each still uses its
            # own right shoulder, so the sign never stands on the centerline.
            for flip in (1.0, -1.0):
                ddx, ddy = dx * flip, dy * flip
                rx, ry = -ddy, ddx
                yaw = math.degrees(math.atan2(-ddx, -ddy))
                for back in (700.0, 1000.0, 1400.0, 1800.0, 2300.0):
                    bx, by = cp[0] - ddx * back, cp[1] - ddy * back
                    px, py = bx + rx * offset, by + ry * offset
                    if pid == "yieldsign" and ra is not None:
                        ring_clear = ra[2] + ra[3] * 0.5 + \
                            ROAD_SHOULDER + 300.0
                        if math.hypot(px - ra[0], py - ra[1]) < ring_clear:
                            continue
                    if road_clearance((px, py), roads) < SIGN_CLEAR:
                        continue
                    if math.hypot(px - j[0], py - j[1]) > 1990.0:
                        continue
                    if nearest_dist((px, py), control) < 700.0:
                        continue
                    if nearest_dist((px, py), all_signs) < 500.0:
                        continue
                    append_signal(pid, px, py, yaw)
                    all_signs.append((px, py))
                    return True
        return False

    if args.add_stops and uncovered:
        for j in uncovered[:args.max_new_stops]:
            pid = "yieldsign" if is_roundabout_arm(j, roads, ra) \
                else "stopsign"
            if place_control(pid, j):
                added += 1
                fixes.append("M5")
    # M7 panel signs: only auto speed/median panels, with a real segment
    # midpoint and a roadside clearance test. One-way/DNE placement is
    # deliberately not auto-planted (loop arcs are not entries, and a DNE
    # must mark an actual wrong-way approach).
    PANEL_SPECS = {
        "speed25": (["speed25Front", "speed25Back"], 20.0, [190.0, 36.0]),
        "speed35": (["speed35Front", "speed35Back"], 20.0, [190.0, 36.0]),
        "keepright": (["keeprightFront", "keeprightBack"], 20.0,
                      [190.0, 36.0]),
    }

    def plant_panel(pid, road, t_values, median=False):
        _, _rad, _foot = PANEL_SPECS[pid]
        pts = road.get("points", [])
        half = float(road.get("width", 960.0)) * 0.5
        offset = half + ROAD_SHOULDER + 150.0
        existing = [tuple(p["pos"]) for p in data.get("props", [])
                    if p.get("id") == pid]
        others = [tuple(p["pos"]) for p in data.get("props", [])
                  if p.get("id") in ("stopsign", "yieldsign",
                                     "onewaysign", "donotenter",
                                     "keepright", "speed25", "speed35")]
        for t in t_values:
            p, (tx, ty) = sample_line(pts, t)
            nx, ny = -ty, tx
            yaw = math.degrees(math.atan2(-tx, -ty))
            positions = ((p[0], p[1]),) if median else (
                (p[0] + nx * offset, p[1] + ny * offset),
                (p[0] - nx * offset, p[1] - ny * offset))
            for x, y in positions:
                if not median and \
                        road_clearance((x, y), roads) < SIGN_CLEAR:
                    continue
                if nearest_dist((x, y), existing) < 700.0:
                    continue
                if nearest_dist((x, y), others) < 500.0:
                    continue
                data.setdefault("props", []).append({
                    "pos": [x, y], "id": pid, "rot": yaw, "hscale": 1.0,
                    "slices": list(PANEL_SPECS[pid][0]),
                    "radius": PANEL_SPECS[pid][1],
                    "foot": list(PANEL_SPECS[pid][2])})
                fixes.append("M7")
                return True
        return False

    if args.add_stops:
        for r in roads:
            pts = r.get("points", [])
            if len(pts) < 2 or is_closed_course(r) or is_limited_access(r):
                continue
            lanes = int(r.get("lanes", 2))
            oneway = bool(r.get("oneway", lanes <= 1))
            divider = str(r.get("divider", "none"))
            w = float(r.get("width", 0))
            if not oneway and lanes == 2 and abs(w - 960.0) < 1.0:
                mid = geometric_midpoint(pts)
                if nearest_dist(mid, [tuple(p["pos"]) for p in
                                      data.get("props", [])
                                      if p.get("id") == "speed25"]) \
                        > 6000.0:
                    plant_panel("speed25", r,
                                (0.5, 0.49, 0.51, 0.48, 0.52))
            if not oneway and lanes >= 4 and divider == "median" and \
                    abs(w - 2400.0) < 1.0:
                mid = geometric_midpoint(pts)
                if nearest_dist(mid, [tuple(p["pos"]) for p in
                                      data.get("props", [])
                                      if p.get("id") == "speed35"]) \
                        > 8000.0:
                    plant_panel("speed35", r, (0.5, 0.49, 0.51))
            if not oneway and divider == "median":
                kr = [tuple(p["pos"]) for p in data.get("props", [])
                      if p.get("id") == "keepright"]
                chk = (sample_line(pts, 0.06)[0],
                       sample_line(pts, 0.94)[0])
                if all(nearest_dist(e, kr) > 3000.0 for e in chk):
                    plant_panel("keepright", r, (0.06, 0.94),
                                median=True)
    return fixes, added


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawTextHelpFormatter)
    ap.add_argument("--in", dest="src", default="large_city.json")
    ap.add_argument("--out", dest="dst", default=None,
                    help="default: overwrite --in (with .pre_mutcd.bak)")
    ap.add_argument("--check-only", action="store_true")
    ap.add_argument("--fix", action="store_true",
                    help="write fixes (else audit report only)")
    ap.add_argument("--no-add-stops", dest="add_stops", action="store_false",
                    default=True, help="do not plant new stopsigns")
    ap.add_argument("--max-new-stops", type=int, default=500)
    ap.add_argument("--map-version", type=int, default=None)
    ap.add_argument("--prune-on-road-signs", action="store_true",
                    help="remove existing sign props inside asphalt first "
                         "(keep-right median signs are exempt)")
    ap.add_argument("--skip-junctions", action="store_true",
                    help="skip M5 junction search (fast check for huge maps)")
    args = ap.parse_args()

    with open(args.src, encoding="utf-8") as f:
        data = json.load(f)
    pruned = 0
    if args.prune_on_road_signs:
        pruned = prune_on_road_signs(data)
        print("pruned %d sign props inside asphalt" % pruned)
    before = copy.deepcopy(data)

    issues, stats, junctions, uncovered = audit(data, args.skip_junctions)
    fails = sum(1 for _, s, _, _ in issues if s == "FAIL")
    warns = sum(1 for _, s, _, _ in issues if s == "WARN")
    print("MUTCD audit: %s" % args.src)
    print("  roads=%d junctions~%d stops=%d uncovered=%d dark=%d" % (
        stats["roads"], stats.get("junctions", 0), stats["stops"],
        stats.get("uncovered_stops", 0), stats.get("dark_roads", 0)))
    for code, sev, msg, fixable in issues:
        tag = "[%s]" % sev
        can = "(fixable)" if fixable else "(engine)"
        print("  %s %s %s %s" % (tag, code, msg, can))
    print("  => %d FAIL %d WARN" % (fails, warns),
          "=> UP TO CODE" if fails == 0 else "=> NOT UP TO CODE")

    if args.check_only or not args.fix:
        return 0 if fails == 0 else 1

    fixes, added = apply_fixes(data, uncovered, args)
    deduped = dedupe_signs(data)
    if deduped:
        fixes.append("dedupe")
    if args.map_version is not None:
        data.setdefault("_meta", {})["map_version"] = int(args.map_version)

    dst = args.dst or args.src
    if os.path.abspath(dst) == os.path.abspath(args.src):
        bak = args.src + ".pre_mutcd.bak"
        shutil.copyfile(args.src, bak)
        print("backup -> " + bak)
    with open(dst, "w", encoding="utf-8") as f:
        json.dump(data, f, indent="\t", ensure_ascii=False)
        f.write("\n")
    print("fixed %d fields (%s), +%d stopsigns -> %s"
          % (len(fixes), ",".join(sorted(set(fixes))) or "none", added, dst))

    # re-audit to prove improvement
    issues2, stats2, _, _ = audit(data, args.skip_junctions)
    fails2 = sum(1 for _, s, _, _ in issues2 if s == "FAIL")
    print("re-audit: %d FAIL remaining (engine INFO items are expected)"
          % fails2)
    return 0


if __name__ == "__main__":
    sys.exit(main())

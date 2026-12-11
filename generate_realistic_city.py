#!/usr/bin/env python
"""Generate Von City's shipped island as a plausible metropolitan region.

The old generator grew one mirrored street grid between two decorative rings.
This generator instead lays out a small, asymmetric metropolitan area and lets
most of the enlarged island remain rural.  Its structure is deliberately
hierarchical:

* a six-lane beltway with one-way slip roads at eight gateway interchanges;
* a compact, fine-grained downtown and civic square at the player spawn;
* older streetcar suburbs, detached-house grids and curved cul-de-sac estates,
  each with their own orientation, block sizes and building setbacks;
* a working port/warehouse district, a regional airport and a remote road
  circuit, all with access roads rather than isolated decorative geometry;
* discontinuous coastal drives, two beach settlements, farms, woodland and a
  lake district instead of continuous beach-front development.

Roads, footprints and props use schema version 8.  Geometry is authored at the
current 1x world scale; --scale is only a migration/debug helper and never
scales prop instances.  The generator uses the geometry helpers and prop slice
lists from generate_large_city.py, which remains the legacy generator.

Typical rebuild (--road-signs runs the MUTCD pass but deliberately keeps
farm/nature lanes free of sidewalks):
    python generate_realistic_city.py --out large_city.json --road-signs
    python preview_large_city.py --src large_city.json
"""
import argparse
import json
import math
import random

import generate_large_city as legacy
import scale_map as _scale_map


MAP_VERSION = 16
CENTER = (-10000.0, 5000.0)
ROAD_SHOULDER = legacy.ROAD_SHOULDER
LOCAL_W = 960.0
COLLECTOR_W = 1440.0
ARTERIAL_W = 2400.0
HIGHWAY_W = 2880.0
RAMP_W = 640.0
# The seaview resort gateway anchor must clear the beltway ring (highway
# half + arterial half + junction room) so the outer arterial can end there
# without meeting the highway at grade.
RESORT_ANCHOR_CLEAR = 5000.0
# Endpoint-attach pass: no URBAN road should end in the middle of grass.
# A tip CLOSE to another centreline (<= ATTACH_SNAP_DIST) is snapped onto
# it; a FAR tip is extended straight to the nearest legal road when the run
# is short (<= ATTACH_EXTEND_MAX) and keeps every land guard, otherwise the
# road is trimmed back to its last real connection (deleted when nothing is
# left). Touching another asphalt edge already (shared loop corners have
# distance 0) is never moved.
ATTACH_SNAP_DIST = 2500.0
ATTACH_TOUCH_PAD = 30.0
ATTACH_EXTEND_MAX = 12000.0
# Extensions must continue roughly forward (dot > 0.3, ~72 deg), never fold
# back over the road's own asphalt.
ATTACH_EXTEND_DOT = 0.3
ATTACH_SUBJECT_ROLES = frozenset({
    "downtown", "midtown", "residential", "estate", "industrial",
    "arterial", "stadium_access", "coast_resort"})
# Urban streets may get a parallel-parking bay on each curb. add_road() stores
# the widened asphalt (base travel width + 2 * PARKING_LANE_W) and the
# `parking` band width, so the shader keeps the travel lanes at their authored
# width and traffic lane math stays on the carriageway (city_3d.gd /
# traffic.gd). Only the listed share of each role gets bays: the map editor's
# per-road parking switch is the authority for hand-authored edits.
PARKING_LANE_W = 360.0
PARKING_SHARE = {
    "downtown": 0.35,
    "midtown": 0.25,
    "residential": 0.08,
    "industrial": 0.35,
    "estate": 0.15,
    "settlement": 0.30,
    "stadium_access": 0.20,
    "airport_access": 0.30,
    "coast_resort": 0.35,
}


def parking_roll(role, points):
    """Deterministic 0..1 pick so a road either has curb bays or does not."""
    h = 0
    for i, (x, y) in enumerate(points[:4]):
        h = (h * 1000003 + int(round(x)) + int(round(y)) * 31 + i * 7) \
            & 0x7fffffff
    return (h % 1000) / 1000.0

PALM_SLICES = legacy.PALM_SLICES
LAMP_SLICES = legacy.LAMP_SLICES
STREET_SLICES = legacy.STREET_SLICES
UTILITY_SLICES = legacy.UTILITY_SLICES

ROOFS = legacy.ROOFS_BY_DISTRICT
FIELD_COLORS = ["687a48", "78834d", "8b8751", "9a8d58",
                "5f7548", "7d804b", "8d7950"]

# Landmarks are reserved before any neighbourhood streets are generated.
PARK_C = (-47000.0, -56500.0)
STADIUM_C = (20000.0, 72000.0)
RACETRACK_C = (170000.0, -120000.0)
AIRPORT_C = (183000.0, -43000.0)
LAKE_C = (-70000.0, -150000.0)
PORT_C = (-174000.0, 30000.0)

# v4 POI boxes (Builder D, half-extents). These gate *district grids* only
# (see in_poi_box / add_grid_district); add_road() stays permissive so access
# leaves (Agent 1) and POI slabs/buildings (Agent 3) can still attach/build.
# D5-E is the single kept residential district; D4/D6/university are gone.
FAIR_C = (35000.0, 45000.0)
FAIR_HX, FAIR_HY = 18000.0, 12000.0
PRISON_C = (18000.0, -82000.0)
PRISON_HX, PRISON_HY = 15000.0, 11000.0
DRIVEIN_C = (100000.0, -65000.0)
DRIVEIN_HX, DRIVEIN_HY = 15000.0, 10000.0
OUTLETS_C = (105000.0, 78000.0)
OUTLETS_HX, OUTLETS_HY = 17000.0, 10000.0
MARKET_C = (-6000.0, 14000.0)
MARKET_HX, MARKET_HY = 5000.0, 4500.0
PRECINCT_C = (34000.0, 34000.0)
PRECINCT_HX, PRECINCT_HY = 12000.0, 9000.0
# Kept infra (other builders fill buildings; D only keeps grids out).
HOSPITAL_C = (-45000.0, 45000.0)
HOSPITAL_HX, HOSPITAL_HY = 15000.0, 11000.0
TECH_C = (55000.0, -35000.0)
TECH_HX, TECH_HY = 18000.0, 13000.0
LOGISTICS_C = (125000.0, -35000.0)
LOGISTICS_HX, LOGISTICS_HY = 25000.0, 17000.0
GOLF_C = (0.0, -60000.0)
GOLF_HX, GOLF_HY = 25000.0, 12000.0
# Coast: resort box + lighthouse headland + Southaven village reserve.
RESORT_C = (95000.0, 118250.0)
RESORT_HX, RESORT_HY = 18000.0, 7250.0
LIGHTHOUSE_C = (78000.0, 126500.0)
LIGHTHOUSE_HX, LIGHTHOUSE_HY = 6000.0, 4000.0
SOUTHAVEN_C = (38000.0, 143000.0)
SOUTHAVEN_HX, SOUTHAVEN_HY = 15000.0, 12000.0
# ex-D4 west half: woodland buffer, no district streets (planted directly).
D4W_BUFFER_C = (-15000.0, -82000.0)
D4W_BUFFER_HX, D4W_BUFFER_HY = 20000.0, 14000.0


def dist(a, b):
    return math.hypot(a[0] - b[0], a[1] - b[1])


def add2(a, b):
    return (a[0] + b[0], a[1] + b[1])


def sub2(a, b):
    return (a[0] - b[0], a[1] - b[1])


def mul2(a, s):
    return (a[0] * s, a[1] * s)


def unit(a):
    length = math.hypot(a[0], a[1]) or 1.0
    return (a[0] / length, a[1] / length)


def normal(a):
    return (-a[1], a[0])


def rotate_point(p, angle):
    ca, sa = math.cos(angle), math.sin(angle)
    return (p[0] * ca - p[1] * sa, p[0] * sa + p[1] * ca)


def world_point(center, p, angle):
    q = rotate_point(p, angle)
    return (center[0] + q[0], center[1] + q[1])


def world_poly(center, points, angle):
    return [world_point(center, p, angle) for p in points]


def bounds(points):
    xs = [p[0] for p in points]
    ys = [p[1] for p in points]
    return min(xs), min(ys), max(xs), max(ys)


def ellipse_contains(p, c, rx, ry, angle=0.0):
    q = rotate_point((p[0] - c[0], p[1] - c[1]), -angle)
    return (q[0] / rx) ** 2 + (q[1] / ry) ** 2 <= 1.0


def segment_intersection(a, b, c, d):
    den = (b[0] - a[0]) * (d[1] - c[1]) - \
          (b[1] - a[1]) * (d[0] - c[0])
    if abs(den) < 1e-8:
        return None
    t = ((c[0] - a[0]) * (d[1] - c[1]) -
         (c[1] - a[1]) * (d[0] - c[0])) / den
    u = ((c[0] - a[0]) * (b[1] - a[1]) -
         (c[1] - a[1]) * (b[0] - a[0])) / den
    if -1e-7 <= t <= 1.0000001 and -1e-7 <= u <= 1.0000001:
        return (a[0] + (b[0] - a[0]) * t,
                a[1] + (b[1] - a[1]) * t)
    return None


def polygons_touch_or_overlap(a, b):
    """Exact-enough concave polygon overlap test after an AABB broadphase."""
    ab = bounds(a)
    bb = bounds(b)
    if ab[2] < bb[0] or bb[2] < ab[0] or ab[3] < bb[1] or bb[3] < ab[1]:
        return False
    for i in range(len(a)):
        a0, a1 = a[i], a[(i + 1) % len(a)]
        for j in range(len(b)):
            if segment_intersection(a0, a1, b[j], b[(j + 1) % len(b)]) is not None:
                return True
    return legacy.point_in_poly(a[0][0], a[0][1], b) or \
        legacy.point_in_poly(b[0][0], b[0][1], a)


class SpatialSegments:
    """Small uniform-grid index used only while authoring the JSON."""

    def __init__(self, cell=7000.0):
        self.cell = cell
        self.grid = {}
        self.segments = []

    def clear(self):
        self.grid = {}
        self.segments = []

    def add(self, a, b, half, owner=-1):
        idx = len(self.segments)
        self.segments.append((owner, a, b, half))
        x0, y0, x1, y1 = bounds([a, b])
        pad = half + 100.0
        for gx in range(int(math.floor((x0 - pad) / self.cell)),
                        int(math.floor((x1 + pad) / self.cell)) + 1):
            for gy in range(int(math.floor((y0 - pad) / self.cell)),
                            int(math.floor((y1 + pad) / self.cell)) + 1):
                self.grid.setdefault((gx, gy), []).append(idx)

    def nearest_center(self, p, exclude=-1, skip=frozenset(),
                         max_reach=25000.0):
        """Nearest other-road CENTERLINE to p: (dist, owner, point).

        Index-based (grid cells around p, exact projection per candidate),
        never an O(n^2) walk over all segment pairs. `exclude` is one road
        index to ignore (usually the caller's own road); `skip` is a set of
        further road indices to ignore (role-filtered by the caller).
        Iteration order is fixed (cells, then insertion order), ties keep the
        first candidate, so the result is deterministic for a fixed road set.
        Returns (inf, -1, None) when nothing is within max_reach.
        """
        gx = int(math.floor(p[0] / self.cell))
        gy = int(math.floor(p[1] / self.cell))
        radius = int(math.ceil(max_reach / self.cell)) + 1
        best_d = float("inf")
        best_o = -1
        best_q = None
        seen = set()
        for dx in range(-radius, radius + 1):
            for dy in range(-radius, radius + 1):
                for idx in self.grid.get((gx + dx, gy + dy), ()):
                    if idx in seen:
                        continue
                    seen.add(idx)
                    o, a, b, _half = self.segments[idx]
                    if o == exclude or o in skip:
                        continue
                    vx, vy = b[0] - a[0], b[1] - a[1]
                    l2 = vx * vx + vy * vy
                    if l2 < 1e-9:
                        q = a
                    else:
                        t = max(0.0, min(1.0, ((p[0] - a[0]) * vx +
                                               (p[1] - a[1]) * vy) / l2))
                        q = (a[0] + vx * t, a[1] + vy * t)
                    d = dist(p, q)
                    if d < best_d:
                        best_d, best_o, best_q = d, o, q
        return best_d, best_o, best_q

    def clearance(self, p, reach=15000.0):
        """Distance from the nearest asphalt edge; negative means on a road."""
        gx = int(math.floor(p[0] / self.cell))
        gy = int(math.floor(p[1] / self.cell))
        radius = max(1, int(math.ceil(reach / self.cell)))
        best = float("inf")
        for dx in range(-radius, radius + 1):
            for dy in range(-radius, radius + 1):
                for idx in self.grid.get((gx + dx, gy + dy), ()):
                    _o, a, b, half = self.segments[idx]
                    vx, vy = b[0] - a[0], b[1] - a[1]
                    l2 = vx * vx + vy * vy
                    t = 0.0 if l2 < 1e-9 else max(0.0, min(1.0,
                        ((p[0] - a[0]) * vx + (p[1] - a[1]) * vy) / l2))
                    q = (a[0] + vx * t, a[1] + vy * t)
                    best = min(best, dist(p, q) - half)
                    if best < -2000.0:
                        return best
        return best


class CityBuilder:
    def __init__(self, seed):
        self.rng = random.Random(seed)
        self.seed = seed
        self.island = legacy.load_island()
        self.roads = []
        self.roles = []
        self.buildings = []
        self.floors = []
        self.props = []
        self.crosswalks = []
        self.pois = []  # Builder P: {id, kind, pos, size, door} for _meta
        self.poi_bus_stops = []  # Builder P: {id, pos, road_idx}
        self.road_index = SpatialSegments()
        self.building_grid = {}
        self.building_cell = 9000.0
        self.prop_grid = {}
        self.prop_cell = 5000.0
        self.gateway = []
        self.coast_paths = {}
        self.settlements = []
        self.field_regions = []
        self._shore_edges = None
        # (id(road_dict), end) tips the endpoint-attach pass must leave
        # alone: deliberate dead-ends (field gate, lot/driveway stubs, the
        # bounded beachfront). ids stay valid through prune_orphan_streets
        # because prune keeps the same road dict objects.
        self.no_attach_ids = set()
        self.stats = {"rejected_road": 0, "rejected_overlap": 0,
                      "rejected_island": 0, "rejected_reserve": 0,
                      "clipped_roads": 0, "rejected_floors": 0,
                      "rejected_road_reserve": 0, "rejected_shore": 0}

    # ---------------------------------------------------------- reservations
    def in_airport(self, p, pad=0.0):
        return abs(p[0] - AIRPORT_C[0]) < 23500.0 + pad and \
            abs(p[1] - AIRPORT_C[1]) < 30000.0 + pad

    def in_park(self, p, pad=0.0):
        return ellipse_contains(p, PARK_C, 19000.0 + pad,
                                15500.0 + pad, math.radians(-12.0))

    def in_stadium(self, p, pad=0.0):
        return ellipse_contains(p, STADIUM_C, 16000.0 + pad,
                                13500.0 + pad, math.radians(8.0))

    def in_racetrack(self, p, pad=0.0):
        return ellipse_contains(p, RACETRACK_C, 23000.0 + pad,
                                19000.0 + pad, math.radians(-18.0))

    def in_lake(self, p, pad=0.0):
        return ellipse_contains(p, LAKE_C, 17000.0 + pad,
                                11000.0 + pad, math.radians(14.0))

    def reserved(self, p, pad=0.0, airport=True):
        return self.in_park(p, pad) or self.in_stadium(p, pad) or \
            self.in_racetrack(p, pad) or self.in_lake(p, pad) or \
            (airport and self.in_airport(p, pad))

    def in_poi_box(self, p, pad=0.0):
        """v4 district-grid exclusion: every POI/infra/coast box + D4W buffer.

        Checked in add_grid_district() (run midpoints + block cells) so grids
        never cross a POI box. Deliberately NOT in add_road()'s global reject:
        beltway/arterial/coastal geometry (Agent 1) may cross boxes, and
        access leaves must attach. Main-island only; SE island/islets stay
        nature (on_island/poly_on_island unchanged, main ring)."""
        for c, hx, hy in (
                (FAIR_C, FAIR_HX, FAIR_HY),
                (PRISON_C, PRISON_HX, PRISON_HY),
                (DRIVEIN_C, DRIVEIN_HX, DRIVEIN_HY),
                (OUTLETS_C, OUTLETS_HX, OUTLETS_HY),
                (MARKET_C, MARKET_HX, MARKET_HY),
                (PRECINCT_C, PRECINCT_HX, PRECINCT_HY),
                (HOSPITAL_C, HOSPITAL_HX, HOSPITAL_HY),
                (TECH_C, TECH_HX, TECH_HY),
                (LOGISTICS_C, LOGISTICS_HX, LOGISTICS_HY),
                (GOLF_C, GOLF_HX, GOLF_HY),
                (RESORT_C, RESORT_HX, RESORT_HY),
                (LIGHTHOUSE_C, LIGHTHOUSE_HX, LIGHTHOUSE_HY),
                (SOUTHAVEN_C, SOUTHAVEN_HX, SOUTHAVEN_HY),
                (D4W_BUFFER_C, D4W_BUFFER_HX, D4W_BUFFER_HY)):
            if abs(p[0] - c[0]) <= hx + pad and \
                    abs(p[1] - c[1]) <= hy + pad:
                return True
        return False

    def on_island(self, p):
        return self.island is None or legacy.point_in_poly(p[0], p[1], self.island)

    def poly_on_island(self, points):
        if self.island is None:
            return True
        if not all(self.on_island(p) for p in points):
            return False
        # Vertices alone can bridge a concave bay.  Sample each edge as well.
        for i, a in enumerate(points):
            b = points[(i + 1) % len(points)]
            if not self.on_island(mul2(add2(a, b), 0.5)):
                return False
        return True

    def shore_distance(self, p):
        """True nearest-shore distance from the baked main-island ring.

        build_coastal_roads lays its centerline from radial ray_hit() readings,
        but a radial clearance is not a true clearance in a concave bay: the
        nearest water can sit far off the CENTER ray (v4 gate B: two coast_rural
        arcs dipped to ~100-200 px mid-run while every radial sample read
        6500+). Every coastal / seaward point is proven against the real ring
        edges instead, exactly the way eyesore_audit/audit_island.py measures
        it (half = width/2 + 60 must clear the waterline).
        """
        if self._shore_edges is None:
            isl = self.island
            self._shore_edges = list(zip(isl, isl[1:] + isl[:1]))
        best = float("inf")
        for a, b in self._shore_edges:
            if max(a[0], b[0]) < p[0] - best or \
                    min(a[0], b[0]) > p[0] + best or \
                    max(a[1], b[1]) < p[1] - best or \
                    min(a[1], b[1]) > p[1] + best:
                continue
            best = min(best, legacy.dist_point_polyline(p[0], p[1], [a, b]))
        return best

    def push_landward(self, p, half, extra=1400.0):
        """Walk a shore-tight point toward CENTER until its asphalt clears.

        `half` is the audit half-width (width/2 + 60, parking bays included);
        `extra` is the end-trim margin add_road() pulls fresh shore cuts back
        by, so a pushed centerline also survives the trim. Endpoints are never
        passed here (see shore_safe_path): attach points stay put.
        """
        need = half + extra
        p = (float(p[0]), float(p[1]))
        for _ in range(60):
            d = self.shore_distance(p)
            if d >= need or not self.on_island(p):
                break
            inward = unit(sub2(CENTER, p))
            p = add2(p, mul2(inward, (need - d) + 500.0))
        return p

    def shore_safe_path(self, pts, half, extra=1400.0):
        """Landward-corrected copy of a coastal path (endpoints untouched).

        Interior samples are pushed landward, then long spans are midpoint
        checked (up to 4 adaptive rounds): a straight chord between two clear
        soundings can still cut a bay corner, so a tight midpoint is pushed
        too and spliced in. Keeps the discontinuous-coast shape: gateways and
        T-junction ends never move, only the water-side bow does.
        """
        pts = [tuple(p) for p in pts]
        for i in range(1, len(pts) - 1):
            pts[i] = self.push_landward(pts[i], half, extra)
        for _ in range(4):
            out = [pts[0]]
            added = False
            for a, b in zip(pts, pts[1:]):
                mid = mul2(add2(a, b), 0.5)
                if dist(a, b) > 2000.0 and self.on_island(mid) and \
                        self.shore_distance(mid) < half + extra:
                    out.append(self.push_landward(mid, half, extra))
                    added = True
                out.append(b)
            pts = out
            if not added:
                break
        return pts

    def _shore_clear_pieces(self, run, half):
        """Split a clipped run where its asphalt would cross the waterline.

        add_road()'s clip keeps centerlines on land, but a mid-run bow can
        still sit closer than `half` (audit_island rule) to the shore. Runs
        whose midpoint provably clears (shore bow-tie bound) pass through
        untouched; the rest are dense-sampled at 700 px and only the clear
        stretches survive, so the coast stays discontinuous and no road
        file ever carries wet asphalt.
        """
        total = sum(dist(a, b) for a, b in zip(run, run[1:]))
        mid = run[len(run) // 2]
        if self.shore_distance(mid) >= total * 0.5 + half:
            return [run]
        samples = [run[0]]
        for a, b in zip(run, run[1:]):
            length = dist(a, b)
            count = max(1, int(math.ceil(length / 700.0)))
            for k in range(1, count + 1):
                t = k / count
                samples.append((a[0] + (b[0] - a[0]) * t,
                                a[1] + (b[1] - a[1]) * t))
        pieces = []
        cur = []
        for p in samples:
            if self.on_island(p) and self.shore_distance(p) >= half:
                cur.append(p)
            else:
                if len(cur) >= 2:
                    pieces.append(cur)
                cur = []
        if len(cur) >= 2:
            pieces.append(cur)
        return pieces

    # ---------------------------------------------------------- roads
    def add_road(self, points, width=LOCAL_W, lanes=2, center="double_yellow",
                 divider="none", sidewalk="both", sidewalk_w=390.0,
                 role="local", sharp=True, oneway=False, oneway_dir=1,
                 layer=0, bridge=False, parking=None):
        clean = []
        for p in points:
            q = (float(p[0]), float(p[1]))
            if not clean or dist(clean[-1], q) > 1.0:
                clean.append(q)
        if len(clean) < 2:
            return -1
        # Only a deterministic share of each urban role gets curb parking.
        # The editor's per-road switch is the authority for hand edits.
        if parking is None:
            share = PARKING_SHARE.get(role, 0.0)
            parking = PARKING_LANE_W if share > 0.0 \
                and parking_roll(role, clean) < share else 0.0
        parking = max(0.0, float(parking))
        full_width = width + 2.0 * parking
        # Landmark grounds are not just a placement hint. A long grid segment
        # can cross a park or stadium even when both endpoints sit outside it,
        # so reject the whole street unless it is the landmark's own access or
        # closed course. This keeps the reservation valid after curves/skips.
        if role not in ("rural", "airport_access", "racetrack"):
            for a, b in zip(clean, clean[1:]):
                count = max(1, int(math.ceil(dist(a, b) / 900.0)))
                for k in range(count + 1):
                    t = k / count
                    p = (a[0] + (b[0] - a[0]) * t,
                         a[1] + (b[1] - a[1]) * t)
                    if self.reserved(p, 800.0):
                        self.stats["rejected_road_reserve"] += 1
                        return -1
        runs = [clean]
        if self.island is not None:
            runs = legacy.clip_runs_to_polygon(clean, self.island)
            if not runs:
                self.stats["clipped_roads"] += 1
                return -1
            if len(runs) != 1 or len(runs[0]) != len(clean):
                self.stats["clipped_roads"] += 1
        # The clip above keeps centerlines on land, but a mid-run bow can
        # still sit closer than half the asphalt to the shore (v4 gate B).
        # Prove every run against the audit rule and keep only the clear
        # stretches; split coasts stay discontinuous.
        half_audit = full_width * 0.5 + ROAD_SHOULDER
        first = -1
        for run in runs:
            run = [tuple(p) for p in run]
            if len(run) < 2 or dist(run[0], run[-1]) < 1.0:
                continue
            pieces = self._shore_clear_pieces(run, half_audit)
            if not pieces:
                self.stats["rejected_shore"] += 1
                continue
            kept = sum(sum(dist(a, b) for a, b in zip(p, p[1:]))
                       for p in pieces)
            whole = sum(dist(a, b) for a, b in zip(run, run[1:]))
            if len(pieces) != 1 or kept < whole - 1.0:
                self.stats["clipped_roads"] += 1
            for piece in pieces:
                piece = [tuple(p) for p in piece]
                if len(piece) < 2 or dist(piece[0], piece[-1]) < 1.0:
                    continue
                # Clipping to the waterline alone would leave half the asphalt
                # in the sea. Pull newly created shore endpoints back by the
                # road's own half-width plus a shoulder; untouched junction
                # ends stay put.
                trim = half_audit + 1400.0
                if dist(piece[0], clean[0]) > 1.0:
                    piece[0] = add2(piece[0], mul2(unit(sub2(piece[1], piece[0])),
                                                   min(trim, dist(piece[0], piece[1]) * 0.45)))
                if dist(piece[-1], clean[-1]) > 1.0:
                    piece[-1] = add2(piece[-1], mul2(unit(sub2(piece[-2], piece[-1])),
                                                     min(trim, dist(piece[-2], piece[-1]) * 0.45)))
                # A clipped road must still have measurable length, not just
                # two nearly coincident shoreline intersection samples.
                if sum(dist(a, b) for a, b in zip(piece, piece[1:])) < 120.0:
                    continue
                self.roads.append(legacy.road_entry(
                    piece, full_width, lanes, center, divider, sidewalk,
                    sidewalk_w, layer=layer, bridge=bridge, sharp=sharp,
                    oneway=oneway, oneway_dir=oneway_dir, parking=parking))
                self.roles.append(role)
                if first < 0:
                    first = len(self.roads) - 1
        return first

    def add_arc_path(self, points, arc_segments=4, **kwargs):
        """Split long curves into exactly abutting, broadphase-friendly arcs."""
        if len(points) < 2:
            return []
        out = []
        start = 0
        while start < len(points) - 1:
            end = min(start + arc_segments, len(points) - 1)
            out.append(self.add_road(points[start:end + 1], **kwargs))
            start = end
        return out

    def index_roads(self):
        self.road_index.clear()
        for idx, road in enumerate(self.roads):
            pts = road["points"]
            half = road["width"] * 0.5 + ROAD_SHOULDER
            for a, b in zip(pts, pts[1:]):
                self.road_index.add(tuple(a), tuple(b), half, owner=idx)

    def road_clear(self, p):
        return self.road_index.clearance(p)

    def ray_hit(self, origin, direction, poly):
        best = float("inf")
        dx, dy = direction
        for i, a in enumerate(poly):
            b = poly[(i + 1) % len(poly)]
            ex, ey = b[0] - a[0], b[1] - a[1]
            den = dx * ey - dy * ex
            if abs(den) < 1e-10:
                continue
            t = ((a[0] - origin[0]) * ey - (a[1] - origin[1]) * ex) / den
            u = ((a[0] - origin[0]) * dy - (a[1] - origin[1]) * dx) / den
            if t > 0.0 and 0.0 <= u <= 1.0:
                best = min(best, t)
        return best

    def build_beltway(self):
        ring = []
        count = 128
        exponent = 3.15
        for i in range(count):
            a = math.tau * i / count
            ca, sa = math.cos(a), math.sin(a)
            radius = ((abs(ca) / 148000.0) ** exponent +
                      (abs(sa) / 126000.0) ** exponent) ** (-1.0 / exponent)
            radius *= 1.0 + 0.070 * math.sin(3.0 * a + 0.7) + \
                0.038 * math.sin(7.0 * a - 0.4)
            shore = self.ray_hit(CENTER, (ca, sa), self.island)
            radius = min(radius, shore - 18500.0)
            ring.append((CENTER[0] + ca * radius, CENTER[1] + sa * radius))
        ring = legacy.chaikin(ring, closed=True, passes=1)
        # Chaikin doubles the vertices; use every second one to retain the
        # authored gateway indices while softening the rounded rectangle.
        ring = ring[::2]
        for i, p in enumerate(ring):
            while not self.on_island(p):
                p = add2(CENTER, mul2(sub2(p, CENTER), 0.97))
            ring[i] = p
        self.beltway = ring
        for start in range(0, count, 4):
            pts = [ring[(start + j) % count] for j in range(5)]
            self.add_road(pts, HIGHWAY_W, 6, "double_yellow", "median",
                          "none", 390.0, role="highway", sharp=False)

        targets = [(39000, -5000), (43000, 39000), (0, 47000),
                   (-47000, 40000), (-43000, -4000), (-20000, -5000),
                   (-5000, -43000), (39000, -42000)]
        for number, gi in enumerate(range(0, count, 16)):
            c = ring[gi]
            prev = ring[(gi - 4) % count]
            nex = ring[(gi + 4) % count]
            radial = unit(sub2(c, CENTER))
            tangent = unit(sub2(ring[(gi + 2) % count],
                                ring[(gi - 2) % count]))
            inner = add2(c, mul2(radial, -7200.0))
            outer = add2(c, mul2(radial, 7200.0))
            # An outward radial can enter a concave bay even though the ring
            # itself is well inland. Keep the shared outer gateway on land,
            # with a little extra room for the ramp shoulder.
            for _ in range(100):
                if self.on_island(outer):
                    break
                outer = add2(c, mul2(sub2(outer, c), 0.95))
            for _ in range(3):
                outer = add2(c, mul2(sub2(outer, c), 0.97))

            def entry(a, merge):
                return legacy.bezier_points(
                    a, add2(a, mul2(radial, 2100.0 if a == inner else -2100.0)),
                    add2(merge, mul2(tangent, -2700.0)), merge, 12)

            def leave(merge, a):
                return legacy.bezier_points(
                    merge, add2(merge, mul2(tangent, 2700.0)),
                    add2(a, mul2(radial, 2100.0 if a == inner else -2100.0)),
                    a, 12)

            for path in (entry(inner, prev), leave(nex, inner),
                         entry(outer, nex), leave(prev, outer)):
                self.add_road(path, RAMP_W, 1, "none", "none", "none",
                              390.0, role="ramp", sharp=False, oneway=True)

            target = targets[number]
            # Arterials respect the same reserved landmark grounds as the
            # local grid. In particular, the south-east gateway must curve
            # around the stadium instead of driving through its stands.
            bend_amount = 0.0
            arterial = []
            for attempt in range(12):
                if attempt:
                    bend_amount = (1.0 if attempt % 2 else -1.0) * \
                        (6500.0 + 5000.0 * ((attempt - 1) // 2))
                bend = mul2(normal(radial), bend_amount)
                mid = add2(mul2(add2(inner, target), 0.5), bend)
                arterial = [inner,
                            add2(inner, mul2(sub2(target, inner), 0.28)),
                            mid,
                            add2(inner, mul2(sub2(target, inner), 0.76)), target]
                if not any(self.reserved(legacy.sample_polyline(arterial, t)[0], 2500.0)
                           for t in [j / 24.0 for j in range(25)]):
                    break
            arterial_index = self.add_road(
                arterial, ARTERIAL_W, 4, "double_yellow", "median",
                "both", 500.0, role="arterial", sharp=False)
            self.gateway.append({"index": gi, "center": c, "inner": inner,
                                 "outer": outer, "radial": radial,
                                 "tangent": tangent, "prev": prev, "next": nex,
                                 "arterial_index": arterial_index,
                                 "arterial_target": target})

    def build_coastal_roads(self):
        # Three separated facilities, not another continuous decorative ring.
        # Each begins/ends at a real beltway gateway, so remote roads remain
        # reachable in the pause-map graph and by traffic.
        for k in (0, 1, 3, 5, 6):
            g0, g1 = self.gateway[k], self.gateway[(k + 1) % 8]
            p0, p1 = g0["outer"], g1["outer"]
            a0 = math.atan2(g0["center"][1] - CENTER[1],
                            g0["center"][0] - CENTER[0])
            a1 = math.atan2(g1["center"][1] - CENTER[1],
                            g1["center"][0] - CENTER[0])
            while a1 <= a0:
                a1 += math.tau
            pts = [p0]
            for j in range(1, 12):
                t = j / 12.0
                a = a0 + (a1 - a0) * t
                direction = (math.cos(a), math.sin(a))
                shore = self.ray_hit(CENTER, direction, self.island)
                belt = self.ray_hit(CENTER, direction, self.beltway)
                radius = max(shore - 10500.0, belt + 6500.0)
                radius = min(radius, shore - 6500.0)
                radius += 1400.0 * math.sin(t * math.pi * 3.0 + k)
                pts.append((CENTER[0] + direction[0] * radius,
                            CENTER[1] + direction[1] * radius))
            pts.append(p1)
            # A radial ray_hit clearance is not a true clearance in a concave
            # bay (v4 gate B: arcs dipped to ~100-200 px mid-run while every
            # radial sample read 6500+). Prove every sample against the real
            # ring and bow the path landward; gateways stay put so the coast
            # stays discontinuous and attached. Half covers a rolled parking
            # bay too, so the asphalt clears even where bays spawn.
            pts = self.shore_safe_path(
                pts, COLLECTOR_W * 0.5 + ROAD_SHOULDER + PARKING_LANE_W)
            role = "coast_resort" if k in (0, 1) else "coast_rural"
            self.add_arc_path(pts, arc_segments=4, width=COLLECTOR_W,
                              lanes=2, center="double_yellow", divider="none",
                              sidewalk="both", sidewalk_w=390.0,
                              role=role, sharp=False)
            self.coast_paths[k] = pts

    def region_contains(self, shape, center, p, hx, hy, angle):
        q = rotate_point(sub2(p, center), -angle)
        if shape == "rect":
            return abs(q[0]) <= hx and abs(q[1]) <= hy
        return (q[0] / hx) ** 2 + (q[1] / hy) ** 2 <= 1.0

    def add_grid_district(self, name, center, xs, ys, hx, hy, angle,
                          role, skip=0.0, shape="ellipse"):
        """Add interrupted street runs and return local block rectangles."""
        accepted_v = {}
        accepted_h = {}
        for i, x in enumerate(xs):
            for j in range(len(ys) - 1):
                a = world_point(center, (x, ys[j]), angle)
                b = world_point(center, (x, ys[j + 1]), angle)
                mid = mul2(add2(a, b), 0.5)
                ok = self.region_contains(shape, center, a, hx, hy, angle) and \
                    self.region_contains(shape, center, b, hx, hy, angle) and \
                    not self.reserved(mid, 1300.0) and \
                    not self.in_poi_box(mid, 1300.0)
                if ok and skip > 0.0:
                    # Keep the central 70% continuous; fragment the fringe.
                    q = rotate_point(sub2(mid, center), -angle)
                    fringe = max(abs(q[0]) / hx, abs(q[1]) / hy)
                    if self.rng.random() < skip * max(0.15, fringe):
                        ok = False
                accepted_v[(i, j)] = ok
        for j, y in enumerate(ys):
            for i in range(len(xs) - 1):
                a = world_point(center, (xs[i], y), angle)
                b = world_point(center, (xs[i + 1], y), angle)
                mid = mul2(add2(a, b), 0.5)
                ok = self.region_contains(shape, center, a, hx, hy, angle) and \
                    self.region_contains(shape, center, b, hx, hy, angle) and \
                    not self.reserved(mid, 1300.0) and \
                    not self.in_poi_box(mid, 1300.0)
                if ok and skip > 0.0:
                    q = rotate_point(sub2(mid, center), -angle)
                    fringe = max(abs(q[0]) / hx, abs(q[1]) / hy)
                    if self.rng.random() < skip * max(0.15, fringe):
                        ok = False
                accepted_h[(i, j)] = ok

        def emit_runs(vertical, fixed_index):
            accepted = accepted_v if vertical else accepted_h
            values = ys if vertical else xs

            def emit(run_start, end):
                local = [(xs[fixed_index], values[k]) for k in range(run_start, end + 1)] \
                    if vertical else [(values[k], ys[fixed_index]) for k in range(run_start, end + 1)]
                major = fixed_index % 3 == 0
                self.add_road(world_poly(center, local, angle),
                              COLLECTOR_W if major else LOCAL_W, 2,
                              "double_yellow", "none", "both", 390.0,
                              role=role, sharp=True)

            run_start = None
            for j in range(len(values) - 1):
                active = accepted.get((fixed_index, j), False)
                if active and run_start is None:
                    run_start = j
                if run_start is not None and not active:
                    emit(run_start, j)
                    run_start = None
            if run_start is not None:
                emit(run_start, len(values) - 1)

        for i in range(len(xs)):
            emit_runs(True, i)
        for j in range(len(ys)):
            emit_runs(False, j)

        cells = []
        for i in range(len(xs) - 1):
            for j in range(len(ys) - 1):
                local = [(xs[i], ys[j]), (xs[i + 1], ys[j]),
                         (xs[i + 1], ys[j + 1]), (xs[i], ys[j + 1])]
                wc = world_point(center, ((xs[i] + xs[i + 1]) * 0.5,
                                          (ys[j] + ys[j + 1]) * 0.5), angle)
                if not self.region_contains(shape, center, wc, hx * 0.96,
                                            hy * 0.96, angle):
                    continue
                if self.reserved(wc, 2500.0) or self.in_poi_box(wc, 2500.0):
                    continue
                cells.append({"center": center, "angle": angle,
                              "rect": (xs[i], ys[j], xs[i + 1], ys[j + 1]),
                              "role": role, "world_center": wc,
                              "name": name})
        return cells

    def build_neighborhood_roads(self):
        cells = []
        cells += self.add_grid_district(
            "downtown", (0.0, 0.0),
            [-44000, -35000, -27000, -19000, -11000, -4000, 4000,
             12000, 20000, 28000, 36000, 45000],
            [-38000, -30000, -22000, -14000, -5000, 4000,
             12000, 20000, 28000, 37000],
            50000, 43000, math.radians(-6.0), "downtown", shape="rect")
        cells += self.add_grid_district(
            "west_midtown", (-85000.0, 5000.0),
            [-38000, -28500, -19000, -9500, 0, 9500, 19000, 28500, 38000],
            [-58000, -46500, -35000, -23500, -12000, 0,
             12000, 23500, 35000, 46500, 58000],
            43000, 64000, math.radians(4.0), "midtown", skip=0.08)
        cells += self.add_grid_district(
            "south_midtown", (-12000.0, 76000.0),
            [-58000, -45000, -32000, -19000, -6000, 7000,
             20000, 33000, 46000, 58000],
            [-31000, -18500, -6000, 6500, 19000, 31000],
            64000, 35000, math.radians(-3.0), "midtown", skip=0.12)
        # v4: D4 north grid DELETED (replaced by PRISON box + D4W woodland
        # buffer reserves above; no district streets there). D5-E is the only
        # residential district, shrunk to ~30k x 38k half-extents.
        cells += self.add_grid_district(
            "east_residential", (90000.0, 8000.0),
            [-30000, -18000, -6000, 6000, 18000, 30000],
            [-36000, -24000, -12000, 0, 12000, 24000, 36000],
            30000, 38000, math.radians(-12.0), "residential", skip=0.20)
        self.grid_cells = cells

        # v4: both D6 estates DELETED. Ex-E1 is the STARLITE DRIVE-IN field and
        # ex-E2 the GATEWAY OUTLETS park (Agent 1 access collectors + Agent 3
        # slabs/buildings); no cul-de-sac housing, no add_subdivision calls.

        # The eight radial arterials are authored before the local grids. Their
        # destination is snapped onto the nearest actual local centerline now
        # that the grids exist, so no grand avenue ends in the middle of a lot.
        for gateway in self.gateway:
            idx = int(gateway["arterial_index"])
            if idx < 0:
                continue
            current = tuple(self.roads[idx]["points"][-1])
            distance, target = self.nearest_street_point(
                current, {"downtown", "midtown", "residential"})
            if target is not None and distance > 1.0:
                self.roads[idx]["points"][-1] = [target[0], target[1]]

    def nearest_street_point(self, p, allowed_roles, exclude=frozenset()):
        best = (float("inf"), None)
        for i, road in enumerate(self.roads):
            if i in exclude or self.roles[i] not in allowed_roles:
                continue
            for a, b in zip(road["points"], road["points"][1:]):
                vx, vy = b[0] - a[0], b[1] - a[1]
                l2 = vx * vx + vy * vy
                if l2 < 1e-8:
                    continue
                t = max(0.0, min(1.0, ((p[0] - a[0]) * vx +
                                      (p[1] - a[1]) * vy) / l2))
                q = (a[0] + vx * t, a[1] + vy * t)
                d = dist(p, q)
                if d < best[0]:
                    best = (d, q)
        return best

    def build_industrial(self):
        center = PORT_C
        angle = math.radians(-7.0)
        xs = [-28000, -14000, 0, 14000, 28000]
        ys = [-24000, -8000, 8000, 24000]
        for x in xs:
            self.add_road(world_poly(center, [(x, ys[0]), (x, ys[-1])], angle),
                          COLLECTOR_W, 2, "double_yellow", "none", "both",
                          390.0, role="industrial")
        for y in ys:
            self.add_road(world_poly(center, [(xs[0], y), (xs[-1], y)], angle),
                          COLLECTOR_W, 2, "double_yellow", "none", "both",
                          390.0, role="industrial")
        # Freight access joins the western/south-western gateway rather than
        # ending as an isolated decorative road.
        g = self.gateway[4]
        port_gate = world_point(center, (28000, -8000), angle)
        self.add_road([g["outer"], (-162000.0, 9000.0), port_gate],
                      ARTERIAL_W, 4, "double_yellow", "median", "both",
                      500.0, role="arterial", sharp=False)
        self.industrial_cells = []
        for i in range(len(xs) - 1):
            for j in range(len(ys) - 1):
                self.industrial_cells.append({
                    "center": center, "angle": angle,
                    "rect": (xs[i], ys[j], xs[i + 1], ys[j + 1])})

    def build_airport(self):
        x, y = AIRPORT_C
        # Airfield pavement is walkable/drivable floor geometry, not a public
        # road route: AI traffic must never spawn on a runway or taxiway.
        self.add_floor(legacy.rect_pts(x, y, 1800.0, 37000.0),
                       color="424950", radius=40.0)
        self.add_floor(legacy.rect_pts(x - 4700, y - 500, 600.0, 32000.0),
                       color="646963", radius=35.0)
        for yy in (-12500.0, -2500.0, 11500.0):
            self.add_floor(legacy.rect_pts(x - 2350, y + yy, 4700.0, 600.0),
                           color="646963", radius=35.0)
            self.add_floor(legacy.rect_pts(x - 2350, y + yy, 4700.0, 55.0),
                           color="c5a84d", radius=0.0)
        self.add_floor(legacy.rect_pts(x - 4700, y - 500, 55.0, 31500.0),
                       color="c5a84d", radius=0.0)
        for yy in range(-15600, 15601, 2400):
            self.add_floor(legacy.rect_pts(x, y + yy, 95.0, 1050.0),
                           color="dedfd8", radius=0.0)
        for end in (-1.0, 1.0):
            for bar in range(-4, 5):
                self.add_floor(legacy.rect_pts(x + bar * 175.0,
                                               y + end * 16900.0,
                                               105.0, 1050.0),
                               color="dedfd8", radius=0.0)
        # Airport access is an ordinary public road only west of the secure
        # apron; the airfield pavement above never enters the road graph.
        access = [self.gateway[0]["outer"], (151000.0, -39000.0),
                  (161000.0, -39000.0), (166000.0, -43000.0)]
        self.add_road(access, COLLECTOR_W, 2, "double_yellow", "none",
                      "both", 390.0, role="airport_access", sharp=False)
        self.add_road([(166000.0, -58000.0), (166000.0, -27000.0)],
                      COLLECTOR_W, 2, "double_yellow", "none", "both",
                      390.0, role="airport_access")

    def build_racetrack(self):
        cx, cy = RACETRACK_C
        local = [(-15000, -5000), (-8000, -13000), (4000, -14500),
                 (15000, -8000), (17000, 2000), (9000, 10500),
                 (-1000, 14000), (-12000, 10000), (-17000, 2500),
                 (-11000, -1000), (-6000, 2000), (-2500, -2500),
                 (-15000, -5000)]
        angle = math.radians(-18.0)
        track = world_poly((cx, cy), local, angle)
        self.add_arc_path(track, arc_segments=3, width=1800.0, lanes=3,
                          center="dashed_white", divider="none", sidewalk="none",
                          sidewalk_w=390.0, role="racetrack", sharp=False,
                          oneway=True)
        # Pit lane peels off the long right-hand straight along the racing
        # line and rejoins it the same way, instead of floating as an
        # isolated decorative curve inside the infield. Both bezier handles
        # at the track joints run ALONG the track's rendered tangent there
        # (the across-vertex chord the centripetal Catmull-Rom sampler in
        # city.gd fits through the same control points: departure leaves
        # down the straight, arrival comes back along it); the 3000 px
        # infield offset between the endpoints supplies the inward bow, so
        # the pit runs parallel inside the oval, clear of the racing line.
        track_a = world_point((cx, cy), (15000, -8000), angle)
        track_b = world_point((cx, cy), (17000, 2000), angle)
        track_prev = world_point((cx, cy), (4000, -14500), angle)
        track_next = world_point((cx, cy), (9000, 10500), angle)
        tan_a = unit(sub2(track_b, track_prev))
        tan_b = unit(sub2(track_next, track_a))
        mid_track = mul2(add2(track_a, track_b), 0.5)
        offset_dir = unit(sub2((cx, cy), mid_track))
        pit_a = add2(track_a, mul2(offset_dir, 3000.0))
        pit_b = add2(track_b, mul2(offset_dir, 3000.0))
        # Handle length 1500 keeps the inward S-bow gentle: longer handles
        # would overshoot into a visible swerve, shorter ones would kink the
        # departure. Join angles are exact regardless (bezier endpoint
        # tangents equal the handle directions).
        entry = legacy.bezier_points(track_a,
                                     add2(track_a, mul2(tan_a, 1500.0)),
                                     add2(pit_a, mul2(tan_a, -1500.0)),
                                     pit_a, 10)
        exit_curve = legacy.bezier_points(pit_b,
                                          add2(pit_b, mul2(tan_b, 1500.0)),
                                          add2(track_b, mul2(tan_b, -1500.0)),
                                          track_b, 10)
        pit = entry + [mul2(add2(pit_a, pit_b), 0.5)] + exit_curve
        self.add_road(pit, 620.0, 1, "none", "none", "none", 390.0,
                      role="racetrack", sharp=False, oneway=True)
        gate = world_point((cx, cy), (-18500, 3000), angle)
        self.add_road([self.gateway[7]["outer"], (132000.0, -112000.0), gate],
                      COLLECTOR_W, 2, "double_yellow", "none", "both",
                      390.0, role="rural", sharp=False)
        # Paved paddock gate up to the closed course. It is deliberately floor
        # geometry rather than a public road intersection with the racing line.
        track_gate = world_point((cx, cy), (-17000, 2500), angle)
        self.add_floor(legacy.path_ribbon([gate, track_gate], 900.0),
                       color="55595b", radius=40.0)

    def build_rural_roads(self):
        # Farm lanes double as field boundaries.  Their sparse settlement is a
        # deliberate contrast to the urban street sections.
        for region_index, (center, angle, cols, rows, cw, ch) in enumerate((
                ((-68000.0, 179000.0), math.radians(7.0), 5, 3, 19000.0, 17500.0),
                ((-35000.0, -188000.0), math.radians(-9.0), 4, 3, 21000.0, 18500.0))):
            self.field_regions.append((center, angle, cols, rows, cw, ch))
            width, height = cols * cw, rows * ch
            for i in range(0, cols + 1, 2):
                x = -width * 0.5 + i * cw
                pts = world_poly(center, [(x, -height * 0.5 - 5000),
                                          (x + 1800, 0),
                                          (x, height * 0.5 + 5000)], angle)
                if all(self.on_island(p) for p in pts):
                    self.add_road(pts, LOCAL_W, 2, "double_yellow", "none",
                                  "none", 390.0, role="farm_road", sharp=False)
            for j in range(0, rows + 1, 2):
                y = -height * 0.5 + j * ch
                pts = world_poly(center, [(-width * 0.5 - 5000, y),
                                          (0, y - 1200),
                                          (width * 0.5 + 5000, y)], angle)
                if all(self.on_island(p) for p in pts):
                    self.add_road(pts, LOCAL_W, 2, "double_yellow", "none",
                                  "none", 390.0, role="farm_road", sharp=False)
            gateway = self.gateway[2 if region_index == 0 else 6]
            _, target = self.nearest_street_point(gateway["outer"], {"farm_road"})
            if target is not None:
                mid = mul2(add2(gateway["outer"], target), 0.5)
                self.add_road([gateway["outer"],
                               add2(mid, (2400.0, -1800.0)), target],
                              LOCAL_W, 2, "double_yellow", "none", "none", 390.0,
                              role="farm_road", sharp=False)
        # Lake access comes from the north-west gateway and stays west of the
        # arable patchwork; no suburban grid invades the woodland shoreline.
        self.add_road([self.gateway[6]["outer"], (-30000.0, -137000.0),
                       (-45000.0, -141000.0), (-50000.0, -143000.0)],
                      LOCAL_W, 2, "double_yellow", "none", "none", 390.0,
                      role="rural", sharp=False)

    def build_settlements(self):
        # A resort town on the south-east drive and a quieter village on the
        # north coast.  Side streets meet the sampled coastal centerline.
        for k, t, name, size in ((1, 0.53, "Southhaven", 1.3),
                                 (6, 0.47, "Northwick", 1.0)):
            path = self.coast_paths[k]
            p, tangent = legacy.sample_polyline(path, t)
            toward_city = unit(sub2(CENTER, p))
            inland = normal(tangent)
            if inland[0] * toward_city[0] + inland[1] * toward_city[1] < 0.0:
                inland = mul2(inland, -1.0)
            self.settlements.append({"name": name, "pos": p, "size": size,
                                     "tangent": tangent, "inland": inland})
            for offset in (-5200.0, 0.0, 5200.0):
                start = add2(p, mul2(tangent, offset * size))
                end = add2(start, mul2(inland, 10500.0 * size))
                bend = add2(mul2(add2(start, end), 0.5),
                            mul2(tangent, 900.0 * size))
                self.add_road([start, bend, end], LOCAL_W, 2,
                              "double_yellow", "none", "both", 390.0,
                              role="settlement", sharp=False)
            # A short landward collector makes a readable village block.
            a = add2(p, mul2(inland, 10500.0 * size))
            self.add_road([add2(a, mul2(tangent, -6800.0 * size)),
                           add2(a, mul2(tangent, 6800.0 * size))],
                          LOCAL_W, 2, "double_yellow", "none", "both", 390.0,
                          role="settlement")
            # Mark nearby coastal arcs for appropriately sparse beach homes.
            for i, road in enumerate(self.roads):
                if not self.roles[i].startswith("coast_"):
                    continue
                mid = legacy.sample_polyline(road["points"], 0.5)[0]
                if dist(mid, p) < 14500.0 * size:
                    self.roles[i] = "settlement_coast"

    def build_landmark_access_roads(self):
        # Stadium: an outer circulation loop plus two real connections. This
        # also gives the two parking fields and all stands a street address.
        ring = [world_point(STADIUM_C,
                            (math.cos(math.tau * k / 24) * 18500.0,
                             math.sin(math.tau * k / 24) * 15500.0),
                            math.radians(8.0)) for k in range(25)]
        ring_ids = set(x for x in self.add_arc_path(
            ring, arc_segments=4, width=COLLECTOR_W, lanes=2,
            center="double_yellow", divider="none",
            sidewalk="both", sidewalk_w=390.0,
            role="stadium_access", sharp=False) if x >= 0)
        for k in (0, 12):
            start = ring[k]
            # The ring itself is excluded so a connector starting on it can
            # never snap back onto its own asphalt; stadium_access is allowed
            # so a connector can land on the ring (or a sibling connector)
            # instead of stopping in the grass short of it.
            _, target = self.nearest_street_point(
                start, {"downtown", "midtown", "residential", "arterial",
                        "stadium_access"}, exclude=ring_ids)
            if target is not None:
                tangent = unit(sub2(target, start))
                mid = add2(mul2(add2(start, target), 0.5),
                           mul2(normal(tangent), 1200.0))
                self.add_road([start, mid, target], COLLECTOR_W, 2,
                              "double_yellow", "none", "both", 390.0,
                              role="stadium_access", sharp=False)

        # Airport terminal forecourt: public traffic reaches the doors instead
        # of stopping in a remote parking apron.
        terminal_loop = [(166000.0, -55500.0), (170000.0, -55500.0),
                         (174000.0, -52000.0), (174000.0, -34000.0),
                         (170000.0, -31000.0), (166000.0, -31000.0)]
        self.add_road(terminal_loop, COLLECTOR_W, 2, "double_yellow",
                      "none", "both", 390.0, role="airport_access",
                      sharp=False)

    # -------------------------------------------------- v4 access (Builder R)
    def seaward_gateway(self, target):
        """Gateway whose outer sits closest to a seaward target point."""
        return min(self.gateway, key=lambda g: dist(g["outer"], target))

    def chord_outside_ring(self, a, b, margin=4000.0, step=4000.0):
        """Densified a->b chord with every INTERIOR sample pushed outside the beltway.

        Both endpoints are expected outside the ring, but the straight chord
        can still clip a ring corner, which would stamp an illegal at-grade
        highway crossing. Intruding INTERIOR samples are pushed radially
        outward from CENTER until they clear the ring by margin (just past
        the combined asphalt shoulders, so the push stays on land near the
        shore). The endpoints are never moved: they are authored attach
        points (a gateway throat, a resort anchor), and pushing the far end
        used to reluctantly drag it a few thousand px off its anchor and
        leave a kinked hook short of where the next road starts. A push
        that would leave the island is reverted: audit_island outranks a
        theoretical highway proximity.
        """
        total = dist(a, b)
        count = max(1, int(math.ceil(total / step)))
        pts = []
        for k in range(count + 1):
            t = k / count
            p = (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t)
            if 0 < k < count:
                for _ in range(12):
                    d = legacy.dist_point_polyline(p[0], p[1], self.beltway)
                    if d >= margin:
                        break
                    q = add2(p, mul2(unit(sub2(p, CENTER)),
                                     margin - d + 1000.0))
                    if not self.on_island(q):
                        break
                    p = q
            pts.append(p)
        return pts

    def inner_leg_points(self, start, end):
        """Bent start->end leg that stays clear of reserves and the beltway."""
        direction = unit(sub2(end, start))
        n = normal(direction)
        for bend_amount in (0.0, 6500.0, -6500.0, 11500.0, -11500.0,
                            16500.0, -16500.0, 21500.0):
            bend = mul2(n, bend_amount)
            pts = [start]
            for t in (0.35, 0.7):
                pts.append(add2(add2(start, mul2(sub2(end, start), t)), bend))
            pts.append(end)
            blocked = False
            for a, b in zip(pts, pts[1:]):
                samples = max(1, int(math.ceil(dist(a, b) / 900.0)))
                for k in range(samples + 1):
                    t = k / samples
                    p = (a[0] + (b[0] - a[0]) * t,
                         a[1] + (b[1] - a[1]) * t)
                    if self.reserved(p, 800.0):
                        blocked = True
                        break
                    if legacy.dist_point_polyline(p[0], p[1], self.beltway) \
                            < 3000.0:
                        blocked = True
                        break
                    if self.shore_distance(p) < ARTERIAL_W * 0.5 + \
                            ROAD_SHOULDER + 1400.0:
                        blocked = True
                        break
                if blocked:
                    break
            if not blocked:
                return pts
        return [start, end]

    def _dist_to_beltway(self, p):
        """Distance from p to the beltway centerline + nearest point on it."""
        best_d = float("inf")
        best_q = self.beltway[0]
        ring = self.beltway
        for a, b in zip(ring, ring[1:] + ring[:1]):
            vx, vy = b[0] - a[0], b[1] - a[1]
            l2 = vx * vx + vy * vy
            if l2 < 1e-9:
                q = a
            else:
                t = max(0.0, min(1.0, ((p[0] - a[0]) * vx +
                                       (p[1] - a[1]) * vy) / l2))
                q = (a[0] + vx * t, a[1] + vy * t)
            d = dist(p, q)
            if d < best_d:
                best_d, best_q = d, q
        return best_d, best_q

    def _resort_anchor(self, seed):
        """Seaview gateway anchor pushed clear of the beltway ring.

        The authored resort gateway sits ~600 px from the beltway centerline,
        inside the highway's own asphalt, so an outer leg ending there would
        either stop short in a kinked hook or meet the highway at grade.
        Walk the anchor away from the nearest beltway point until it clears
        the ring by RESORT_ANCHOR_CLEAR, keeping it on the island and clear
        of shore/reserves; fall back to the authored point if the walk fails
        its guards. Deterministic: no RNG, segment order is fixed.
        """
        anchor = (float(seed[0]), float(seed[1]))
        for _ in range(40):
            d, q = self._dist_to_beltway(anchor)
            if d >= RESORT_ANCHOR_CLEAR:
                break
            away = unit(sub2(anchor, q))
            if away == (0.0, 0.0):
                break
            nxt = add2(anchor, mul2(away, 500.0))
            if not self.on_island(nxt):
                break
            if self.shore_distance(nxt) < ARTERIAL_W * 0.5 + \
                    ROAD_SHOULDER + 1400.0:
                break
            if self.reserved(nxt, 800.0):
                break
            anchor = nxt
        return anchor

    def build_v4_access_roads(self):
        """Access leaves for the v4 replacements + Seaview (Builder R).

        E1/E2 estate spines are gone: the drive-in reuses the E1 corridor as
        an entry collector, the outlets reuse the E2 site as a retail loop.
        The D4 North grid is gone except one gated prison spur. The old
        university box holds the fairground (N+E collectors). Market and
        precinct are infill on existing streets plus one lot stub. Seaview is
        an A4 arterial via the nearest seaward gateway outer, a resort
        collector loop and a beachfront street. Every road below attaches to
        the main component (shared endpoints / real junctions); no new road
        is a through-road.
        Width law: HIGHWAY 2880 / ARTERIAL 2400 / COLLECTOR 1440 / LOCAL
        960 / RAMP 640. Arterials never take parking bays.
        """
        # ---- fairground N + E collectors around the old university box.
        self.add_road([(8000.0, 31000.0), (62000.0, 31000.0)],
                      COLLECTOR_W, 2, "double_yellow", "none",
                      "both", 390.0, role="midtown", sharp=True, parking=0.0)
        self.add_road([(55000.0, 25000.0), (55000.0, 63000.0)],
                      COLLECTOR_W, 2, "double_yellow", "none",
                      "both", 390.0, role="midtown", sharp=True,
                      parking=PARKING_LANE_W)
        # ---- drive-in entry collector: E1 corridor reuse, ends at field gate.
        # The gate end is a deliberate dead-end (marked, never attached);
        # the street end is free to snap onto its neighbour.
        gate = (DRIVEIN_C[0] - DRIVEIN_HX - 1500.0, DRIVEIN_C[1])
        distance, start = self.nearest_street_point(
            gate, {"downtown", "midtown", "residential", "arterial"})
        if start is not None:
            start = tuple(start)
            mark = len(self.roads)
            self.add_road([start, mul2(add2(start, gate), 0.5), gate],
                          COLLECTOR_W, 2, "double_yellow", "none",
                          "both", 390.0, role="midtown", sharp=False,
                          parking=PARKING_LANE_W)
            self._exempt_recent(mark, ends=(-1,))
        # ---- outlet retail loop + lot entries + connector (E2 site reuse).
        # Built as four open sides (shared corner endpoints link them): a
        # closed duplicate-point ring would trip add_road's degenerate-run
        # skip and build nothing. The connector anchor is resolved BEFORE
        # the loop exists, so it attaches to the pre-existing graph.
        cx, cy = OUTLETS_C
        _, anchor = self.nearest_street_point(
            (cx - 12000.0, cy), {"downtown", "midtown", "residential",
                                "arterial", "rural", "farm_road"})
        x0, x1, y0, y1 = cx - 12000.0, cx + 12000.0, cy - 8000.0, cy + 8000.0
        for side in ([(x0, y0), (x1, y0)], [(x1, y0), (x1, y1)],
                     [(x1, y1), (x0, y1)], [(x0, y1), (x0, y0)]):
            self.add_road(side, COLLECTOR_W, 2, "double_yellow", "none",
                          "both", 390.0, role="midtown", sharp=True,
                          parking=PARKING_LANE_W)
        # The two lot entries are deliberate driveway stubs (marked, never
        # attached); the loop sides and connector join by construction.
        mark = len(self.roads)
        self.add_road([(cx - 4000.0, cy - 8000.0), (cx - 4000.0, cy - 4500.0)],
                      LOCAL_W, 2, "double_yellow", "none",
                      "both", 390.0, role="midtown", sharp=True, parking=0.0)
        self.add_road([(cx + 4000.0, cy + 8000.0), (cx + 4000.0, cy + 4500.0)],
                      LOCAL_W, 2, "double_yellow", "none",
                      "both", 390.0, role="midtown", sharp=True, parking=0.0)
        self._exempt_recent(mark)
        if anchor is not None:
            anchor = tuple(anchor)
            corner = (cx - 12000.0, cy)
            self.add_road([anchor, add2(mul2(add2(anchor, corner), 0.5),
                                        (0.0, 1500.0)), corner],
                          COLLECTOR_W, 2, "double_yellow", "none",
                          "both", 390.0, role="midtown", sharp=False,
                          parking=PARKING_LANE_W)
        # ---- prison spur: single gated LOCAL off the main graph, gate mid-spur
        # (gate prop placed mid-spur by Builder P; rural role keeps it sidewalk-
        # free, unlit and in the MUTCD-restored category).
        gate_p = (PRISON_C[0], PRISON_C[1])
        skirt = (PRISON_C[0], PRISON_C[1] + PRISON_HY + 3000.0)
        _, start = self.nearest_street_point(
            skirt, {"downtown", "midtown", "residential", "arterial",
                    "rural", "farm_road", "stadium_access", "airport_access"})
        if start is not None:
            start = tuple(start)
            end = (PRISON_C[0], PRISON_C[1] - PRISON_HY - 1500.0)
            self.add_road([start, mul2(add2(start, gate_p), 0.5), gate_p,
                           mul2(add2(gate_p, end), 0.5), end],
                          LOCAL_W, 2, "double_yellow", "none",
                          "none", 390.0, role="rural", sharp=False, parking=0.0)
        # ---- precinct lot street: short leaf stub, never a through-route.
        # Deliberate at both ends (marked); the attach pass leaves it alone.
        # Market hall takes no new road (existing high-street frontage).
        lot_c = (PRECINCT_C[0], PRECINCT_C[1])
        distance, start = self.nearest_street_point(
            lot_c, {"downtown", "midtown", "residential", "arterial"})
        if start is not None and distance > 1200.0:
            start = tuple(start)
            direction = unit(sub2(lot_c, start))
            end = add2(start, mul2(direction, min(6000.0,
                                                  dist(start, lot_c) * 0.9)))
            mark = len(self.roads)
            self.add_road([start, mul2(add2(start, end), 0.5), end],
                          LOCAL_W, 2, "double_yellow", "none",
                          "both", 390.0, role="midtown", sharp=True,
                          parking=PARKING_LANE_W)
            self._exempt_recent(mark)
        self.build_seaview_roads()

    def build_seaview_roads(self):
        """A4 arterial + resort loop + beachfront (Agent B coast plan)."""
        # The outer leg and both resort legs share one gateway anchor that
        # is proven clear of the beltway first, so the arterial ends at a
        # real junction instead of a kinked hook short of the legs.
        resort_gw = self._resort_anchor((95000.0, 111000.0))
        gw = self.seaward_gateway(resort_gw)
        # Inner leg: stadium ring south point to the gateway inner.
        ring_s = world_point(STADIUM_C, (0.0, 15500.0), math.radians(8.0))
        inner = self.inner_leg_points(ring_s, tuple(gw["inner"]))
        self.add_road(inner, ARTERIAL_W, 4, "double_yellow", "median",
                      "both", 390.0, role="arterial", sharp=False, parking=0.0)
        # Outer leg: gateway outer to the resort gateway, pushed outside the
        # beltway (never an at-grade highway crossing), then proven against
        # the true shoreline like the coastal drives (audit rule).
        outer = self.chord_outside_ring(tuple(gw["outer"]), resort_gw)
        outer = self.shore_safe_path(
            outer, ARTERIAL_W * 0.5 + ROAD_SHOULDER)
        self.add_road(outer, ARTERIAL_W, 4, "double_yellow", "median",
                      "both", 390.0, role="arterial", sharp=False, parking=0.0)
        # Resort loop: two collector legs from the gateway to the beachfront
        # (T-junction pair); the loop never extends into a beach through-road.
        for x in (91500.0, 98500.0):
            leg = self.shore_safe_path(
                [resort_gw, (x, 116500.0), (x, 122000.0), (x, 124500.0)],
                COLLECTOR_W * 0.5 + ROAD_SHOULDER + PARKING_LANE_W)
            self.add_road(leg, COLLECTOR_W, 2, "double_yellow", "none",
                          "both", 390.0, role="coast_resort", sharp=False,
                          parking=PARKING_LANE_W)
        # Beachfront street: bounded stub with parking both curbs.
        # Discontinuous coast (ruling 7); the no-centerline-south-of-shore
        # rule is automatic in add_road (half-width + 60 + 1400 trim). Both
        # tips are deliberate bounds (marked), never attached.
        beach = self.shore_safe_path(
            [(84000.0, 124500.0), (95000.0, 124500.0), (106000.0, 124300.0)],
            LOCAL_W * 0.5 + ROAD_SHOULDER + PARKING_LANE_W)
        mark = len(self.roads)
        self.add_road(beach, LOCAL_W, 2, "double_yellow", "none",
                      "both", 390.0, role="coast_resort", sharp=False,
                      parking=PARKING_LANE_W)
        self._exempt_recent(mark)

    def road_link(self, ai, bi):
        """True when two roads cross or one endpoint lands on the other."""
        if ai == bi:
            return False
        a = self.roads[ai]
        b = self.roads[bi]
        ap = [tuple(p) for p in a["points"]]
        bp = [tuple(p) for p in b["points"]]
        for p, q in zip(ap, ap[1:]):
            for r, s in zip(bp, bp[1:]):
                if segment_intersection(p, q, r, s) is not None:
                    return True
        ah = a["width"] * 0.5 + ROAD_SHOULDER
        bh = b["width"] * 0.5 + ROAD_SHOULDER
        for endpoint in (ap[0], ap[-1]):
            if legacy.dist_point_polyline(endpoint[0], endpoint[1], bp) <= bh + 900.0:
                return True
        for endpoint in (bp[0], bp[-1]):
            if legacy.dist_point_polyline(endpoint[0], endpoint[1], ap) <= ah + 900.0:
                return True
        return False

    def prune_orphan_streets(self):
        """Drop autoroad fragments that never join the metropolitan network."""
        count = len(self.roads)
        adjacency = [set() for _ in range(count)]
        for i in range(count):
            for j in range(i + 1, count):
                if self.road_link(i, j):
                    adjacency[i].add(j)
                    adjacency[j].add(i)
        seen = set()
        components = []
        for start in range(count):
            if start in seen:
                continue
            stack = [start]
            seen.add(start)
            comp = []
            while stack:
                node = stack.pop()
                comp.append(node)
                for nxt in adjacency[node]:
                    if nxt not in seen:
                        seen.add(nxt)
                        stack.append(nxt)
            components.append(comp)
        main = max(components, key=len)
        main_set = set(main)
        prunable = {"downtown", "midtown", "residential", "estate",
                    "settlement", "settlement_coast", "industrial", "rural",
                    "farm_road", "airport_access", "stadium_access"}
        remove = set()
        for comp in components:
            if comp is main or comp[0] in main_set:
                continue
            roles = sorted(set(self.roles[i] for i in comp))
            print("  detached street component: %d roads %s" % (len(comp), roles))
            if all(self.roles[i] in prunable for i in comp):
                remove.update(comp)
        if remove:
            self.roads = [r for i, r in enumerate(self.roads) if i not in remove]
            self.roles = [r for i, r in enumerate(self.roles) if i not in remove]
        self.stats["pruned_orphan_roads"] = len(remove)
        print("street graph: %d roads, %d components, pruned %d orphans" % (
            len(self.roads), len(components), len(remove)))

    # -------------------------------------------------- endpoint attach
    def _exempt_recent(self, start, ends=(0, -1)):
        """Mark roads added since `start` as deliberate dead-ends.

        The attach pass leaves those (road, end) tips alone: a field gate, a
        lot/driveway stub, or the bounded beachfront reads as deliberate,
        and "fixing" it would pave over the design. add_road() can split one
        call into several shore pieces, so every road added since `start`
        is marked, not just the first index returned.
        """
        for r in self.roads[start:]:
            key = id(r)
            for e in ends:
                self.no_attach_ids.add((key, e))

    def _attach_nearest(self, i, tip, skip_roles):
        """Nearest other-road centreline to tip, skipping `skip_roles`."""
        skip = set()
        for k, role in enumerate(self.roles):
            if role in skip_roles:
                skip.add(k)
        skip.discard(i)
        return self.road_index.nearest_center(tip, exclude=i, skip=skip)

    def _attach_path_guards(self, a, b, half_audit):
        """True when a new tip segment a->b keeps every land guard.

        Mirrors the checks add_road() runs (reserve / island / shore) plus
        the POI-box and beltway rules its callers pre-check, so an extension
        or snap can never pave through a landmark ground, a plaza box, the
        water, or across the highway ring. Sampled every ~700 px like the
        reserve scan in add_road().
        """
        length = dist(a, b)
        count = max(1, int(math.ceil(length / 700.0)))
        for k in range(count + 1):
            t = k / count
            p = (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t)
            if not self.on_island(p):
                return False
            if self.reserved(p, 800.0):
                return False
            if self.in_poi_box(p, 800.0):
                return False
            if self.shore_distance(p) < half_audit:
                return False
            if legacy.dist_point_polyline(p[0], p[1], self.beltway) < 3000.0:
                return False
        return True

    def _attach_trim(self, i, end):
        """Cut a far dangling tip back to its last real connection.

        Connections are exact segment crossings with any other road plus
        points where the roads rest on each other's asphalt. With no
        connection at all the road is fully isolated and is queued for
        deletion; a stub left shorter than 120 px (the degenerate-run floor
        add_road() uses) is queued too. Returns True when the road changed.
        """
        pts = [tuple(p) for p in self.roads[i]["points"]]
        total = sum(dist(a, b) for a, b in zip(pts, pts[1:]))
        cum = [0.0]
        for a, b in zip(pts, pts[1:]):
            cum.append(cum[-1] + dist(a, b))
        own_half = self.roads[i]["width"] * 0.5 + ROAD_SHOULDER
        hits = []
        for k, road in enumerate(self.roads):
            if k == i:
                continue
            op = [tuple(p) for p in road["points"]]
            ohalf = road["width"] * 0.5 + ROAD_SHOULDER
            for si in range(len(pts) - 1):
                a, b = pts[si], pts[si + 1]
                for sj in range(len(op) - 1):
                    x = segment_intersection(a, b, op[sj], op[sj + 1])
                    if x is not None:
                        seglen = dist(a, b)
                        t = 0.0 if seglen < 1e-9 else dist(a, x) / seglen
                        hits.append(cum[si] + t * seglen)
            for si, v in enumerate(pts):
                if legacy.dist_point_polyline(v[0], v[1], op) <= \
                        ohalf + ATTACH_TOUCH_PAD:
                    hits.append(cum[si])
            for v in (op[0], op[-1]):
                best_d, best_s = float("inf"), 0.0
                for si in range(len(pts) - 1):
                    a, b = pts[si], pts[si + 1]
                    vx, vy = b[0] - a[0], b[1] - a[1]
                    l2 = vx * vx + vy * vy
                    if l2 < 1e-9:
                        q, s = a, cum[si]
                    else:
                        t = max(0.0, min(1.0, ((v[0] - a[0]) * vx +
                                               (v[1] - a[1]) * vy) / l2))
                        q = (a[0] + vx * t, a[1] + vy * t)
                        s = cum[si] + t * dist(a, b)
                    d = dist(v, q)
                    if d < best_d:
                        best_d, best_s = d, s
                if best_d <= own_half + ATTACH_TOUCH_PAD:
                    hits.append(best_s)
        if end == -1:
            cuts = [s for s in hits if s < total - 1.0]
            if not cuts:
                self._attach_delete.append(i)
                self.stats["attached_delete"] += 1
                print("  attach: delete isolated R%d(%s)" % (i, self.roles[i]))
                return True
            s_cut = max(cuts)
            if s_cut < 120.0:
                # The only connection is the far tip itself: trimming the
                # dangling end would erase the whole road.
                self._attach_delete.append(i)
                self.stats["attached_delete"] += 1
                print("  attach: delete stub R%d(%s)" % (i, self.roles[i]))
                return True
            self._attach_cut_points(i, s_cut, cum, total, keep_start=True)
        else:
            cuts = [s for s in hits if s > 1.0]
            if not cuts:
                self._attach_delete.append(i)
                self.stats["attached_delete"] += 1
                print("  attach: delete isolated R%d(%s)" % (i, self.roles[i]))
                return True
            s_cut = min(cuts)
            if total - s_cut < 120.0:
                # The only connection is the far tip itself: trimming the
                # dangling end would erase the whole road.
                self._attach_delete.append(i)
                self.stats["attached_delete"] += 1
                print("  attach: delete stub R%d(%s)" % (i, self.roles[i]))
                return True
            self._attach_cut_points(i, s_cut, cum, total, keep_start=False)
        self.index_roads()
        self.stats["attached_trim"] += 1
        print("  attach: trim R%d(%s) end=%d" % (i, self.roles[i], end))
        return True

    def _attach_cut_points(self, i, s_cut, cum, total, keep_start):
        """Rewrite road i's points/sharp, cutting at arclength s_cut.

        A cut landing on an existing vertex truncates exactly there (no
        duplicate point is ever inserted: zero-length segments would trip
        the renderer's curve sampler downstream).
        """
        pts = [tuple(p) for p in self.roads[i]["points"]]
        sharp = list(self.roads[i]["sharp"])
        if keep_start:
            # Keep [0 .. s_cut]: vertices fully before the cut, then the cut.
            new_pts, new_sharp = [], []
            for si, v in enumerate(pts):
                if cum[si] <= s_cut + 1e-6:
                    new_pts.append([v[0], v[1]])
                    new_sharp.append(sharp[si] if si < len(sharp) else False)
            a, b = pts[len(new_pts) - 1], pts[len(new_pts)]
            seglen = dist(a, b)
            t = 0.0 if seglen < 1e-9 else (s_cut - cum[len(new_pts) - 1]) / seglen
            cut = (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t)
            if dist(cut, (new_pts[-1][0], new_pts[-1][1])) > 1e-6:
                new_pts.append([cut[0], cut[1]])
                nxt = sharp[len(new_pts) - 1] \
                    if len(new_pts) - 1 < len(sharp) else new_sharp[-1]
                new_sharp.append(nxt)
        else:
            # Keep [s_cut .. end]: the cut, then vertices fully after it.
            tail_pts, tail_sharp = [], []
            for si, v in enumerate(pts):
                if cum[si] >= s_cut - 1e-6:
                    tail_pts.append([v[0], v[1]])
                    tail_sharp.append(sharp[si] if si < len(sharp) else False)
            a, b = pts[len(pts) - len(tail_pts) - 1], pts[len(pts) - len(tail_pts)]
            seglen = dist(a, b)
            t = 0.0 if seglen < 1e-9 else \
                (s_cut - cum[len(pts) - len(tail_pts) - 1]) / seglen
            cut = (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t)
            if dist(cut, (tail_pts[0][0], tail_pts[0][1])) > 1e-6:
                new_pts = [[cut[0], cut[1]]] + tail_pts
                prev = sharp[len(pts) - len(tail_pts) - 1] \
                    if len(pts) - len(tail_pts) - 1 < len(sharp) \
                    else tail_sharp[0]
                new_sharp = [prev] + tail_sharp
            else:
                new_pts, new_sharp = tail_pts, tail_sharp
        self.roads[i]["points"] = new_pts
        self.roads[i]["sharp"] = new_sharp

    def _attach_tip(self, i, end):
        """Attach one endpoint: snap, extend, or trim back. Returns changed."""
        road = self.roads[i]
        pts = road["points"]
        tip = (float(pts[end][0]), float(pts[end][1]))
        half_audit = road["width"] * 0.5 + ROAD_SHOULDER
        # Already a legal connection (shared loop corners read as distance
        # 0): never move it, or closed loops would break open.
        d_all, j_all, _q = self._attach_nearest(
            i, tip, ("highway", "racetrack"))
        if j_all >= 0:
            ohalf = self.roads[j_all]["width"] * 0.5 + ROAD_SHOULDER
            if d_all <= ohalf + ATTACH_TOUCH_PAD:
                return False
        # CLOSE but not touching: snap exactly onto the other centreline so
        # the two roads really meet. Ramps are fair game (gateway throats);
        # a highway or the closed racetrack course is never a snap target.
        d, j, q = self._attach_nearest(i, tip, ("highway", "racetrack"))
        if j >= 0 and d <= ATTACH_SNAP_DIST:
            if self._attach_path_guards(tip, q, half_audit):
                pts[end][0], pts[end][1] = q[0], q[1]
                self.index_roads()
                self.stats["attached_snap"] += 1
                print("  attach: snap R%d(%s) end=%d to R%d (%.0f px)" %
                      (i, self.roles[i], end, j, d))
                return True
            return False
        # FAR: extend straight to the nearest legal road when the run is
        # short and keeps every land guard, else fall back to trimming.
        # Long spurs onto slip roads, highways or the course are never
        # built: those join at interchanges, not mid-span T-junctions.
        d2, j2, q2 = self._attach_nearest(
            i, tip, ("highway", "racetrack", "ramp"))
        if j2 >= 0 and d2 <= ATTACH_EXTEND_MAX:
            if end == 0:
                out = unit(sub2(tip, (pts[1][0], pts[1][1])))
            else:
                out = unit(sub2(tip, (pts[-2][0], pts[-2][1])))
            want = unit(sub2(q2, tip))
            if out[0] * want[0] + out[1] * want[1] > ATTACH_EXTEND_DOT and \
                    self._attach_path_guards(tip, q2, half_audit):
                if end == 0:
                    pts.insert(0, [q2[0], q2[1]])
                    road["sharp"].insert(0, road["sharp"][0])
                else:
                    pts.append([q2[0], q2[1]])
                    road["sharp"].append(road["sharp"][-1])
                self.index_roads()
                self.stats["attached_extend"] += 1
                print("  attach: extend R%d(%s) end=%d to R%d (%.0f px)" %
                      (i, self.roles[i], end, j2, d2))
                return True
        return self._attach_trim(i, end)

    def _attach_sweep(self):
        """One fixed-order pass over every subject endpoint. Returns changed."""
        changed = False
        for i in range(len(self.roads)):
            if self.roles[i] not in ATTACH_SUBJECT_ROLES:
                continue
            key = id(self.roads[i])
            for end in (0, -1):
                if (key, end) in self.no_attach_ids:
                    continue
                if self._attach_tip(i, end):
                    changed = True
        return changed

    def attach_dangling_tips(self):
        """Snap/extend/trim every urban endpoint dangling in the grass.

        Runs after all district/access roads are added and before buildings
        are placed, then the road index is rebuilt so the building-perimeter
        clearance test sees the new geometry. Sweeps repeat until stable
        (a trim can expose a neighbour's tip) with a cap; each sweep walks
        roads in fixed index order with no RNG, so the output is
        byte-identical for a fixed seed.
        """
        for k in ("attached_snap", "attached_extend", "attached_trim",
                  "attached_delete"):
            self.stats[k] = 0
        for _sweep in range(10):
            self._attach_delete = []
            changed = self._attach_sweep()
            if self._attach_delete:
                for i in sorted(set(self._attach_delete), reverse=True):
                    dead = id(self.roads[i])
                    self.no_attach_ids = set(
                        k for k in self.no_attach_ids if k[0] != dead)
                    del self.roads[i]
                    del self.roles[i]
                self.index_roads()
                changed = True
            if not changed:
                break
        print("endpoint attach: %d snaps, %d extends, %d trims, %d deletes" % (
            self.stats["attached_snap"], self.stats["attached_extend"],
            self.stats["attached_trim"], self.stats["attached_delete"]))

    # ---------------------------------------------------------- buildings
    def building_candidates(self, points):
        x0, y0, x1, y1 = bounds(points)
        out = set()
        for gx in range(int(math.floor(x0 / self.building_cell)),
                        int(math.floor(x1 / self.building_cell)) + 1):
            for gy in range(int(math.floor(y0 / self.building_cell)),
                            int(math.floor(y1 / self.building_cell)) + 1):
                out.update(self.building_grid.get((gx, gy), ()))
        return out

    def inside_building(self, p):
        key = (int(math.floor(p[0] / self.building_cell)),
               int(math.floor(p[1] / self.building_cell)))
        for idx in self.building_grid.get(key, ()):
            if legacy.point_in_poly(p[0], p[1], self.buildings[idx]["_poly"]):
                return True
        return False

    def add_building(self, points, height, palette="mid", force=False):
        points = [(float(x), float(y)) for x, y in points]
        if len(points) < 3 or not legacy.triangulatable(points):
            return False
        if not self.poly_on_island(points):
            self.stats["rejected_island"] += 1
            return False
        cx = sum(p[0] for p in points) / len(points)
        cy = sum(p[1] for p in points) / len(points)
        if not force and self.reserved((cx, cy), -500.0, airport=False):
            self.stats["rejected_reserve"] += 1
            return False
        # Test the whole perimeter, not only a center point: diagonal avenues
        # must never clip a corner or leave a collider on asphalt. Landmarks
        # may sit inside their reserved grounds, but never across a live road.
        samples = list(points)
        for i, a in enumerate(points):
            b = points[(i + 1) % len(points)]
            count = max(1, int(math.ceil(dist(a, b) / 550.0)))
            for k in range(1, count):
                t = k / count
                samples.append((a[0] + (b[0] - a[0]) * t,
                                a[1] + (b[1] - a[1]) * t))
        if any(self.road_clear(p) < 260.0 for p in samples):
            self.stats["rejected_road"] += 1
            return False
        if not force:
            for idx in self.building_candidates(points):
                if polygons_touch_or_overlap(points, self.buildings[idx]["_poly"]):
                    self.stats["rejected_overlap"] += 1
                    return False
        x0, y0, x1, y1 = bounds(points)
        if x1 - x0 < 350.0 or y1 - y0 < 350.0:
            return False
        colors = ROOFS.get(palette, ROOFS["mid"])
        record = {"pos": [(x0 + x1) * 0.5, (y0 + y1) * 0.5],
                  "size": [x1 - x0, y1 - y0], "height": float(height),
                  "color": self.rng.choice(colors),
                  "points": [[x, y] for x, y in points],
                  "_poly": points}
        idx = len(self.buildings)
        self.buildings.append(record)
        for gx in range(int(math.floor(x0 / self.building_cell)),
                        int(math.floor(x1 / self.building_cell)) + 1):
            for gy in range(int(math.floor(y0 / self.building_cell)),
                            int(math.floor(y1 / self.building_cell)) + 1):
                self.building_grid.setdefault((gx, gy), []).append(idx)
        return True

    def add_floor(self, points, color=None, radius=160.0):
        if len(points) < 3 or not legacy.triangulatable(points):
            return False
        if not self.poly_on_island(points):
            self.stats["rejected_floors"] += 1
            return False
        x0, y0, x1, y1 = bounds(points)
        record = {"pos": [(x0 + x1) * 0.5, (y0 + y1) * 0.5],
                  "size": [x1 - x0, y1 - y0], "radius": float(radius),
                  "points": [[float(x), float(y)] for x, y in points]}
        if color:
            record["color"] = color
        self.floors.append(record)
        return True

    def add_block_floor(self, cell, margin, color=None):
        x0, y0, x1, y1 = cell["rect"]
        local = legacy.rect_pts((x0 + x1) * 0.5, (y0 + y1) * 0.5,
                                x1 - x0 - 2 * margin, y1 - y0 - 2 * margin)
        return self.add_floor(world_poly(cell["center"], local, cell["angle"]),
                              color=color, radius=160.0)

    def urban_row(self, cell, edge, margin, district):
        rx0, ry0, rx1, ry1 = cell["rect"]
        x0, x1 = rx0 + margin, rx1 - margin
        y0, y1 = ry0 + margin, ry1 - margin
        horizontal = edge in ("north", "south")
        length = (x1 - x0) if horizontal else (y1 - y0)
        if length < 1700.0:
            return
        # Pave a frontage band under this street wall, not the whole block.
        # The interior stays a courtyard/garden, which avoids the old
        # "buildings around a concrete parking void" look.
        available = (y1 - y0) if horizontal else (x1 - x0)
        pave_depth = min(3800.0, available * 0.52)
        if horizontal:
            pave_center = (x0 + x1) * 0.5, \
                y0 + pave_depth * 0.5 if edge == "north" \
                else y1 - pave_depth * 0.5
            pave_size = x1 - x0, pave_depth
        else:
            pave_center = x0 + pave_depth * 0.5 if edge == "west" \
                else x1 - pave_depth * 0.5, (y0 + y1) * 0.5
            pave_size = pave_depth, y1 - y0
        self.add_floor(world_poly(
            cell["center"], legacy.rect_pts(pave_center[0], pave_center[1],
                                            pave_size[0], pave_size[1]),
            cell["angle"]), color="92928c", radius=100.0)
        cursor = (x0 if horizontal else y0) + self.rng.uniform(100.0, 450.0)
        end = x1 if horizontal else y1
        while cursor < end - 1200.0:
            if district == "downtown":
                frontage = self.rng.uniform(1700.0, 3100.0)
                depth = self.rng.uniform(1900.0, 3300.0)
                gap = self.rng.uniform(100.0, 320.0)
            else:
                frontage = self.rng.uniform(1500.0, 2800.0)
                depth = self.rng.uniform(1800.0, 3000.0)
                gap = self.rng.uniform(160.0, 480.0)
            frontage = min(frontage, end - cursor)
            if frontage < 1000.0:
                break
            available = (y1 - y0) if horizontal else (x1 - x0)
            depth = min(depth, available * 0.47)
            setback = self.rng.uniform(100.0, 450.0)
            if horizontal:
                cx = cursor + frontage * 0.5
                cy = y0 + setback + depth * 0.5 if edge == "north" \
                    else y1 - setback - depth * 0.5
            else:
                cx = x0 + setback + depth * 0.5 if edge == "west" \
                    else x1 - setback - depth * 0.5
                cy = cursor + frontage * 0.5
            fw, fh = (frontage, depth) if horizontal else (depth, frontage)
            wc = world_point(cell["center"], (cx, cy), cell["angle"])
            dcenter = math.hypot(wc[0] - 6000.0, wc[1] + 8000.0)
            if district == "downtown":
                if dcenter < 10000.0:
                    height = self.rng.uniform(680.0, 1080.0)
                elif dcenter < 22000.0:
                    height = self.rng.uniform(400.0, 760.0)
                else:
                    height = self.rng.uniform(240.0, 520.0)
                palette = "down" if dcenter < 27000.0 else "mid"
            else:
                height = self.rng.uniform(180.0, 430.0)
                palette = "mid"
            shape = self.rng.random()
            if shape < 0.10 and min(fw, fh) > 1900.0:
                local = legacy.chamfer_pts(cx, cy, fw, fh,
                                           min(fw, fh) * 0.15)
            elif shape < 0.17 and min(fw, fh) > 2200.0:
                local = legacy.l_pts(cx, cy, fw, fh, min(fw, fh) * 0.44)
            else:
                local = legacy.rect_pts(cx, cy, fw, fh)
            self.add_building(world_poly(cell["center"], local, cell["angle"]),
                              height, palette)
            cursor += frontage + gap

    def residential_cell(self, cell):
        rx0, ry0, rx1, ry1 = cell["rect"]
        margin = 1650.0
        x0, x1 = rx0 + margin, rx1 - margin
        y0, y1 = ry0 + margin, ry1 - margin
        if x1 - x0 < 4000.0 or y1 - y0 < 4000.0:
            return
        wc = cell["world_center"]
        # Occasional small apartment / local-shop parcels interrupt the
        # detached houses, especially near the metropolitan core.
        if self.rng.random() < 0.11:
            cx, cy = (x0 + x1) * 0.5, (y0 + y1) * 0.5
            local = legacy.rect_pts(cx, cy, min(5200.0, (x1 - x0) * 0.55),
                                    min(4800.0, (y1 - y0) * 0.55))
            self.add_building(world_poly(cell["center"], local, cell["angle"]),
                              self.rng.uniform(220.0, 390.0), "mid")
            if self.rng.random() < 0.5:
                self.add_block_floor(cell, 1450.0)
            return
        horizontal = (x1 - x0) >= (y1 - y0)
        for edge in (("north", "south") if horizontal else ("west", "east")):
            length = (x1 - x0) if horizontal else (y1 - y0)
            count = max(1, int(length / self.rng.uniform(2600.0, 3300.0)))
            pitch = length / count
            for k in range(count):
                if self.rng.random() < 0.12:
                    continue  # vacant infill / side garden
                frontage = pitch * self.rng.uniform(0.50, 0.70)
                depth = self.rng.uniform(1150.0, 1850.0)
                setback = self.rng.uniform(500.0, 1150.0)
                if horizontal:
                    cx = x0 + (k + 0.5) * pitch + self.rng.uniform(-180.0, 180.0)
                    cy = y0 + setback + depth * 0.5 if edge == "north" \
                        else y1 - setback - depth * 0.5
                    fw, fh = frontage, depth
                else:
                    cx = x0 + setback + depth * 0.5 if edge == "west" \
                        else x1 - setback - depth * 0.5
                    cy = y0 + (k + 0.5) * pitch + self.rng.uniform(-180.0, 180.0)
                    fw, fh = depth, frontage
                if self.rng.random() < 0.20 and min(fw, fh) > 1100.0:
                    # An L-shaped garage wing, not a random star/civic shape.
                    local = legacy.l_pts(cx, cy, fw, fh, min(fw, fh) * 0.38)
                else:
                    local = legacy.rect_pts(cx, cy, fw, fh)
                self.add_building(world_poly(cell["center"], local, cell["angle"]),
                                  self.rng.uniform(120.0, 245.0), "out")

    def build_grid_buildings(self):
        for cell in self.grid_cells:
            role = cell["role"]
            wc = cell["world_center"]
            if role == "downtown" and dist(wc, (0.0, 0.0)) < 5000.0:
                continue  # civic square at the player spawn
            if role == "residential":
                self.residential_cell(cell)
                continue
            if self.rng.random() < (0.05 if role == "downtown" else 0.12):
                # Parking court / vacant redevelopment parcel.
                self.add_block_floor(cell, 1350.0)
                continue
            # Most blocks now get their pavement from the frontage bands in
            # urban_row(); only a minority are poured as full parking courts.
            if self.rng.random() < (0.10 if role == "downtown" else 0.05):
                self.add_block_floor(cell, 1250.0)
            rx0, ry0, rx1, ry1 = cell["rect"]
            long_horizontal = (rx1 - rx0) >= (ry1 - ry0)
            edges = ["north", "south"] if long_horizontal else ["west", "east"]
            if self.rng.random() < 0.55:
                edges.append("west" if long_horizontal else "north")
            for edge in edges:
                self.urban_row(cell, edge, 1350.0, role)

    def add_house_at(self, p, tangent, side, road, beach=False, probability=0.85):
        if self.rng.random() > probability:
            return False
        half = road["width"] * 0.5 + ROAD_SHOULDER
        sidewalk = road.get("sidewalk_w", 390.0) if \
            road.get("sidewalk", "none") != "none" else 0.0
        depth = self.rng.uniform(1150.0, 1800.0)
        frontage = self.rng.uniform(1250.0, 2050.0)
        offset = half + sidewalk * 1.25 + self.rng.uniform(550.0, 1050.0) + depth * 0.5
        n = mul2(normal(tangent), side)
        center = add2(p, mul2(n, offset))
        angle = math.atan2(tangent[1], tangent[0])
        local = legacy.rect_pts(0.0, 0.0, frontage, depth)
        pts = [add2(center, rotate_point(q, angle)) for q in local]
        return self.add_building(pts, self.rng.uniform(120.0, 250.0),
                                 "beach" if beach else "out")

    def houses_on_estates(self):
        for i, road in enumerate(self.roads):
            role = self.roles[i]
            if role not in ("estate", "settlement", "settlement_coast"):
                continue
            pts = road["points"]
            curved = len(pts) > 2 and any(not road["sharp"][k]
                                          for k in range(1, len(pts) - 1))
            line = legacy.smooth_polyline(pts, max(24, len(pts) * 8)) if curved else pts
            total = sum(dist(a, b) for a, b in zip(line, line[1:]))
            spacing = 2850.0 if role == "estate" else 2650.0
            count = max(1, int(total / spacing))
            for k in range(1, count):
                sample = legacy.sample_polyline(line, k / count)
                if sample is None:
                    continue
                p, tangent = sample
                for side in (-1.0, 1.0):
                    self.add_house_at(p, tangent, side, road,
                                      beach=role == "settlement_coast",
                                      probability=0.82 if role == "estate" else 0.67)

    def build_settlement_buildings(self):
        for index, settlement in enumerate(self.settlements):
            p = settlement["pos"]
            tangent = settlement["tangent"]
            inland = settlement["inland"]
            angle = math.atan2(tangent[1], tangent[0])
            # Beach hotels face the water on the resort side; the quieter
            # northern village gets a store and a boathouse instead.
            proposals = []
            if index == 0:
                proposals = [
                    (add2(add2(p, mul2(tangent, -3000.0)),
                          mul2(inland, -2800.0)), 2800.0, 1900.0, 520.0),
                    (add2(add2(p, mul2(tangent, 3200.0)),
                          mul2(inland, -2500.0)), 2400.0, 1700.0, 410.0),
                    (add2(add2(p, mul2(tangent, 2600.0)),
                          mul2(inland, 2700.0)), 2600.0, 1800.0, 270.0),
                ]
            else:
                proposals = [
                    (add2(add2(p, mul2(tangent, 3000.0)),
                          mul2(inland, 2600.0)), 2600.0, 1900.0, 250.0),
                    (add2(add2(p, mul2(tangent, -3600.0)),
                          mul2(inland, 2200.0)), 2100.0, 1500.0, 210.0),
                ]
            for center, width, depth, height in proposals:
                pts = legacy.rot_rect_pts(center[0], center[1],
                                          width, depth, angle)
                self.add_building(pts, height, "beach")

    def build_civic_and_park(self):
        # Spawn square: no through road and no star-shaped novelty tower.
        self.add_floor(legacy.ell_pts(0.0, 0.0, 3350.0, 3500.0, 28),
                       color="aaa49a", radius=300.0)
        hall = legacy.chamfer_pts(-2050.0, -350.0, 1900.0, 3000.0, 260.0)
        self.add_building(hall, 410.0, "mid", force=True)
        self.add_floor(legacy.ell_pts(1050.0, 150.0, 520.0, 520.0, 20),
                       color="4389a7", radius=100.0)

        # Metropolitan park with an irregular pond and only two through paths.
        cx, cy = PARK_C
        angle = math.radians(-12.0)
        pond_local = [(-7600, -1800), (-5800, -4800), (-1800, -5700),
                      (2600, -4500), (5100, -1700), (4300, 1700),
                      (1200, 3500), (-3400, 4100), (-7100, 1900)]
        self.add_floor(world_poly(PARK_C, pond_local, angle), color="347f9c",
                       radius=300.0)
        for flip in (-1.0, 1.0):
            local = [(-16500, flip * 9000), (-9000, flip * 5200),
                     (0, 0), (8500, flip * -4800), (16500, flip * -8500)]
            path = world_poly(PARK_C, local, angle)
            ribbon = legacy.path_ribbon(path, 420.0)
            self.add_floor(ribbon, color="b6ac96", radius=80.0)
        # A small pavilion, kept away from the water and paths.
        pavilion = world_poly(PARK_C, legacy.rect_pts(7800, 5800, 3000, 1900), angle)
        self.add_building(pavilion, 230.0, "mid", force=True)

    def build_stadium(self):
        cx, cy = STADIUM_C
        angle = math.radians(8.0)
        for k in range(12):
            a = math.tau * k / 12.0
            local_center = (math.cos(a) * 8300.0, math.sin(a) * 6100.0)
            p = world_point(STADIUM_C, local_center, angle)
            tangent = angle + a + math.pi * 0.5
            pts = legacy.rot_rect_pts(p[0], p[1], 4100.0, 1750.0, tangent)
            self.add_building(pts, self.rng.uniform(350.0, 480.0), "mid", force=True)
        for side in (-1.0, 1.0):
            lot = world_poly(STADIUM_C, legacy.rect_pts(side * 12500, 0,
                                                        5200, 10500), angle)
            self.add_floor(lot, color="777b7b", radius=200.0)

    def build_industrial_buildings(self):
        for cell in self.industrial_cells:
            rx0, ry0, rx1, ry1 = cell["rect"]
            cx, cy = (rx0 + rx1) * 0.5, (ry0 + ry1) * 0.5
            w, h = rx1 - rx0 - 4300.0, ry1 - ry0 - 4300.0
            if w < 5000.0 or h < 5000.0:
                continue
            if self.rng.random() < 0.20:
                # Tank farm with containment apron.
                apron = world_poly(cell["center"], legacy.rect_pts(cx, cy, w, h),
                                   cell["angle"])
                self.add_floor(apron, color="777b75", radius=120.0)
                for ox, oy in ((-w * 0.23, 0), (w * 0.23, 0)):
                    pts = world_poly(cell["center"],
                                     legacy.ell_pts(cx + ox, cy + oy,
                                                    min(2800.0, h * 0.32),
                                                    min(2800.0, h * 0.32), 18),
                                     cell["angle"])
                    self.add_building(pts, self.rng.uniform(170.0, 260.0), "ind")
                continue
            # A loading yard behind a low, broad warehouse.  Office space is a
            # small second parcel only when it does not overlap the shed.
            local = legacy.rect_pts(cx, cy - h * 0.10, w * 0.82, h * 0.58)
            self.add_floor(world_poly(cell["center"], legacy.rect_pts(cx, cy, w, h),
                                      cell["angle"]), color="7c7d77", radius=100.0)
            self.add_building(world_poly(cell["center"], local, cell["angle"]),
                              self.rng.uniform(145.0, 250.0), "ind")
            office = legacy.rect_pts(cx - w * 0.28, cy + h * 0.30,
                                     w * 0.22, h * 0.18)
            self.add_building(world_poly(cell["center"], office, cell["angle"]),
                              self.rng.uniform(220.0, 330.0), "ind")
        # Quayside container aprons: colored low floors read as stacked freight
        # without adding hundreds of tiny collision footprints.
        for row in range(4):
            for col in range(7):
                p = world_point((PORT_C[0] - 30000.0, PORT_C[1] + 27000.0),
                                (col * 1500.0, row * 850.0), math.radians(-7.0))
                pts = legacy.rot_rect_pts(p[0], p[1], 1250.0, 560.0,
                                          math.radians(-7.0))
                self.add_floor(pts, color=self.rng.choice(
                    ["815c4c", "596e76", "8a774e", "6d765c"]), radius=30.0)

    def build_airport_buildings(self):
        x, y = AIRPORT_C
        apron = legacy.rect_pts(x - 9200.0, y, 8000.0, 23500.0)
        self.add_floor(apron, color="858885", radius=180.0)
        # Apron taxilane stubs meet the parallel taxiway; the physical ground
        # connection is visual pavement, not another public road route.
        for yy in (-12500.0, -2500.0, 11500.0):
            self.add_floor(legacy.rect_pts(x - 5350.0, y + yy, 750.0, 600.0),
                           color="646963", radius=20.0)
        terminal = legacy.chamfer_pts(x - 11600.0, y - 1500.0,
                                      4200.0, 9800.0, 450.0)
        self.add_building(terminal, 320.0, "down", force=True)
        tower = legacy.rect_pts(x - 13700.0, y - 8200.0, 850.0, 850.0)
        self.add_building(tower, 720.0, "down", force=True)
        for yy in (-11300.0, 9900.0):
            hangar = legacy.rect_pts(x - 10600.0, y + yy, 4800.0, 3200.0)
            self.add_building(hangar, 220.0, "ind", force=True)
        parking = legacy.rect_pts(x - 18100.0, y + 1000.0, 5200.0, 12000.0)
        self.add_floor(parking, color="777d7c", radius=180.0)

    def build_racetrack_buildings(self):
        angle = math.radians(-18.0)
        stand = world_poly(RACETRACK_C, legacy.rect_pts(3000, 16500,
                                                         10000, 1800), angle)
        self.add_building(stand, 300.0, "mid", force=True)
        paddock = world_poly(RACETRACK_C, legacy.rect_pts(3000, 14500,
                                                          14000, 5000), angle)
        self.add_floor(paddock, color="777b79", radius=160.0)

    def build_farms_and_lake(self):
        for center, angle, cols, rows, cw, ch in self.field_regions:
            width, height = cols * cw, rows * ch
            for i in range(cols):
                for j in range(rows):
                    cx = -width * 0.5 + (i + 0.5) * cw
                    cy = -height * 0.5 + (j + 0.5) * ch
                    # Small gaps form hedgerows and keep fields from reading as
                    # one giant paved slab.  Game road clipping handles lanes.
                    jitter = (self.rng.uniform(-1200.0, 1200.0),
                              self.rng.uniform(-1000.0, 1000.0))
                    pts = world_poly(center,
                                     legacy.rect_pts(cx + jitter[0],
                                                     cy + jitter[1],
                                                     cw * self.rng.uniform(0.84, 0.98),
                                                     ch * self.rng.uniform(0.84, 0.98)),
                                     angle + self.rng.uniform(-0.025, 0.025))
                    if self.poly_on_island(pts):
                        self.add_floor(pts, color=self.rng.choice(FIELD_COLORS),
                                       radius=300.0)
            # Farmsteads sit at intervals along the western farm lane, each as
            # a house + barn pair, rather than three houses on one edge.
            for k in range(5):
                local_y = -height * 0.5 + (k + 0.65) * height / 5.6
                house = legacy.rect_pts(-width * 0.5 - 2600.0, local_y,
                                        1900.0, 1500.0)
                self.add_building(world_poly(center, house, angle),
                                  self.rng.uniform(120.0, 185.0), "out")
                barn = legacy.rect_pts(-width * 0.5 - 5300.0, local_y - 900.0,
                                       2600.0, 1900.0)
                self.add_building(world_poly(center, barn, angle),
                                  self.rng.uniform(150.0, 230.0), "ind")
        lake_local = [(-15500, -1200), (-12000, -6500), (-5000, -8800),
                      (4000, -7900), (12000, -4200), (15500, 500),
                      (10500, 5300), (3000, 7600), (-6000, 6500),
                      (-13000, 3300)]
        self.add_floor(world_poly(LAKE_C, lake_local, math.radians(14.0)),
                       color="347f9c", radius=400.0)
        for p in ((-16500, 4000), (-14500, 6500), (13000, 7500)):
            pts = world_poly(LAKE_C, legacy.rect_pts(p[0], p[1], 1500, 1200),
                             math.radians(14.0))
            self.add_building(pts, 145.0, "out")

    # -------------------------------------------------- Builder P: v4 POIs
    # POI footprints for the v4 boxes (Builder D reserves). Runs after
    # build_retail so district buildings are in the overlap grid; boxes gate
    # grids out, so force=True only skips the (already clear) overlap test --
    # road_clear >= 260 px and the island test still apply. Doors sit deep
    # inside each box; Agent 1 must keep junctions >= 1300 px from the door
    # coords recorded in self.pois. Heights are authored (x2.5 visual).
    def poi_record(self, pid, kind, cx, cy, w, d, door):
        self.pois.append({"id": pid, "kind": kind, "pos": [round(cx), round(cy)],
                          "size": [w, d], "door": [round(door[0]), round(door[1])]})

    def poi_bus(self, bid, gx, gy):
        """Bus-bay kit (T1 pattern): 3000x1200 pull-out slab + 2 shelters,
        snapped to the nearest streeted road. road_idx is the Agent-4 hook
        (roads carry no names yet)."""
        dist_near, target = self.nearest_street_point(
            (gx, gy), {"downtown", "midtown", "residential", "estate",
                       "settlement", "coast_resort", "industrial", "arterial"})
        if target is None:
            self.stats["rejected_road"] += 1
            return
        self.add_floor(legacy.rect_pts(target[0], target[1], 3000.0, 1200.0),
                       color="7e817e", radius=60.0)
        for ox in (-900.0, 900.0):
            self.add_building(legacy.rect_pts(target[0] + ox, target[1] - 1100.0,
                                              600.0, 400.0), 120.0, "down",
                              force=True)
        self.poi_bus_stops.append({"id": bid,
                                   "pos": [round(target[0]), round(target[1])],
                                   "road_idx": -1})

    def add_floor_shore(self, points, color, radius=60.0):
        """Shore slabs (boardwalk/pier/marina) sit on sand inside the
        waterline, where poly_on_island fails. Force-append after a bounds
        sanity check; audit_island is the judge (Agent B margins: water-side
        edges >= 2k inside the waterline)."""
        if len(points) < 3 or not legacy.triangulatable(points):
            return False
        x0, y0, x1, y1 = bounds(points)
        if x1 - x0 > 30000.0 or y1 - y0 > 30000.0:
            return False
        record = {"pos": [(x0 + x1) * 0.5, (y0 + y1) * 0.5],
                  "size": [x1 - x0, y1 - y0], "radius": float(radius),
                  "points": [[float(x), float(y)] for x, y in points]}
        if color:
            record["color"] = color
        self.floors.append(record)
        self.stats.setdefault("shore_slabs", 0)
        self.stats["shore_slabs"] += 1
        return True

    def build_pois(self):
        # ---- P12 VON FAIR (FAIR_C university site) ----
        fx, fy = FAIR_C
        self.add_floor(legacy.rect_pts(fx, fy, 24000.0, 18000.0),
                       color="8f8d86", radius=320.0)
        self.add_building(legacy.rect_pts(fx - 6000.0, fy - 4500.0, 3600.0,
                                          2200.0), 200.0, "mid", force=True)
        for i, (sx, sy) in enumerate(((-2000.0, 3500.0), (2500.0, 3500.0))):
            self.add_building(legacy.rect_pts(fx + sx, fy + sy, 2800.0, 1600.0),
                              150.0, "down" if i else "mid", force=True)
        self.add_building(legacy.ell_pts(fx + 7000.0, fy - 4000.0, 3000.0,
                                         3000.0, 8), 320.0, "mid", force=True)
        self.add_building(legacy.rect_pts(fx + 7000.0, fy + 5500.0, 1200.0,
                                          1200.0), 150.0, "down", force=True)
        for r in range(3):
            for k in range(5):
                w = self.rng.uniform(500.0, 800.0)
                dpt = self.rng.uniform(500.0, 800.0)
                self.add_building(
                    legacy.rect_pts(fx - 9000.0 + k * 4200.0,
                                    fy - 1500.0 + r * 2200.0, w, dpt),
                    self.rng.uniform(100.0, 140.0),
                    "down" if (r + k) % 2 else "mid", force=True)
        self.poi_record("P12", "fairground", fx, fy, 24000.0, 18000.0,
                        (fx + 9000.0, fy))
        self.poi_bus("B1", fx + 9000.0, fy)

        # ---- P14 VON CORRECTIONAL gate (PRISON_C, ex-D4 east) ----
        px, py = PRISON_C
        self.add_building(legacy.rect_pts(px, py - 2500.0, 3000.0, 1400.0),
                          320.0, "down", force=True)
        for sx in (-3500.0, 3500.0):
            self.add_building(legacy.rect_pts(px + sx, py - 2500.0, 2000.0,
                                              1200.0), 220.0, "down",
                              force=True)
        self.add_building(legacy.rect_pts(px, py + 3500.0, 1500.0, 1000.0),
                          180.0, "mid", force=True)
        self.add_floor(legacy.rect_pts(px, py + 6500.0, 8000.0, 6000.0),
                       color="8f8d86", radius=60.0)
        for sx, sy in ((-7000.0, -6500.0), (7000.0, -6500.0)):
            self.add_building(legacy.rect_pts(px + sx, py + sy, 600.0, 600.0),
                              500.0, "down", force=True)
        # Two gate signs flanking the prison spur at mid-spur (gate_p ==
        # PRISON_C in build_v4_access_roads), never at the detach point:
        # one stopsign + one keepright (build_X row 5). The old ~70-panel
        # donotenter wall ring is gone: it drew a DNE rectangle N of
        # downtown and 4 panels sat in road 208 asphalt (gate failure A).
        # The spur meets the gate diagonally (its detach leg runs in from
        # the SW), so the signs step out along the local normal of the leg
        # entering the gate; each nudges outward until road_clear >= 260
        # (failure-A gate).
        gate = (px, py)
        leg = (0.0, 1.0)  # fallback: pretend the spur runs N-S
        for road in self.roads:
            pts = road["points"]
            for k in range(1, len(pts)):
                if dist(pts[k], gate) < 150.0:
                    d = sub2(pts[k], pts[k - 1])
                    n = math.hypot(d[0], d[1])
                    if n > 1e-6:
                        leg = (d[0] / n, d[1] / n)
        nrm = (-leg[1], leg[0])
        for pid, slices, radius, foot, side in (
                ("stopsign", list(legacy.STOP_SLICES), 30.0,
                 [160.0, 60.0], 1.0),
                ("keepright", list(legacy.KEEPRIGHT_SLICES), 20.0,
                 [190.0, 36.0], -1.0)):
            q = (gate[0] + side * nrm[0] * 950.0,
                 gate[1] + side * nrm[1] * 950.0)
            for lateral in (950.0, 1200.0, 1500.0, 2000.0):
                cand = (gate[0] + side * nrm[0] * lateral,
                        gate[1] + side * nrm[1] * lateral)
                if self.road_clear(cand) >= 260.0:
                    q = cand
                    break
            self.record_prop(
                {"pos": [q[0], q[1]], "id": pid, "rot": 0.0,
                 "hscale": 1.0, "slices": slices, "radius": radius,
                 "foot": foot}, dedupe=200.0)
        # Door stays at the old south-gate coordinate so Agent 1's
        # keep-junctions->=1300-px contract is unchanged (gate failure A
        # moves signs only, not the recorded door).
        y1 = py + 8000.0
        self.poi_record("P14", "prison", px, py, 22000.0, 16000.0,
                        (px, y1 - 1500.0))

        # ---- P13 STARLITE DRIVE-IN (DRIVEIN_C, ex-E1) ----
        dx, dy = DRIVEIN_C
        self.add_building(legacy.rect_pts(dx, dy - 6000.0, 2400.0, 600.0),
                          420.0, "down", force=True)
        self.add_building(legacy.rect_pts(dx, dy + 5500.0, 800.0, 600.0),
                          120.0, "down", force=True)
        for sx in (-3500.0, 3500.0):
            self.add_building(legacy.rect_pts(dx + sx, dy + 2500.0, 1200.0,
                                              900.0), 130.0, "mid", force=True)
        self.add_floor(legacy.rect_pts(dx, dy, 20000.0, 14000.0),
                       color="777b7b", radius=60.0)
        for r in range(4):  # speaker-post rows (short poles, static)
            for k in range(9):
                self.record_prop(
                    {"pos": [dx - 8000.0 + k * 2000.0, dy - 3000.0 + r * 2000.0],
                     "id": "avenuelamp", "rot": 0.0, "hscale": 1.0,
                     "slices": ["st-1"] * 4, "radius": 25.0,
                     "foot": [0.0, 0.0]}, dedupe=400.0)
        self.poi_record("P13", "drivein", dx, dy, 20000.0, 14000.0,
                        (dx, dy + 7000.0))
        self.poi_bus("B3", dx, dy + 7000.0)

        # ---- P15 GATEWAY OUTLETS (OUTLETS_C, ex-E2) ----
        ox, oy = OUTLETS_C
        widths = (4000.0, 3600.0, 3000.0)
        cursor = ox - sum(widths) / 2.0 - 150.0
        for i, w in enumerate(widths):
            cx = cursor + w / 2.0
            self.add_building(legacy.rect_pts(cx, oy - 3500.0, w, 1800.0),
                              170.0 + i * 20.0,
                              ("mid", "down", "ind")[i], force=True)
            cursor += w + 150.0
        self.add_floor(legacy.rect_pts(ox, oy + 3500.0, 16000.0, 9000.0),
                       color="7e817e", radius=100.0)
        self.poi_record("P15", "outlets", ox, oy, 34000.0, 20000.0,
                        (ox, oy + 3500.0))
        self.poi_bus("B2", ox, oy + 3500.0)

        # ---- P16 CENTRAL MARKET (MARKET_C infill, no reserve needed) ----
        mx, my = MARKET_C
        self.add_building(legacy.rect_pts(mx, my, 5200.0, 3200.0), 240.0,
                          "mid", force=True)
        self.add_floor(legacy.rect_pts(mx, my - 2600.0, 6000.0, 2000.0),
                       color="aaa49a", radius=320.0)
        for k in range(8):
            self.add_building(
                legacy.rect_pts(mx - 2450.0 + (k % 4) * 1630.0,
                                my - 2600.0 + (k // 4) * 1200.0 - 300.0,
                                600.0, 600.0), 100.0, "down", force=True)
        self.poi_record("P16", "market", mx, my, 6000.0, 5200.0, (mx, my - 2600.0))

        # ---- P17 PRECINCT + IMPOUND (PRECINCT_C infill) ----
        qx, qy = PRECINCT_C
        self.add_building(legacy.rect_pts(qx - 2500.0, qy - 3500.0, 3200.0,
                                          2200.0), 260.0, "down", force=True)
        self.add_building(legacy.rect_pts(qx + 2500.0, qy - 3500.0, 2800.0,
                                          2000.0), 220.0, "down", force=True)
        self.add_building(legacy.rect_pts(qx + 2500.0, qy + 500.0, 800.0, 800.0),
                          500.0, "mid", force=True)
        self.add_floor(legacy.rect_pts(qx - 2500.0, qy + 500.0, 4000.0, 3000.0),
                       color="aaa49a", radius=100.0)
        self.add_floor(legacy.rect_pts(qx, qy + 6500.0, 12000.0, 8000.0),
                       color="777b7b", radius=60.0)
        self.poi_record("P17", "precinct", qx, qy, 12000.0, 17000.0,
                        (qx - 2500.0, qy - 3500.0))

        # ---- P18 SEAVIEW RESORT (RESORT_C + lighthouse headland) ----
        rx, ry = RESORT_C
        for i, (hx, hy, h) in enumerate(
                ((90000.0, 127000.0, 500.0), (97000.0, 127000.0, 650.0),
                 (104000.0, 125500.0, 800.0))):
            self.add_building(legacy.rect_pts(hx, hy, 2600.0, 2200.0), h,
                              ("mid", "down", "mid")[i], force=True)
        for k in range(3):
            self.add_building(legacy.rect_pts(95000.0 - 1000.0 + k * 1000.0,
                                              123500.0, 900.0, 1800.0), 180.0,
                              ("down", "mid", "down")[k], force=True)
        self.add_building(legacy.rect_pts(88000.0, 119000.0, 4200.0, 3000.0),
                          220.0, "down", force=True)
        self.add_floor(legacy.rect_pts(88000.0, 116750.0, 5000.0, 1500.0),
                       color="aaa49a", radius=320.0)
        self.add_building(legacy.rect_pts(88000.0, 124500.0, 2000.0, 1400.0),
                          200.0, "mid", force=True)
        lx, ly = LIGHTHOUSE_C
        self.add_building(legacy.rect_pts(lx, ly, 1200.0, 1200.0), 900.0,
                          "down", force=True)
        self.add_floor(legacy.ell_pts(lx, ly, 1500.0, 1500.0, 20),
                       color="aaa49a", radius=300.0)
        for i, (px0, py0) in enumerate(
                ((85000.0, 116000.0), (105000.0, 116000.0))):
            self.add_floor(legacy.rect_pts(px0, py0, 6000.0, 4000.0),
                           color="7e817e", radius=100.0)
        self.poi_bus("B4", 95000.0, 114500.0)
        # Boardwalk: sand slabs south of the lots, stepped down with the
        # falling shoreline (Agent B §2 waterline: ~134k at x80-95k, ~132k
        # at x100k, ~129.8k at x105k, ~122.9k at x110k+). Every slab's
        # water-side (south) edge stays >= 2k inside the waterline
        # (audit_island is the judge). W keeps its 12k run where the shore
        # is high; C pulls its east end back to x97k (old SE corner dipped
        # past the bake); E stops at x105k, clear of the 109k+ plunge
        # (gate failure C). Marina basin + pier already sit >= 2.5k
        # inside, so they are unchanged.
        for bx, by, bw in ((83000.0, 131000.0, 12000.0),
                           (92000.0, 130000.0, 10000.0),
                           (101000.0, 126500.0, 8000.0)):
            self.add_floor_shore(legacy.rect_pts(bx, by, bw, 1600.0),
                                 color="b6ac96", radius=60.0)
        self.add_floor_shore(legacy.rect_pts(88000.0, 128500.0, 8000.0, 5000.0),
                             color="8f8d86", radius=60.0)
        self.add_floor_shore(legacy.rect_pts(88000.0, 129500.0, 1200.0, 4000.0),
                             color="8f8d86", radius=60.0)
        # Palm row south of the boardwalk (plant_landscapes skips POI boxes).
        # No hand-placed lamps here: furnish_roads() owns every sidewalked
        # road, and the coast_resort sidewalk<=>streetlight rule (3.3k pitch,
        # pole 90px inside the curb, arm yawed over the asphalt, alternating
        # sides) already lights the beachfront. A manual centerline row here
        # sat exactly on road 214's carriageway (v4 gate defect D: yaw
        # alternated fine but the lateral curb offset was never applied) and
        # duplicated the correct offset row, so it was deleted.
        for k in range(12):
            p = (84000.0 + k * 1900.0, 132200.0)
            if any(legacy.point_in_poly(p[0], p[1], f["points"])
                   for f in self.floors):
                continue
            self.add_palm(p, check=True)
        self.poi_record("P18", "seaview", rx, ry, 36000.0, 14500.0,
                        (95000.0, 122000.0))

    def build_retail(self):
        # Highway-oriented retail belongs at interchanges, not evenly through
        # residential blocks.  Four varied sites are enough at this map scale.
        for k in (0, 2, 4, 6):
            g = self.gateway[k]
            p = add2(g["inner"], add2(mul2(g["radial"], -6500.0),
                                      mul2(g["tangent"], 5200.0 if k % 4 == 0 else -5200.0)))
            ang = math.atan2(g["tangent"][1], g["tangent"][0])
            lot = legacy.rot_rect_pts(p[0], p[1], 9800.0, 7200.0, ang)
            self.add_floor(lot, color="7e817e", radius=200.0)
            shop_center = add2(p, mul2(g["radial"], -1700.0))
            pts = legacy.rot_rect_pts(shop_center[0], shop_center[1],
                                      6800.0, 3000.0, ang)
            self.add_building(pts, self.rng.uniform(170.0, 260.0), "ind")

    # ---------------------------------------------------------- props
    def prop_near(self, p, radius=350.0):
        gx = int(math.floor(p[0] / self.prop_cell))
        gy = int(math.floor(p[1] / self.prop_cell))
        reach = max(1, int(math.ceil(radius / self.prop_cell)))
        for dx in range(-reach, reach + 1):
            for dy in range(-reach, reach + 1):
                for q, _ in self.prop_grid.get((gx + dx, gy + dy), ()):
                    if dist(p, q) < radius:
                        return True
        return False

    def record_prop(self, prop, dedupe=350.0):
        p = tuple(prop["pos"])
        if not self.on_island(p) or self.prop_near(p, dedupe):
            return False
        self.props.append(prop)
        key = (int(math.floor(p[0] / self.prop_cell)),
               int(math.floor(p[1] / self.prop_cell)))
        self.prop_grid.setdefault(key, []).append((p, len(self.props) - 1))
        return True

    def add_palm(self, p, hlo=0.8, hhi=1.7, check=True):
        p = (float(p[0]), float(p[1]))
        if check and (self.road_clear(p) < 180.0 or self.inside_building(p) or
                      self.in_lake(p, 500.0) or self.in_airport(p)):
            return False
        return self.record_prop({"pos": list(p), "id": "palmtree",
                                 "rot": self.rng.uniform(0.0, 360.0),
                                 "hscale": self.rng.uniform(hlo, hhi),
                                 "slices": list(PALM_SLICES), "radius": 35.0,
                                 "foot": [0.0, 0.0]}, dedupe=650.0)

    def add_streetlight(self, p, yaw):
        return self.record_prop({"pos": [p[0], p[1]], "id": "streetlight",
                                 "rot": float(yaw) % 360.0, "hscale": 1.0,
                                 "slices": list(STREET_SLICES), "radius": 28.0,
                                 "foot": [0.0, 0.0]}, dedupe=850.0)

    def add_avenue_lamp(self, p, yaw):
        return self.record_prop({"pos": [p[0], p[1]], "id": "avenuelamp",
                                 "rot": float(yaw) % 360.0, "hscale": 1.0,
                                 "slices": list(LAMP_SLICES), "radius": 25.0,
                                 "foot": [0.0, 0.0]}, dedupe=900.0)

    def add_utilitypole(self, p, yaw):
        return self.record_prop({"pos": [p[0], p[1]], "id": "utilitypole",
                                 "rot": float(yaw) % 360.0, "hscale": 1.0,
                                 "slices": list(UTILITY_SLICES), "radius": 40.0,
                                 "foot": [0.0, 0.0]}, dedupe=1000.0)

    def sampled_road(self, road):
        pts = road["points"]
        curved = len(pts) > 2 and any(not road["sharp"][k]
                                      for k in range(1, len(pts) - 1))
        return legacy.smooth_polyline(pts, min(180, max(24, len(pts) * 10))) \
            if curved else pts

    def furnish_roads(self):
        for i, road in enumerate(self.roads):
            role = self.roles[i]
            line = self.sampled_road(road)
            if len(line) < 2:
                continue
            half = road["width"] * 0.5
            if road.get("sidewalk", "none") != "none":
                pitch = 2400.0 if role in ("downtown", "midtown") else 3300.0
                count = max(1, int(sum(dist(a, b) for a, b in zip(line, line[1:])) / pitch))
                for k in range(count):
                    sample = legacy.sample_polyline(line, (k + 0.5) / count)
                    if sample is None:
                        continue
                    p, tangent = sample
                    n = normal(tangent)
                    side = 1.0 if (k + i) % 2 == 0 else -1.0
                    q = add2(p, mul2(n, side * (half + ROAD_SHOULDER + 90.0)))
                    yaw = math.degrees(math.atan2(-side * n[1], side * n[0]))
                    if self.road_clear(q) > 20.0 and not self.inside_building(q):
                        self.add_streetlight(q, yaw)
            if role in ("arterial", "highway"):
                pitch = 6200.0 if role == "arterial" else 10500.0
                total = sum(dist(a, b) for a, b in zip(line, line[1:]))
                count = max(1, int(total / pitch))
                for k in range(count):
                    p, tangent = legacy.sample_polyline(line, (k + 0.5) / count)
                    n = normal(tangent)
                    side = 1.0 if (k + i) % 2 == 0 else -1.0
                    q = add2(p, mul2(n, side * (half + 900.0)))
                    if self.road_clear(q) > 200.0 and self.on_island(q) and \
                            not self.inside_building(q):
                        self.add_avenue_lamp(q, math.degrees(
                            math.atan2(tangent[0], tangent[1])) + 90.0)
            if role in ("residential", "estate", "settlement", "farm_road") and \
                    i % 2 == 0:
                total = sum(dist(a, b) for a, b in zip(line, line[1:]))
                count = max(1, int(total / 5900.0))
                for k in range(count):
                    p, tangent = legacy.sample_polyline(line, (k + 0.5) / count)
                    n = normal(tangent)
                    side = 1.0 if i % 4 == 0 else -1.0
                    off = half + ROAD_SHOULDER + \
                        (road.get("sidewalk_w", 390.0) * 1.25 if
                         road.get("sidewalk", "none") != "none" else 200.0) + 150.0
                    q = add2(p, mul2(n, side * off))
                    if self.road_clear(q) > 100.0 and not self.inside_building(q):
                        self.add_utilitypole(q, math.degrees(math.atan2(
                            -tangent[0], -tangent[1])))
            # Street trees occur in chosen urban sections, never one identical
            # row along every road on the island.
            if role in ("midtown", "residential", "estate") and i % 3 == 0:
                total = sum(dist(a, b) for a, b in zip(line, line[1:]))
                count = max(1, int(total / 5200.0))
                for k in range(count):
                    p, tangent = legacy.sample_polyline(line, (k + 0.5) / count)
                    n = normal(tangent)
                    side = 1.0 if k % 2 else -1.0
                    q = add2(p, mul2(n, side * (half + 1250.0)))
                    self.add_palm(q, 0.75, 1.35)

    def plant_landscapes(self):
        # Park groves: cluster at the edges, leaving the pond and promenades open.
        for _ in range(470):
            a = self.rng.uniform(0.0, math.tau)
            r = math.sqrt(self.rng.random())
            local = (math.cos(a) * 18000.0 * r, math.sin(a) * 14000.0 * r)
            p = world_point(PARK_C, local, math.radians(-12.0))
            if abs(local[0]) < 8500.0 and abs(local[1]) < 6200.0:
                continue
            self.add_palm(p, 0.75, 1.9)
        # A handful of resort palms, concentrated rather than wall-to-wall.
        for settlement in self.settlements:
            p, tangent = settlement["pos"], settlement["tangent"]
            inland = settlement["inland"]
            for k in range(-12, 13):
                q = add2(p, add2(mul2(tangent, k * 1050.0),
                                 mul2(inland, -1650.0)))
                self.add_palm(q, 0.9, 1.65)
        # Woodland grows in separated groves, not a uniform random-dot field.
        # Rejection sampling against final roads/roofs keeps the spaces between
        # those groves genuinely open.
        def woodland_ok(p):
            if not self.on_island(p) or legacy.point_in_poly(p[0], p[1], self.beltway):
                return False
            if self.reserved(p, 1500.0) or self.in_airport(p, 3000.0):
                return False
            if self.in_poi_box(p, 1500.0):
                return False
            if any(ellipse_contains(p, s["pos"], 18000.0, 18000.0)
                   for s in self.settlements):
                return False
            for center, angle, cols, rows, cw, ch in self.field_regions:
                if self.region_contains("rect", center, p, cols * cw * 0.55,
                                        rows * ch * 0.58, angle):
                    return False
            return True

        groves = []
        for _ in range(4200):
            if len(groves) >= 52:
                break
            p = (self.rng.uniform(-265000.0, 255000.0),
                 self.rng.uniform(-235000.0, 225000.0))
            if not woodland_ok(p):
                continue
            northness = max(0.0, min(1.0, (-p[1] + 20000.0) / 180000.0))
            if self.rng.random() > 0.22 + northness * 0.68:
                continue
            if any(dist(p, q) < 14500.0 for q, _ in groves):
                continue
            groves.append((p, self.rng.uniform(3200.0, 7600.0)))
        for center, radius in groves:
            for _ in range(self.rng.randint(12, 30)):
                a = self.rng.uniform(0.0, math.tau)
                r = abs(self.rng.gauss(0.0, radius * 0.52))
                p = add2(center, (math.cos(a) * r, math.sin(a) * r))
                if woodland_ok(p):
                    self.add_palm(p, 0.65, 2.15)
        # ex-D4 west half: explicit woodland buffer fill (no district streets
        # there since the D4 grid was deleted; prison box sliver excluded).
        for _ in range(170):
            p = (self.rng.uniform(D4W_BUFFER_C[0] - D4W_BUFFER_HX,
                                  D4W_BUFFER_C[0] + D4W_BUFFER_HX),
                 self.rng.uniform(D4W_BUFFER_C[1] - D4W_BUFFER_HY,
                                  D4W_BUFFER_C[1] + D4W_BUFFER_HY))
            if abs(p[0] - PRISON_C[0]) > PRISON_HX + 500.0 or \
                    abs(p[1] - PRISON_C[1]) > PRISON_HY + 500.0:
                self.add_palm(p, 0.65, 2.0)
        # Park pavilion / civic lamps.
        for a in range(8):
            theta = math.tau * a / 8.0
            q = (math.cos(theta) * 3000.0, math.sin(theta) * 3100.0)
            self.add_streetlight(q, math.degrees(theta) + 90.0)

    # ---------------------------------------------------------- output
    def clean_output(self):
        # Final prop/roof check is cheap with the authoring grid and prevents
        # later landmark additions from swallowing a previously planted pole.
        kept = []
        for prop in self.props:
            if prop["id"] in ("palmtree", "streetlight", "avenuelamp", "utilitypole") \
                    and self.inside_building(tuple(prop["pos"])):
                continue
            kept.append(prop)
        self.props = kept
        for building in self.buildings:
            building.pop("_poly", None)
        return {
            "version": 8,
            "roads": self.roads,
            "buildings": self.buildings,
            "props": self.props,
            "crosswalks": self.crosswalks,
            "floors": self.floors,
            "_meta": {
                "source": "generate_realistic_city.py (metropolitan procedural)",
                "seed": self.seed,
                "map_version": MAP_VERSION,
                "world_scale": 1.0,
                "design": "asymmetric core + beltway gateways + distinct suburbs + rural island",
                "landmarks": {
                    "CIVIC SQUARE": [0, 0],
                    "METROPOLITAN PARK": [int(PARK_C[0]), int(PARK_C[1])],
                    "STADIUM": [int(STADIUM_C[0]), int(STADIUM_C[1])],
                    "PORT OF VON": [int(PORT_C[0]), int(PORT_C[1])],
                    "REGIONAL AIRPORT": [int(AIRPORT_C[0]), int(AIRPORT_C[1])],
                    "ROAD CIRCUIT": [int(RACETRACK_C[0]), int(RACETRACK_C[1])],
                    "LAKE DISTRICT": [int(LAKE_C[0]), int(LAKE_C[1])],
                    "SOUTHHAVEN": [int(self.settlements[0]["pos"][0]),
                                   int(self.settlements[0]["pos"][1])],
                    "NORTHWICK": [int(self.settlements[1]["pos"][0]),
                                  int(self.settlements[1]["pos"][1])],
                    "VON FAIR": [int(FAIR_C[0]), int(FAIR_C[1])],
                    "STARLITE DRIVE-IN": [int(DRIVEIN_C[0]),
                                          int(DRIVEIN_C[1])],
                    "SEAVIEW RESORT": [int(RESORT_C[0]), int(RESORT_C[1])],
                },
                "transit": {
                    "bus_stations": self.poi_bus_stops,
                    "lightrail": {"status": "reserved",
                                  "stops": ["L1", "L2", "L3", "L4"],
                                  "corridor": "downtown plaza ring -> midtown "
                                  "-> suburb E -> airport perimeter"},
                },
                "pois": self.pois,
                "interchanges": [[round(g["center"][0]), round(g["center"][1])]
                                 for g in self.gateway],
                "rejected": self.stats,
            },
        }

    def build(self):
        self.build_beltway()
        self.build_coastal_roads()
        self.build_neighborhood_roads()
        self.build_industrial()
        self.build_airport()
        self.build_racetrack()
        self.build_rural_roads()
        self.build_settlements()
        self.build_landmark_access_roads()
        self.build_v4_access_roads()
        self.prune_orphan_streets()
        self.index_roads()
        self.attach_dangling_tips()
        self.index_roads()
        print("roads:", len(self.roads), "grid blocks:", len(self.grid_cells))

        self.build_grid_buildings()
        self.houses_on_estates()
        self.build_settlement_buildings()
        self.build_civic_and_park()
        self.build_stadium()
        self.build_industrial_buildings()
        self.build_airport_buildings()
        self.build_racetrack_buildings()
        self.build_farms_and_lake()
        self.build_retail()
        self.build_pois()
        print("buildings:", len(self.buildings), "floors:", len(self.floors))

        self.furnish_roads()
        self.plant_landscapes()
        city = self.clean_output()
        print("props:", len(city["props"]), "rejected:", self.stats)
        return city


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", default="large_city.json")
    parser.add_argument("--seed", type=int, default=27)
    parser.add_argument("--scale", type=float, default=1.0,
                        help="uniform world scale; prop sizes stay authored")
    parser.add_argument("--road-signs", action="store_true",
                        help="run the MUTCD roadside-control completion pass")
    args = parser.parse_args()
    builder = CityBuilder(args.seed)
    city = builder.build()
    if args.road_signs:
        import mutcd_audit_fix as mutcd

        rural_attributes = {i: (road["sidewalk"], road["sidewalk_w"])
                            for i, road in enumerate(city["roads"])
                            if builder.roles[i] in ("farm_road", "rural")}
        _, _, _, uncovered = mutcd.audit(city, False)
        fix_args = argparse.Namespace(add_stops=True, max_new_stops=500)
        fixes, added = mutcd.apply_fixes(city, uncovered, fix_args)
        mutcd.dedupe_signs(city)
        # M3 is a useful urban audit, but its blanket fix would pave sidewalks
        # beside every field and through the nature preserve. Restore just the
        # deliberately rural roles; all urban fixes and signs remain intact.
        for i, (sidewalk, sidewalk_w) in rural_attributes.items():
            city["roads"][i]["sidewalk"] = sidewalk
            city["roads"][i]["sidewalk_w"] = sidewalk_w
        city["_meta"]["road_signs"] = "MUTCD completion; rural lanes intentionally unsidewalked"
        print("road signs: %d fields changed, %d stop/yield panels added" % (
            len(fixes), added))
    _scale_map.scale_map(city, args.scale, scale_prop_sizes=False)
    with open(args.out, "w", encoding="utf-8") as handle:
        json.dump(city, handle, indent="\t")
        handle.write("\n")
    print("wrote %s: %d roads, %d buildings, %d floors, %d props" % (
        args.out, len(city["roads"]), len(city["buildings"]),
        len(city["floors"]), len(city["props"])))
    print("landmarks:", city["_meta"]["landmarks"])


if __name__ == "__main__":
    main()

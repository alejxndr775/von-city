#!/usr/bin/env python
"""Import a to-scale portion of Detroit from OpenStreetMap into von-city.

Fetches OSM ways (highway + building) for Detroit around Campus Martius
via the Overpass API, projects lat/lon to the game's 2D world units at
SCALE game units per meter, centers the bbox middle on world (0,0) -- the
middle of the map -- and cuts everything outside the island polygon
(island_shape.gd) so the import fits the map's shape instead of a bbox
rectangle. Writes a von_city_map.json (schema version 8, map_version 5,
matches city.gd from_dict()).

Usage:
    python osm_import.py [--out detroit_downtown.json] [--install]
    python osm_import.py --bbox 42.3255,-83.0585,42.3365,-83.0375 --out out.json --tiles 1x1

Large areas fetch as a tile grid (default 3x3) because one big query
trips the public mirrors' limits; tiles are cached next to --out so an
interrupted run resumes. --no-clip keeps the raw bbox rectangle.
--install also copies the result to the Godot user:// save so the game
loads it on next boot:
    %APPDATA%/Godot/app_userdata/von-city/von_city_map.json
"""
import argparse
import json
import math
import os
import shutil
import sys
import urllib.parse
import urllib.request

# Downtown Detroit centered on Campus Martius (42.331, -83.048).
# Sized to cover the central city footprint to scale: the island polygon is
# now ~576000 x 511000 game units (1x world scale), so at SCALE=60 the bbox
# below spans ~4.8km (E-W) x ~4.3km (N-S), the old city area inside the
# larger island. convert() projects the bbox center to world (0,0) and clips
# everything outside the island polygon so the import fits the map's
# irregular shoreline instead of a bbox rectangle.
DEFAULT_BBOX = (42.3119, -83.0771, 42.3501, -83.0189)  # south, west, north, east
DEFAULT_CENTER = (42.331, -83.048)  # Campus Martius -> world (0,0)

SCALE = 60.0  # game units per meter (1x). 20x30m building -> 1200x1800u
# The importer authors in game units; the shipped map's lane width and
# building-height heuristics are legacy 4x values, used as-is at 1x.
WORLD_SCALE = 1.0
LANE_W = 480.0 * WORLD_SCALE
SIDEWALK_W = 390.0 * WORLD_SCALE

OVERPASS_URLS = [
    "https://overpass-api.de/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
]

# OSM highway values that are not drivable streets (skip these ways).
SKIP_HIGHWAY = {
    "footway", "cycleway", "steps", "path", "bridleway", "corridor",
    "elevator", "escalator", "proposed", "construction", "platform",
    "pedestrian",  # plazas: would paint huge asphalt slabs; skip
    "track", "raceway",
}

# Fallback lane counts by highway type when the lanes= tag is missing.
LANES_FALLBACK = {
    "motorway": 4, "trunk": 4,
    "primary": 4, "primary_link": 2,
    "secondary": 2, "secondary_link": 1,
    "tertiary": 2, "tertiary_link": 1,
    "unclassified": 2, "residential": 2,
    "living_street": 1, "service": 1,
    "motorway_link": 1, "trunk_link": 1,
    "busway": 2, "bus_guideway": 1,
}

ROOFS = ["94969e", "a8856b", "8092a0", "99917f", "858c80"]

ISLAND_SHAPE_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                 "island_shape.gd")
ISLAND_MAP_SCALE = 8.0  # matches island_shape.gd MAP_SCALE (576k px island)


def load_island_polygon(path=ISLAND_SHAPE_FILE):
    """Parse the baked landmass rings from island_shape.gd, scaled to world.

    The SVG bake now stores one PackedVector2Array per island; the import
    clips to the largest ring (the main island), which is where the Detroit
    bbox lands. Returns a list of (x, y) tuples centered on (0,0), or None
    when the file cannot be read (caller then skips clipping).
    """
    import re
    try:
        with open(path, encoding="utf-8") as f:
            txt = f.read()
    except OSError as e:
        print(f"island shape not found ({path}): {e}; skipping clip",
              file=sys.stderr)
        return None
    best = None
    for block in re.findall(r"PackedVector2Array\(\[(.*?)\]\)", txt, re.S):
        pts = re.findall(r"Vector2\(\s*([^,]+?)\s*,\s*([^\)]+?)\s*\)", block)
        poly = []
        for xs, ys in pts:
            try:
                poly.append((float(xs) * ISLAND_MAP_SCALE,
                             float(ys) * ISLAND_MAP_SCALE))
            except ValueError:
                continue
        if len(poly) >= 3 and (best is None or len(poly) > len(best)):
            best = poly
    if best is None:
        print("island shape parse failed; skipping clip", file=sys.stderr)
    return best


def _point_in_poly(x, y, poly):
    inside = False
    n = len(poly)
    j = n - 1
    for i in range(n):
        xi, yi = poly[i]
        xj, yj = poly[j]
        if ((yi > y) != (yj > y)) and (
                x < (xj - xi) * (y - yi) / (yj - yi) + xi):
            inside = not inside
        j = i
    return inside


def _seg_int(p1, p2, p3, p4):
    d = (p2[0] - p1[0]) * (p4[1] - p3[1]) - (p2[1] - p1[1]) * (p4[0] - p3[0])
    if abs(d) < 1e-12:
        return None
    t = ((p3[0] - p1[0]) * (p4[1] - p3[1]) - (p3[1] - p1[1]) * (p4[0] - p3[0])) / d
    u = ((p3[0] - p1[0]) * (p2[1] - p1[1]) - (p3[1] - p1[1]) * (p2[0] - p1[0])) / d
    if 0.0 <= t <= 1.0 and 0.0 <= u <= 1.0:
        return (p1[0] + (p2[0] - p1[0]) * t, p1[1] + (p2[1] - p1[1]) * t)
    return None


def clip_polyline_to_polygon(pts, poly):
    """Clip an open polyline to a closed polygon; returns list of inside runs.

    Each run is a list of [x, y] with >= 2 points. Crossings get an exact
    intersection point so cut roads end at the shoreline instead of the
    nearest node.
    """
    if poly is None or len(pts) < 2:
        return [pts] if len(pts) >= 2 else []
    runs = []
    cur = []
    n = len(poly)
    # Precompute edge bounding boxes for a cheap broadphase.
    for i in range(len(pts) - 1):
        a = (pts[i][0], pts[i][1])
        b = (pts[i + 1][0], pts[i + 1][1])
        a_in = _point_in_poly(a[0], a[1], poly)
        if a_in and not cur:
            cur = [[a[0], a[1]]]
        elif a_in:
            if not cur or abs(cur[-1][0] - a[0]) > 1e-9 or abs(cur[-1][1] - a[1]) > 1e-9:
                cur.append([a[0], a[1]])
        # Intersections of segment a->b with every polygon edge.
        hits = []
        for k in range(n):
            c = poly[k]
            dpt = poly[(k + 1) % n]
            # Broadphase: skip edges whose bbox cannot touch the segment.
            if (max(a[0], b[0]) < min(c[0], dpt[0]) or
                    min(a[0], b[0]) > max(c[0], dpt[0]) or
                    max(a[1], b[1]) < min(c[1], dpt[1]) or
                    min(a[1], b[1]) > max(c[1], dpt[1])):
                continue
            h = _seg_int(a, b, c, dpt)
            if h is not None:
                t = ((h[0] - a[0]) ** 2 + (h[1] - a[1]) ** 2) ** 0.5
                hits.append((t, h))
        hits.sort(key=lambda th: th[0])
        # Dedupe near-identical hits (segment grazing a polygon vertex).
        uniq = []
        for _, h in hits:
            if not uniq or ((h[0] - uniq[-1][0]) ** 2 + (h[1] - uniq[-1][1]) ** 2) ** 0.5 > 1.0:
                uniq.append(h)
        b_in = _point_in_poly(b[0], b[1], poly)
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
            # Walk a -> hit(s) -> b, toggling inside/outside at each crossing.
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


def fetch_osm(south, west, north, east, timeout=180):
    query = (
        "[out:json][timeout:180];("
        f'way["highway"]({south},{west},{north},{east});'
        f'way["building"]({south},{west},{north},{east});'
        ");out geom;"
    )
    data = urllib.parse.urlencode({"data": query}).encode()
    last_err = None
    for base in OVERPASS_URLS:
        try:
            req = urllib.request.Request(
                base, data=data,
                headers={"User-Agent": "von-city-osm-importer/1.0",
                         "Content-Type": "application/x-www-form-urlencoded"},
            )
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                raw = resp.read()
            print(f"fetched {len(raw)} bytes from {base}")
            return json.loads(raw)
        except Exception as e:  # try next mirror
            print(f"mirror {base} failed: {e}", file=sys.stderr)
            last_err = e
    raise RuntimeError(f"all Overpass mirrors failed: {last_err}")


def fetch_osm_tiled(south, west, north, east, rows=3, cols=3,
                    cache_dir=None, refresh=False):
    """Fetch a large bbox as rows x cols tiles and merge (dedupe by way id).

    One big island-covering query 502s on the public mirrors; tiles sized
    like the known-good downtown excerpt (~2km^2) succeed reliably.
    Each tile retries a few times with a breather so a transient 502/504
    on the dense downtown tile does not abort the whole import.
    Tiles are cached to cache_dir (one file per tile) so an interrupted
    run resumes without refetching completed tiles.
    """
    import time
    seen = {}
    total = rows * cols
    if cache_dir:
        os.makedirs(cache_dir, exist_ok=True)
    for r in range(rows):
        s = south + (north - south) * r / rows
        n = south + (north - south) * (r + 1) / rows
        for c in range(cols):
            w = west + (east - west) * c / cols
            e = west + (east - west) * (c + 1) / cols
            # Overlap tiles slightly so ways crossing tile borders are
            # returned whole by at least one tile (dedupe by id after).
            pad_lat = (n - s) * 0.05
            pad_lon = (e - w) * 0.05
            print(f"tile {r * cols + c + 1}/{total}: "
                  f"{s - pad_lat:.5f},{w - pad_lon:.5f},"
                  f"{n + pad_lat:.5f},{e + pad_lon:.5f}", flush=True)
            tile = None
            cache_path = (os.path.join(cache_dir, f"tile_{r}_{c}.json")
                          if cache_dir else None)
            if cache_path and os.path.exists(cache_path) and not refresh:
                with open(cache_path, encoding="utf-8") as f:
                    tile = json.load(f)
                print(f"  loaded from cache {cache_path} "
                      f"({len(tile.get('elements', []))} elements)", flush=True)
            else:
                for attempt in range(1, 5):
                    try:
                        tile = fetch_osm(s - pad_lat, w - pad_lon,
                                         n + pad_lat, e + pad_lon)
                        break
                    except RuntimeError as ex:
                        print(f"  attempt {attempt}/4 failed: {ex}; "
                              f"sleeping before retry", file=sys.stderr, flush=True)
                        time.sleep(10 * attempt)
                if tile is None:
                    raise RuntimeError(
                        f"tile {r * cols + c + 1}/{total} failed after 4 attempts; "
                        f"re-run the same command to resume (cached tiles are kept)")
                if cache_path:
                    with open(cache_path, "w", encoding="utf-8") as f:
                        json.dump(tile, f)
            for el in tile.get("elements", []):
                seen[(el.get("type"), el.get("id"))] = el
            time.sleep(2)  # politeness breather between tiles
    print(f"tiled fetch: {total} tiles, {len(seen)} unique elements")
    return {"elements": list(seen.values())}


def project(lon, lat, lon0, lat0):
    mx = (lon - lon0) * 111320.0 * math.cos(math.radians(lat0))
    my = (lat - lat0) * 111320.0
    return mx * SCALE, -my * SCALE  # north (lat+) -> -Y (up)


def parse_lanes(tags, highway):
    raw = str(tags.get("lanes", "")).strip()
    # handle "2;3", "3|3", take max lane count mentioned
    nums = [int(s) for s in raw.replace("|", ";").split(";") if s.strip().isdigit()]
    if nums:
        return max(1, min(6, max(nums)))
    return max(1, min(6, LANES_FALLBACK.get(highway, 2)))


def is_oneway(tags, highway):
    if tags.get("oneway", "").lower() in ("yes", "true", "1"):
        return True
    if tags.get("junction", "") == "roundabout":
        return True
    if highway in ("motorway", "motorway_link", "trunk_link"):
        return True
    return False


def convert(osm, bbox, island=None):
    south, west, north, east = bbox
    lat0 = (south + north) / 2.0
    lon0 = (west + east) / 2.0
    roads = []
    buildings = []
    n_road_nodes = 0
    skipped = {"tunnel": 0, "skiptype": 0, "short": 0, "bldg": 0,
               "outside": 0, "clipped_runs": 0}
    for el in osm.get("elements", []):
        if el.get("type") != "way":
            continue
        tags = el.get("tags", {})
        geom = el.get("geometry", [])
        if len(geom) < (3 if "building" in tags else 2):
            continue
        if "building" in tags:
            pts = []
            for g in geom:
                x, y = project(g["lon"], g["lat"], lon0, lat0)
                if not pts or abs(pts[-1][0] - x) > 1.0 or abs(pts[-1][1] - y) > 1.0:
                    pts.append([x, y])
            if len(pts) >= 2 and math.hypot(pts[0][0] - pts[-1][0], pts[0][1] - pts[-1][1]) < 1.0:
                pts.pop()  # drop duplicated closing node
            if len(pts) < 3:
                continue
            # area (shoelace) in game units
            area = 0.0
            cx = cy = 0.0
            for px, py in pts:
                cx += px
                cy += py
            cx /= len(pts)
            cy /= len(pts)
            for i in range(len(pts)):
                x1, y1 = pts[i]
                x2, y2 = pts[(i + 1) % len(pts)]
                area += x1 * y2 - x2 * y1
            area = abs(area) * 0.5
            if area < 5000.0 * WORLD_SCALE * WORLD_SCALE:
                skipped["bldg"] += 1
                continue
            xs = [p[0] for p in pts]
            ys = [p[1] for p in pts]
            sx, sy = max(xs) - min(xs), max(ys) - min(ys)
            # height: explicit height (m) > levels > footprint heuristic
            h = None
            if tags.get("height"):
                try:
                    hm = float(str(tags["height"]).strip().rstrip("m ").split(";")[0])
                    h = hm * 35.0 * WORLD_SCALE
                except ValueError:
                    h = None
            if h is None and tags.get("building:levels"):
                try:
                    h = float(str(tags["building:levels"]).split(";")[0]) * 90.0 * WORLD_SCALE
                except ValueError:
                    h = None
            if h is None:
                area_m2 = area / (SCALE * SCALE)
                h = (450.0 if area_m2 > 5000
                     else (350.0 if area_m2 > 1500 else 250.0)) * WORLD_SCALE
            h = max(60.0 * WORLD_SCALE, min(900.0 * WORLD_SCALE, h))
            color = ROOFS[int(el.get("id", 0)) % len(ROOFS)]
            if island is not None:
                # Cut buildings to the map shape: drop footprints fully
                # outside the island (centroid + all vertices outside).
                # Straddling footprints are kept whole (extrusion matches
                # the 2D footprint 1:1; slicing them would desync).
                if (not _point_in_poly(cx, cy, island)
                        and not any(_point_in_poly(px, py, island)
                                    for px, py in pts)):
                    skipped["outside"] += 1
                    continue
            buildings.append({
                "pos": [cx, cy],
                "size": [max(sx, 200.0 * WORLD_SCALE),
                         max(sy, 200.0 * WORLD_SCALE)],
                "height": h,
                "color": color,
                "points": pts,
            })
        elif "highway" in tags:
            hw = str(tags["highway"])
            if hw in SKIP_HIGHWAY:
                skipped["skiptype"] += 1
                continue
            if hw == "service" and str(tags.get("service", "")) in (
                    "parking_aisle", "driveway", "drive-through"):
                skipped["skiptype"] += 1
                continue
            if tags.get("tunnel") == "yes" or tags.get("covered") == "yes":
                skipped["tunnel"] += 1
                continue
            pts = []
            for g in geom:
                x, y = project(g["lon"], g["lat"], lon0, lat0)
                if not pts or math.hypot(pts[-1][0] - x, pts[-1][1] - y) > 1.0:
                    pts.append([x, y])
            if len(pts) < 2:
                skipped["short"] += 1
                continue
            lanes = parse_lanes(tags, hw)
            oneway = is_oneway(tags, hw)
            # Vertical separation: OSM layer tag (-5..5, default 0) plus
            # bridge=yes (implies +1 when no explicit layer). Tunnels are
            # skipped above; bridges stay but render stacked above grade so
            # freeway overpasses stop flattening into at-grade intersections
            # (false junction discs, paint gaps, zebras and corner fillets).
            # Stored per-road as "layer" (int); the 3D builder offsets Y by
            # layer and only junctions same-layer roads.
            layer = 0
            try:
                layer = int(str(tags.get("layer", "0")).split(";")[0].strip() or "0")
            except ValueError:
                layer = 0
            layer = max(-5, min(5, layer))
            bridge = str(tags.get("bridge", "")).lower() in ("yes", "true", "1", "viaduct")
            if bridge and layer <= 0:
                layer = 1
            # Lane width follows the shipped map's 1x world scale
            # (480u authored), matching its 960u two-lane streets.
            # Clamps keep 1-lane alleys drivable.
            width = max(LANE_W, min(3000.0 * WORLD_SCALE, lanes * LANE_W))
            if lanes <= 1:
                center = "none"
            elif oneway:
                center = "dashed_white"
            else:
                center = "double_yellow"
            divider = "median" if (lanes >= 4 and hw in ("motorway", "trunk", "primary", "secondary")) else "none"
            sidewalk = "none" if hw in ("motorway", "motorway_link", "trunk", "trunk_link") else "both"
            runs = [pts]
            if island is not None:
                # Cut roads to the map shape: keep only the inside runs,
                # with exact shoreline crossings so streets end at the
                # beach instead of running into the water.
                runs = clip_polyline_to_polygon(pts, island)
                if len(runs) > 1:
                    skipped["clipped_runs"] += len(runs) - 1
                if not runs:
                    skipped["outside"] += 1
                    continue
            for run in runs:
                if len(run) < 2:
                    skipped["short"] += 1
                    continue
                roads.append({
                    "points": run,
                    "width": width,
                    # Sharp: OSM nodes are dense surveyed points, not sparse
                    # hand-placed control points, so the ribbon must follow
                    # straight segments through every node 1:1. Smoothing
                    # (False) fits splines that cut corners and drift up to
                    # ~9m off the surveyed street line while building
                    # footprints render at exact survey coordinates -- which
                    # reads as buildings offset relative to roads.
                    "sharp": [True] * len(run),
                    "lanes": lanes,
                    "center": center,
                    "divider": divider,
                    "sidewalk": sidewalk,
                    "bridge": bridge,
                    "layer": layer,
                    # OSM sidewalks ~6.5m rendered (390 authored
                    # x 1.25 game widen): real downtown sidewalks, not the
                    # 8.75m default that ate the setbacks of street-front
                    # buildings.
                    "sidewalk_w": SIDEWALK_W,
                    # Traffic direction (AI must not spawn oncoming cars on
                    # a one-way street). Way point order is preserved; the
                    # importer does not flip it, so +1 follows the OSM way.
                    "oneway": bool(oneway),
                    "oneway_dir": 1,
                })
                n_road_nodes += len(run)
    print(f"roads={len(roads)} (nodes={n_road_nodes}) buildings={len(buildings)} skipped={skipped}")
    return {
        "version": 8,
        "roads": roads,
        "buildings": buildings,
        "props": [],
        "crosswalks": [],
        "_meta": {
            "source": "OpenStreetMap (ODbL) via Overpass API",
            "map_version": 5,
            "bbox": list(bbox),
            "bbox_name": "Downtown Detroit, MI (Campus Martius)",
            "center_latlon": [lat0, lon0],
            "scale_units_per_meter": SCALE,
            "clipped_to_island": island is not None,
        },
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bbox", default=",".join(map(str, DEFAULT_BBOX)),
                    help="south,west,north,east")
    ap.add_argument("--out", default="detroit_downtown.json")
    ap.add_argument("--install", action="store_true",
                    help="also copy to the Godot user:// save so the game loads it")
    ap.add_argument("--from-cache", default=None,
                    help="convert a previously downloaded Overpass .json instead of fetching")
    ap.add_argument("--no-clip", action="store_true",
                    help="skip clipping to the island polygon (keep the raw bbox rectangle)")
    ap.add_argument("--tiles", default="3x3",
                    help="tiled fetch grid for large areas, e.g. 3x3 (use 1x1 to disable)")
    ap.add_argument("--refresh-tiles", action="store_true",
                    help="ignore cached tiles and refetch everything")
    args = ap.parse_args()
    bbox = tuple(map(float, args.bbox.split(",")))
    assert len(bbox) == 4, "bbox must be south,west,north,east"
    island = None if args.no_clip else load_island_polygon()
    if island is not None:
        print(f"clipping to island polygon ({len(island)} pts)")
    if args.from_cache:
        with open(args.from_cache, encoding="utf-8") as f:
            osm = json.load(f)
    else:
        try:
            rows, cols = map(int, args.tiles.lower().split("x"))
        except ValueError:
            rows, cols = 1, 1
        if rows * cols <= 1:
            osm = fetch_osm(*bbox)
        else:
            tile_cache = os.path.splitext(args.out)[0] + "_tiles"
            osm = fetch_osm_tiled(*bbox, rows=rows, cols=cols,
                                  cache_dir=tile_cache,
                                  refresh=args.refresh_tiles)
        cache = os.path.splitext(args.out)[0] + "_osm_raw.json"
        with open(cache, "w", encoding="utf-8") as f:
            json.dump(osm, f)
        print(f"raw OSM cached to {cache}")
    city = convert(osm, bbox, island)
    with open(args.out, "w", encoding="utf-8") as f:
        json.dump(city, f, indent="\t")
    print(f"wrote {args.out}: {len(city['roads'])} roads, {len(city['buildings'])} buildings")
    if args.install:
        save_path = os.path.join(os.environ.get("APPDATA", ""),
                                  "Godot", "app_userdata", "von-city", "von_city_map.json")
        if os.path.isdir(os.path.dirname(save_path)):
            shutil.copyfile(args.out, save_path)
            print(f"installed to {save_path}")
        else:
            print(f"save dir not found: {save_path}", file=sys.stderr)


if __name__ == "__main__":
    main()

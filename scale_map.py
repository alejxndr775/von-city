#!/usr/bin/env python
"""Scale a von-city map JSON by a uniform factor.

Usage:
    python scale_map.py [--factor 1.0] [--in large_city.json]
                        [--out large_city.json] [--map-version 4]
                        [--scale-prop-sizes]

Layout fields are multiplied by the factor:

  * roads:       points, width, sidewalk_w
  * buildings:   pos, size, height, points
  * floors:      pos, size, radius, points
  * crosswalks:  pos, width, length
  * props:       pos only by default
  * _meta:       center and the airport/racetrack landmark positions

By default each prop's own size fields (radius, foot, hscale, slices) are
left untouched: only the layout scales, while palms / lamps / stop signs keep
their authored size. Pass --scale-prop-sizes to shrink those too.

When --in and --out point at the same file the original is copied to
<name>.pre_scale.bak first.
"""
import argparse
import json
import os
import shutil


# 0.15 is 3/20, so use the exact ratio rather than the binary float and
# round away the last few float digits (0.1 px precision is far below any
# visible or physical threshold in this game).
def _scaled(v, factor):
    return round(float(v) * factor, 6)


def _scale_xy(value, factor):
    if isinstance(value, (list, tuple)) and len(value) >= 2:
        return [_scaled(value[0], factor), _scaled(value[1], factor)]
    return value


def _scale_points(points, factor):
    if not isinstance(points, list):
        return points
    return [_scale_xy(p, factor) for p in points]


def scale_map(data, factor, scale_prop_sizes=False, map_version=None):
    """Return ``data`` scaled in place (and return it for convenience)."""
    for road in data.get("roads", []):
        road["points"] = _scale_points(road.get("points", []), factor)
        if "width" in road:
            road["width"] = _scaled(road["width"], factor)
        if "parking" in road:
            road["parking"] = _scaled(road["parking"], factor)
        if "sidewalk_w" in road:
            road["sidewalk_w"] = _scaled(road["sidewalk_w"], factor)

    for building in data.get("buildings", []):
        if "pos" in building:
            building["pos"] = _scale_xy(building["pos"], factor)
        if "size" in building:
            building["size"] = _scale_xy(building["size"], factor)
        if "height" in building:
            building["height"] = _scaled(building["height"], factor)
        if "points" in building:
            building["points"] = _scale_points(building["points"], factor)

    for floor in data.get("floors", []):
        if "pos" in floor:
            floor["pos"] = _scale_xy(floor["pos"], factor)
        if "size" in floor:
            floor["size"] = _scale_xy(floor["size"], factor)
        if "radius" in floor:
            floor["radius"] = _scaled(floor["radius"], factor)
        if "points" in floor:
            floor["points"] = _scale_points(floor["points"], factor)

    for cw in data.get("crosswalks", []):
        if "pos" in cw:
            cw["pos"] = _scale_xy(cw["pos"], factor)
        if "width" in cw:
            cw["width"] = _scaled(cw["width"], factor)
        if "length" in cw:
            cw["length"] = _scaled(cw["length"], factor)

    for prop in data.get("props", []):
        if "pos" in prop:
            prop["pos"] = _scale_xy(prop["pos"], factor)
        if scale_prop_sizes:
            if "radius" in prop:
                prop["radius"] = _scaled(prop["radius"], factor)
            if "foot" in prop:
                prop["foot"] = _scale_xy(prop["foot"], factor)
            # hscale is a multiplier, not a world length, so it is never
            # scaled. Slice keys are identity strings.

    meta = data.get("_meta")
    if isinstance(meta, dict):
        if "center" in meta:
            meta["center"] = _scale_xy(meta["center"], factor)
        landmarks = meta.get("landmarks")
        if isinstance(landmarks, dict):
            for key in ("airport", "racetrack"):
                if key in landmarks:
                    landmarks[key] = _scale_xy(landmarks[key], factor)
            # stadium is a [cell_x, cell_y] grid index, not a world position.
        if map_version is not None:
            meta["map_version"] = int(map_version)
    return data


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--factor", type=float, default=1.0,
                        help="uniform scale factor (default 1.0)")
    parser.add_argument("--in", dest="src", default="large_city.json",
                        help="input map JSON")
    parser.add_argument("--out", dest="dst", default="large_city.json",
                        help="output map JSON")
    parser.add_argument("--map-version", type=int, default=None,
                        help="write this _meta.map_version (default: leave it)")
    parser.add_argument("--scale-prop-sizes", action="store_true",
                        help="also scale each prop's radius/foot (default: keep "
                             "each prop at its authored size)")
    args = parser.parse_args()

    if args.factor <= 0.0:
        parser.error("--factor must be positive")

    with open(args.src, encoding="utf-8") as f:
        data = json.load(f)

    if os.path.abspath(args.src) == os.path.abspath(args.dst):
        backup = args.src + ".pre_scale.bak"
        shutil.copyfile(args.src, backup)
        print("backup -> " + backup)

    scale_map(data, args.factor, args.scale_prop_sizes, args.map_version)

    with open(args.dst, "w", encoding="utf-8") as f:
        json.dump(data, f, indent="\t", ensure_ascii=False)
        f.write("\n")

    counts = {k: len(data.get(k, [])) for k in
              ("roads", "buildings", "floors", "props", "crosswalks")}
    print("scaled %s x%g -> %s  %s" % (args.src, args.factor, args.dst, counts))


if __name__ == "__main__":
    main()

#!/usr/bin/env python
"""Render large_city.json to a top-down PNG preview (dev-only).

Requires Pillow (PIL). Examples:
    python preview_large_city.py
    python preview_large_city.py --src large_city.json --out large_city_preview.png

The preview is documentation only; the game loads the JSON directly.
Colours match the generator's district palettes; landmark labels are
written next to the park, stadium, airport, racetrack and coastal loop.
"""
import argparse
import json
import math
import os
import re
import sys

try:
    from PIL import Image, ImageDraw, ImageFont
except ImportError:
    sys.exit("Pillow is required: pip install pillow")

ROOT = os.path.dirname(os.path.abspath(__file__))

# The shipped map is authored at 1x world scale; the island bake is at 2x its
# old 4x size (island_shape.gd MAP_SCALE 8.0).
WORLD_SCALE = 1.0
ISLAND_MAP_SCALE = 8.0

# Landmark anchors mirrored from generate_large_city.py (legacy 4x layout
# units = world units at 1x).
PARK = (-32390.0, 5860.0)
STADIUM = (26890.0, -33500.0)
RACETRACK = (-100000.0, -8000.0)
AIRPORT = (90000.0, -14000.0)
LABEL_COAST = (0.0, -101000.0)
LABEL_PLAZA = (0.0, -8000.0)


def load_islands():
    path = os.path.join(ROOT, "island_shape.gd")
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
                poly.append((float(xs) * ISLAND_MAP_SCALE,
                             float(ys) * ISLAND_MAP_SCALE))
            except ValueError:
                pass
        if len(poly) >= 3:
            islands.append(poly)
    return islands


def load_island():
    islands = load_islands()
    return islands[0] if islands else []


def scale_hex(hex_col, factor):
    hex_col = hex_col.strip().lstrip("#")
    if len(hex_col) < 6:
        return (120, 120, 120)
    r = int(hex_col[0:2], 16)
    g = int(hex_col[2:4], 16)
    b = int(hex_col[4:6], 16)
    return (max(0, min(255, int(r * factor))),
            max(0, min(255, int(g * factor))),
            max(0, min(255, int(b * factor))))


def road_colour(width):
    if width >= 2800.0 * WORLD_SCALE:
        return (245, 160, 40)     # beltway
    if width >= 2000.0 * WORLD_SCALE:
        return (78, 178, 184)     # avenue
    if width >= 1700.0 * WORLD_SCALE:
        return (178, 130, 205)    # race track / runway
    if width >= 1300.0 * WORLD_SCALE:
        return (120, 190, 150)    # coastal boulevard
    if width >= 1100.0 * WORLD_SCALE:
        return (185, 175, 110)    # access roads
    return (105, 105, 116)       # ordinary street


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", default=os.path.join(ROOT, "large_city.json"))
    ap.add_argument("--out", default=os.path.join(ROOT,
                                                 "large_city_preview.png"))
    ap.add_argument("--size", type=int, default=2000)
    args = ap.parse_args()

    data = json.load(open(args.src, encoding="utf-8"))
    islands = load_islands()

    xs = [p[0] for island in islands for p in island]
    ys = [p[1] for island in islands for p in island]
    if not xs:
        xs = [0.0, 1.0]
        ys = [0.0, 1.0]
    pad = 7000.0 * WORLD_SCALE
    minx, maxx = min(xs) - pad, max(xs) + pad
    miny, maxy = min(ys) - pad, max(ys) + pad
    span = max(maxx - minx, maxy - miny)
    cx, cy = (minx + maxx) * 0.5, (miny + maxy) * 0.5
    minx, maxx = cx - span * 0.5, cx + span * 0.5
    miny, maxy = cy - span * 0.5, cy + span * 0.5

    def sx(x):
        return int((x - minx) / span * args.size)

    def sy(y):
        return int((y - miny) / span * args.size)

    img = Image.new("RGB", (args.size, args.size), (10, 27, 48))
    dr = ImageDraw.Draw(img)
    if islands:
        for island in islands:
            dr.polygon([(sx(x), sy(y)) for x, y in island],
                       fill=(34, 64, 42), outline=(190, 170, 95))

    # Floors (block slabs, park paths, ponds, promenades).
    for f in data.get("floors", []):
        pts = f.get("points")
        if pts:
            poly = [(sx(x), sy(y)) for x, y in pts]
        else:
            x, y = f["pos"]
            w, h = f["size"]
            poly = [(sx(x - w / 2), sy(y - h / 2)),
                    (sx(x + w / 2), sy(y - h / 2)),
                    (sx(x + w / 2), sy(y + h / 2)),
                    (sx(x - w / 2), sy(y + h / 2))]
        col = f.get("color")
        fill = scale_hex(col, 1.0) if col else (92, 92, 88)
        dr.polygon(poly, fill=fill)

    # Buildings: wall palette tint, brighter with height.
    for b in data.get("buildings", []):
        h = float(b.get("height", 0.0))
        factor = 0.72 + min(h, 900.0 * WORLD_SCALE) / (900.0 * WORLD_SCALE) * 0.55
        fill = scale_hex(b.get("color", "94969e"), factor)
        pts = b.get("points")
        if pts:
            poly = [(sx(x), sy(y)) for x, y in pts]
        else:
            x, y = b["pos"]
            w, hh = b["size"]
            poly = [(sx(x - w / 2), sy(y - hh / 2)),
                    (sx(x + w / 2), sy(y - hh / 2)),
                    (sx(x + w / 2), sy(y + hh / 2)),
                    (sx(x - w / 2), sy(y + hh / 2))]
        dr.polygon(poly, fill=fill, outline=(28, 28, 32))

    # Roads.
    for r in data.get("roads", []):
        pts = [(sx(x), sy(y)) for x, y in r["points"]]
        width = max(1, int(r["width"] / span * args.size))
        dr.line(pts, fill=road_colour(float(r["width"])), width=width,
                joint="curve")

    # Props.
    for p in data.get("props", []):
        x, y = p["pos"]
        pid = p.get("id")
        if pid == "palmtree":
            fill = (58, 176, 92)
            rad = 2
        elif pid == "streetlight":
            fill = (240, 225, 130)
            rad = 2
        elif pid == "avenuelamp":
            fill = (220, 165, 80)
            rad = 2
        elif pid == "utilitypole":
            fill = (146, 100, 58)
            rad = 2
        else:
            fill = (220, 60, 60)
            rad = 2
        dr.ellipse([sx(x) - rad, sy(y) - rad, sx(x) + rad, sy(y) + rad],
                   fill=fill)

    # Crosswalks.
    for c in data.get("crosswalks", []):
        x, y = c["pos"]
        dr.ellipse([sx(x) - 2, sy(y) - 2, sx(x) + 2, sy(y) + 2],
                   fill=(235, 235, 235))

    # Landmark labels. New generators carry their own authoritative anchors;
    # keep the legacy constants only for older map JSON files.
    font = None
    for name in ("arialbd.ttf", "arial.ttf", "segoeuib.ttf"):
        try:
            font = ImageFont.truetype(name, max(13, args.size // 95))
            break
        except OSError:
            continue
    if font is None:
        font = ImageFont.load_default()
    authored = data.get("_meta", {}).get("landmarks")
    if isinstance(authored, dict) and authored:
        labels = [(str(text), tuple(pos)) for text, pos in authored.items()
                  if isinstance(pos, list) and len(pos) >= 2]
    else:
        labels = [("GRAND PARK", PARK), ("STADIUM", STADIUM),
                  ("RACETRACK", RACETRACK), ("AIRPORT", AIRPORT),
                  ("COASTAL DRIVE", LABEL_COAST),
                  ("CIVIC PLAZA", LABEL_PLAZA)]
    for text, (x, y) in labels:
        px, py = sx(x * WORLD_SCALE), sy(y * WORLD_SCALE)
        dr.text((px, py), text, fill=(255, 245, 210), font=font,
                anchor="mm", stroke_width=2, stroke_fill=(15, 18, 24))

    img.save(args.out)
    print("wrote %s (%dx%d): %d roads, %d buildings, %d floors, %d props"
          % (args.out, args.size, args.size, len(data.get("roads", [])),
             len(data.get("buildings", [])), len(data.get("floors", [])),
             len(data.get("props", []))))


if __name__ == "__main__":
    main()

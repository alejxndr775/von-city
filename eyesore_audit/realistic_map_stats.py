#!/usr/bin/env python
"""Read-only structural statistics for procedural city candidates."""
import collections
import json
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import generate_large_city as legacy

path = sys.argv[1] if len(sys.argv) > 1 else "large_city.json"
with open(path, encoding="utf-8") as handle:
    data = json.load(handle)
print("meta", data.get("_meta", {}))
for key in ("roads", "buildings", "floors", "props", "crosswalks"):
    print(key, len(data.get(key, [])))
print("road widths", collections.Counter(r["width"] for r in data["roads"]))
print("road lanes", collections.Counter(r["lanes"] for r in data["roads"]))
print("road layers", collections.Counter(r.get("layer", 0) for r in data["roads"]))
print("building heights", collections.Counter(round(b["height"] / 100) * 100 for b in data["buildings"]))
print("prop ids", collections.Counter(p["id"] for p in data["props"]))
points = [p for b in data["buildings"] for p in b.get("points", [])]
if points:
    print("building bounds", min(p[0] for p in points), max(p[0] for p in points),
          min(p[1] for p in points), max(p[1] for p in points))
islands = legacy.load_islands()
print("island rings", len(islands), "points", [len(r) for r in islands])
for i, island in enumerate(islands):
    print("  island %d: bounds" % i, min(x for x, y in island),
          max(x for x, y in island), min(y for x, y in island),
          max(y for x, y in island))

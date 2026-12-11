extends RefCounted
## Building wall textures: UV layout, editable SVG base-sheet export and the
## runtime lookup used by `city_3d.gd`.
##
## Dev-mode clicks (`dev_inspect.gd`) call `export()` for the hovered building.
## The export writes one folder under `user://building_textures/`:
##
##   base.svg     Color-coded, UV-unwrapped wall sheet (the file to paint over)
##   layout.json  Face -> UV rect metadata (the authoritative mapping)
##   README.txt   Painting / re-import instructions
##
## The layout is deterministic and shared by the exporter and the renderer, so
## the UVs baked into `base.svg` are exactly the UVs `city_3d.gd` uses. A
## painted image saved next to it (`albedo.png` and friends) is picked up by
## `load_texture()`; `layout.json` keeps the mapping stable even if the atlas
## image is later cropped or resized, as long as the face rectangles stay put.
##
## Walls are laid out as upright elevations: for face i (vertices a -> b of the
## footprint, normalized so the exterior is to the right of a -> b) the
## rectangle's left edge is `a`, its right edge is `b`, its top is the wall top
## and its bottom is the ground. The roof gets one separate top-down rectangle
## (a bbox projection for custom outlines).
##
## Nothing here is imported by Godot's asset pipeline: the SVG is generated as
## text and loaded back at runtime with `Image.load_svg_from_string`.

const BUILDING_TEXTURE_DIR := "user://building_textures"
const LAYOUT_FILE := "layout.json"
const BASE_FILE := "base.svg"
const README_FILE := "README.txt"
## Runtime texture search order: painted art first, then the generated base
## sheet (so a freshly exported building previews its flat color-coded UVs).
const TEXTURE_FILES := [
	"albedo.png", "albedo.jpg", "albedo.jpeg", "albedo.webp", "albedo.svg",
	"base.png", "base.svg",
]
## Packing budget. The sheet is sized from total face area (SHEET_FILL of a
## SHEET_MAX square) and then shrunk until it fits, so the same building always
## produces the same rects on every machine.
const SHEET_MAX := 2048.0
const SHEET_FILL := 0.62
const FACE_GAP := 10.0
const BLEED := 4.0
const MIN_SCALE := 0.015
const MAX_SCALE := 4.0
const MIN_FACE_PX := 4.0

## Parsed layout.json cache. The dev panel calls load_layout() every frame
## while a building is hovered; re-reading + JSON-parsing the file each frame
## would stutter. Keyed by path + mtime so a Ctrl+click re-export invalidates.
static var _layout_cache := {}
## Cached active-texture pixel size (path + mtime). The dev panel uses it to
## flag a painted canvas whose aspect differs from the atlas — the usual cause
## of a "warped/projected wrong" texture (trimmed or resized export).
static var _size_cache := {}


# ---------------------------------------------------------------- paths

## Stable per-building folder. Buildings have no id, so the centroid rounded to
## whole world px is the key: it survives reorders and edits elsewhere in the
## map, and two buildings cannot share a rounded centroid.
static func dir_for(b: Dictionary) -> String:
	var pos: Vector2 = b.get("pos", Vector2.ZERO)
	return "%s/b_%s_%s" % [BUILDING_TEXTURE_DIR, _coord(pos.x), _coord(pos.y)]


static func _coord(v: float) -> String:
	return str(roundi(v)).replace("-", "m")


static func texture_file(dir: String) -> String:
	if dir.is_empty():
		return ""
	for name in TEXTURE_FILES:
		var p := dir.path_join(String(name))
		if FileAccess.file_exists(p):
			return p
	return ""


## Pixel size of the active texture (cached by path + mtime). The panel compares
## this to `layout.json`'s atlas size: equal aspect is fine (any uniform scale),
## a different aspect means the painted canvas was cropped/resized and every
## wall will look stretched even though the UVs are correct.
static func image_size(dir: String) -> Vector2i:
	var path := texture_file(dir)
	if path.is_empty():
		return Vector2i.ZERO
	var key := path + "|" + str(FileAccess.get_modified_time(path))
	if _size_cache.has(key):
		var cached: Vector2i = _size_cache[key]
		return cached
	var img := Image.new()
	var err := ERR_FILE_NOT_FOUND
	if path.get_extension().to_lower() == "svg":
		err = img.load_svg_from_string(FileAccess.get_file_as_string(path), 1.0)
	else:
		err = img.load(path)
	var size := img.get_size() if err == OK and not img.is_empty() else Vector2i.ZERO
	if _size_cache.size() > 64:
		_size_cache.clear()
	_size_cache[key] = size
	return size


## Atlas canvas size recorded in a folder's layout.json (0 when missing).
static func atlas_size(dir: String) -> Vector2i:
	var meta := load_layout(dir)
	var atlas: Dictionary = meta.get("atlas", {})
	return Vector2i(int(atlas.get("width", 0)), int(atlas.get("height", 0)))


# ---------------------------------------------------------------- geometry

## World-space footprint ring in the winding `city_3d.gd` walls use: the shoelace
## sum below is positive, which puts the exterior to the right of each a -> b
## edge (SVG path order is clockwise in Y-down 2D). Keeping one canonical
## winding is what lets the SVG's left-to-right face direction match the
## outside viewer's left-to-right on every wall, rect or custom outline.
static func footprint(b: Dictionary) -> PackedVector2Array:
	var raw := PackedVector2Array()
	if b.has("points") and (b["points"] as Array).size() >= 3:
		for q in (b["points"] as Array):
			raw.append(q as Vector2)
	else:
		var pos: Vector2 = b.get("pos", Vector2.ZERO)
		var half: Vector2 = (b.get("size", Vector2(200, 200)) as Vector2) * 0.5
		raw = PackedVector2Array([
			pos + Vector2(-half.x, -half.y),
			pos + Vector2(-half.x, half.y),
			pos + Vector2(half.x, half.y),
			pos + Vector2(half.x, -half.y),
		])
	var clean := PackedVector2Array()
	for p in raw:
		if clean.is_empty() or clean[clean.size() - 1].distance_to(p) > 1.0:
			clean.append(p)
	if clean.size() >= 2 and clean[0].distance_to(clean[clean.size() - 1]) < 1.0:
		clean.remove_at(clean.size() - 1)
	if clean.size() < 3:
		return PackedVector2Array()
	var signed := 0.0
	for i in range(clean.size()):
		var p := clean[i]
		var q := clean[(i + 1) % clean.size()]
		signed += (q.x - p.x) * (q.y + p.y)
	if signed < 0.0:
		clean.reverse()
	return clean


## Total face count (walls + roof) for a building, without packing. Used by the
## dev panel to flag an exported layout that no longer matches the footprint.
static func face_count(b: Dictionary) -> int:
	var poly := footprint(b)
	if poly.size() < 3:
		return 0
	return poly.size() + 1


## Face list + packed atlas rects for one building.
## `height_scale` is `City3D.BUILDING_HEIGHT_SCALE`: map heights are authored,
## the visible tower is taller, and the UV sheet must match the visible wall.
## Returns {} when the footprint cannot be unwrapped.
static func build_layout(b: Dictionary, height_scale: float) -> Dictionary:
	var poly := footprint(b)
	if poly.size() < 3:
		return {}
	var h := maxf(float(b.get("height", 250.0)) * height_scale, 1.0)
	var faces: Array = []
	for i in range(poly.size()):
		var a := poly[i]
		var bb := poly[(i + 1) % poly.size()]
		var edge := bb - a
		var length := edge.length()
		if length < 1.0:
			continue
		faces.append({
			"index": faces.size(),
			"kind": "wall",
			"a": a,
			"b": bb,
			"len": length,
			"wall_h": h,
			"normal": Vector2(-edge.y, edge.x) / length,
			"pw": length,
			"ph": h,
		})
	var bbox := Rect2(poly[0], Vector2.ZERO)
	for p in poly:
		bbox = bbox.expand(p)
	faces.append({
		"index": faces.size(),
		"kind": "roof",
		"bbox": bbox,
		"pw": maxf(bbox.size.x, 1.0),
		"ph": maxf(bbox.size.y, 1.0),
	})
	# Area-based texel density, then shrink-to-fit. Absolute density is not
	# meaningful for an unwrapped sheet; uniform density per building is (so
	# window sizes stay proportional from wall to wall).
	var world_area := 0.0
	for f in faces:
		world_area += float(f["pw"]) * float(f["ph"])
	var s := sqrt((SHEET_MAX * SHEET_MAX * SHEET_FILL) / maxf(world_area, 1.0))
	s = clampf(s, MIN_SCALE, MAX_SCALE)
	var packed := {}
	for _attempt in range(4):
		packed = _pack(faces, s)
		var size: Vector2 = packed.get("size", Vector2.ZERO)
		var over := maxf(size.x / SHEET_MAX, size.y / SHEET_MAX)
		if over <= 1.0:
			break
		s /= maxf(over, 1.001)
	var atlas: Vector2 = packed.get("size", Vector2(64, 64))
	# The SVG canvas is the rounded atlas; normalize by that same size so a
	# fractional packing size can never drift the UVs by a pixel.
	var aw := maxf(roundf(atlas.x), 4.0)
	var ah := maxf(roundf(atlas.y), 4.0)
	var out_faces: Array = []
	for f in (packed.get("faces", []) as Array):
		var fd: Dictionary = f
		var r: Rect2 = fd["rect"]
		fd["uv"] = Rect2(r.position.x / aw, r.position.y / ah,
			r.size.x / aw, r.size.y / ah)
		out_faces.append(fd)
	return {
		"atlas": Vector2i(roundi(aw), roundi(ah)),
		"height": h,
		"poly": poly,
		"bbox": bbox,
		"faces": out_faces,
	}


## Shelf packing (left to right, wrap at SHEET_MAX). Deterministic; the
## renderer never re-packs, it reads the saved UV rects.
static func _pack(faces: Array, s: float) -> Dictionary:
	var x := FACE_GAP
	var y := FACE_GAP
	var row_h := 0.0
	var used_w := 0.0
	var placed: Array = []
	for f in faces:
		var fd: Dictionary = (f as Dictionary).duplicate()
		var w := maxf(roundf(float(fd["pw"]) * s), MIN_FACE_PX)
		var hh := maxf(roundf(float(fd["ph"]) * s), MIN_FACE_PX)
		if x + w + FACE_GAP > SHEET_MAX and row_h > 0.0:
			x = FACE_GAP
			y += row_h + FACE_GAP
			row_h = 0.0
		fd["rect"] = Rect2(x, y, w, hh)
		placed.append(fd)
		x += w + FACE_GAP
		row_h = maxf(row_h, hh)
		used_w = maxf(used_w, x)
	var used_h := y + row_h + FACE_GAP
	return {
		"faces": placed,
		"size": Vector2(maxf(roundf(used_w), 8.0), maxf(roundf(used_h), 8.0)),
	}


# ---------------------------------------------------------------- colors

## Color coding: one stable hue per outward direction, so the same side of
## every building reads the same color; the roof is neutral dark. Brightness is
## kept mid so black ink and white highlights both stay readable on top.
static func face_color(f: Dictionary) -> Color:
	if String(f.get("kind", "")) == "roof":
		return Color(0.34, 0.37, 0.42)
	var n: Vector2 = f.get("normal", Vector2.RIGHT)
	return Color.from_hsv(fposmod(atan2(n.y, n.x) / TAU + 0.06, 1.0), 0.52, 0.64)


static func _hex(c: Color) -> String:
	return "#" + c.to_html(false)


# ---------------------------------------------------------------- svg + metadata

## The paintable base sheet. Face fills are pure color blocks (no strokes and
## no text/guide overlays): the hue identifies the outward compass side and the
## roof is neutral grey, which is all the artist needs. The same SVG doubles as
## a clean flat runtime preview texture.
static func svg_text(b: Dictionary, layout: Dictionary, index: int) -> String:
	var atlas: Vector2i = layout["atlas"]
	var faces: Array = layout["faces"]
	var w := atlas.x
	var h := atlas.y
	var lines := PackedStringArray()
	lines.append('<?xml version="1.0" encoding="UTF-8"?>')
	lines.append('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">' % [w, h, w, h])
	lines.append('  <title>Von City building %d base texture</title>' % index)
	lines.append('  <rect width="100%" height="100%" fill="#14161b"/>')
	lines.append('  <g id="faces">')
	for f in faces:
		var fd: Dictionary = f
		var r: Rect2 = fd["rect"]
		var col := face_color(fd)
		var bleed := r.grow(BLEED)
		lines.append('    <g id="face-%d-%s">' % [int(fd["index"]), String(fd["kind"])])
		lines.append('      <rect x="%.2f" y="%.2f" width="%.2f" height="%.2f" fill="%s"/>' % [
			bleed.position.x, bleed.position.y, bleed.size.x, bleed.size.y, _hex(col)])
		lines.append('      <rect x="%.2f" y="%.2f" width="%.2f" height="%.2f" fill="%s"/>' % [
			r.position.x, r.position.y, r.size.x, r.size.y, _hex(col)])
		lines.append('    </g>')
	lines.append('  </g>')
	lines.append('</svg>')
	return "\n".join(lines) + "\n"


static func metadata(b: Dictionary, layout: Dictionary, index: int) -> Dictionary:
	var faces: Array = []
	for f in (layout["faces"] as Array):
		var fd: Dictionary = f
		var a: Vector2 = fd.get("a", Vector2.ZERO)
		var bb: Vector2 = fd.get("b", Vector2.ZERO)
		var nn: Vector2 = fd.get("normal", Vector2.ZERO)
		var rect: Rect2 = fd["rect"]
		var uv: Rect2 = fd["uv"]
		var entry := {
			"index": int(fd["index"]),
			"kind": String(fd["kind"]),
			"rect": [rect.position.x, rect.position.y, rect.size.x, rect.size.y],
			"uv": [uv.position.x, uv.position.y, uv.size.x, uv.size.y],
		}
		if String(fd["kind"]) == "wall":
			entry["a"] = [a.x, a.y]
			entry["b"] = [bb.x, bb.y]
			entry["len"] = float(fd["len"])
			entry["wall_h"] = float(fd["wall_h"])
			entry["normal"] = [nn.x, nn.y]
		else:
			var roof_bbox: Rect2 = fd["bbox"]
			entry["bbox"] = [roof_bbox.position.x, roof_bbox.position.y,
				roof_bbox.size.x, roof_bbox.size.y]
		faces.append(entry)
	var atlas: Vector2i = layout["atlas"]
	var pos: Vector2 = b.get("pos", Vector2.ZERO)
	var col: Color = b.get("color", Color(0.55, 0.56, 0.6))
	return {
		"format": "von-city-building-texture",
		"version": 1,
		"building": {
			"index": index,
			"center": [pos.x, pos.y],
			"color": "#" + col.to_html(false),
			"height_map": float(b.get("height", 250.0)),
			"height_visual": float(layout["height"]),
			"outline": "polygon" if b.has("points") else "rect",
		},
		"atlas": {"width": atlas.x, "height": atlas.y},
		"texture_order": TEXTURE_FILES,
		"faces": faces,
		"notes": "Face UVs are fixed: keep the atlas canvas and every face rect where they are. Geometry follows the live building; faces are matched by index.",
	}


# ---------------------------------------------------------------- export

## Write (or refresh) the export folder and return a report for the dev panel.
## `force` rewrites `base.svg` / `layout.json` / `README.txt`; a painted
## `albedo.*` is never touched. Without `force`, existing files are left alone
## (clicking a second time only applies what is already on disk).
static func export(b: Dictionary, index: int, height_scale: float,
		force: bool = false) -> Dictionary:
	# Re-export into the folder the building is already attached to (so a moved
	# building keeps its painted albedo); a fresh building gets the centroid key.
	var dir := String(b.get("texture", ""))
	if dir.is_empty():
		dir = dir_for(b)
	var layout := build_layout(b, height_scale)
	if layout.is_empty():
		return {"ok": false, "error": "footprint cannot be unwrapped", "dir": dir}
	var err := DirAccess.make_dir_recursive_absolute(
		ProjectSettings.globalize_path(dir))
	if err != OK:
		return {"ok": false, "error": "cannot create folder (err %d)" % err, "dir": dir}
	var wrote := PackedStringArray()
	var svg_path := dir.path_join(BASE_FILE)
	var layout_path := dir.path_join(LAYOUT_FILE)
	var readme_path := dir.path_join(README_FILE)
	# Ctrl+click overwrites the editable sheet. Keep the previous version next
	# to it so a re-export can never silently destroy hand-painted art.
	if force:
		_backup_file(svg_path)
		_backup_file(layout_path)
	if force or not FileAccess.file_exists(svg_path):
		if not _write_text(svg_path, svg_text(b, layout, index)):
			return {"ok": false, "error": "cannot write " + BASE_FILE, "dir": dir}
		wrote.append(BASE_FILE)
	if force or not FileAccess.file_exists(layout_path):
		var meta := metadata(b, layout, index)
		if not _write_text(layout_path, JSON.stringify(meta, "  ") + "\n"):
			return {"ok": false, "error": "cannot write " + LAYOUT_FILE, "dir": dir}
		wrote.append(LAYOUT_FILE)
	if force or not FileAccess.file_exists(readme_path):
		if not _write_text(readme_path, _readme_text(b, layout, index, dir)):
			return {"ok": false, "error": "cannot write " + README_FILE, "dir": dir}
		wrote.append(README_FILE)
	return {
		"ok": true,
		"dir": dir,
		"wrote": wrote,
		"atlas": layout["atlas"],
		"faces": (layout["faces"] as Array).size(),
	}


static func _write_text(path: String, text: String) -> bool:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(text)
	f.close()
	return true


## Copy an existing file to `<path>.bak` (one rolling backup per force export).
static func _backup_file(path: String) -> void:
	if not FileAccess.file_exists(path):
		return
	var src := FileAccess.open(path, FileAccess.READ)
	if src == null:
		return
	var data := src.get_buffer(src.get_length())
	src.close()
	var dst := FileAccess.open(path + ".bak", FileAccess.WRITE)
	if dst == null:
		return
	dst.store_buffer(data)
	dst.close()


static func _readme_text(b: Dictionary, layout: Dictionary, index: int,
		dir: String) -> String:
	var atlas: Vector2i = layout["atlas"]
	var pos: Vector2 = b.get("pos", Vector2.ZERO)
	var lines := PackedStringArray()
	lines.append("VON CITY - BUILDING TEXTURE #%d" % index)
	lines.append("")
	lines.append("Building centre  (%.1f, %.1f)" % [pos.x, pos.y])
	lines.append("Atlas            %d x %d px" % [atlas.x, atlas.y])
	lines.append("Faces            %d walls + roof" % ((layout["faces"] as Array).size() - 1))
	lines.append("Folder           %s" % dir)
	lines.append("")
	lines.append("WHAT THIS IS")
	lines.append("  base.svg is a UV-unwrapped elevation sheet of this building.")
	lines.append("  Every wall is one upright rectangle, color coded by compass side;")
	lines.append("  the roof is one grey top-down rectangle. The rectangles never move:")
	lines.append("  the game's UVs are baked to them (see layout.json).")
	lines.append("  Color key: wall hue = outward direction (E orange, S green, N")
	lines.append("  purple, W blue, diagonals between); roof neutral grey.")
	lines.append("  The sheet has no text or guides: the color blocks are the template.")
	lines.append("")
	lines.append("HOW TO PAINT")
	lines.append("  1. Open base.svg (Inkscape, Illustrator, Affinity, Photopea, ...).")
	lines.append("  2. Paint inside each face rectangle. Keep the blocks where they are;")
	lines.append("     the colors are only a key for which wall is which.")
	lines.append("  3. Export the WHOLE canvas as albedo.png at exactly %d x %d px" % [atlas.x, atlas.y])
	lines.append("     in this folder (albedo.jpg / .webp / .svg also work). Do not")
	lines.append("     use a trimmed 'drawing'/'selection' export, and do not resize to a")
	lines.append("     different aspect: the whole page (or an exact 2x/3x of it) is the")
	lines.append("     texture. A different aspect stretches every wall even though the")
	lines.append("     UVs are correct.")
	lines.append("  4. In the game, dev mode: hover the building and left-click again.")
	lines.append("     The panel's 'texture' line must show albedo.png (not base.svg).")
	lines.append("     Press X to clear it; Ctrl+click re-exports the base sheet.")
	lines.append("")
	lines.append("TROUBLESHOOTING")
	lines.append("  - Panel still says 'texture base.svg': the painted image was not found.")
	lines.append("    It must be named albedo.* and sit in the folder above (watch for a")
	lines.append("    double extension such as albedo.png.png, or another folder).")
	lines.append("  - Each wall shows a crop of one picture: the image is not laid out as")
	lines.append("    this atlas. Paint inside the existing face rectangles; do not replace")
	lines.append("    base.svg with a single facade/photo.")
	lines.append("  - Warped/stretched walls: the exported canvas was cropped or resized to")
	lines.append("    a different aspect ratio. The panel shows texture size vs atlas size.")
	lines.append("  - Ctrl+click keeps the previous sheet as base.svg.bak (and layout.json.bak)")
	lines.append("    before overwriting it; rename it back to recover that version.")
	lines.append("  - Roof corners stretch a little on an L-shaped outline: the roof is a")
	lines.append("    top-down bounding-box projection (documented below).")
	lines.append("")
	lines.append("RULES")
	lines.append("  - Do not resize the canvas or move/scale the face rectangles.")
	lines.append("  - Wall rectangles read left-to-right as seen from OUTSIDE; the top")
	lines.append("    edge is the wall top, the bottom edge is the ground.")
	lines.append("  - The roof rectangle is a bounding-box projection, so a custom")
	lines.append("    (non-rectangular) roof outline stretches slightly at its edges.")
	lines.append("  - Ctrl+click re-exports base.svg / layout.json. It never overwrites")
	lines.append("    albedo.*, so a painted texture is safe.")
	return "\n".join(lines) + "\n"


# ---------------------------------------------------------------- runtime

## Saved face UVs for a building folder, or {} when the folder has no (valid)
## layout file. The renderer uses these rects verbatim; it only matches the
## live face count/kind so a re-shaped building cannot paint garbled UVs.
static func load_layout(dir: String) -> Dictionary:
	if dir.is_empty():
		return {}
	var path := dir.path_join(LAYOUT_FILE)
	if not FileAccess.file_exists(path):
		return {}
	var key := path + "|" + str(FileAccess.get_modified_time(path))
	if _layout_cache.has(key):
		var cached: Dictionary = _layout_cache[key]
		return cached
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not (parsed is Dictionary):
		return {}
	var d: Dictionary = parsed
	if String(d.get("format", "")) != "von-city-building-texture":
		return {}
	if not (d.get("faces", null) is Array):
		return {}
	# A handful of entries is plenty (one per building being inspected); drop
	# the cache wholesale rather than tracking LRU order.
	if _layout_cache.size() > 64:
		_layout_cache.clear()
	_layout_cache[key] = d
	return d


## Painted image if present, else the generated base sheet. Returns null when
## nothing loadable is in the folder.
static func load_texture(dir: String) -> Texture2D:
	var path := texture_file(dir)
	if path.is_empty():
		return null
	var img := Image.new()
	var err := ERR_FILE_NOT_FOUND
	if path.get_extension().to_lower() == "svg":
		err = img.load_svg_from_string(FileAccess.get_file_as_string(path), 1.0)
	else:
		err = img.load(path)
	if err != OK or img.is_empty():
		return null
	if img.get_width() > 1 and img.get_height() > 1:
		img.generate_mipmaps()
	return ImageTexture.create_from_image(img)

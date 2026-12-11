extends SceneTree
## Headless Phase 1 surface probe (docs/specs/PHASE_1.md §11.1).
## Run: Godot_v4.7.2-stable_win64.exe --headless --path . --script res://surface_probe.gd
## Exercises pavement/island validation, save/load, mask sampling and erase
## priority. Prints PASS and exits 0, or FAIL and exits 1.

const CityScript := preload("res://city.gd")
const CityLayout := CityScript

var _holder: Node = null
var _city: Node2D = null
var _stage := 0


func _initialize() -> void:
	_holder = Node.new()
	_holder.name = "ProbeHolder"
	root.add_child(_holder)
	_city = CityScript.new()
	_city.name = "City"
	_city.set("autoload_default", false)
	_holder.add_child(_city)


func _process(_delta: float) -> bool:
	if _stage > 0:
		return true
	_stage = 1
	var ok := _run()
	print("PASS" if ok else "FAIL")
	quit(0 if ok else 1)
	return true


func _check(cond: bool, msg: String) -> bool:
	if cond:
		return true
	print("FAIL: " + msg)
	return false


func _run() -> bool:
	_city.from_dict({"version": 9,
		"roads": [{"points": [[-6000.0, 0.0], [6000.0, 0.0]],
			"width": 1500.0}],
		"floors": [{"pos": [0.0, 7000.0], "size": [1200.0, 1200.0],
			"radius": 0.0}]})
	var rect := [Vector2(-1500.0, -1000.0), Vector2(1500.0, -1000.0),
		Vector2(1500.0, 1000.0), Vector2(-1500.0, 1000.0)]
	var pav_idx: int = _city.add_pavement(rect, "asphalt")
	if not _check(pav_idx == 0, "add_pavement returned %d" % pav_idx):
		return false
	if not _check(_city.pavement_at(Vector2.ZERO) == 0,
			"pavement_at(center) != 0"):
		return false

	var tri := [Vector2(2600.0, -700.0), Vector2(3800.0, -700.0),
		Vector2(3200.0, 500.0)]
	var isl_idx: int = _city.add_island(tri, "brick", "#a34a3f",
		CityLayout.ISLAND_HEIGHT_DEFAULT, "sloped", false)
	if not _check(isl_idx == 0, "add_island returned %d" % isl_idx):
		return false
	var tc: Vector2 = (tri[0] + tri[1] + tri[2]) / 3.0
	if not _check(_city.island_at(tc) == 0, "island_at(triangle center) != 0"):
		return false

	var bowtie := [Vector2(-500.0, -500.0), Vector2(500.0, 500.0),
		Vector2(500.0, -500.0), Vector2(-500.0, 500.0)]
	if not _check(_city.add_pavement(bowtie) == -1,
			"self-crossing bow-tie was accepted"):
		return false

	var maskers: Array = _city.get_pavement_maskers()
	if not _check(CityLayout.surface_keep(Vector2.ZERO, maskers,
			CityLayout.SURFACE_MASK_FADE) == 0.0,
			"surface_keep(center) != 0"):
		return false
	if not _check(CityLayout.surface_keep(Vector2(2000.0, 0.0), maskers,
			CityLayout.SURFACE_MASK_FADE) == 1.0,
			"surface_keep(500px away) != 1"):
		return false
	var edge_keep := CityLayout.surface_keep(Vector2(1510.0, 0.0), maskers,
		CityLayout.SURFACE_MASK_FADE)
	if not _check(edge_keep > 0.0 and edge_keep < 1.0,
			"surface_keep(10px outside) = %f, expected 0..1" % edge_keep):
		return false

	if not _check(_city.save_map("user://surface_probe.json"),
			"save_map failed"):
		return false
	var city2: Node2D = CityScript.new()
	city2.name = "City2"
	city2.set("autoload_default", false)
	_holder.add_child(city2)
	if not _check(city2.load_map("user://surface_probe.json"),
			"load_map failed"):
		return false
	var pav2: Array = city2.get_pavements()
	var isl2: Array = city2.get_islands()
	if not _check(pav2.size() == 1 and isl2.size() == 1,
			"reload arrays %d/%d, expected 1/1" % [pav2.size(), isl2.size()]):
		return false
	if not _check((pav2[0]["points"] as Array).size() == rect.size(),
			"reloaded pavement point count != %d" % rect.size()):
		return false
	if not _check((isl2[0]["points"] as Array).size() == tri.size(),
			"reloaded island point count != %d" % tri.size()):
		return false

	if not _check(city2.erase_at(tc) == "island",
			"erase_at(island) did not return island"):
		return false
	if not _check(city2.erase_at(Vector2.ZERO) == "pavement",
			"erase_at(pavement) did not return pavement"):
		return false
	return true

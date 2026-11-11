extends SceneTree
## Headless load profiler: times each phase of the Detroit map build.
## Run: Godot_v4.7.2-stable_win64.exe --headless --path . --script res://profile_load.gd
## Staged across frames: nodes added in _initialize get _ready() before
## the first _process, so collision builds and deferred rebuilds are
## included like in the real game.

const CityScript := preload("res://city.gd")
const City3DScript := preload("res://city_3d.gd")
const TrafficScript := preload("res://traffic.gd")

var _stage := 0
var _t0 := 0
var _holder: Node = null
var _city: Node2D = null
var _city3d: Node3D = null
var _traffic: Node2D = null
var _parsed: Variant = null


func _now() -> int:
	return Time.get_ticks_msec()


func _initialize() -> void:
	_t0 = _now()
	_holder = Node.new()
	_holder.name = "ProfHolder"
	root.add_child(_holder)
	_city = CityScript.new()
	_city.name = "City"
	_holder.add_child(_city)
	_city3d = City3DScript.new()
	_city3d.name = "City3D"
	_holder.add_child(_city3d)
	_traffic = TrafficScript.new()
	_traffic.name = "Traffic"
	_holder.add_child(_traffic)
	var f := FileAccess.open("res://detroit_downtown.json", FileAccess.READ)
	_parsed = JSON.parse_string(f.get_as_text())
	f.close()
	print("PROF setup+json_parse: %d ms" % (_now() - _t0))


func _process(_delta: float) -> bool:
	# Advance first: a stage that errors must never repeat (a stuck
	# stage 0 once wrote a 6 GB log). Guard each stage's inputs.
	var stage := _stage
	_stage += 1
	var t := _now()
	match stage:
		0:
			print("PROF city_ready: %d ms (roads=%d buildings=%d)" % [
				_now() - _t0, _city.roads.size(), _city.buildings.size()])
			if _parsed is Dictionary:
				_city.from_dict(_parsed)
				print("PROF from_dict: %d ms (%d roads %d buildings)" % [
					_now() - t, _city.roads.size(), _city.buildings.size()])
			else:
				print("PROF from_dict: SKIPPED (res:// parse failed)")
		1:
			var polys: Array = _city.get_road_polylines(60.0)
			var npts := 0
			for pd in polys:
				npts += (pd["pts"] as PackedVector2Array).size()
			print("PROF get_road_polylines: %d ms (%d verts)" % [_now() - t, npts])
			var t2 := _now()
			var junctions: Array = _city.get_junctions_for(polys)
			print("PROF get_junctions_for: %d ms (%d junctions)" % [_now() - t2, junctions.size()])
			t2 = _now()
			var zebras: Array = _city.get_auto_crosswalks_for(polys, junctions)
			print("PROF get_auto_crosswalks_for: %d ms (%d zebras)" % [_now() - t2, zebras.size()])
		2:
			_city3d._try_build()
			print("PROF city3d_try_build: %d ms" % (_now() - t))
		3:
			_traffic._rebuild()
			print("PROF traffic_rebuild: %d ms" % (_now() - t))
			print("PROF TOTAL: %d ms" % (_now() - _t0))
			return true
	return false

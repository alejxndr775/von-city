extends SceneTree
## Headless load profiler: times each phase of a map build.
## Run: Godot_v4.7.2-stable_win64.exe --headless --path . --script res://profile_load.gd
## Staged across frames: nodes added in _initialize get _ready() before
## the first _process, so collision builds and deferred rebuilds are
## included like in the real game.
##
## The profiler disables City's own auto-load and loads exactly one map,
## so TOTAL is the real one-load path (the old version loaded the shipped
## default first and then threw it away before loading the target map,
## inflating every phase that depended on the road frame).

const CityScript := preload("res://city.gd")
const City3DScript := preload("res://city_3d.gd")
const TrafficScript := preload("res://traffic.gd")

## Optional override: `-- res://large_city.json` profiles another map.
var _map_path := "res://detroit_downtown.json"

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
	var args := OS.get_cmdline_user_args()
	if args.size() > 0:
		_map_path = String(args[0])
	_holder = Node.new()
	_holder.name = "ProfHolder"
	root.add_child(_holder)
	_city = CityScript.new()
	_city.name = "City"
	_city.set("autoload_default", false)
	_holder.add_child(_city)
	_city3d = City3DScript.new()
	_city3d.name = "City3D"
	_holder.add_child(_city3d)
	_traffic = TrafficScript.new()
	_traffic.name = "Traffic"
	_holder.add_child(_traffic)
	var f := FileAccess.open(_map_path, FileAccess.READ)
	_parsed = JSON.parse_string(f.get_as_text())
	f.close()
	print("PROF setup+json_parse: %d ms (%s)" % [_now() - _t0, _map_path])


func _process(_delta: float) -> bool:
	# Advance first: a stage that errors must never repeat (a stuck
	# stage 0 once wrote a 6 GB log). Guard each stage's inputs.
	var stage := _stage
	_stage += 1
	var t := _now()
	match stage:
		0:
			if _parsed is Dictionary:
				_city.from_dict(_parsed)
				print("PROF from_dict: %d ms (%d roads %d buildings)" % [
					_now() - t, _city.roads.size(), _city.buildings.size()])
			else:
				print("PROF from_dict: SKIPPED (res:// parse failed)")
		1:
			# City3D's _process runs its deferred/first build this frame or
			# the next; the frame cache is built by that pass and shared with
			# traffic/pedestrians. Report it rather than recomputing.
			if not bool(_city3d.get("_built")):
				if _now() - _t0 < 120000:
					_stage = 1
					return false
				print("PROF city3d: NOT BUILT (timeout)")
			else:
				print("PROF city3d: built (see PROF-IN lines), %d ms total" % [
					_now() - _t0])
			var frame: Dictionary = _city.get_road_frame()
			print("PROF road_frame: %d polylines %d junctions %d zebras %d median runs" % [
				(frame["polys"] as Array).size(),
				(frame["junctions"] as Array).size(),
				(frame["zebras"] as Array).size(),
				(frame["medians"] as Array).size()])
		2:
			_traffic._rebuild()
			print("PROF traffic_rebuild: %d ms" % (_now() - t))
			print("PROF TOTAL: %d ms" % (_now() - _t0))
			return true
	return false

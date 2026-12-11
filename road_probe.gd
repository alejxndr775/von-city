extends SceneTree

const CityLayout = preload("res://city.gd")

## Dev probe: load the map, dump junction / crosswalk statistics and
## sample per-junction items so the road-connection bugs are measurable.
## Run: Godot_v4.7.2-stable_win64.exe --headless --path . --script res://road_probe.gd

func _init() -> void:
	var city: Node = (load("res://city.gd") as GDScript).new()
	root.add_child(city)
	await process_frame
	var ready := false
	for i in range(300):
		if bool(city.call("is_map_ready")):
			ready = true
			break
		await process_frame
	print("map_ready=", ready, " roads=", (city.get("roads") as Array).size())
	var polys: Array = city.call("get_road_polylines", 60.0)
	var juncs: Array = city.call("get_junctions_for", polys)
	var cws: Array = city.call("get_auto_crosswalks_for", polys, juncs)
	print("polys=", polys.size(), " junctions=", juncs.size(), " crosswalks=", cws.size())
	# Crosswalk count per junction by proximity.
	var hist := {}
	for j in juncs:
		var jp: Vector2 = (j as Dictionary)["pos"]
		var n := 0
		for c in cws:
			if ((c as Dictionary)["pos"] as Vector2).distance_to(jp) < 4000.0 * CityLayout.MAP_SCALE:
				n += 1
		hist[n] = int(hist.get(n, 0)) + 1
	print("crosswalks near junction hist: ", hist)
	# Print a few junctions in detail.
	var shown := 0
	for ji in range(juncs.size()):
		var jd: Dictionary = juncs[ji]
		var jp: Vector2 = jd["pos"]
		if jp.length() > 12000.0 * CityLayout.MAP_SCALE:
			continue
		print("J", ji, " pos=", jp, " half=", jd["half"])
		for c in cws:
			var cd: Dictionary = c
			if (cd["pos"] as Vector2).distance_to(jp) < 4000.0 * CityLayout.MAP_SCALE:
				print("   cw pos=", cd["pos"], " ang=", cd.get("angle", 0.0),
					" w=", cd.get("width", 0.0), " len=", cd.get("length", 0.0))
		shown += 1
		if shown >= 8:
			break
	quit()

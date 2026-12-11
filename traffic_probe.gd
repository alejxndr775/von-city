extends SceneTree

## Dev probe: run traffic headless, flag one-way violations, wrong-side
## lane offsets and crash/derail events.
## Run: Godot --headless --path . --script res://traffic_probe.gd

func _init() -> void:
	var main: Node = (load("res://main.tscn") as PackedScene).instantiate()
	root.add_child(main)
	await process_frame
	var city: Node = main.get_node("City")
	var city3d: Node = main.get_node("City3D")
	for i in range(1200):
		await physics_frame
		if bool(city.call("is_map_ready")) and bool(city3d.get("_built")):
			break
	print("built city3d=", bool(city3d.get("_built")))
	var traffic: Node = main.get_node("Traffic")
	var player: Node2D = main.get_node("Player")
	player.set("input_enabled", false)
	var links: Dictionary = traffic.get("_route_links")
	print("route_links=", links.size())
	var polys: Array = city.call("get_road_polylines", 60.0)
	var oneway_bad := 0
	var wrong_side := 0
	var derails := 0
	var same_lane_oncoming := 0
	var samples := 0
	for step in range(3000):
		await physics_frame
		if step % 15 != 0:
			continue
		samples += 1
		if samples % 20 == 0:
			var st := 0
			var mv := 0
			for c in traffic.get_children():
				if not c.is_in_group("traffic_cars"):
					continue
				if float(c.get("_cur_speed")) < 80.0:
					st += 1
				else:
					mv += 1
			print("  t=", samples, " moving=", mv, " stopped=", st)
		var cars: Array = []
		for c in traffic.get_children():
			if c.is_in_group("traffic_cars"):
				cars.append(c)
		for c in cars:
			var ri: int = int(c.get("_route_idx"))
			if ri < 0 or ri >= polys.size():
				continue
			var pd: Dictionary = polys[ri]
			var oneway := bool(pd.get("oneway", false))
			var dirn: int = int(c.get("_dir"))
			var off: float = float(c.get("_lane_offset"))
			var base: float = float(c.get("_base_lane"))
			var lanes: int = int(pd.get("lanes", 2))
			if oneway and dirn != int(pd.get("oneway_dir", 1)):
				oneway_bad += 1
			if not oneway and lanes >= 2:
				if (dirn > 0 and base < -1.0) or (dirn < 0 and base > 1.0):
					wrong_side += 1
			if float(c.get("_derailed_t")) > 0.0:
				derails += 1
		# Same-lane opposite travel within collision range = real head-on.
		for i in range(cars.size()):
			for j in range(i + 1, cars.size()):
				var a: Node2D = cars[i]
				var b: Node2D = cars[j]
				var d: float = a.global_position.distance_to(b.global_position)
				if d > 450.0:
					continue
				var ha: Vector2 = Vector2.RIGHT.rotated(a.rotation)
				var hb: Vector2 = Vector2.RIGHT.rotated(b.rotation)
				if ha.dot(hb) < -0.5:
					same_lane_oncoming += 1
					if same_lane_oncoming <= 8:
						print("oncoming A route=", a.get("_route_idx"),
							" dir=", a.get("_dir"), " off=", a.get("_lane_offset"),
							" pos=", a.global_position,
							" | B route=", b.get("_route_idx"),
							" dir=", b.get("_dir"), " off=", b.get("_lane_offset"),
							" pos=", b.global_position, " d=", int(d))
	print("samples=", samples, " oneway_bad=", oneway_bad,
		" wrong_side=", wrong_side, " derails=", derails,
		" head_on_close=", same_lane_oncoming)
	# One-way cars must all point one way per route.
	var by_route := {}
	for c in traffic.get_children():
		if not c.is_in_group("traffic_cars"):
			continue
		var ri2: int = int(c.get("_route_idx"))
		if ri2 < 0 or ri2 >= polys.size():
			continue
		var ow := bool((polys[ri2] as Dictionary).get("oneway", false))
		if ow:
			var k := str(ri2) + " dir=" + str(c.get("_dir"))
			by_route[k] = int(by_route.get(k, 0)) + 1
	var mixed := 0
	for ri3 in range(polys.size()):
		var pd3: Dictionary = polys[ri3]
		if not bool(pd3.get("oneway", false)):
			continue
		var dpos := int(by_route.get(str(ri3) + " dir=1", 0))
		var dneg := int(by_route.get(str(ri3) + " dir=-1", 0))
		if dpos > 0 and dneg > 0:
			mixed += 1
			print("  MIXED one-way route ", ri3, " +", dpos, " -", dneg,
				" width=", pd3["width"])
	print("mixed_oneway_routes=", mixed)
	var stopped := 0
	var moving := 0
	var total_spd := 0.0
	for c in traffic.get_children():
		if not c.is_in_group("traffic_cars"):
			continue
		var spd := float(c.get("_cur_speed"))
		total_spd += spd
		if spd < 80.0:
			stopped += 1
		else:
			moving += 1
	var n_cars := stopped + moving
	print("cars=", n_cars, " moving=", moving, " stopped=", stopped,
		" avg_speed=", int(total_spd / float(maxi(n_cars, 1))))
	quit()

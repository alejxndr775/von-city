extends SceneTree

## Headless check for blast prop knock-down (dynamite.gd _apply_damage +
## city.gd knock_props_in_radius): a detonating stick topples every knockable
## prop inside PROP_KNOCK_RADIUS away from the epicenter, while far props and
## non-knockable props (palms / avenue lamps — no fallen art) stay standing.
## Run: Godot --headless --path . --script res://blast_knock_probe.gd

func _init() -> void:
	var CityScript = load("res://city.gd")
	var Dyn = load("res://dynamite.gd")
	assert(float(Dyn.PROP_KNOCK_RADIUS) == float(Dyn.BLAST_RADIUS),
		"knock radius matches the damage crater")

	# Main-like holder: City and the stick share a parent so the blast's
	# get_parent().get_node_or_null("City") lookup resolves like in-game.
	var main := Node2D.new()
	main.name = "ProbeMain"
	root.add_child(main)
	var city = CityScript.new()
	city.name = "City" # the blast finds it by name, like main.tscn's child
	city.autoload_default = false # set before the node enters the tree
	main.add_child(city)
	# One frame so both nodes enter the live tree and City._ready() seeds
	# prop_defs (`_initialize()` runs before the tree starts processing).
	await process_frame

	# Props: one knockable streetlight inside the crater, one outside it, and
	# two non-knockable props (palm + avenue lamp) beside the near streetlight.
	var near_idx: int = city.add_prop(Vector2(200.0, 0.0), "streetlight")
	var far_idx: int = city.add_prop(Vector2(5000.0, 0.0), "streetlight")
	var palm_idx: int = city.add_prop(Vector2(200.0, 0.0), "palmtree")
	var lamp_idx: int = city.add_prop(Vector2(-150.0, 0.0), "avenuelamp")

	var signals: Array = []
	city.prop_knocked.connect(func(idx: int, dir: Vector2) -> void:
		signals.append([idx, dir]))

	var d: Node2D = Dyn.spawn(main, Vector2.ZERO)
	d.set("_age", 999.0)
	d.call("_explode")

	var props: Array = city.get_props()
	var prop_nodes: Array = city.get("_prop_nodes")
	var near: Dictionary = props[near_idx]
	assert(bool(near.get("fallen", false)), "streetlight inside the crater is knocked")
	var fall_dir: Vector2 = near.get("fall_dir")
	assert(absf(fall_dir.x - 1.0) < 0.001 and absf(fall_dir.y) < 0.001,
		"prop falls directly away from the epicenter")
	var near_node: Node = prop_nodes[near_idx]
	assert(bool(near_node.get("knocked")), "prop node marks itself knocked")
	assert(signals.size() == 1 and int(signals[0][0]) == near_idx,
		"prop_knocked fired once for the near prop")

	assert(not bool((props[far_idx] as Dictionary).get("fallen", false)),
		"streetlight outside the radius stays standing")
	assert(not bool((props[palm_idx] as Dictionary).get("fallen", false)),
		"palm is not knockable and stays standing")
	assert(not bool((props[lamp_idx] as Dictionary).get("fallen", false)),
		"avenue lamp is not knockable and stays standing")

	# Re-running the sweep over the same crater changes nothing (already down).
	assert(city.knock_props_in_radius(Vector2(200.0, 0.0),
		float(Dyn.PROP_KNOCK_RADIUS)) == 0, "second sweep knocks nothing new")
	print("PROBE blast-knock ALL OK")
	quit(0)

extends Node2D
## Main: Game Start equivalent — spawns Player (Scratch create_clone),
## drives the crosshair and debug UI.
##
## Loading hand-off: the title screen instantiates this scene under the root
## and keeps covering the screen while City3D stages its build (see
## city_3d.gd `_build_pump`). Progress is forwarded through `build_progress`,
## and `game_ready` fires once the city, traffic and pedestrians have all
## finished their first pass so the title screen can switch without showing
## an empty sky.

signal build_progress(ratio: float, label: String)
signal game_ready

const PlayerScene := preload("res://player.tscn")
const WindAmbienceScript := preload("res://wind_ambience.gd")
const MapEditorScript := preload("res://map_editor.gd")
const MobileControlsScript := preload("res://mobile_controls.gd")
const MinimapScript := preload("res://minimap.gd")
const RouteGuideScript := preload("res://route_guide.gd")
const AimGuideScript := preload("res://aim_guide.gd")
const PlayerHudScript := preload("res://player_hud.gd")
const WeaponHudScript := preload("res://weapon_hud.gd")
const HijackScript := preload("res://hijack_minigame.gd")
const CarjackScript := preload("res://carjack_minigame.gd")
const ConsoleScript := preload("res://console.gd")
const DevInspectScript := preload("res://dev_inspect.gd")
const PauseMenuScript := preload("res://pause_menu.gd")
const DeathScreenScript := preload("res://death_screen.gd")

var player: CharacterBody2D
var ambience: AudioStreamPlayer
var editor: Node2D
var mobile: CanvasLayer
var minimap: Control
var route_guide: Node3D
var aim_guide: Node3D
var player_hud: Control
var weapon_hud: Control
var hijack: Control
var carjack: Control
var console: Control
var dev_inspect: Control
var pause_menu: Control
var death_screen: Control
var _ready_emitted := false
var _input_gate := false # true when this scene parked player input for loading
@onready var crosshair: Sprite2D = $Crosshair


func _is_touch() -> bool:
	return mobile != null and is_instance_valid(mobile) \
		and bool(mobile.get("touch_mode"))


func _ready() -> void:
	# Spawn in a Player character (Scratch: set myID/myProperties, create clone).
	player = PlayerScene.instantiate()
	player.name = "Player"
	player.position = Vector2.ZERO
	add_child(player)
	# Natural background wind bed (synthesized once, seamlessly looping).
	# Non-positional and owned by the scene, so the pause menu's stream park
	# freezes it with every other audio source.
	ambience = WindAmbienceScript.new()
	add_child(ambience)
	# Touch twin-sticks + buttons (visible only on touch devices).
	mobile = MobileControlsScript.new()
	mobile.name = "MobileControls"
	add_child(mobile)
	# Runtime map editor (roads / buildings / props). Toggle with E.
	editor = MapEditorScript.new()
	editor.name = "MapEditor"
	add_child(editor)
	editor.bind($City, player, crosshair)
	# Bottom-left minimap: static north-up city map centred on the player.
	minimap = MinimapScript.new()
	minimap.name = "Minimap"
	$HUD.add_child(minimap)
	minimap.bind($City, player)
	# Yellow waypoint guide arrow in the 3D world, a little ahead of the
	# player/car and aimed along the planned street route. Added under City3D
	# so the top-down camera sees it on the asphalt and towers occlude it.
	route_guide = RouteGuideScript.new()
	route_guide.name = "RouteGuide"
	$City3D.add_child(route_guide)
	route_guide.bind(player)
	# On-foot aim chevron: orbits the player at a fixed radius and yaws onto
	# the live aim direction (see aim_guide.gd). Added under City3D so it
	# tracks the world in 3D, but its material skips the depth test so it
	# stays on top like a UI element instead of being occluded by towers.
	aim_guide = AimGuideScript.new()
	aim_guide.name = "AimGuide"
	$City3D.add_child(aim_guide)
	aim_guide.bind(player)
	# Top-right HP bar, fed by the player's `hp_changed` signal. Added before
	# the console/dev panel so opt-in dev overlays still draw over it.
	player_hud = PlayerHudScript.new()
	player_hud.name = "PlayerHud"
	$HUD.add_child(player_hud)
	player_hud.bind(player)
	# Weapon switcher flash + hold-Q weapon wheel (icons, name, slow-motion
	# blurred radial menu). Sits above the HP bar, below the console/overlays.
	weapon_hud = WeaponHudScript.new()
	weapon_hud.name = "WeaponHud"
	$HUD.add_child(weapon_hud)
	# Parked-car hijack minigame (pop-the-lock circular dial). Same HUD layer as the
	# weapon wheel: above the HP bar, below the console/dev/pause overlays.
	hijack = HijackScript.new()
	hijack.name = "HijackMinigame"
	$HUD.add_child(hijack)
	hijack.bind(player)
	# NPC carjack struggle (spam-click to pull the driver out). Same layer.
	carjack = CarjackScript.new()
	carjack.name = "CarjackMinigame"
	$HUD.add_child(carjack)
	carjack.bind(player)
	# Runtime console (`/`): live commands such as set_time noon|night|…
	console = ConsoleScript.new()
	console.name = "Console"
	$HUD.add_child(console)
	console.bind($City3D, player, editor)
	# Bind after the console exists so a Q typed into its entry field is
	# ignored instead of opening the wheel behind it.
	weapon_hud.bind(player, editor, console)
	# Developer inspect mode (`dev_mode on` in the console): hover a walker or
	# traffic car for a live behavior readout; Ctrl+C copies it.
	dev_inspect = DevInspectScript.new()
	dev_inspect.name = "DevInspect"
	$HUD.add_child(dev_inspect)
	dev_inspect.bind($City3D, player, $Traffic, $City)
	# Remove OS cursor clutter: keep arrow + world crosshair from sprite assets.
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	# Pause overlay (Esc / window focus loss). Added last so it draws above the
	# HUD minimap and the touch controls.
	pause_menu = PauseMenuScript.new()
	pause_menu.name = "PauseMenu"
	$HUD.add_child(pause_menu)
	pause_menu.bind($City, player, editor, console, mobile)
	# The pause map owns the waypoint; mirror its yellow route onto the HUD
	# minimap and into the world-space guide arrow while playing.
	pause_menu.route_changed.connect(minimap.set_route)
	pause_menu.route_changed.connect(route_guide.set_route)
	# Death overlay: added after the pause menu so it draws above every HUD
	# layer. It binds to the player's `died` signal itself; Main only parks the
	# tools that could otherwise open on top of it.
	death_screen = DeathScreenScript.new()
	death_screen.name = "DeathScreen"
	$HUD.add_child(death_screen)
	death_screen.bind(player)
	if player.has_signal("died") \
			and not player.is_connected("died", Callable(self, "_on_player_died")):
		player.connect("died", Callable(self, "_on_player_died"))
	if player.has_signal("respawned") \
			and not player.is_connected("respawned",
				Callable(self, "_on_player_respawned")):
		player.connect("respawned", Callable(self, "_on_player_respawned"))
	_begin_loading()


# ---------------------------------------------------------------- loading

## The title screen owns the screen (and the keyboard) until the city build
## finishes. Input stays parked on the player so a key press meant for the
## loading screen cannot walk or fire.
func _begin_loading() -> void:
	# Only the title-screen boot sets this meta; dev harnesses that instantiate
	# main.tscn directly (fps_bench, tours) keep their own input state.
	if has_meta("loading_gate"):
		if player != null and is_instance_valid(player) \
				and bool(player.get("input_enabled")):
			player.set("input_enabled", false)
			_input_gate = true
		# The map editor (E/F1), console (`/`) and touch layer read `_input`
		# directly, which bypasses player.input_enabled; park them so a key
		# press meant for the loading screen cannot open them behind the title.
		for n in [editor, console, mobile, dev_inspect, weapon_hud, hijack, carjack]:
			if n != null and is_instance_valid(n):
				n.set_process_input(false)
		if pause_menu != null and is_instance_valid(pause_menu):
			pause_menu.set_enabled(false)
		if weapon_hud != null and is_instance_valid(weapon_hud):
			weapon_hud.call("set_enabled", false)
	var city3d := get_node_or_null("City3D")
	if city3d == null:
		_finish_loading()
		return
	if city3d.has_signal("build_progress"):
		city3d.connect("build_progress", _on_city_build_progress)
	if city3d.has_signal("build_finished"):
		city3d.connect("build_finished", _on_city_built)
	else:
		_on_city_built()


func _on_city_build_progress(ratio: float, label: String) -> void:
	build_progress.emit(ratio, label)


func _on_city_built() -> void:
	if _ready_emitted:
		return
	_ready_emitted = true
	# Traffic and pedestrians rebuild their route graphs on the frames after
	# the city geometry (pedestrians explicitly wait for City3D._built), so
	# hold the hand-over until their first pass lands. The deadline stops a
	# broken subsystem from trapping the player on the title screen.
	var deadline := Time.get_ticks_msec() + 5000
	build_progress.emit(0.99, "Traffic")
	while Time.get_ticks_msec() < deadline and not _sub_systems_ready():
		await get_tree().process_frame
	_finish_loading()


func _sub_systems_ready() -> bool:
	var traffic := get_node_or_null("Traffic")
	var peds := get_node_or_null("Pedestrians")
	# Both managers start at _built_for = -1 and only raise it after their
	# first route rebuild (see traffic.gd / pedestrians.gd).
	if traffic != null and int(traffic.get("_built_for")) < 0:
		return false
	if peds != null and int(peds.get("_built_for")) < 0:
		return false
	return true


func _finish_loading() -> void:
	if _input_gate:
		for n in [editor, console, mobile, dev_inspect, weapon_hud, hijack, carjack]:
			if n != null and is_instance_valid(n):
				n.set_process_input(true)
		if player != null and is_instance_valid(player):
			player.set("input_enabled", true)
		_input_gate = false
	if weapon_hud != null and is_instance_valid(weapon_hud):
		weapon_hud.call("set_enabled", true)
	if pause_menu != null and is_instance_valid(pause_menu):
		pause_menu.set_enabled(true)
	build_progress.emit(1.0, "Ready")
	game_ready.emit()


## The run ends at 0 HP: park the overlays/tools that bypass the player's
## input flag (they read `_input` directly) and let the death screen own the
## frame. Everything is rebuilt by the title-screen restart.
func _on_player_died() -> void:
	# Close the tools that would otherwise sit under (or keep focus behind)
	# the overlay. Both close paths restore the player's input flag, so it is
	# forced back off after they run.
	if console != null and is_instance_valid(console) \
			and bool(console.get("_open")) and console.has_method("close"):
		console.call("close")
	if editor != null and is_instance_valid(editor) \
			and bool(editor.get("editing")) and editor.has_method("set_editing"):
		editor.call("set_editing", false)
	for n in [editor, console, mobile, dev_inspect, weapon_hud, hijack, carjack]:
		if n != null and is_instance_valid(n):
			n.set_process_input(false)
	if weapon_hud != null and is_instance_valid(weapon_hud):
		weapon_hud.call("set_enabled", false)
	if hijack != null and is_instance_valid(hijack) \
			and player != null and is_instance_valid(player) \
			and player.has_method("cancel_hijack"):
		player.call("cancel_hijack")
	if carjack != null and is_instance_valid(carjack) \
			and player != null and is_instance_valid(player) \
			and player.has_method("cancel_carjack"):
		player.call("cancel_carjack")
	if mobile != null and is_instance_valid(mobile):
		mobile.visible = false
	if pause_menu != null and is_instance_valid(pause_menu):
		pause_menu.set_enabled(false)
	if player != null and is_instance_valid(player):
		player.set("input_enabled", false)
		player.set("is_firing", false)


## PLAY AGAIN after death: player.gd has already restored HP/input and put the
## body back on the spawn point; hand the HUD tools back too. The loading gate
## still owns the screen on the very first build, so leave them parked then.
func _on_player_respawned() -> void:
	if _input_gate:
		return
	for n in [editor, console, mobile, dev_inspect, weapon_hud, hijack, carjack]:
		if n != null and is_instance_valid(n):
			n.set_process_input(true)
	if weapon_hud != null and is_instance_valid(weapon_hud):
		weapon_hud.call("set_enabled", true)
	if mobile != null and is_instance_valid(mobile):
		mobile.visible = bool(mobile.get("touch_mode"))
	if pause_menu != null and is_instance_valid(pause_menu):
		pause_menu.set_enabled(true)


# NOTE: ground/streets/buildings are drawn by City (city.gd); no grid here
# so the city pavement stays clean.


func _process(_delta: float) -> void:
	if player and is_instance_valid(player):
		# Crosshair follows mouse in world space (Scratch `crosshair` costume).
		# Hidden while the map editor is active (it draws its own ghost) and
		# while riding a car (you cannot shoot from a car anyway).
		var editing: bool = editor != null and bool(editor.get("editing"))
		var riding: bool = player.has_method("is_in_car") \
			and bool(player.call("is_in_car"))
		var dead: bool = bool(player.get("is_dead"))
		var wheel: bool = weapon_hud != null and is_instance_valid(weapon_hud) \
			and bool(weapon_hud.call("is_wheel_open"))
		var hijacking: bool = hijack != null and is_instance_valid(hijack) \
			and bool(hijack.call("is_open"))
		var carjacking: bool = carjack != null and is_instance_valid(carjack) \
			and bool(carjack.call("is_open"))
		crosshair.visible = not editing and not riding and not dead \
			and not wheel and not hijacking and not carjacking
		if aim_guide != null and is_instance_valid(aim_guide) \
				and aim_guide.has_method("set_overlay_hidden"):
			aim_guide.call("set_overlay_hidden", editing or wheel or hijacking or carjacking)
		if _is_touch():
			# On touch there is no mouse (its emulated position follows
			# fingers). While swiping, pin the crosshair to the world
			# point under the finger; otherwise show it down-range of
			# the player's facing.
			if bool(mobile.get("aim_active")):
				crosshair.global_position = player.touch_look_world(
					mobile.get("look_pos"))
			else:
				var a := deg_to_rad(float(player.get("my_direction")))
				crosshair.global_position = player.global_position \
					+ Vector2(sin(a), -cos(a)) * 600.0
		else:
			crosshair.global_position = get_global_mouse_position()

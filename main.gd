extends Node2D
## Main: Game Start equivalent — spawns Player (Scratch create_clone),
## draws a reference grid, drives crosshair + HUD.

const PlayerScene := preload("res://player.tscn")
const MapEditorScript := preload("res://map_editor.gd")

var player: CharacterBody2D
var editor: Node2D
@onready var crosshair: Sprite2D = $Crosshair
@onready var hud: Label = $HUD/Info


func _ready() -> void:
	# Spawn in a Player character (Scratch: set myID/myProperties, create clone).
	player = PlayerScene.instantiate()
	player.name = "Player"
	player.position = Vector2.ZERO
	add_child(player)
	# Runtime map editor (roads / buildings / props). Toggle with E.
	editor = MapEditorScript.new()
	editor.name = "MapEditor"
	add_child(editor)
	editor.bind($City, player, crosshair)
	# Remove OS cursor clutter: keep arrow + world crosshair from sprite assets.
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


# NOTE: ground/streets/buildings are drawn by City (city.gd); no grid here
# so the city pavement stays clean.


func _process(_delta: float) -> void:
	if player and is_instance_valid(player):
		# Crosshair follows mouse in world space (Scratch `crosshair` costume).
		# Hidden while the map editor is active (it draws its own ghost).
		var editing: bool = editor != null and bool(editor.get("editing"))
		crosshair.visible = not editing
		crosshair.global_position = get_global_mouse_position()
		# HUD: weapon / HP / controls (uses PricedownBL imported from sprite).
		var in_car: bool = player.get("current_car") != null
		var status := "DRIVING" if in_car else "Weapon: %s   HP: %d" % [player.get("my_weapon"), int(player.get("my_hp"))]
		hud.text = "WASD move/drive  |  Mouse aim  |  LMB fire/punch  |  Shift sprint  |  1-4 weapon  |  F enter/exit car  |  E map editor\n%s   Pos: (%d, %d)" % [
			status,
			int(player.position.x), int(player.position.y)]

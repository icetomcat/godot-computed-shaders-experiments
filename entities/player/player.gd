extends CharacterBody2D
class_name Player

const SPEED = 3600.0
const RELOAD = 0.1

var reload: float = RELOAD

var level := 0:
	set(value):
		if level == value: return
		level = value
		match level:
			1: modulate = Color(2.0, 2.0, 2.0, 1.0)
			2: modulate = Color(0.1, 0.2, 15.0, 1.0)
			3: modulate = Color(15.0, 0.2, 0.1, 1.0)

func _ready():
	position.x = Constants.GAME_FIELD_WIDTH * 0.5
	position.y = Constants.GAME_FIELD_HEIGHT * 0.5
	
	var on_score_changed := func (score: float):
		if score > 20: level = 3
		elif score > 10: level = 2
		else: level = 1

	EventBus.score_changed.connect(on_score_changed)
	on_score_changed.call(State.score)

func _process(_delta: float) -> void:
	pass

func _physics_process(delta: float) -> void:
	if Input.is_action_pressed("fire_up"):
		$Camera2D.zoom += $Camera2D.zoom * 1.01 * delta

	if Input.is_action_pressed("fire_down"):
		$Camera2D.zoom -= $Camera2D.zoom * 1.01 * delta

	var direction := Input.get_vector("move_left", "move_right", "move_up", "move_down")
	if direction:
		velocity = velocity.lerp(direction * SPEED, 1.0 - exp(-10.0 * delta)) 
	else:
		velocity = velocity.lerp(Vector2.ZERO, 1.0 - exp(-10.0 * delta))

	if velocity:
		rotation = lerp_angle(rotation, velocity.angle() + PI * 0.5, 1.0 - exp(-15.0 * delta))

	move_and_slide()

	if global_position.x < 0.0:
		global_position.x = 0.0
	elif global_position.x > Constants.GAME_FIELD_WIDTH:
		global_position.x = Constants.GAME_FIELD_WIDTH

	if global_position.y < 0.0:
		global_position.y = 0.0
	elif global_position.y > Constants.GAME_FIELD_HEIGHT:
		global_position.y = Constants.GAME_FIELD_HEIGHT

func serialize() -> Dictionary:
	return {
		"transform": transform
	}

func deserialize(data: Dictionary):
	transform = data.get("transform", transform)

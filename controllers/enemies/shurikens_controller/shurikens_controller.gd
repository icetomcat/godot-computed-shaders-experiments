extends MultiMeshInstance2D

const AgentTask = AgentInstancesController.AgentTask
const AgentData = AgentInstancesController.AgentData
const AgentDescriptor = AgentInstancesController.AgentDescriptor
const ThreadContext = AgentInstancesController.ThreadContext

static var STATE_STRUCT_SIZE: int = 4 * 6;

@onready var aic: AgentInstancesController = $".."

var update_shurikens_task: AgentTask

var is_initialized := false

var agent_data: AgentData

var shuriken_shader: RID
var shurikens_buffer: RID
var shurikens_uniform: RDUniform
var velocity_buffer: RID
var velocity_uniform: RDUniform
var state_bytes: PackedByteArray
var state_buffer: RID
var state_uniform: RDUniform

func _ready() -> void:
	state_bytes = PackedByteArray();
	state_bytes.resize(multimesh.instance_count * STATE_STRUCT_SIZE)

	for i: int in mini(multimesh.instance_count, 1 << 18):
		spawn_shuriken(Transform2D(randf_range(0, TAU), Vector2(randf_range(0.0, Constants.GAME_FIELD_WIDTH), randf_range(0.0, Constants.GAME_FIELD_HEIGHT))))

	var agent_descriptor = AgentDescriptor.new()
	agent_descriptor.multi_mesh = self.multimesh
	agent_descriptor.has_velocity = true
	agent_descriptor.is_rigid_body = true
	agent_descriptor.radius = 32.0
	agent_descriptor.mass = 1.0

	# struct AgentState {
	#    int state;
	#    float health;
	#    vec2 direction;
	#    float attack_preparing_timeout;
	#    float attacking_timeout;
	# };
	agent_descriptor.additional_buffers["state_buffer"] = state_bytes
	agent_data = AgentData.new(agent_descriptor)

	await aic.submit(AgentTask.register_agent(agent_data))
	await aic.submit(AgentTask.process(initialize_shurikens))
	is_initialized = true

func spawn_shuriken(_transform: Transform2D) -> bool:
	aic.state_mutex.lock()
	if multimesh.visible_instance_count >= multimesh.instance_count:
		aic.state_mutex.unlock()
		return false
	multimesh.set_instance_transform_2d(multimesh.visible_instance_count, _transform)
	multimesh.set_instance_color(multimesh.visible_instance_count, Color(randf_range(0.25, 2.0), randf_range(0.25, 2.0), randf_range(0.25, 2.0)))
	set_instance_state(multimesh.visible_instance_count, 0)
	set_instance_health(multimesh.visible_instance_count, 3.0)
	set_instance_direction(multimesh.visible_instance_count, Vector2.from_angle(randf_range(0, TAU)))
	multimesh.visible_instance_count += 1
	aic.state_mutex.unlock()
	return true

func set_instance_state(instance: int, state: int) -> void:
	state_bytes.encode_u32(instance * STATE_STRUCT_SIZE, state)

func set_instance_health(instance: int, health: float) -> void:
	state_bytes.encode_float(instance * STATE_STRUCT_SIZE + 4, health)

func set_instance_direction(instance: int, direction: Vector2) -> void:
	state_bytes.encode_float(instance * STATE_STRUCT_SIZE + 8, direction.x)
	state_bytes.encode_float(instance * STATE_STRUCT_SIZE + 12, direction.y)

func initialize_shurikens(context: ThreadContext) -> void:
	var rd := context.rd
	shuriken_shader = rd.shader_create_from_spirv(load("res://controllers/enemies/shurikens_controller/shurikens.glsl").get_spirv())

	shurikens_buffer = rd.storage_buffer_create(agent_data.buffers.multi_mesh_buffer.size(), agent_data.buffers.multi_mesh_buffer)
	shurikens_uniform = RDUniform.new()
	shurikens_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	shurikens_uniform.add_id(shurikens_buffer)

	velocity_buffer = rd.storage_buffer_create(agent_data.buffers.velocity_buffer.size(), agent_data.buffers.velocity_buffer)
	velocity_uniform = RDUniform.new()
	velocity_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	velocity_uniform.add_id(velocity_buffer)

	state_buffer = rd.storage_buffer_create(agent_data.buffers.state_buffer.size(), agent_data.buffers.state_buffer)
	state_uniform = RDUniform.new()
	state_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	state_uniform.add_id(state_buffer)

func update_shurikens(context: ThreadContext) -> void:
	var grid_uniform := context.grid_uniform
	var player: Node2D = get_tree().get_first_node_in_group(Constants.GROUP_PLAYER)

	var rd := context.rd

	aic.state_mutex.lock()
	rd.buffer_update(shurikens_buffer, 0, agent_data.buffers.multi_mesh_buffer.size(), agent_data.buffers.multi_mesh_buffer)
	rd.buffer_update(velocity_buffer, 0, agent_data.buffers.velocity_buffer.size(), agent_data.buffers.velocity_buffer)
	aic.state_mutex.unlock()

	# push_constants
	var push_constants := PackedByteArray()
	push_constants.resize(4 * (16))
	push_constants.encode_float(0, context.delta) # float dt
	push_constants.encode_float(4, context.time) # float time
	push_constants.encode_float(8, player.global_position.x) # vec2 player_position
	push_constants.encode_float(12, player.global_position.y)
	push_constants.encode_u32(16, multimesh.visible_instance_count) # uint visible_instances
	push_constants.encode_float(20, 0.5) # float attacking_timeout
	push_constants.encode_float(24, 1.0) # float attack_prepare_timeout
	push_constants.encode_float(28, 3800.0) # float fly_speed
	push_constants.encode_u32(32, int(Constants.GAME_FIELD_WIDTH / context.grid_cell_size) + 1)
	push_constants.encode_u32(36, int(Constants.GAME_FIELD_HEIGHT / context.grid_cell_size) + 1)
	push_constants.encode_float(40, 0.0)
	push_constants.encode_float(44, 0.0)
	push_constants.encode_float(48, context.grid_cell_size)
	push_constants.encode_float(52, context.grid_cell_size)
	push_constants.encode_u32(56, context.max_agents_per_cell)
	push_constants.encode_float(60, 1600.0) # float attack_speed
	push_constants.resize(64)

	var shurikens_uniform_set := rd.uniform_set_create([shurikens_uniform], shuriken_shader, 0)
	var velocity_uniform_set := rd.uniform_set_create([velocity_uniform], shuriken_shader, 1)
	var state_uniform_set := rd.uniform_set_create([state_uniform], shuriken_shader, 2)
	var grid_uniform_set := rd.uniform_set_create([grid_uniform], shuriken_shader, 3)

	var pipeline := rd.compute_pipeline_create(shuriken_shader)
	var compute_list := rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(compute_list, pipeline)
	rd.compute_list_bind_uniform_set(compute_list, shurikens_uniform_set, 0)
	rd.compute_list_bind_uniform_set(compute_list, velocity_uniform_set, 1)
	rd.compute_list_bind_uniform_set(compute_list, state_uniform_set, 2)
	rd.compute_list_bind_uniform_set(compute_list, grid_uniform_set, 3)
	rd.compute_list_set_push_constant(compute_list, push_constants, push_constants.size())
	rd.compute_list_dispatch(compute_list, maxi(1, multimesh.visible_instance_count >> 8), 1, 1)
	rd.compute_list_end()

	rd.submit()
	rd.sync()

	aic.state_mutex.lock()
	#agent_data.buffers.state_buffer = rd.buffer_get_data(state_buffer)
	agent_data.buffers.velocity_buffer = rd.buffer_get_data(velocity_buffer)
	agent_data._is_dirty = true
	aic.state_mutex.unlock()

	rd.free_rid(pipeline)
	rd.free_rid(shurikens_uniform_set)
	rd.free_rid(velocity_uniform_set)

func _physics_process(_delta: float) -> void:
	if not is_initialized:
		return
	if not update_shurikens_task or update_shurikens_task.is_completed:
		update_shurikens_task = AgentTask.process(update_shurikens)
		aic.submit(update_shurikens_task)

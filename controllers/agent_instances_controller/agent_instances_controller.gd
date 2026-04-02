extends Node
class_name AgentInstancesController

var thread: Thread
var semaphore: Semaphore
var state_mutex: Mutex
var queue_mutex: Mutex
var running: bool = true

var _time: float = 0.0
var _delta: float = 0.0

var task_queue: Array[AgentTask] = []
var grid_task: AgentTask
var apply_velocity_task: AgentTask

class AgentDescriptor extends RefCounted:
	var multi_mesh: MultiMesh

	var has_velocity: bool = false
	var has_angular_velocity: bool = false
	var additional_buffers: Dictionary[String, PackedByteArray] = {} # [buffer_name, item_size]

	var is_rigid_body: bool = false

	var radius: float = 1.0
	var mass: float = 1.0

class AgentData extends RefCounted:
	var multi_mesh: MultiMesh
	var buffers: Dictionary[String, PackedByteArray] = {}

	var is_rigid_body: bool = false

	var radius: float = 1.0
	var mass: float = 1.0

	var _is_dirty := true

	func _init(descriptor: AgentDescriptor):
		multi_mesh = descriptor.multi_mesh
		is_rigid_body = descriptor.is_rigid_body

		radius = descriptor.radius
		mass = descriptor.mass

		buffers['multi_mesh_buffer'] = descriptor.multi_mesh.buffer.to_byte_array()

		if descriptor.has_velocity:
			buffers['velocity_buffer'] = PackedByteArray()
			buffers['velocity_buffer'].resize(descriptor.multi_mesh.instance_count * 16)

		for buffer_name: String in descriptor.additional_buffers:
			buffers[buffer_name] = descriptor.additional_buffers[buffer_name]

class ThreadContext extends RefCounted:
	var rd: RenderingDevice
	var delta: float = 0.0
	var time: float = 0.0
	var _agents_is_dirty := false
	var _velocity_is_dirty := false
	var agents: Array[AgentData] = []
	var agents_buffer: RID
	var agents_uniform: RDUniform
	var velocity_buffer: RID
	var velocity_uniform: RDUniform
	var grid_buffer: RID
	var grid_uniform: RDUniform
	var grid_shader: RID
	var grid_cell_size: float = float(Constants.CELL_SIZE)
	var push_shader: RID
	var apply_velocity_shader: RID
	var max_agents_per_cell: int = 8

class AgentTask extends RefCounted:
	signal done()

	enum TaskType {
		REGISTER_AGENT,
		INITIALIZE,
		PROCESS,
	}
	var type: TaskType
	var data: Dictionary
	var created_at: int
	var is_completed: bool = false

	func _init():
		created_at = Time.get_ticks_msec()

	static func register_agent(agent_data: AgentData) -> AgentTask:
		var task = AgentTask.new()
		task.type = TaskType.REGISTER_AGENT
		task.data = {
			"agent_data": agent_data
		}
		return task

	static func process(_process: Callable) -> AgentTask:
		var task = AgentTask.new()
		task.type = TaskType.PROCESS
		task.data = {
			"process": _process
		}
		return task

	func emit_done() -> void:
		is_completed = true
		done.emit()

func submit(task: AgentTask) -> Signal:
	queue_mutex.lock()
	if task_queue.size() < 100:
		task_queue.append(task)
	queue_mutex.unlock()
	return task.done

func _init():
	state_mutex = Mutex.new()
	queue_mutex = Mutex.new()
	semaphore = Semaphore.new()

	thread = Thread.new()
	thread.start(_thread_process)

func apply_velocity(context: ThreadContext):
	var rd := context.rd
	var apply_velocity_shader := context.apply_velocity_shader
	var agents_uniform := context.agents_uniform
	var velocity_uniform := context.velocity_uniform
	var visible_agents_count := 0

	var agent_info_bytes := PackedByteArray()
	agent_info_bytes.resize(context.agents.size() * 12) # offset + visible_count + radius

	var offset := 0
	var index := 0
	for agent in context.agents:
		agent_info_bytes.encode_u32(index * 12, offset)
		agent_info_bytes.encode_u32(index * 12 + 4, agent.multi_mesh.visible_instance_count)
		agent_info_bytes.encode_float(index * 12 + 8, agent.radius)
		visible_agents_count += agent.multi_mesh.visible_instance_count
		offset += agent.multi_mesh.instance_count
		index += 1

	if not visible_agents_count:
		return

	var agent_info_buffer := rd.storage_buffer_create(agent_info_bytes.size(), agent_info_bytes)
	var agent_info_uniform := RDUniform.new()
	agent_info_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	agent_info_uniform.add_id(agent_info_buffer)

	# push_constants
	var push_constants := PackedByteArray()
	push_constants.resize(4 * (1 + 1 + 1 + 1)) # float + float + uvec2 + vec2 + vec2 + uint + uint + uint
	push_constants.encode_float(0, context.delta)
	push_constants.encode_float(4, context.time)
	push_constants.encode_u32(8, visible_agents_count)
	push_constants.encode_u32(12, context.agents.size())
	push_constants.resize(ceili(push_constants.size() / 16.0) * 16)

	var agents_uniform_set := rd.uniform_set_create([agents_uniform], apply_velocity_shader, 0)
	var velocity_uniform_set := rd.uniform_set_create([velocity_uniform], apply_velocity_shader, 1)
	var agent_info_uniform_set := rd.uniform_set_create([agent_info_uniform], apply_velocity_shader, 2)

	var pipeline := rd.compute_pipeline_create(apply_velocity_shader)
	var compute_list := rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(compute_list, pipeline)
	rd.compute_list_bind_uniform_set(compute_list, agents_uniform_set, 0)
	rd.compute_list_bind_uniform_set(compute_list, velocity_uniform_set, 1)
	rd.compute_list_bind_uniform_set(compute_list, agent_info_uniform_set, 2)
	rd.compute_list_set_push_constant(compute_list, push_constants, push_constants.size())
	rd.compute_list_dispatch(compute_list, maxi(1, visible_agents_count >> 8), 1, 1)
	rd.compute_list_end()

	rd.submit()
	rd.sync()

	rd.free_rid(pipeline)
	rd.free_rid(agents_uniform_set)
	rd.free_rid(agent_info_uniform_set)
	rd.free_rid(velocity_uniform_set)
	rd.free_rid(agent_info_buffer)

	context._agents_is_dirty = true

func update_grid(context: ThreadContext):
	var rd := context.rd
	var grid_shader := context.grid_shader
	var push_shader := context.push_shader
	var agents_uniform := context.agents_uniform
	var velocity_uniform := context.velocity_uniform
	var grid_uniform := context.grid_uniform
	var visible_agents_count := 0

	var agent_info_bytes := PackedByteArray()
	agent_info_bytes.resize(context.agents.size() * 12) # offset + visible_count + radius

	var offset := 0
	var index := 0
	for agent in context.agents:
		agent_info_bytes.encode_u32(index * 12, offset)
		agent_info_bytes.encode_u32(index * 12 + 4, agent.multi_mesh.visible_instance_count)
		agent_info_bytes.encode_float(index * 12 + 8, agent.radius)
		visible_agents_count += agent.multi_mesh.visible_instance_count
		offset += agent.multi_mesh.instance_count
		index += 1

	if not visible_agents_count:
		return

	var agent_info_buffer := rd.storage_buffer_create(agent_info_bytes.size(), agent_info_bytes)
	var agent_info_uniform := RDUniform.new()
	agent_info_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	agent_info_uniform.add_id(agent_info_buffer)

	# push_constants
	var push_constants := PackedByteArray()
	push_constants.resize(4 * (2 + 1 + 2 + 2 + 2 + 1 + 1 + 1)) # float + float + uvec2 + vec2 + vec2 + uint + uint + uint
	push_constants.encode_float(0, context.delta)
	push_constants.encode_float(4, context.time)
	push_constants.encode_u32(8, int(Constants.GAME_FIELD_WIDTH / context.grid_cell_size) + 1)
	push_constants.encode_u32(12, int(Constants.GAME_FIELD_HEIGHT / context.grid_cell_size) + 1)
	push_constants.encode_float(16, 0.0)
	push_constants.encode_float(20, 0.0)
	push_constants.encode_float(24, context.grid_cell_size)
	push_constants.encode_float(28, context.grid_cell_size)
	push_constants.encode_u32(32, context.max_agents_per_cell)
	push_constants.encode_u32(36, visible_agents_count)
	push_constants.encode_u32(40, context.agents.size())
	push_constants.resize(ceili(push_constants.size() / 16.0) * 16)

	var agents_uniform_set := rd.uniform_set_create([agents_uniform], grid_shader, 0)
	var agent_info_uniform_set := rd.uniform_set_create([agent_info_uniform], grid_shader, 1)

	rd.buffer_clear(context.grid_buffer, 0, int(Constants.GAME_FIELD_WIDTH / context.grid_cell_size * Constants.GAME_FIELD_HEIGHT / context.grid_cell_size) * 2 * 4 * (1 + context.max_agents_per_cell))
	var grid_uniform_set := rd.uniform_set_create([grid_uniform], grid_shader, 2)

	var pipeline := rd.compute_pipeline_create(grid_shader)
	var compute_list := rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(compute_list, pipeline)
	rd.compute_list_bind_uniform_set(compute_list, agents_uniform_set, 0)
	rd.compute_list_bind_uniform_set(compute_list, agent_info_uniform_set, 1)
	rd.compute_list_bind_uniform_set(compute_list, grid_uniform_set, 2)
	rd.compute_list_set_push_constant(compute_list, push_constants, push_constants.size())
	rd.compute_list_dispatch(compute_list, maxi(1, visible_agents_count >> 8), 1, 1)
	rd.compute_list_end()

	rd.submit()
	rd.sync()

	rd.free_rid(pipeline)
	rd.free_rid(agents_uniform_set)
	rd.free_rid(agent_info_uniform_set)
	rd.free_rid(grid_uniform_set)

	agents_uniform_set = rd.uniform_set_create([agents_uniform], push_shader, 0)
	var velocity_uniform_set := rd.uniform_set_create([velocity_uniform], push_shader, 1)
	agent_info_uniform_set = rd.uniform_set_create([agent_info_uniform], push_shader, 2)
	grid_uniform_set = rd.uniform_set_create([grid_uniform], push_shader, 3)

	pipeline = rd.compute_pipeline_create(push_shader)
	compute_list = rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(compute_list, pipeline)
	rd.compute_list_bind_uniform_set(compute_list, agents_uniform_set, 0)
	rd.compute_list_bind_uniform_set(compute_list, velocity_uniform_set, 1)
	rd.compute_list_bind_uniform_set(compute_list, agent_info_uniform_set, 2)
	rd.compute_list_bind_uniform_set(compute_list, grid_uniform_set, 3)
	rd.compute_list_set_push_constant(compute_list, push_constants, push_constants.size())
	rd.compute_list_dispatch(compute_list, maxi(1, visible_agents_count >> 8), 1, 1)
	rd.compute_list_end()

	rd.submit()
	rd.sync()
	
	rd.free_rid(pipeline)
	rd.free_rid(agents_uniform_set)
	rd.free_rid(agent_info_uniform_set)
	rd.free_rid(grid_uniform_set)
	rd.free_rid(velocity_uniform_set)
	rd.free_rid(agent_info_buffer)

	context._velocity_is_dirty = true

func _thread_process():
	var context: ThreadContext = ThreadContext.new()

	var rd := RenderingServer.create_local_rendering_device()
	var time := 0.0
	var delta := 0.0

	context.rd = rd
	context.delta = 0.0
	context.time = 0.0
	context.agents = []

	var agents_bytes: PackedByteArray = PackedByteArray()
	var velocity_bytes: PackedByteArray = PackedByteArray()

	var grid_bytes: PackedByteArray = PackedByteArray()
	grid_bytes.resize(int(Constants.GAME_FIELD_WIDTH / context.grid_cell_size * Constants.GAME_FIELD_HEIGHT / context.grid_cell_size) * 2 * 4 * (1 + context.max_agents_per_cell))
	
	context.grid_buffer = rd.storage_buffer_create(grid_bytes.size(), grid_bytes)
	context.grid_uniform = RDUniform.new()
	context.grid_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	context.grid_uniform.add_id(context.grid_buffer)

	context.grid_shader = rd.shader_create_from_spirv(load("res://controllers/agent_instances_controller/uniform_grid.glsl").get_spirv())
	context.push_shader = rd.shader_create_from_spirv(load("res://controllers/agent_instances_controller/push.glsl").get_spirv())
	context.apply_velocity_shader = rd.shader_create_from_spirv(load("res://controllers/agent_instances_controller/apply_velocity.glsl").get_spirv())

	while running:
		semaphore.wait()

		var task: AgentTask

		queue_mutex.lock()
		if task_queue.size() > 0:
			task = task_queue.pop_back()
		queue_mutex.unlock()

		if not task:
			continue

		state_mutex.lock()
		time = _time
		delta = minf(0.016, _delta + (Time.get_ticks_msec() - task.created_at) / 1000.0)

		context.time = time
		context.delta = delta
		state_mutex.unlock()

		match task.type:
			AgentTask.TaskType.REGISTER_AGENT:
				state_mutex.lock()
				var agent: AgentData = task.data.agent_data
				context.agents.append(agent)
				agents_bytes.append_array(agent.buffers.multi_mesh_buffer)
				velocity_bytes.append_array(agent.buffers.velocity_buffer)

				queue_mutex.lock()
				if context.agents_buffer:
					rd.free_rid(context.agents_buffer)
				context.agents_buffer = rd.storage_buffer_create(agents_bytes.size(), agents_bytes)
				context.agents_uniform = RDUniform.new()
				context.agents_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
				context.agents_uniform.add_id(context.agents_buffer)

				if context.velocity_buffer:
					rd.free_rid(context.velocity_buffer)
				context.velocity_buffer = rd.storage_buffer_create(velocity_bytes.size(), velocity_bytes)
				context.velocity_uniform = RDUniform.new()
				context.velocity_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
				context.velocity_uniform.add_id(context.velocity_buffer)
				agent._is_dirty = false
				queue_mutex.unlock()
				state_mutex.unlock()
			AgentTask.TaskType.INITIALIZE:
				task.data.callback.call(context)
			AgentTask.TaskType.PROCESS:
				task.data.process.call(context)

		# Sync agents buffers
		state_mutex.lock()

		var offset := 0
		for agent: AgentData in context.agents:
			if agent._is_dirty:
				rd.buffer_update(context.agents_buffer, offset * 64, agent.buffers.multi_mesh_buffer.size(), agent.buffers.multi_mesh_buffer)
				rd.buffer_update(context.velocity_buffer, offset * 16, agent.buffers.velocity_buffer.size(), agent.buffers.velocity_buffer)
				agent._is_dirty = false
			offset += agent.multi_mesh.instance_count

		offset = 0
		if context._agents_is_dirty:
			agents_bytes = rd.buffer_get_data(context.agents_buffer)
		if context._velocity_is_dirty:
			velocity_bytes = rd.buffer_get_data(context.velocity_buffer)
		for agent: AgentData in context.agents:
			if context._agents_is_dirty:
				agent.buffers.multi_mesh_buffer = agents_bytes.slice(offset * 64, offset * 64 + agent.buffers.multi_mesh_buffer.size())
				agent.multi_mesh.buffer = agent.buffers.multi_mesh_buffer.to_float32_array()
			if context._velocity_is_dirty:
				agent.buffers.velocity_buffer = velocity_bytes.slice(offset * 16, offset * 16 + agent.buffers.velocity_buffer.size())
			offset += agent.multi_mesh.instance_count

		context._agents_is_dirty = false
		context._velocity_is_dirty = false

		state_mutex.unlock()

		task.emit_done.call()

		queue_mutex.lock()
		if task_queue.size() > 0:
			semaphore.post()
		queue_mutex.unlock()

func _physics_process(delta):
	state_mutex.lock()
	_time += delta
	_delta = delta
	state_mutex.unlock()

	if not grid_task or grid_task.is_completed:
		grid_task = AgentTask.process(update_grid)
		submit(grid_task)

	if not apply_velocity_task or apply_velocity_task.is_completed:
		apply_velocity_task = AgentTask.process(apply_velocity)
		submit(apply_velocity_task)

	semaphore.post()

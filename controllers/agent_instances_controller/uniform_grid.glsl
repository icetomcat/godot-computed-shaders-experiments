#[compute]
#version 460
layout(local_size_x = 256, local_size_y = 1, local_size_z = 1) in;

layout(push_constant, std430) uniform Params {
	float delta;
	float time;
	uvec2 grid_resolution;
	vec2 grid_min;
	vec2 cell_size;
	uint max_agents_per_cell;
	uint visible_instances;
	uint multi_instances_count;
};

struct Agent {
	vec2 x;
	vec2 t1;
	vec2 y;
	vec2 t2;
	vec4 color;
	vec4 data;
};

layout(set = 0, binding = 0, std430) readonly buffer AgentBuffer {
	Agent agents[];
};

struct AgentInfo {
	uint offset;
	uint visible_count;
	uint radius;
};

layout(set = 1, binding = 0, std430) readonly buffer AgentInfoBuffer {
	AgentInfo agent_info[];
};

layout(set = 2, binding = 0, std430) restrict buffer GridBuffer {
	uint grid_data[];
};

uint CELL_STRIDE = 1 + max_agents_per_cell;

// Morton helpers
uint part1by1(uint n) {
	n &= 0x0000ffffu;
	n = (n | (n << 8)) & 0x00FF00FFu;
	n = (n | (n << 4)) & 0x0F0F0F0Fu;
	n = (n | (n << 2)) & 0x33333333u;
	n = (n | (n << 1)) & 0x55555555u;
	return n;
}

uint morton2D(uvec2 coord) {
	return (part1by1(coord.y) << 1) | part1by1(coord.x);
}

void main() {
	if (gl_GlobalInvocationID.x >= visible_instances) return;

	uint global_id = gl_GlobalInvocationID.x;
	uint agent_id = 0;

	for (uint i = 0; i < multi_instances_count; i++) {
		AgentInfo info = agent_info[i];
		if (global_id < info.visible_count) {
			agent_id = info.offset + global_id;
			break;
		}
		global_id -= info.visible_count;
	}

	Agent agent = agents[agent_id];
	vec2 pos = vec2(agent.t1.y, agent.t2.y);

	uvec2 cell_coord = uvec2((pos - grid_min) / cell_size);
	if (any(greaterThanEqual(cell_coord, grid_resolution))) return;

	uint cell_index = morton2D(cell_coord);
	uint base = cell_index * CELL_STRIDE;

	uint offset = atomicAdd(grid_data[base], 1); // grid_data[base] == count

	if (offset >= max_agents_per_cell) {
		// overflow — агент не помещается в ячейку
		return;
	}

	grid_data[base + 1 + offset] = agent_id; // смещаемся на 1, чтобы записать агент
}

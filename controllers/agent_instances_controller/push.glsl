#[compute]
#version 460
layout(local_size_x = 256, local_size_y = 1, local_size_z = 1) in;

layout(push_constant, std430) uniform Params {
	float dt;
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

layout(set = 0, binding = 0, std430) buffer AgentBuffer {
	Agent agents[];
};

struct AgentVelocity {
	vec2 velocity;
	float angular_velocity;
};

layout(set = 1, binding = 0, std430) buffer AgentVelocityBuffer {
	AgentVelocity agent_velocity[];
};

struct AgentInfo {
	uint offset;
	uint visible_count;
	float radius;
};

layout(set = 2, binding = 0, std430) readonly buffer AgentInfoBuffer {
	AgentInfo agent_info[];
};

layout(set = 3, binding = 0, std430) readonly buffer GridBuffer {
	uint grid_data[];
};

uint CELL_STRIDE = 1 + max_agents_per_cell;

const float boundary_strength = 0.5;
const float separation_strength = 500.0;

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
	
	// Find agent_id and multimesh id
	uint agent_id = 0;
	uint instance_id = 0;
	for (uint i = 0; i < multi_instances_count; i++) {
		AgentInfo info = agent_info[i];
		if (global_id < info.visible_count) {
			agent_id = info.offset + global_id;
			instance_id = i;
			break;
		}
		global_id -= info.visible_count;
	}

	Agent agent = agents[agent_id];
	vec2 pos = vec2(agent.t1.y, agent.t2.y);
	float radius = agent_info[instance_id].radius;
	vec2 velocity = agent_velocity[agent_id].velocity;

	uvec2 cell_coord = uvec2((pos - grid_min) / cell_size);
	for (int dy = -1; dy <= 1; dy++) {
		for (int dx = -1; dx <= 1; dx++) {
			ivec2 neighbor = ivec2(cell_coord) + ivec2(dx, dy);
			if (any(lessThan(neighbor, ivec2(0))) || any(greaterThanEqual(uvec2(neighbor), grid_resolution)))
				continue;

			uint neighbor_index = morton2D(uvec2(neighbor));
			uint base = neighbor_index * (1 + max_agents_per_cell);
			uint count = grid_data[base];

			for (uint i = 0; i < count; i++) {
				uint other_id = grid_data[base + 1 + i];
				if (other_id == agent_id) continue;

				Agent other = agents[other_id];
				vec2 other_pos = vec2(other.t1.y, other.t2.y);
				vec2 delta = pos - other_pos;
				float dist = length(delta);
				if (dist < radius && dist > 0.01) {
					vec2 dir = normalize(delta);
					float push = (radius - dist) / radius;
					velocity += dir * push * separation_strength;
				}
			}
		}
	}

	// World borders
	vec2 grid_max = grid_min + vec2(grid_resolution) * cell_size;
	vec2 padding = vec2(radius * 0.5); // offset

	if (pos.x < grid_min.x + padding.x)
		velocity.x += (grid_min.x + padding.x - pos.x) * boundary_strength;
	else if (pos.x > grid_max.x - padding.x)
		velocity.x += (grid_max.x - padding.x - pos.x) * boundary_strength;

	if (pos.y < grid_min.y + padding.y)
		velocity.y += (grid_min.y + padding.y - pos.y) * boundary_strength;
	else if (pos.y > grid_max.y - padding.y)
		velocity.y += (grid_max.y - padding.y - pos.y) * boundary_strength;

	// Save velocity
	agent_velocity[agent_id].velocity = velocity;
}

#[compute]
#version 460
layout(local_size_x = 256, local_size_y = 1, local_size_z = 1) in;

#define TAU 6.283185
#define PI 3.14159

const int STATE_FLING = 0;
const int STATE_PREPARE = 1;
const int STATE_ATTACK = 2;

const float epsilon = 1e-5;

layout(push_constant, std430) uniform Params {
	float dt;
	float time;
	vec2 player_position;
	uint visible_instances;
	float attacking_timeout;
	float attack_prepare_timeout;
	float fly_speed;
	uvec2 grid_resolution;
	vec2 grid_min;
	vec2 cell_size;
	uint max_agents_per_cell;
	float attack_speed;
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
	AgentVelocity agent_velocities[];
};

struct AgentState {
	int state;
	float health;
	vec2 direction;
	float attack_preparing_timeout;
	float attacking_timeout;
};

layout(set = 2, binding = 0, std430) buffer AgentStateBuffer {
	AgentState agent_states[];
};

layout(set = 3, binding = 0, std430) readonly buffer GridBuffer {
	uint grid_data[];
};

vec2 rotate_toward(vec2 current, vec2 target, float max_angle) {
	float angle_between = acos(clamp(dot(normalize(current), normalize(target)), -1.0, 1.0));
	if (angle_between < 1e-5) return normalize(target) * length(current);

	float angle = min(angle_between, max_angle);
	float sign = sign(current.x * target.y - current.y * target.x); // 2D cross product

	float c = cos(angle);
	float s = sin(angle) * sign;

	mat2 rot = mat2(c, -s, s, c);
	return normalize(rot * current) * length(current);
}

vec2 move_toward(vec2 current, vec2 target, float speed) {
	return current + (target - current) * min(1.0, speed);
}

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
	if (gl_GlobalInvocationID.x > visible_instances) return;

	uint agent_id = gl_GlobalInvocationID.x;

	Agent agent = agents[agent_id];
	AgentVelocity agent_velocity = agent_velocities[agent_id];
	AgentState agent_state = agent_states[agent_id];


	vec2 pos = vec2(agent.t1.y, agent.t2.y);
	vec2 direction = agent_state.direction;
	vec2 velocity = agent_velocities[agent_id].velocity;
	float angular_velocity = agent_velocities[agent_id].angular_velocity;

	uint count = 0;

	for (uint i = 1; i <= 3; i++) {
		uvec2 cell_coord = uvec2((pos + direction * cell_size * i - grid_min) / cell_size);
		uint cell_index = morton2D(cell_coord);
		uint base = cell_index * CELL_STRIDE;
		count += grid_data[base];
	}

	if (agent_state.state == STATE_ATTACK) {
		agent_states[agent_id].attacking_timeout -= dt;

		velocity = move_toward(velocity, direction * fly_speed * 2.0 * clamp(1.0 - count / 6.0, 0.0, 1.0), 10.0 * dt);
		angular_velocity = TAU + 10.0 * TAU * clamp(agent_states[agent_id].attacking_timeout / attacking_timeout, 0.0, 1.0);
		velocity = clamp(velocity, -fly_speed, fly_speed);

		if (agent_states[agent_id].attacking_timeout < 0.0) {
			agent_states[agent_id].state = STATE_FLING;
		}
	} else if (agent_state.state == STATE_PREPARE) {
		agent_states[agent_id].attack_preparing_timeout -= dt;
		angular_velocity = TAU + 5.0 * TAU * clamp(1.0 - agent_states[agent_id].attack_preparing_timeout / attack_prepare_timeout, 0.0, 1.0);
		velocity = move_toward(velocity, direction * fly_speed * 0.025, 25 * dt);
		velocity = clamp(velocity, -fly_speed, fly_speed);

		if (agent_states[agent_id].attack_preparing_timeout < 0.0) {
			agent_states[agent_id].state = STATE_ATTACK;
			agent_states[agent_id].attacking_timeout = attacking_timeout;
		}
	} else if (agent_state.state == STATE_FLING) {
		vec2 to_player = normalize(pos - player_position);

		// Убедись, что direction нормализован и ненулевой
		if (length(direction) < 1e-3) {
			direction = to_player; // если неинициализирован — смотри на игрока
		} else {
			direction = rotate_toward(direction, to_player, 3.14 * dt);
		}

		if (length(player_position - pos) < 500 ) {
			agent_states[agent_id].state = STATE_PREPARE;
			agent_states[agent_id].attack_preparing_timeout = attack_prepare_timeout;
		}

		velocity = move_toward(velocity, direction * fly_speed * clamp(1.0 - count / 6.0, 0.0, 1.0), 10.0 * dt);
		angular_velocity = TAU;
		velocity = clamp(velocity, -fly_speed, fly_speed);
	}

	// Save the result
	agent_states[agent_id].direction = direction;

	agent_velocities[agent_id].velocity = velocity;
	agent_velocities[agent_id].angular_velocity = angular_velocity;
}

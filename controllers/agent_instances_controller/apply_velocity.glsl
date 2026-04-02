#[compute]
#version 460
layout(local_size_x = 256, local_size_y = 1, local_size_z = 1) in;

layout(push_constant, std430) uniform Params {
	float dt;
	float time;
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

	vec2 pos = vec2(agents[agent_id].t1.y, agents[agent_id].t2.y);

	// Update position
	pos += agent_velocity[agent_id].velocity * dt;

	// Save position
	agents[agent_id].t1.y = pos.x;
	agents[agent_id].t2.y = pos.y;

	// Get the current orientation (rotation matrix)
	vec2 x = agents[agent_id].x; // [cos, sin]
	vec2 y = agents[agent_id].y; // [-sin, cos]
	
	// Angular velocity
	float angle = agent_velocity[agent_id].angular_velocity * dt;
 
	// Construct the rotation matrix for angle
	float c = cos(angle);
	float s = sin(angle);

	mat2 rot = mat2(x.x, x.y, y.x, y.y) * mat2(c, s, -s, c);
	
	// // Save the result
	agents[agent_id].x = vec2(rot[0][0], rot[0][1]);
	agents[agent_id].y = vec2(rot[1][0], rot[1][1]);
}

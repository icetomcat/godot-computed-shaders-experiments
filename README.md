# Computed Shaders Experiment

A Godot 4.6 experiment demonstrating 128,000 enemies with physical interactions using compute shaders.

![Screenshot](.screenshots/Screenshot_20260402_215658.png)

[Watch Demo Video](.screenshots/2026-04-02%2021-58-54.mp4)

## Overview

This project explores high-performance GPU-based simulation in Godot by leveraging compute shaders to manage massive numbers of interacting agents. The core idea is to store all enemy positions, velocities, and states in separate GPU buffers and manipulate them directly in shaders—bypassing traditional CPU-based game logic bottlenecks.

## Key Features

- **128,000+ Simultaneous Enemies**: All agents physically interact with each other in real-time
- **GPU-Driven Simulation**: Positions, velocities, and states stored in separate storage buffers
- **Spatial Grid Partitioning**: Uniform grid with Morton encoding for efficient neighbor lookups
- **Multi-Agent Support**: Extensible architecture supporting different enemy types with custom logic
- **Shuriken Enemies**: Demo enemy type with three behavioral states (fling, prepare, attack)
- **Threaded Compute Pipeline**: Dedicated thread for compute shader dispatch and buffer synchronization

## Architecture

### Compute Shader Pipeline

The simulation runs on a separate thread using Godot's `RenderingDevice` API:

1. **Uniform Grid Shader** (`uniform_grid.glsl`): Builds a spatial hash grid every frame, storing enemy indices in Morton-ordered cells
2. **Push Shader** (`push.glsl`): Calculates collision responses between neighboring agents using the grid for O(1) neighbor lookups
3. **Apply Velocity Shader** (`apply_velocity.glsl`): Integrates velocities and updates agent positions/orientations
4. **Shuriken Shader** (`shurikens.glsl`): Handles enemy-specific AI logic (separate for extensibility)

### Data Layout

```glsl
struct Agent {
    vec2 x;          // orientation X
    vec2 t1;         // position X component
    vec2 y;          // orientation Y  
    vec2 t2;         // position Y component
    vec4 color;
    vec4 data;
};

struct AgentVelocity {
    vec2 velocity;
    float angular_velocity;
};

struct AgentState {
    int state;
    float health;
    vec2 direction;
    float attack_preparing_timeout;
    float attacking_timeout;
};
```

### Spatial Grid

The game field is divided into cells (32 units). Each cell stores:
- Agent count (atomic counter)
- Agent indices (up to 8 per cell)

Morton encoding (Z-order curve) provides cache-friendly spatial indexing.

## Controls

| Input | Action |
|-------|--------|
| W/A/S/D | Move player |
| I/J/K/L | Camera zoom |
| Gamepad | Full controller support |

## Project Structure

```
computed-shaders-experiment/
├── autoload/                    # Global singletons
│   ├── constants/               # Game constants (field size, cell size)
│   ├── event_bus/               # Event system
│   └── state/                   # Global state (score, UID generator)
├── controllers/
│   ├── agent_instances_controller/   # Core compute shader pipeline
│   │   ├── agent_instances_controller.gd
│   │   ├── uniform_grid.glsl         # Grid building shader
│   │   ├── push.glsl                 # Collision resolution shader
│   │   └── apply_velocity.glsl       # Integration shader
│   └── enemies/
│       └── shurikens_controller/     # Shuriken enemy implementation
│           ├── shurikens_controller.gd
│           └── shurikens.glsl        # Shuriken AI shader
├── entities/
│   └── player/                       # Player character
└── .screenshots/                     # Media assets
```

## Technical Details

### Performance Optimizations

- **Storage Buffers**: All agent data lives in GPU memory, avoiding CPU-GPU transfers
- **Work Group Size**: 256 threads per work group (matches GPU warp size)
- **Atomic Operations**: Lock-free grid cell population using `atomicAdd`
- **Double Buffering**: Separate velocity/state buffers prevent read-write hazards
- **Thread Pool**: Dedicated simulation thread with semaphore-based synchronization

### Physics Parameters

- Separation strength: 500.0
- Boundary strength: 0.5
- Agent radius: 32.0 units
- Physics tick rate: 120 Hz

### Shuriken AI States

1. **FLING**: Idle state—agents drift toward player while maintaining formation
2. **PREPARE**: Attack windup—agents spin up and align toward player
3. **ATTACK**: Charge phase—agents accelerate at 2× speed with increased rotation

## Requirements

- Godot 4.6+
- Vulkan-compatible GPU with compute shader support
- OpenGL Compatibility rendering backend (configured in project.godot)

## Building & Running

1. Clone the repository
2. Open in Godot 4.6+
3. Run the main scene (`main.tscn`)

## License

This is an experimental project. Feel free to use the code and techniques in your own projects.

## Acknowledgments

Inspired by GPU particle systems and Boids flocking simulations. The spatial grid approach follows standard GPGPU patterns for neighbor-based computations.

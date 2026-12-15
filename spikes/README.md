# Plugin System Spikes

This folder contains proof-of-concept implementations for different plugin/extension system architectures for Labelle GUI.

## Spikes Overview

### 01-compile-time-modules

**Status:** Working

A compile-time module system where plugins are registered at build time.

```bash
cd 01-compile-time-modules && zig build run
```

**Pros:**
- Type-safe at compile time
- No runtime overhead
- Simple to implement
- Full access to Zig's type system

**Cons:**
- Requires recompilation to add/remove modules
- All modules must be known at build time
- Not suitable for user-created plugins

**Best for:** Core application features, built-in tools

### 02-dynamic-loading

**Status:** Working

Dynamic library loading using Zig's `std.DynLib` for runtime plugin loading.

```bash
cd 02-dynamic-loading && zig build run
```

**Pros:**
- Plugins can be added/removed without recompiling host
- Users can create and distribute plugins
- Hot-reloading possible

**Cons:**
- ABI stability concerns between versions
- Platform-specific (.so, .dll, .dylib)
- More complex error handling
- Potential security concerns with arbitrary code

**Best for:** Power user plugins, third-party extensions

### 04-imgui-modules

**Status:** Working

Compile-time modules with actual ImGui panels. Demonstrates how modules register panels and menu items.

```bash
cd 04-imgui-modules && zig build run
```

**Features:**
- Hierarchy panel with tree view
- Inspector panel with property editors
- Console panel with command input
- Asset Browser panel with file list
- View menu to toggle panels on/off

**Best for:** Seeing compile-time modules with real UI

### 05-dynamic-imgui

**Status:** Working

Dynamic library plugins with ImGui integration. Plugins provide data, host renders UI.

```bash
cd 05-dynamic-imgui && zig build run
```

**Features:**
- Counter plugin with buttons and slider
- Color Picker plugin with color editor and presets
- Plugin Manager panel to toggle plugins
- Plugins loaded from .dylib/.so/.dll files

**Best for:** Seeing dynamic plugins with real UI

## Recommendations

### Hybrid Approach

For Labelle GUI, a hybrid approach is recommended:

1. **Core Features:** Use compile-time modules (spike 01) for built-in panels like Scene Hierarchy, Properties, Asset Browser, etc.

2. **Advanced Plugins:** Support dynamic loading (spike 02) for power users who want to create compiled plugins with full access.

### Implementation Priority

1. Start with compile-time modules for core features
2. Consider dynamic loading for advanced use cases later

## Running All Spikes

```bash
# From spikes/ directory
for spike in 01-* 02-* 04-* 05-*; do
    echo "=== Running $spike ==="
    (cd "$spike" && zig build run)
    echo
done
```

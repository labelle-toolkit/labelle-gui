//! Project Settings panel — edits the current `ProjectConfig` and writes
//! `project.labelle` back to disk.
//!
//! The panel keeps its own sentinel-terminated string buffers because
//! `zgui.inputText` writes into the buffer in-place; we can't hand it
//! the arena-allocated `[]const u8` slices stored on `Project.config`.
//! Buffers re-sync from the live config whenever the active project
//! pointer changes. Save dupes the buffers back into `Project.arena`
//! (old strings stay in the arena until project close — acceptable
//! since the arena is short-lived).

const std = @import("std");
const zgui = @import("zgui");

const App = @import("../app.zig").App;
const module = @import("../module.zig");
const project = @import("../project.zig");
const buf = @import("../buf.zig");

const name_cap = 128;
const description_cap = 256;
const title_cap = 128;
const scene_cap = 64;
const version_cap = 32;
const repo_cap = 256;

pub const ProjectSettings = struct {
    name: [name_cap:0]u8 = @splat(0),
    description: [description_cap:0]u8 = @splat(0),
    title: [title_cap:0]u8 = @splat(0),
    initial_scene: [scene_cap:0]u8 = @splat(0),
    core_version: [version_cap:0]u8 = @splat(0),
    engine_version: [version_cap:0]u8 = @splat(0),
    gfx_version: [version_cap:0]u8 = @splat(0),
    assembler_version: [version_cap:0]u8 = @splat(0),

    width: i32 = 800,
    height: i32 = 600,
    target_fps: i32 = 60,

    backend_name: [scene_cap:0]u8 = @splat(0),
    backend_repo: [repo_cap:0]u8 = @splat(0),
    /// Long enough for a `local:` path.
    backend_version: [repo_cap:0]u8 = @splat(0),
    ecs: project.EcsChoice = .zig_ecs,

    /// `ProjectManager.generation` value at the time these buffers
    /// were filled. Comparing the counter instead of `*Project`
    /// avoids the ABA case where GPA hands back the same address
    /// after a close/new cycle and the panel would otherwise show
    /// the previous project's values.
    last_generation: ?u64 = null,
};

pub fn makeModule(app: *App) module.Module {
    return .{
        .name = "project_settings",
        .display_name = "Project Settings",
        .is_open = &app.show_project_settings,
        .render_panel = render,
    };
}

fn render(app: *App) void {
    if (!zgui.begin("Project Settings", .{
        .popen = &app.show_project_settings,
        .flags = .{ .always_auto_resize = true },
    })) {
        zgui.end();
        return;
    }
    defer zgui.end();

    const proj = app.project_manager.current_project orelse {
        zgui.textDisabled("No project open", .{});
        return;
    };

    syncIfNeeded(&app.project_settings, app.project_manager.generation, proj);
    const s = &app.project_settings;

    textInput("Name", &s.name, proj.config.name);
    textInput("Description", &s.description, proj.config.description);
    textInput("Title", &s.title, proj.config.title);
    textInput("Initial scene", &s.initial_scene, proj.config.initial_scene);

    zgui.separator();
    _ = zgui.inputInt("Width", .{ .v = &s.width });
    _ = zgui.inputInt("Height", .{ .v = &s.height });
    _ = zgui.inputInt("Target FPS", .{ .v = &s.target_fps });

    zgui.separator();
    if (proj.config.backend_package) |package| {
        textInput("Backend", &s.backend_name, package.name);
        textInput("Backend repo", &s.backend_repo, package.repo);
        textInput("Backend version", &s.backend_version, package.version);
    } else {
        zgui.textDisabled("Backend: run `labelle upgrade all` in the project's folder", .{});
    }
    _ = zgui.comboFromEnum("ECS", &s.ecs);

    zgui.separator();
    textInput("core_version", &s.core_version, proj.config.core_version);
    textInput("engine_version", &s.engine_version, proj.config.engine_version);
    textInput("gfx_version", &s.gfx_version, proj.config.gfx_version);
    textInput("assembler_version", &s.assembler_version, proj.config.assembler_version);

    zgui.separator();
    if (zgui.button("Save", .{ .w = 120 })) saveAndPersist(app, proj);
    zgui.sameLine(.{});
    if (zgui.button("Revert", .{ .w = 120 })) {
        s.last_generation = null; // force resync next frame
    }
}

/// A text input. A value too long for its buffer is shown cut and cannot be
/// edited here: saving the cut text would lose the rest.
fn textInput(label: [:0]const u8, input: [:0]u8, value: []const u8) void {
    _ = zgui.inputText(label, .{ .buf = input, .flags = .{ .read_only = value.len > input.len } });
}

fn syncIfNeeded(s: *ProjectSettings, gen: u64, proj: *project.Project) void {
    if (s.last_generation) |g| {
        if (g == gen) return;
    }
    syncFromConfig(s, proj);
    s.last_generation = gen;
}

fn syncFromConfig(s: *ProjectSettings, proj: *const project.Project) void {
    const c = proj.config;
    buf.writeZeroed(&s.name, c.name);
    buf.writeZeroed(&s.description, c.description);
    buf.writeZeroed(&s.title, c.title);
    buf.writeZeroed(&s.initial_scene, c.initial_scene);
    buf.writeZeroed(&s.core_version, c.core_version);
    buf.writeZeroed(&s.engine_version, c.engine_version);
    buf.writeZeroed(&s.gfx_version, c.gfx_version);
    buf.writeZeroed(&s.assembler_version, c.assembler_version);
    s.width = @intCast(c.width);
    s.height = @intCast(c.height);
    s.target_fps = @intCast(c.target_fps);
    const backend: project.BackendPackage = c.backend_package orelse .{};
    buf.writeZeroed(&s.backend_name, backend.name);
    buf.writeZeroed(&s.backend_repo, backend.repo);
    buf.writeZeroed(&s.backend_version, backend.version);
    s.ecs = c.ecs;
}

fn saveAndPersist(app: *App, proj: *project.Project) void {
    applyBuffers(app, proj) catch |err| {
        std.log.err("Project Settings: apply failed: {s}", .{@errorName(err)});
        app.setStatus("Error applying settings!");
        return;
    };
    const dir = proj.dir orelse {
        app.setStatus("Project has no path — use Save As first");
        return;
    };
    app.project_manager.saveProject(dir) catch |err| {
        std.log.err("Project Settings: save failed: {s}", .{@errorName(err)});
        app.setStatus(project.saveErrorText(err));
        return;
    };
    app.setStatus("Project settings saved!");
}

/// Write buffer values back into `proj.config`. Strings are duped into
/// the project's arena, so the original arena-allocated slices are not
/// freed — they're abandoned. That's intentional: ArenaAllocator
/// doesn't reclaim individual frees and the project's arena lives only
/// as long as the project itself, so the leak is bounded.
fn applyBuffers(app: *App, proj: *project.Project) !void {
    const a = proj.arena.allocator();
    const s = &app.project_settings;

    try applyString(a, &proj.config.name, &s.name);
    try applyString(a, &proj.config.description, &s.description);
    try applyString(a, &proj.config.title, &s.title);
    try applyString(a, &proj.config.initial_scene, &s.initial_scene);
    try applyString(a, &proj.config.core_version, &s.core_version);
    try applyString(a, &proj.config.engine_version, &s.engine_version);
    try applyString(a, &proj.config.gfx_version, &s.gfx_version);
    try applyString(a, &proj.config.assembler_version, &s.assembler_version);
    proj.config.width = @intCast(@max(s.width, 0));
    proj.config.height = @intCast(@max(s.height, 0));
    proj.config.target_fps = @intCast(@max(s.target_fps, 0));
    if (proj.config.backend_package) |*package| {
        try applyString(a, &package.name, &s.backend_name);
        try applyString(a, &package.repo, &s.backend_repo);
        try applyString(a, &package.version, &s.backend_version);
    }
    proj.config.ecs = s.ecs;
    proj.markDirty();
}

/// Take the text of an input, unless it was left alone: the buffer may hold
/// only the start of a long value.
fn applyString(a: std.mem.Allocator, value: *[]const u8, input: []const u8) !void {
    if (buf.edited(input, value.*)) value.* = try a.dupe(u8, std.mem.sliceTo(input, 0));
}

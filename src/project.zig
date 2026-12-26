const std = @import("std");
const zon_scan = @import("zon_scan.zig");
const io_global = @import("io_global.zig");

pub const PROJECT_FILENAME = "project.labelle";

pub const ProjectFolders = struct {
    pub const assets = "assets";
    pub const components = "components";
    pub const fixtures = "fixtures";
    pub const gizmos = "gizmos";
    pub const prefabs = "prefabs";
    pub const scenes = "scenes";
    pub const scripts = "scripts";
    /// Nested subfolder under `scripts/` for visual-scripting
    /// `.flow.zon` files (issue #45 — Flows editor). Scaffolded as
    /// part of `ProjectFolders.all` so `createProjectFolders`
    /// creates it on new project, but `std.Io.Dir.createDirPath`
    /// will create the `scripts` parent if it's missing. The Flow
    /// tab router (`project_tree.isFlowPath`) requires this exact
    /// relative path.
    pub const scripts_flows = "scripts/flows";
    pub const resources = "resources";

    pub const all = [_][]const u8{
        assets,
        components,
        fixtures,
        gizmos,
        prefabs,
        scenes,
        scripts,
        scripts_flows,
        resources,
    };
};

/// The fields of `labelle-assembler`'s `config.PluginDep` that the editor
/// edits. Any other field of the package stays as written (see
/// `renderBackendPackage`).
pub const BackendPackage = struct {
    name: []const u8 = "",
    repo: []const u8 = "",
    version: []const u8 = "",
};

/// The backend of a new project.
pub const default_backend_package: BackendPackage = .{
    .name = "bgfx",
    .repo = "github.com/labelle-toolkit/labelle-bgfx",
    .version = "0.62.0",
};

/// A new project: the tested-coherent set from `labelle-cli/versions.zon`
/// and the assembler that goes with it. All pinned, so the project builds the
/// same whatever versions the installed CLI defaults to.
const new_project_config: ProjectConfig = .{
    .name = "",
    .backend_package = default_backend_package,
    .core_version = "4.0.0",
    .engine_version = "8.0.0",
    .gfx_version = "4.0.0",
    .assembler_version = "0.156.0",
};

/// Fields of a new project that the gui does not model, so they go in
/// `Project.extras`: the Y axis, which the assembler requires and the
/// viewports draw upwards, and the backend `labelle test` builds the
/// project's tests on.
const new_project_extras = [_][]const u8{
    ".y_axis = .up",
    ".tests_backend_package = .{ .name = \"null\", .repo = \"github.com/labelle-toolkit/labelle-null\", .version = \"0.6.0\" }",
};

/// Backends the toolkit removed (labelle-assembler#913). A `project.labelle`
/// that names one in `.backend`, or pins its package in `.backend_package`,
/// cannot build any more. `loadProject` replaces it with
/// `.backend = .bgfx`, the old default, marks the project dirty and sets
/// `Project.load_notice`. From there `labelle upgrade` names the package, at
/// the version that fits the project's assembler.
pub const removed_backends = [_][]const u8{ "raylib", "sokol" };
const legacy_default_tag = "bgfx";

/// Added to the notice of a project with no `.backend_package`.
/// labelle-assembler 0.155.0 removed the `.backend` key (labelle-gui#234).
const upgrade_hint = "Close it, run `labelle upgrade all` in the project's folder and open it again.";

/// Mirrors `labelle-assembler`'s `config.EcsChoice`.
pub const EcsChoice = enum { mock, zig_ecs, zflecs, mr_ecs };

/// Mirrors `labelle-assembler`'s `config.ResourceDef`. The `lazy` flag is
/// omitted for now — the assembler infers it from scene asset blocks.
pub const ResourceDef = struct {
    name: []const u8,
    json: []const u8 = "",
    texture: []const u8 = "",
};

/// Project configuration written to `<project_dir>/project.labelle` in ZON
/// format. Schema-compatible with the subset of `labelle-assembler`'s
/// `ProjectConfig` that gui edits today; the assembler fills in defaults
/// for fields we omit (layers, resources, plugins, etc.).
///
/// A new project pins every version (see `new_project_config`). A version an
/// existing file does not pin is left to the CLI's defaults, and stays out of
/// the file on save.
pub const ProjectConfig = struct {
    name: []const u8,
    description: []const u8 = "",
    title: []const u8 = "",
    width: u32 = 800,
    height: u32 = 600,
    target_fps: u32 = 60,
    /// null when the file has none: it still has the removed `.backend` key,
    /// which is kept as written in `Project.extras`, or no backend at all.
    backend_package: ?BackendPackage = null,
    ecs: EcsChoice = .zig_ecs,
    initial_scene: []const u8 = "main",
    /// Empty when the file does not pin it.
    core_version: []const u8 = "",
    engine_version: []const u8 = "",
    gfx_version: []const u8 = "",
    assembler_version: []const u8 = "",
    /// Sprite atlas resources — name + JSON manifest + texture file. The
    /// engine consumes these via the generated `main.zig` (see assembler
    /// codegen). Defaults to empty; the editor adds entries.
    resources: []const ResourceDef = &.{},
};

pub const Project = struct {
    allocator: std.mem.Allocator,
    /// Owns every string in `config`, `extras`, and the `dir` field.
    /// Freed in `deinit`.
    arena: *std.heap.ArenaAllocator,
    /// Project directory (absolute path). null until the project is saved.
    dir: ?[]const u8,
    config: ProjectConfig,
    /// Verbatim text for top-level `project.labelle` fields the gui's
    /// `ProjectConfig` doesn't model (e.g. `states`, `plugins`, `layers`,
    /// `gui`, `ios`, `android`, `labelle_version`, `hidden`). Captured on
    /// `loadProject` and re-emitted on `saveProject` so external projects
    /// round-trip without data loss. Each element is one field's source
    /// text, starting at `.name` and ending right before the trailing
    /// comma. Empty for projects authored by the gui.
    extras: []const []const u8,
    /// The value of `.backend_package` as written in the file, so that saving
    /// keeps the fields and comments `BackendPackage` does not model. null
    /// for a project authored by the gui.
    backend_package_source: ?[]const u8 = null,
    is_dirty: bool,
    /// Cached result of `scenesAvailable`. Built lazily on first call;
    /// owned by the project's arena and invalidated implicitly when the
    /// Project is destroyed (project new/load/close bumps
    /// `ProjectManager.generation` and recreates the Project). Walks
    /// the top-level `<dir>/scenes/*.jsonc` only — subdirectory scenes
    /// (e.g. `scenes/debug/main.jsonc`) are out of scope for the v1
    /// picker; can grow later when the project tree starts exposing
    /// nested scene folders.
    scenes_cache: ?[]const []const u8 = null,
    /// A message for the user about how `loadProject` read the file, e.g.
    /// that its backend was removed and replaced (see `removed_backends`).
    /// null when the file loaded as written. Owned by `arena`.
    load_notice: ?[]const u8 = null,

    const Self = @This();

    pub fn create(allocator: std.mem.Allocator, name: []const u8) !*Self {
        const project = try allocator.create(Self);
        errdefer allocator.destroy(project);

        const arena = try allocator.create(std.heap.ArenaAllocator);
        errdefer allocator.destroy(arena);
        arena.* = std.heap.ArenaAllocator.init(allocator);
        errdefer arena.deinit();

        const name_copy = try arena.allocator().dupe(u8, name);

        project.* = .{
            .allocator = allocator,
            .arena = arena,
            .dir = null,
            .config = new_project_config,
            .extras = &new_project_extras,
            .is_dirty = true,
            .scenes_cache = null,
        };
        project.config.name = name_copy;
        return project;
    }

    pub fn deinit(self: *Self) void {
        self.arena.deinit();
        self.allocator.destroy(self.arena);
        self.allocator.destroy(self);
    }

    pub fn markDirty(self: *Self) void {
        self.is_dirty = true;
    }

    pub fn getProjectDir(self: *const Self) ?[]const u8 {
        return self.dir;
    }

    /// Return the list of scene basenames (extension stripped) found at
    /// `<dir>/scenes/*.jsonc`, sorted alphabetically. Cached against the
    /// project's lifetime — the cache is built on the first call and
    /// owned by `arena`. Project transitions (new/load/close) recreate
    /// the Project entirely, so the cache invalidates implicitly.
    ///
    /// The `alloc` parameter is unused today (the arena is the real
    /// owner) but exposed in the signature so future callers can pass a
    /// short-lived allocator if cache-invalidation grows beyond
    /// per-project lifetime — e.g. a "Refresh" button.
    ///
    /// Returns an empty slice if `dir` is null (unsaved project) or the
    /// `scenes/` subdirectory is missing.
    pub fn scenesAvailable(self: *Self, alloc: std.mem.Allocator) ![]const []const u8 {
        _ = alloc;
        if (self.scenes_cache) |c| return c;

        const arena_alloc = self.arena.allocator();
        const dir_path = self.dir orelse {
            self.scenes_cache = &.{};
            return &.{};
        };

        const scenes_dir_path = std.fs.path.join(arena_alloc, &.{ dir_path, ProjectFolders.scenes }) catch {
            self.scenes_cache = &.{};
            return &.{};
        };

        const io = io_global.io();
        var scenes_dir = std.Io.Dir.cwd().openDir(io, scenes_dir_path, .{ .iterate = true }) catch {
            // Missing scenes/ subdir is the default for new projects —
            // not an error from the picker's perspective.
            self.scenes_cache = &.{};
            return &.{};
        };
        defer scenes_dir.close(io);

        var names: std.ArrayListUnmanaged([]const u8) = .empty;
        // Names live in the arena, so no separate cleanup needed on the
        // success path — the arena deinit catches everything.

        var it = scenes_dir.iterate();
        while (it.next(io) catch null) |dirent| {
            if (dirent.kind != .file) continue;
            if (!std.mem.endsWith(u8, dirent.name, ".jsonc")) continue;
            const stem = dirent.name[0 .. dirent.name.len - ".jsonc".len];
            if (stem.len == 0) continue;
            const copy = arena_alloc.dupe(u8, stem) catch continue;
            names.append(arena_alloc, copy) catch continue;
        }

        const mut_slice: [][]const u8 = names.toOwnedSlice(arena_alloc) catch {
            self.scenes_cache = &.{};
            return &.{};
        };
        std.mem.sort([]const u8, mut_slice, {}, struct {
            fn lessThan(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.lessThan);

        const slice: []const []const u8 = mut_slice;
        self.scenes_cache = slice;
        return slice;
    }
};

pub const ProjectManager = struct {
    allocator: std.mem.Allocator,
    current_project: ?*Project,
    /// Monotonic counter bumped every time `current_project` is
    /// replaced (new / load / close). Modules that cache per-project
    /// state should track this rather than the raw `*Project` pointer —
    /// `DebugAllocator` can reuse an address after `deinit`,
    /// so two different projects can have the same pointer in
    /// sequence. Comparing the generation avoids that ABA trap.
    generation: u64,

    const Self = @This();

    pub fn init(allocator: std.mem.Allocator) Self {
        return .{
            .allocator = allocator,
            .current_project = null,
            .generation = 0,
        };
    }

    pub fn deinit(self: *Self) void {
        if (self.current_project) |project| project.deinit();
    }

    pub fn newProject(self: *Self, name: []const u8) !void {
        if (self.current_project) |project| project.deinit();
        self.current_project = try Project.create(self.allocator, name);
        self.generation +%= 1;
    }

    pub fn createProjectFolders(_: *Self, base_path: []const u8) !void {
        const io = io_global.io();
        var dir = try std.Io.Dir.cwd().openDir(io, base_path, .{});
        defer dir.close(io);

        // `createDirPath` instead of `createDir` so `scripts/flows`
        // creates the `scripts` parent if it's missing — and so
        // path separators in entries work on Windows (where
        // `createDir` only accepts a single component).
        for (ProjectFolders.all) |folder| {
            dir.createDirPath(io, folder) catch |err| {
                if (err != error.PathAlreadyExists) return err;
            };
        }
    }

    /// Save the current project to `<dir>/project.labelle` (ZON, assembler-compatible).
    /// Creates the directory's scaffold folders if they don't exist.
    pub fn saveProject(self: *Self, dir_path: []const u8) !void {
        const proj = self.current_project orelse return error.NoProjectOpen;

        const io = io_global.io();
        std.Io.Dir.cwd().createDirPath(io, dir_path) catch |err| switch (err) {
            error.PathAlreadyExists => {},
            else => return err,
        };
        try self.createProjectFolders(dir_path);

        const file_path = try std.fs.path.join(self.allocator, &.{ dir_path, PROJECT_FILENAME });
        defer self.allocator.free(file_path);

        const content = try renderProjectLabelle(self.allocator, proj.config, proj.backend_package_source, proj.extras);
        defer self.allocator.free(content);

        try std.Io.Dir.cwd().writeFile(io, .{
            .sub_path = file_path,
            .data = content,
        });

        proj.dir = try proj.arena.allocator().dupe(u8, dir_path);
        proj.is_dirty = false;
    }

    /// Load a project from `<dir>/project.labelle`. The argument may be the
    /// directory itself or the `project.labelle` file inside it — both are
    /// resolved to the containing directory.
    pub fn loadProject(self: *Self, path: []const u8) !void {
        const dir_path = if (std.mem.endsWith(u8, path, PROJECT_FILENAME))
            std.fs.path.dirname(path) orelse "."
        else
            path;

        const file_path = try std.fs.path.join(self.allocator, &.{ dir_path, PROJECT_FILENAME });
        defer self.allocator.free(file_path);

        const io = io_global.io();
        // 16 MB cap is overkill for project.labelle (real ones are <10 KB)
        // but the bot reviewer flagged 1 MB as too tight for "robustness";
        // bumping it costs nothing and removes the question.
        const raw = try std.Io.Dir.cwd().readFileAlloc(io, file_path, self.allocator, .limited(16 * 1024 * 1024));
        defer self.allocator.free(raw);

        // Build the project up front so its arena owns every string we parse
        // into. Bail and tear it down on error so we don't leak.
        const project = try self.allocator.create(Project);
        errdefer self.allocator.destroy(project);

        const arena = try self.allocator.create(std.heap.ArenaAllocator);
        errdefer self.allocator.destroy(arena);
        arena.* = std.heap.ArenaAllocator.init(self.allocator);
        errdefer arena.deinit();

        const arena_alloc = arena.allocator();
        var source = try arena_alloc.dupeSentinel(u8, raw, 0);

        // Replace a backend the toolkit removed with the old default, and
        // tell the user (labelle-gui#222). Its `.backend_package` still points
        // at the removed backend's package: drop it too.
        var removed_name: ?[]const u8 = null;
        if (findRemovedBackend(source)) |removed| {
            source = try std.mem.concatWithSentinel(arena_alloc, u8, &.{
                source[0..removed.start],
                "." ++ legacy_default_tag,
                source[removed.end..],
            }, 0);
            removed_name = removed.name;
        }
        // Whether the file now says the old default, not another backend that
        // was beside the removed package.
        var now_default = removed_name != null;
        var dropped_package: ?[]const u8 = null;
        if (try findRemovedBackendPackage(arena_alloc, source)) |package| {
            // Without a `.backend` the project would name no backend.
            const no_key = findTopLevelField(source, "backend") == null;
            now_default = now_default or no_key;
            source = try std.mem.concatWithSentinel(arena_alloc, u8, &.{
                source[0..package.start],
                if (no_key) ".backend = ." ++ legacy_default_tag ++ "," else "",
                source[package.end..],
            }, 0);
            dropped_package = package.name;
            removed_name = removed_name orelse package.name;
        }

        // Real-world project.labelle files (e.g. ../flying-platform-labelle/)
        // carry fields the assembler models that we don't yet — states,
        // layers, plugins, gui, ios, android, labelle_version, hidden.
        // Default ZON parsing rejects unknown fields, so we'd refuse to
        // open any project that wasn't created by this gui. Tolerant
        // parse lets the user open them and edit the fields we *do*
        // know — at the cost of dropping the unknown ones on Save.
        // Saving an externally-authored project is therefore unsafe;
        // the editor needs full pass-through before we lift that caveat.
        var diag: std.zon.parse.Diagnostics = undefined;
        const parsed = std.zon.parse.fromSlice(ProjectConfig, .{
            .gpa = arena_alloc,
            .arena = arena_alloc,
            .source = source,
            .diagnostics = &diag,
            .ignore_unknown_fields = true,
        }) catch |err| {
            std.log.err("project.labelle parse failed at {s}: {s}", .{ file_path, @errorName(err) });
            return err;
        };

        const load_notice: ?[]const u8 = if (removed_name) |name|
            try std.fmt.allocPrint(
                arena_alloc,
                "The {s} backend was removed.{s}{s} Save this project. " ++ upgrade_hint,
                .{
                    name,
                    if (dropped_package != null) " Its backend_package was dropped." else "",
                    if (now_default and parsed.backend_package == null) " This project now uses " ++ legacy_default_tag ++ "." else "",
                },
            )
        else if (findTopLevelField(source, "backend") != null)
            "This project has the `.backend` key, which was replaced by `.backend_package`. " ++ upgrade_hint
        else if (parsed.backend_package == null)
            "This project names no backend. " ++ upgrade_hint
        else
            null;
        if (load_notice) |notice| std.log.warn("{s}: {s}", .{ file_path, notice });

        const backend_package_source: ?[]const u8 = if (findTopLevelField(source, "backend_package")) |field|
            source[field.value_start..field.value_end]
        else if (parsed.backend_package != null)
            // Spelled `.@"backend_package"`: the scanner cannot read this file,
            // so saving it would lose fields.
            ""
        else
            null;

        // Capture text for any top-level field our ProjectConfig doesn't
        // model, so we can re-emit them on save without dropping data.
        const extras = extractUnmodeledFields(arena_alloc, source) catch |err| blk: {
            std.log.warn("project.labelle extras scan failed at {s}: {s} (saving will drop unknown fields)", .{ file_path, @errorName(err) });
            break :blk &.{};
        };

        project.* = .{
            .allocator = self.allocator,
            .arena = arena,
            .dir = try arena_alloc.dupe(u8, dir_path),
            .config = parsed,
            .extras = extras,
            .backend_package_source = backend_package_source,
            // A replaced backend is an unsaved change.
            .is_dirty = removed_name != null,
            .scenes_cache = null,
            .load_notice = load_notice,
        };

        if (self.current_project) |old| old.deinit();
        self.current_project = project;
        self.generation +%= 1;
    }

    pub fn closeProject(self: *Self) void {
        if (self.current_project) |project| {
            project.deinit();
            self.current_project = null;
            self.generation +%= 1;
        }
    }

    pub fn hasUnsavedChanges(self: *const Self) bool {
        if (self.current_project) |project| return project.is_dirty;
        return false;
    }

    pub fn getProjectName(self: *const Self) ?[]const u8 {
        if (self.current_project) |project| return project.config.name;
        return null;
    }
};

/// Field names we render explicitly via `renderProjectLabelle`. Any
/// top-level key in the loaded file that isn't in this set is captured
/// verbatim into `Project.extras` for round-trip preservation. Keep in
/// sync with the field list in `renderProjectLabelle` above — these are
/// the names of the fields we emit ourselves and must not duplicate.
const managed_field_names = [_][]const u8{
    "name",              "description",    "title",
    "width",             "height",         "target_fps",
    "backend_package",   "ecs",            "initial_scene",
    "core_version",      "engine_version", "gfx_version",
    "assembler_version", "resources",
};

fn isManaged(name: []const u8) bool {
    for (managed_field_names) |m| {
        if (std.mem.eql(u8, m, name)) return true;
    }
    return false;
}

/// Extract verbatim source text for every top-level field in a ZON
/// document that the gui's `ProjectConfig` doesn't model. The returned
/// slices live in `arena` and each is the field's text starting at the
/// leading `.` and ending right before the trailing comma (or the
/// closing `}` for a final field).
///
/// Scope: handles the ZON dialect actually used in `project.labelle` —
/// `// ... \n` comments, `"..."` strings with `\"` escapes, multi-line
/// strings (`\\...`), and brace / bracket / paren nesting in values.
/// `'...'` character literals are not handled because the assembler's
/// project schema doesn't use them; if one appears in a future schema,
/// this scanner will need to grow.
fn extractUnmodeledFields(arena: std.mem.Allocator, raw: []const u8) ![]const []const u8 {
    var i: usize = 0;
    zon_scan.skipWsAndComments(raw, &i);
    // Top-level shape is `.{ ... }`. Bail quietly on anything else; the
    // caller treats a missing extras list as "no preservation possible".
    if (i + 1 >= raw.len or raw[i] != '.' or raw[i + 1] != '{') return &.{};
    i += 2;

    var out: std.ArrayList([]const u8) = .empty;
    errdefer out.deinit(arena);

    while (i < raw.len) {
        // Mark the start of this field's "block" *before* skipping
        // leading whitespace + comments. We then skip past whitespace
        // (so blank lines between fields don't accumulate) and any
        // `//` comment lines, landing on the field's `.`. The captured
        // block runs from this marker through the field value — so any
        // comments directly above an unmodeled field travel with it,
        // not lost between save / load cycles.
        const block_start = i;
        skipWhitespace(raw, &i);
        while (i + 1 < raw.len and raw[i] == '/' and raw[i + 1] == '/') {
            while (i < raw.len and raw[i] != '\n') i += 1;
            skipWhitespace(raw, &i);
        }
        if (i >= raw.len) break;
        if (raw[i] == '}') break;
        if (raw[i] != '.') break; // unexpected; stop rather than mis-parse

        i += 1; // past '.'
        const name_start = i;
        while (i < raw.len) : (i += 1) {
            const c = raw[i];
            if (!std.ascii.isAlphanumeric(c) and c != '_') break;
        }
        const name = raw[name_start..i];
        if (name.len == 0) break;

        zon_scan.skipWsAndComments(raw, &i);
        if (i >= raw.len or raw[i] != '=') break;
        i += 1; // past '='

        // Scan the value up to (but not including) the next top-level
        // `,` or the outer `}`. Brace/string/comment aware.
        zon_scan.scanValue(raw, &i);
        const field_end = i;

        // Consume optional trailing comma.
        const save = i;
        zon_scan.skipWsAndComments(raw, &i);
        if (i < raw.len and raw[i] == ',') {
            i += 1;
        } else {
            i = save;
        }

        if (!isManaged(name)) {
            // Trim outer whitespace but keep internal newlines so a
            // multi-line `// comment\n.field = .{ ... }` block stays
            // visually intact. The renderer prepends `"    "` to the
            // first line; subsequent lines retain their original
            // indentation from the source.
            const trimmed = std.mem.trim(u8, raw[block_start..field_end], " \t\r\n");
            if (trimmed.len > 0) {
                const text = try arena.dupe(u8, trimmed);
                try out.append(arena, text);
            }
        }
    }
    return out.toOwnedSlice(arena);
}

/// The source spans of one top-level field of a ZON document.
const FieldSpan = struct {
    /// The field's leading `.`.
    start: usize,
    /// The value: from its first byte up to the next top-level `,` or the
    /// closing `}`, so it can end in whitespace or a `//` comment.
    value_start: usize,
    value_end: usize,
    /// Past the field's trailing `,` when it has one, else `value_end`.
    end: usize,
};

/// Find the first top-level field called `field`. Uses the same scanner as
/// `extractUnmodeledFields`; any other shape returns null and is left to
/// the ZON parser.
fn findTopLevelField(raw: []const u8, field: []const u8) ?FieldSpan {
    var i: usize = 0;
    zon_scan.skipWsAndComments(raw, &i);
    if (i + 1 >= raw.len or raw[i] != '.' or raw[i + 1] != '{') return null;
    i += 2;

    while (true) {
        zon_scan.skipWsAndComments(raw, &i);
        if (i >= raw.len or raw[i] != '.') return null;
        const field_start = i;
        i += 1; // past '.'
        const name_start = i;
        while (i < raw.len and (std.ascii.isAlphanumeric(raw[i]) or raw[i] == '_')) i += 1;
        const name = raw[name_start..i];
        if (name.len == 0) return null;

        zon_scan.skipWsAndComments(raw, &i);
        if (i >= raw.len or raw[i] != '=') return null;
        i += 1; // past '='
        zon_scan.skipWsAndComments(raw, &i);
        const value_start = i;
        zon_scan.scanValue(raw, &i);
        const value_end = i;
        const has_comma = i < raw.len and raw[i] == ',';
        if (has_comma) i += 1;

        if (std.mem.eql(u8, name, field)) {
            return .{ .start = field_start, .value_start = value_start, .value_end = value_end, .end = i };
        }
        if (!has_comma) return null;
    }
}

fn removedBackendName(name: []const u8) ?[]const u8 {
    for (removed_backends) |removed| {
        if (std.mem.eql(u8, name, removed)) return removed;
    }
    return null;
}

const RemovedBackend = struct {
    /// The removed backend's name, from `removed_backends`.
    name: []const u8,
    /// The source span to replace or cut.
    start: usize,
    end: usize,
};

/// A top-level `.backend = .<name>` whose name is in `removed_backends`.
/// The span covers the `.<name>` token only, so a comment after it stays
/// where it is.
fn findRemovedBackend(raw: []const u8) ?RemovedBackend {
    const field = findTopLevelField(raw, "backend") orelse return null;
    var i = field.value_start;
    if (i >= field.value_end or raw[i] != '.') return null;
    i += 1;
    const tag_start = i;
    while (i < field.value_end and (std.ascii.isAlphanumeric(raw[i]) or raw[i] == '_')) i += 1;
    // Only whitespace and comments may follow the tag.
    var rest = i;
    zon_scan.skipWsAndComments(raw, &rest);
    if (rest != field.value_end) return null;
    const name = removedBackendName(raw[tag_start..i]) orelse return null;
    return .{ .name = name, .start = field.value_start, .end = i };
}

/// A top-level `.backend_package` whose `.name` is in `removed_backends`.
/// The span covers the whole field and its trailing comma.
fn findRemovedBackendPackage(arena: std.mem.Allocator, raw: []const u8) !?RemovedBackend {
    const field = findTopLevelField(raw, "backend_package") orelse return null;
    const value = try arena.dupeSentinel(u8, raw[field.value_start..field.value_end], 0);
    var diag: std.zon.parse.Diagnostics = undefined;
    const package = std.zon.parse.fromSlice(struct { repo: []const u8 = "" }, .{
        .gpa = arena,
        .arena = arena,
        .source = value,
        .diagnostics = &diag,
        .ignore_unknown_fields = true,
    }) catch return null;
    const name = removedBackendFromRepo(package.repo) orelse return null;
    return .{ .name = name, .start = field.start, .end = field.end };
}

/// The removed backend a `.backend_package` `.repo` points at (labelle-gui
/// #226): its last path segment is `labelle-<name>` for a removed `<name>`.
/// The package's `.name` is not looked at: a third-party override may be
/// called `raylib`, and a pin to `labelle-raylib` may have any name.
///
/// A step-for-step port of labelle-assembler's `removed_backends.lookupRepo`
/// (after assembler#991, which closed #949), so both refuse exactly the same
/// spellings: `config.normalizeRemote` drops a `git+` prefix, a scheme, a
/// `?ref=`/`#sha` suffix, trailing slashes and a `.git` suffix (a `local:`
/// path is left verbatim); then trailing `/` or `\` and a `.git` suffix in
/// any case are trimmed, and the last segment (after `/`, `\` or `:`) is
/// matched case-insensitively. Any owner matches.
pub fn removedBackendFromRepo(repo: []const u8) ?[]const u8 {
    var r = repo;
    if (!std.mem.startsWith(u8, r, "local:")) {
        if (std.ascii.startsWithIgnoreCase(r, "git+")) r = r["git+".len..];
        inline for (.{ "https://", "http://", "git://", "ssh://" }) |scheme| {
            if (std.ascii.startsWithIgnoreCase(r, scheme)) {
                r = r[scheme.len..];
                break;
            }
        }
        if (std.mem.indexOfAny(u8, r, "?#")) |i| r = r[0..i];
        while (r.len > 0 and r[r.len - 1] == '/') r = r[0 .. r.len - 1];
        if (std.mem.endsWith(u8, r, ".git")) r = r[0 .. r.len - ".git".len];
    }
    while (r.len > 0 and (r[r.len - 1] == '/' or r[r.len - 1] == '\\')) r = r[0 .. r.len - 1];
    if (std.ascii.endsWithIgnoreCase(r, ".git")) r = r[0 .. r.len - ".git".len];
    const last = r[(if (std.mem.lastIndexOfAny(u8, r, "/\\:")) |j| j + 1 else 0)..];
    const prefix = "labelle-";
    if (!std.ascii.startsWithIgnoreCase(last, prefix)) return null;
    const name = last[prefix.len..];
    for (removed_backends) |removed| {
        if (std.ascii.eqlIgnoreCase(removed, name)) return removed;
    }
    return null;
}

fn skipWhitespace(raw: []const u8, i: *usize) void {
    while (i.* < raw.len) {
        const c = raw[i.*];
        if (c != ' ' and c != '\t' and c != '\n' and c != '\r') break;
        i.* += 1;
    }
}

/// The value of `.backend_package` to write. With `source`, the text it was
/// loaded from, only the strings that changed are replaced, so other fields
/// (`.subdir`), comments and layout stay. A spelling the scanner does not
/// handle (`.@"name"`) can make that edit go wrong, so
/// the text is read back; when it does not say `package`, nothing is saved:
/// writing it from scratch would lose those other fields.
fn renderBackendPackage(arena: std.mem.Allocator, package: BackendPackage, source: ?[]const u8) ![]const u8 {
    const text = source orelse return std.fmt.allocPrint(arena, ".{{ .name = \"{f}\", .repo = \"{f}\", .version = \"{f}\" }}", .{
        std.zig.fmtString(package.name), std.zig.fmtString(package.repo), std.zig.fmtString(package.version),
    });
    const loaded = try parsePackage(arena, text) orelse return error.BackendPackageNotEditable;
    if (samePackage(loaded, package)) return text;
    var edited: []const u8 = trimValue(text);
    const rest = text[edited.len..];
    inline for (.{ "name", "repo", "version" }) |field| {
        if (!std.mem.eql(u8, @field(loaded, field), @field(package, field)))
            edited = try replaceStringField(arena, edited, field, @field(package, field)) orelse return error.BackendPackageNotEditable;
    }
    const whole = try std.mem.concat(arena, u8, &.{ edited, rest });
    const reread = try parsePackage(arena, whole) orelse return error.BackendPackageNotEditable;
    return if (samePackage(reread, package)) whole else error.BackendPackageNotEditable;
}

/// What to tell the user when `saveProject` fails.
pub fn saveErrorText(err: anyerror) []const u8 {
    return switch (err) {
        error.BackendPackageNotEditable => "Not saved: edit .backend_package in project.labelle by hand, it is written in a way the editor cannot change",
        else => "Error saving project!",
    };
}

fn samePackage(a: BackendPackage, b: BackendPackage) bool {
    return std.mem.eql(u8, a.name, b.name) and std.mem.eql(u8, a.repo, b.repo) and std.mem.eql(u8, a.version, b.version);
}

fn parsePackage(arena: std.mem.Allocator, text: []const u8) !?BackendPackage {
    var diag: std.zon.parse.Diagnostics = undefined;
    return std.zon.parse.fromSlice(BackendPackage, .{
        .gpa = arena,
        .arena = arena,
        .source = try arena.dupeSentinel(u8, text, 0),
        .diagnostics = &diag,
        .ignore_unknown_fields = true,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
}

/// The struct literal `text` with its string field `field` set to `value`,
/// adding the field when it is not there. null when the field's value is not
/// a plain `"..."`.
fn replaceStringField(arena: std.mem.Allocator, text: []const u8, field: []const u8, value: []const u8) !?[]const u8 {
    if (findTopLevelField(text, field)) |span| {
        const old = trimValue(text[span.value_start..span.value_end]);
        if (old.len < 2 or old[0] != '"' or old[old.len - 1] != '"') return null;
        return try std.fmt.allocPrint(arena, "{s}\"{f}\"{s}", .{
            text[0..span.value_start], std.zig.fmtString(value), text[span.value_start + old.len ..],
        });
    }
    if (value.len == 0) return text;
    const at = (std.mem.indexOfScalar(u8, text, '{') orelse return null) + 1;
    return try std.fmt.allocPrint(arena, "{s} .{s} = \"{f}\",{s}", .{ text[0..at], field, std.zig.fmtString(value), text[at..] });
}

/// The value without the whitespace and comments `FieldSpan` can leave at
/// its end.
fn trimValue(value: []const u8) []const u8 {
    var i: usize = 0;
    var end: usize = 0;
    while (true) {
        zon_scan.skipWsAndComments(value, &i);
        if (i >= value.len) return value[0..end];
        if (zon_scan.atMultilineString(value, i)) {
            while (i < value.len and value[i] != '\n') i += 1;
        } else if (value[i] == '"' or value[i] == '{') {
            zon_scan.scanBracketOrString(value, &i);
        } else i += 1;
        end = i;
    }
}

/// Write a field and its comma. A comment after the value goes after the
/// comma: before it, the comma would be part of the comment.
fn appendField(allocator: std.mem.Allocator, out: *std.ArrayList(u8), prefix: []const u8, text: []const u8) !void {
    const value = trimValue(text);
    const rest = std.mem.trim(u8, text[value.len..], " \t\r\n");
    // A multi-line string runs to the end of its line, a comma included.
    const last_line = value[if (std.mem.lastIndexOfScalar(u8, value, '\n')) |n| n + 1 else 0..];
    const multiline = zon_scan.atMultilineString(std.mem.trimStart(u8, last_line, " \t"), 0);
    try out.print(allocator, "    {s}{s}{s},{s}{s}\n", .{ prefix, value, if (multiline) "\n    " else "", if (rest.len > 0) " " else "", rest });
}

/// Format a `ProjectConfig` as ZON source matching `labelle-assembler`'s
/// expected schema. Omits fields the assembler can default so the file
/// stays minimal and hand-editable.
fn renderProjectLabelle(
    allocator: std.mem.Allocator,
    cfg: ProjectConfig,
    backend_package_source: ?[]const u8,
    extras: []const []const u8,
) ![]u8 {
    const title = if (cfg.title.len > 0) cfg.title else cfg.name;
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(allocator);

    try buf.appendSlice(allocator, ".{\n");
    try buf.print(allocator, "    .name = \"{s}\",\n", .{cfg.name});
    try buf.print(allocator, "    .description = \"{s}\",\n", .{cfg.description});
    try buf.print(allocator, "    .title = \"{s}\",\n", .{title});
    try buf.print(allocator, "    .width = {d},\n", .{cfg.width});
    try buf.print(allocator, "    .height = {d},\n", .{cfg.height});
    try buf.print(allocator, "    .target_fps = {d},\n", .{cfg.target_fps});
    if (cfg.backend_package) |package| {
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        try appendField(allocator, &buf, ".backend_package = ", try renderBackendPackage(arena.allocator(), package, backend_package_source));
    }
    try buf.print(allocator, "    .ecs = .{s},\n", .{@tagName(cfg.ecs)});
    try buf.print(allocator, "    .initial_scene = \"{s}\",\n", .{cfg.initial_scene});
    // A pin the file did not have stays out: writing one would move the
    // project to a version nobody chose.
    inline for (.{ "core_version", "engine_version", "gfx_version", "assembler_version" }) |pin| {
        const version = @field(cfg, pin);
        if (version.len > 0) try buf.print(allocator, "    .{s} = \"{s}\",\n", .{ pin, version });
    }

    if (cfg.resources.len > 0) {
        try buf.appendSlice(allocator, "    .resources = .{\n");
        for (cfg.resources) |r| {
            try buf.print(
                allocator,
                "        .{{ .name = \"{s}\", .json = \"{s}\", .texture = \"{s}\" }},\n",
                .{ r.name, r.json, r.texture },
            );
        }
        try buf.appendSlice(allocator, "    },\n");
    }

    // Re-emit fields the gui doesn't model, verbatim from the source we
    // loaded. Captured text already starts at `.name` and excludes the
    // trailing comma; we just indent and add `,\n`. Multi-line values
    // (e.g. nested struct literals) keep their original line breaks but
    // not their original indentation level — good enough; the file is
    // still ZON-parseable and human-editable.
    for (extras) |field_text| {
        try appendField(allocator, &buf, "", field_text);
    }

    try buf.appendSlice(allocator, "}\n");
    return buf.toOwnedSlice(allocator);
}

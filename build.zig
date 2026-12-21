const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const engine_mod = createEngineModule(b, target, optimize);

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "engine", .module = engine_mod },
        },
        .link_libc = true,
    });
    configurePlatformLink(b, exe_mod, target, optimize);

    const exe = b.addExecutable(.{
        .name = "virus",
        .root_module = exe_mod,
    });
    b.installArtifact(exe);

    const run_step = b.step("run", "Run native Virus (Zarch) on macOS via SDL3");
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    run_step.dependOn(&run_cmd.step);

    const engine_tests = b.addTest(.{
        .root_module = createEngineModule(b, target, optimize),
    });
    const run_engine_tests = b.addRunArtifact(engine_tests);
    const test_step = b.step("test", "Run engine unit tests");
    test_step.dependOn(&run_engine_tests.step);
}

fn createEngineModule(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *std.Build.Module {
    const mod = b.createModule(.{
        .root_source_file = b.path("src/engine/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const asset_files = .{
        .{ "title_screen.bin", "assets/title_screen.bin" },
        .{ "palettes.bin", "assets/palettes.bin" },
        .{ "sin_lut.bin", "assets/sin_lut.bin" },
        .{ "atan_lut.bin", "assets/atan_lut.bin" },
        .{ "sqrt_lut.bin", "assets/sqrt_lut.bin" },
        .{ "font.bin", "assets/font.bin" },
        .{ "launchpad_map.bin", "assets/launchpad_map.bin" },
        .{ "virus_colors.bin", "assets/virus_colors.bin" },
        .{ "models.bin", "assets/models.bin" },
        .{ "scenery_table.bin", "assets/scenery_table.bin" },
        .{ "audio_waves.bin", "assets/audio_waves.bin" },
        .{ "audio_sfx.bin", "assets/audio_sfx.bin" },
        .{ "waves.bin", "assets/waves.bin" },
    };
    inline for (asset_files) |entry| {
        mod.addAnonymousImport(entry[0], .{
            .root_source_file = b.path(entry[1]),
        });
    }
    return mod;
}

fn configurePlatformLink(
    b: *std.Build,
    mod: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    switch (target.result.os.tag) {
        .macos => {
            const sdl_c = b.addTranslateC(.{
                .root_source_file = b.path("src/platform/sdl3_shim.h"),
                .target = target,
                .optimize = optimize,
            });
            sdl_c.addIncludePath(.{ .cwd_relative = "/opt/homebrew/include" });
            sdl_c.addIncludePath(.{ .cwd_relative = "/usr/local/include" });
            mod.addImport("sdl3", sdl_c.createModule());

            mod.addLibraryPath(.{ .cwd_relative = "/opt/homebrew/lib" });
            mod.addRPath(.{ .cwd_relative = "/opt/homebrew/lib" });
            mod.addLibraryPath(.{ .cwd_relative = "/usr/local/lib" });
            mod.linkSystemLibrary("SDL3", .{});
        },
        .linux => {
            const sdl_c = b.addTranslateC(.{
                .root_source_file = b.path("src/platform/sdl3_shim.h"),
                .target = target,
                .optimize = optimize,
            });
            mod.addImport("sdl3", sdl_c.createModule());
            mod.linkSystemLibrary("SDL3", .{});
        },
        else => {},
    }
}

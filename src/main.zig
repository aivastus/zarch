//! Virus (Zarch, David Braben 1988) — Native Reverse-Engineered macOS Zig/SDL3 Port
//!
//! Driven directly by original assets extracted from `Virus.adf` via `tools/extract_virus.py`.

const std = @import("std");
const builtin = @import("builtin");
const engine = @import("engine");

const Config = struct {
    headless: bool = false,
    no_audio: bool = false,
    start_play: bool = false,
    start_demo: bool = false,
    max_frames: ?u64 = null,
    dump_ppm: ?[:0]const u8 = null,
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const io = init.io;

    const args = try init.minimal.args.toSlice(arena);
    const cfg = try parseArgs(args);

    if (cfg.headless) {
        try runHeadless(gpa, io, cfg);
        return;
    }

    switch (builtin.os.tag) {
        .macos, .linux => try runDesktopSdl3(gpa, io, cfg),
        else => try runHeadless(gpa, io, cfg),
    }
}

fn parseArgs(args: []const [:0]const u8) !Config {
    var cfg: Config = .{};
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--headless")) {
            cfg.headless = true;
        } else if (std.mem.eql(u8, arg, "--no-audio")) {
            cfg.no_audio = true;
        } else if (std.mem.eql(u8, arg, "--play")) {
            cfg.start_play = true;
        } else if (std.mem.eql(u8, arg, "--demo")) {
            cfg.start_demo = true;
        } else if (std.mem.startsWith(u8, arg, "--frames=")) {
            cfg.max_frames = try std.fmt.parseInt(u64, arg["--frames=".len..], 10);
        } else if (std.mem.startsWith(u8, arg, "--dump-ppm=")) {
            cfg.dump_ppm = arg["--dump-ppm=".len..];
        } else if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            printUsage();
            std.process.exit(0);
        }
    }
    return cfg;
}

fn printUsage() void {
    std.debug.print(
        \\Virus (Zarch, David Braben 1988) — Native Reverse-Engineered Zig Port
        \\
        \\Usage: virus [options]
        \\  --play             Jump straight onto the launchpad
        \\  --demo             Launch straight into built-in Demo Mode
        \\  --no-audio         Disable Paula audio output
        \\  --headless         Run offscreen benchmark / verification
        \\  --frames=N         Exit after N game frames
        \\  --dump-ppm=PATH    Write final 320x200 frame as PPM image (headless)
        \\
        \\Controls:
        \\  Mouse              Tilt pitch/yaw (polar steering, Tab to release/capture cursor)
        \\  LMB / Shift        Thruster (hold to fly)
        \\  RMB / Ctrl / X     Rapid-fire autocannon (-1 pt per shot)
        \\  M / Middle Click   Launch homing missile
        \\  K                  Toggle Keyboard flight mode (A/Z pitch, ,/. yaw)
        \\  D                  Toggle Demo Mode
        \\  P                  Pause / Resume
        \\  S                  Mute / Unmute Paula SFX
        \\  F                  Toggle Fullscreen
        \\  Esc                Quit
        \\
    , .{});
}

fn runHeadless(allocator: std.mem.Allocator, io: std.Io, cfg: Config) !void {
    const frames = cfg.max_frames orelse 120;
    const game = try allocator.create(engine.Game);
    defer allocator.destroy(game);
    game.initInPlace();
    if (cfg.start_demo) {
        game.startNewGame(true);
    } else if (cfg.start_play) {
        game.startNewGame(false);
    }

    const fb = try allocator.alloc(u32, engine.NATIVE_W * engine.NATIVE_H);
    defer allocator.free(fb);
    var audio_buf: [engine.AUDIO_SAMPLES_PER_VBL * 2]i16 = undefined;

    const t0 = std.Io.Clock.awake.now(io);
    var audio_sum: i64 = 0;
    for (0..frames) |_| {
        game.stepFrame(.{});
        game.audio.mixVbl(&audio_buf);
        game.audio.mixVbl(&audio_buf);
        audio_sum +%= audio_buf[0];
        game.renderer.blitToXrgb8888(fb);
    }
    const t1 = std.Io.Clock.awake.now(io);
    const elapsed_ns = @max(@as(i96, 1), t0.durationTo(t1).nanoseconds);
    const elapsed_ms = @as(f64, @floatFromInt(elapsed_ns)) / 1_000_000.0;
    const fps = (@as(f64, @floatFromInt(frames)) * 1000.0) / elapsed_ms;

    if (cfg.dump_ppm) |path| {
        const fd = std.c.open(path.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, @as(std.c.mode_t, 0o644));
        if (fd < 0) return error.OpenFailed;
        defer _ = std.c.close(fd);
        const hdr = "P6\n320 200\n255\n";
        _ = std.c.write(fd, hdr.ptr, hdr.len);
        var rgb: [engine.NATIVE_W * engine.NATIVE_H * 3]u8 = undefined;
        for (fb, 0..) |px, idx| {
            rgb[idx * 3 + 0] = @truncate(px >> 16);
            rgb[idx * 3 + 1] = @truncate(px >> 8);
            rgb[idx * 3 + 2] = @truncate(px);
        }
        var written: usize = 0;
        while (written < rgb.len) {
            const rc = std.c.write(fd, @ptrCast(&rgb[written]), rgb.len - written);
            if (rc <= 0) break;
            written += @intCast(rc);
        }
    }

    std.debug.print(
        "Headless Virus ({s}): {d} frames in {d:.2} ms ({d:.1} FPS) | score={d} enemies={d} particles={d} audio={d}\n",
        .{ @tagName(game.mode), frames, elapsed_ms, fps, game.score, game.enemy_count, game.particle_count, audio_sum },
    );
}

fn runDesktopSdl3(allocator: std.mem.Allocator, io: std.Io, cfg: Config) !void {
    if (builtin.os.tag != .macos and builtin.os.tag != .linux) return;
    const sdl = @import("platform/macos_sdl3.zig");

    var display = try sdl.Display.init(
        allocator,
        engine.NATIVE_W,
        engine.NATIVE_H,
        960,
        720,
        engine.AUDIO_SAMPLE_RATE,
        !cfg.no_audio,
        "Virus (Zarch, 1988) [Native Zig/macOS]",
    );
    defer display.deinit();

    const game = try allocator.create(engine.Game);
    defer allocator.destroy(game);
    game.initInPlace();
    if (cfg.start_demo) {
        game.startNewGame(true);
    } else if (cfg.start_play) {
        game.startNewGame(false);
    }

    var audio_tick_buf: [engine.AUDIO_SAMPLES_PER_VBL * 2]i16 = undefined;
    const pal_period_ns: i96 = @divTrunc(@as(i96, std.time.ns_per_s), @as(i96, engine.PAL_VBL_HZ));
    const target_audio_bytes: usize = engine.AUDIO_SAMPLES_PER_VBL * 2 * @sizeOf(i16) * 4;

    var prev_time = std.Io.Clock.awake.now(io);
    var vbl_accum_ns: i96 = 0;
    var vbl_count: u64 = 0;
    var game_frames: u64 = 0;
    var user_ungrabbed = false;

    if (!cfg.no_audio) {
        for (0..2) |_| {
            game.audio.mixVbl(&audio_tick_buf);
            display.queueAudio(&audio_tick_buf);
        }
    }

    main_loop: while (true) {
        if (cfg.max_frames) |lim| {
            if (game_frames >= lim) break;
        }

        const cmd = display.pollEvents();
        switch (cmd) {
            .quit => break :main_loop,
            .toggle_pause => {
                if (game.mode == .playing) {
                    game.paused = !game.paused;
                    if (game.paused) game.audio.stopAll();
                }
            },
            .toggle_mute => {
                display.muted = !display.muted;
                game.audio.muted = display.muted;
                if (display.muted) game.audio.stopAll();
            },
            .toggle_demo => {
                if (game.mode == .playing) {
                    game.demo_mode = !game.demo_mode;
                }
            },
            .toggle_mouse_grab => {
                user_ungrabbed = !user_ungrabbed;
                display.setMouseGrab(!user_ungrabbed and game.mode == .playing and !game.paused and !game.demo_mode);
            },
            .none => {},
        }

        // Auto-capture relative mouse during active non-demo gameplay
        const want_grab = !user_ungrabbed and game.mode == .playing and !game.paused and !game.demo_mode and !game.keyboard_mode;
        display.setMouseGrab(want_grab);

        const now = std.Io.Clock.awake.now(io);
        const dt_ns = @min(@max(prev_time.durationTo(now).nanoseconds, @as(i96, 0)), pal_period_ns * 6);
        prev_time = now;
        vbl_accum_ns += dt_ns;

        var stepped = false;
        while (vbl_accum_ns >= pal_period_ns) {
            vbl_accum_ns -= pal_period_ns;
            vbl_count += 1;

            // Step game simulation at 25 Hz (every 2nd 50 Hz PAL VBL — authentic Amiga 500 pace)
            if ((vbl_count & 1) == 0) {
                const inp = display.consumeInput();
                game.stepFrame(inp);
                game_frames += 1;
                stepped = true;
            }

            // Step Paula audio at exact 50 Hz PAL VBL
            if (!cfg.no_audio) {
                game.audio.mixVbl(&audio_tick_buf);
                display.queueAudio(&audio_tick_buf);
            }
        }

        if (!cfg.no_audio and display.queuedAudioBytes() < target_audio_bytes / 2) {
            game.audio.mixVbl(&audio_tick_buf);
            display.queueAudio(&audio_tick_buf);
        }

        if (stepped or game_frames == 0) {
            game.renderer.blitToXrgb8888(display.backbuffer);
            try display.present();
        }
    }
}

//! macOS (and desktop) display, real-time Paula audio, and mouse/keyboard backend built on SDL3.

const std = @import("std");
const c = @import("sdl3");
const engine = @import("engine");

pub const UiCommand = enum {
    none,
    quit,
    toggle_pause,
    toggle_mute,
    toggle_demo,
    toggle_mouse_grab,
};

pub const Display = struct {
    window: *c.SDL_Window,
    renderer: *c.SDL_Renderer,
    texture: *c.SDL_Texture,
    audio_stream: ?*c.SDL_AudioStream,
    tex_w: usize,
    tex_h: usize,
    backbuffer: []u32,
    allocator: std.mem.Allocator,
    muted: bool = false,
    fullscreen: bool = false,
    mouse_grabbed: bool = false,

    // Accumulated sub-pixel mouse motion for smooth modern trackpad/mouse feel
    mouse_acc_x: f32 = 0,
    mouse_acc_y: f32 = 0,

    // Held input states
    lmb: bool = false,
    rmb: bool = false,
    key_pitch_up: bool = false,
    key_pitch_dn: bool = false,
    key_yaw_l: bool = false,
    key_yaw_r: bool = false,
    key_thrust: bool = false,
    key_fire: bool = false,
    key_missile: bool = false,
    key_space: bool = false,
    key_demo_edge: bool = false,
    key_kbd_edge: bool = false,

    pub fn init(
        allocator: std.mem.Allocator,
        tex_w: usize,
        tex_h: usize,
        win_w: usize,
        win_h: usize,
        sample_rate: u32,
        enable_audio: bool,
        title: [*:0]const u8,
    ) !Display {
        const init_flags: u32 = c.SDL_INIT_VIDEO | (if (enable_audio) c.SDL_INIT_AUDIO else 0);
        if (!c.SDL_Init(init_flags)) {
            std.log.err("SDL_Init failed: {s}", .{c.SDL_GetError()});
            return error.SdlInitFailed;
        }
        errdefer c.SDL_Quit();

        const window = c.SDL_CreateWindow(
            title,
            @intCast(win_w),
            @intCast(win_h),
            c.SDL_WINDOW_RESIZABLE,
        ) orelse {
            std.log.err("SDL_CreateWindow failed: {s}", .{c.SDL_GetError()});
            return error.SdlWindowFailed;
        };
        errdefer c.SDL_DestroyWindow(window);

        const renderer = c.SDL_CreateRenderer(window, null) orelse {
            std.log.err("SDL_CreateRenderer failed: {s}", .{c.SDL_GetError()});
            return error.SdlRendererFailed;
        };
        errdefer c.SDL_DestroyRenderer(renderer);

        _ = c.SDL_SetRenderVSync(renderer, 1);
        _ = c.SDL_SetRenderDrawColor(renderer, 0, 0, 0, 255);
        _ = c.SDL_SetRenderLogicalPresentation(
            renderer,
            @intCast(win_w),
            @intCast(win_h),
            c.SDL_LOGICAL_PRESENTATION_LETTERBOX,
        );

        const texture = c.SDL_CreateTexture(
            renderer,
            c.SDL_PIXELFORMAT_XRGB8888,
            c.SDL_TEXTUREACCESS_STREAMING,
            @intCast(tex_w),
            @intCast(tex_h),
        ) orelse {
            std.log.err("SDL_CreateTexture failed: {s}", .{c.SDL_GetError()});
            return error.SdlTextureFailed;
        };
        errdefer c.SDL_DestroyTexture(texture);

        _ = c.SDL_SetTextureScaleMode(texture, c.SDL_SCALEMODE_NEAREST);

        var audio_stream: ?*c.SDL_AudioStream = null;
        if (enable_audio) {
            const spec: c.SDL_AudioSpec = .{
                .format = c.SDL_AUDIO_S16,
                .channels = 2,
                .freq = @intCast(sample_rate),
            };
            audio_stream = c.SDL_OpenAudioDeviceStream(
                c.SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK,
                &spec,
                null,
                null,
            );
            if (audio_stream) |stream| {
                _ = c.SDL_ResumeAudioStreamDevice(stream);
            } else {
                std.log.warn("SDL audio unavailable ({s}); continuing muted", .{c.SDL_GetError()});
            }
        }
        errdefer if (audio_stream) |stream| c.SDL_DestroyAudioStream(stream);

        const backbuffer = try allocator.alloc(u32, tex_w * tex_h);
        @memset(backbuffer, 0xFF00_0000);

        return .{
            .window = window,
            .renderer = renderer,
            .texture = texture,
            .audio_stream = audio_stream,
            .tex_w = tex_w,
            .tex_h = tex_h,
            .backbuffer = backbuffer,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Display) void {
        self.setMouseGrab(false);
        self.allocator.free(self.backbuffer);
        if (self.audio_stream) |stream| c.SDL_DestroyAudioStream(stream);
        c.SDL_DestroyTexture(self.texture);
        c.SDL_DestroyRenderer(self.renderer);
        c.SDL_DestroyWindow(self.window);
        c.SDL_Quit();
    }

    pub fn setTitle(self: *Display, title: [*:0]const u8) void {
        _ = c.SDL_SetWindowTitle(self.window, title);
    }

    pub fn setMouseGrab(self: *Display, grab: bool) void {
        if (self.mouse_grabbed == grab) return;
        if (c.SDL_SetWindowRelativeMouseMode(self.window, grab)) {
            self.mouse_grabbed = grab;
        }
    }

    pub fn toggleFullscreen(self: *Display) void {
        const next_fs = !self.fullscreen;
        if (c.SDL_SetWindowFullscreen(self.window, next_fs)) {
            self.fullscreen = next_fs;
        }
    }

    pub fn queuedAudioBytes(self: *const Display) usize {
        if (self.audio_stream) |stream| {
            const q = c.SDL_GetAudioStreamQueued(stream);
            return if (q > 0) @intCast(q) else 0;
        }
        return 0;
    }

    pub fn queueAudio(self: *Display, pcm_stereo: []const i16) void {
        if (self.audio_stream) |stream| {
            if (self.muted) {
                var zeros: [2048]i16 = @splat(0);
                var rem = pcm_stereo.len;
                while (rem > 0) {
                    const n = @min(rem, zeros.len);
                    const zbytes = std.mem.sliceAsBytes(zeros[0..n]);
                    _ = c.SDL_PutAudioStreamData(stream, zbytes.ptr, @intCast(zbytes.len));
                    rem -= n;
                }
                return;
            }
            const bytes = std.mem.sliceAsBytes(pcm_stereo);
            _ = c.SDL_PutAudioStreamData(stream, bytes.ptr, @intCast(bytes.len));
        }
    }

    pub fn pollEvents(self: *Display) UiCommand {
        var cmd: UiCommand = .none;
        var ev: c.SDL_Event = undefined;
        while (c.SDL_PollEvent(&ev)) {
            switch (ev.type) {
                c.SDL_EVENT_QUIT => return .quit,
                c.SDL_EVENT_MOUSE_MOTION => {
                    // Scale down high-DPI macOS mouse/trackpad deltas for authentic Amiga feel
                    self.mouse_acc_x += ev.motion.xrel * 0.45;
                    self.mouse_acc_y += ev.motion.yrel * 0.45;
                },
                c.SDL_EVENT_MOUSE_BUTTON_DOWN => {
                    if (ev.button.button == c.SDL_BUTTON_LEFT) self.lmb = true;
                    if (ev.button.button == c.SDL_BUTTON_RIGHT) self.rmb = true;
                    if (ev.button.button == c.SDL_BUTTON_MIDDLE) self.key_missile = true;
                },
                c.SDL_EVENT_MOUSE_BUTTON_UP => {
                    if (ev.button.button == c.SDL_BUTTON_LEFT) self.lmb = false;
                    if (ev.button.button == c.SDL_BUTTON_RIGHT) self.rmb = false;
                    if (ev.button.button == c.SDL_BUTTON_MIDDLE) self.key_missile = false;
                },
                c.SDL_EVENT_KEY_DOWN => {
                    const down = true;
                    if (!ev.key.repeat) {
                        switch (ev.key.key) {
                            c.SDLK_ESCAPE => return .quit,
                            c.SDLK_F => self.toggleFullscreen(),
                            c.SDLK_P => cmd = .toggle_pause,
                            c.SDLK_S => cmd = .toggle_mute,
                            c.SDLK_D => {
                                self.key_demo_edge = true;
                                cmd = .toggle_demo;
                            },
                            c.SDLK_K => self.key_kbd_edge = true,
                            c.SDLK_TAB => cmd = .toggle_mouse_grab,
                            else => {},
                        }
                    }
                    self.setKey(ev.key.key, down);
                },
                c.SDL_EVENT_KEY_UP => {
                    self.setKey(ev.key.key, false);
                },
                else => {},
            }
        }
        return cmd;
    }

    fn setKey(self: *Display, key: c.SDL_Keycode, down: bool) void {
        switch (key) {
            c.SDLK_A, c.SDLK_UP => self.key_pitch_up = down,
            c.SDLK_Z, c.SDLK_DOWN => self.key_pitch_dn = down,
            c.SDLK_COMMA, c.SDLK_LEFT => self.key_yaw_l = down,
            c.SDLK_PERIOD, c.SDLK_RIGHT => self.key_yaw_r = down,
            c.SDLK_SLASH, c.SDLK_LSHIFT, c.SDLK_RSHIFT => self.key_thrust = down,
            c.SDLK_LCTRL, c.SDLK_RCTRL, c.SDLK_X => self.key_fire = down,
            c.SDLK_M, c.SDLK_RETURN => self.key_missile = down,
            c.SDLK_SPACE => self.key_space = down,
            else => {},
        }
    }

    pub fn consumeInput(self: *Display) engine.InputState {
        const dx: i32 = @intFromFloat(self.mouse_acc_x);
        const dy: i32 = @intFromFloat(self.mouse_acc_y);
        self.mouse_acc_x -= @floatFromInt(dx);
        self.mouse_acc_y -= @floatFromInt(dy);

        const inp: engine.InputState = .{
            .mouse_dx = dx,
            .mouse_dy = dy,
            .lmb = self.lmb,
            .rmb = self.rmb,
            .key_pitch_up = self.key_pitch_up,
            .key_pitch_dn = self.key_pitch_dn,
            .key_yaw_l = self.key_yaw_l,
            .key_yaw_r = self.key_yaw_r,
            .key_thrust = self.key_thrust,
            .key_fire = self.key_fire,
            .key_missile = self.key_missile,
            .key_space = self.key_space,
            .key_demo = self.key_demo_edge,
            .key_keyboard_mode = self.key_kbd_edge,
        };
        self.key_demo_edge = false;
        self.key_kbd_edge = false;
        return inp;
    }

    pub fn present(self: *Display) !void {
        const pitch: c_int = @intCast(self.tex_w * @sizeOf(u32));
        if (!c.SDL_UpdateTexture(self.texture, null, self.backbuffer.ptr, pitch)) {
            std.log.err("SDL_UpdateTexture failed: {s}", .{c.SDL_GetError()});
            return error.SdlPresentFailed;
        }
        _ = c.SDL_RenderClear(self.renderer);
        _ = c.SDL_RenderTexture(self.renderer, self.texture, null, null);
        _ = c.SDL_RenderPresent(self.renderer);
    }
};

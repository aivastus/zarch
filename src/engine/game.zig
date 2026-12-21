//! Complete David Braben's Virus (1988) Game Engine:
//!   - Title Screen -> Spinning Lander Attract/Menu -> Gameplay -> Wave Tally -> Game Over -> High Scores
//!   - Exact Lander flight model, polar mouse + keyboard controls, fuel, ceiling, landing/refueling
//!   - All 7 enemy AI classes (Seeder, Pest, Mutant -> Super-Mutant, Fighter, Bomber, Attractor, Mothership)
//!     plus Mini-Drones, Player Homing Missiles, Jumping Water Fish, and Virus Bombs
//!   - Full particle system (bullets, thrust, smoke, debris, explosions, splashes, virus droplets, floating score popups)

const std = @import("std");
const assets = @import("assets.zig");
const audio_mod = @import("audio.zig");
const math = @import("math.zig");
const render_mod = @import("render.zig");
const terrain_mod = @import("terrain.zig");

pub const GameMode = enum {
    title_splash,
    menu_lander,
    playing,
    dying,
    wave_clear,
    game_over,
    high_scores,
};

pub const InputState = struct {
    mouse_dx: i32 = 0,
    mouse_dy: i32 = 0,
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
    key_demo: bool = false,
    key_keyboard_mode: bool = false,
};

pub const ParticleKind = enum {
    exhaust,
    splash,
    player_bullet,
    enemy_bullet,
    explosion_ember,
    smoke,
    air_dust,
    virus_drop,
    virus_bomb,
    debris_3d,
    fish_r,
    fish_l,
    score_popup,
};

const Particle = struct {
    kind: ParticleKind,
    x: i16,
    y: i16,
    z: i16,
    vx: i16,
    vy: i16,
    vz: i16,
    life: i16,
    value: i32 = 0,
};

pub const EnemyKind = enum(u8) {
    seeder = 0,
    pest = 1,
    mutant = 2,
    fighter = 3,
    bomber = 4,
    attractor = 5,
    mothership = 6,
    mini_drone = 7,
    missile = 8,
    super_mutant = 9,
};

const SeederState = enum(u8) {
    waiting,
    cruising,
    landing,
    seeding,
    takeoff,
};

const MutantState = enum(u8) {
    waiting,
    patrol,
    seek_tree,
    chase_player,
};

const Enemy = struct {
    kind: EnemyKind,
    x: i16,
    y: i16,
    z: i16,
    vx: i16,
    vy: i16,
    vz: i16,
    timer: i16, // spawn delay or state timer
    hp: i16 = 1,
    active: bool = false, // false while waiting for spawn timer
    hit_flag: bool = false,
    instant_kill: bool = false,
    can_mutate: bool = false,
    damaged: bool = false,
    seeder_state: SeederState = .waiting,
    mutant_state: MutantState = .waiting,
    // 3D steering state (pitch byte, yaw byte, pitch/yaw flags — matching $63b3c)
    steer_pitch: u8 = 0,
    steer_yaw: u8 = 0,
    steer_pitch_up: bool = false,
    steer_yaw_neg: bool = false,
    id: u32 = 0,
    target_id: u32 = 0,
};

const HighScoreEntry = struct {
    score: i32,
    name: [24]u8,
    name_len: usize,
};

const MAX_PARTICLES: usize = 375;
const MAX_ENEMIES: usize = 128;

pub const Game = struct {
    mode: GameMode = .title_splash,
    mode_timer: u32 = 0,

    prng: math.Prng = .{},
    terrain: terrain_mod.Terrain = .{},
    renderer: render_mod.Renderer = .{},
    audio: audio_mod.AudioEngine = .{},

    // Core gameplay counters
    frame: u16 = 0,
    wave: u16 = 0,
    score: i32 = 0,
    high_score: i32 = 20000,
    next_extra_life: i32 = 5000,
    lives: u16 = 3,
    missiles: u16 = 3,
    gravity: i16 = 3,
    fuel: u16 = 0x0E00,

    // Controls & demo flags
    mouse_x: i16 = 128,
    mouse_y: i16 = 128,
    keyboard_mode: bool = false,
    demo_mode: bool = false,
    paused: bool = false,
    missile_held: bool = false,
    fuel_warn_critical: bool = false,

    // Player lander state ($1060..$106b, $c9e2..$c9e8)
    lander_x: i16 = 0x0400,
    lander_y: i16 = 0x03CA,
    lander_z: i16 = 0x0400,
    lander_vx: i16 = 0,
    lander_vy: i16 = 0,
    lander_vz: i16 = 0,
    lander_pitch: u16 = 0,
    lander_yaw: u16 = 0,
    kbd_pitch: u16 = 0,
    kbd_yaw: u16 = 0,
    lander_mat: math.Mat3 = .{},
    lander_airborne: bool = false,
    lander_dead: bool = false,
    lander_killed_flag: bool = false,

    // Demo autopilot state ($1052, $3ca0d)
    demo_takeoff_ticks: u8 = 5,
    demo_steer_pitch: u8 = 0,
    demo_steer_yaw: u8 = 0,
    demo_pitch_up: bool = false,
    demo_yaw_neg: bool = false,
    demo_target_id: u32 = 0,
    next_enemy_id: u32 = 1,

    // Camera ($107e..$1082)
    cam_x: i16 = 0x0400,
    cam_y: i16 = 0x0200,
    cam_z: i16 = 0x0400,

    // Menu spinning lander state ($65d3e)
    menu_pitch: u16 = 0x4000,
    menu_yaw: u16 = 0x0800,
    menu_z: i16 = 0x3C00,
    menu_exiting: bool = false,

    // Wave summary tally state
    tally_infected: u32 = 0,
    tally_uninfected: u32 = 0,
    tally_bonus: u32 = 0,
    tally_remaining: i32 = 0,

    // Shared animated rotation matrices ($109c, $10ae, $10c0, $10d2)
    mat_spin_y: math.Mat3 = .{},
    mat_tumble: math.Mat3 = .{},
    mat_wobble: math.Mat3 = .{},
    mat_identity: math.Mat3 = .{},

    particles: [MAX_PARTICLES]Particle = undefined,
    particle_count: usize = 0,

    enemies: [MAX_ENEMIES]Enemy = undefined,
    enemy_count: usize = 0,

    high_scores: [10]HighScoreEntry = undefined,

    pub fn initInPlace(self: *Game) void {
        self.* = .{};
        self.renderer.init();
        self.mat_identity = math.Mat3.fromPitchYaw(0, 0);
        self.initHighScores();
        self.prng.reset();
        self.terrain.generate(0, &self.prng);
        self.spawnWave(0);
        self.mode = .title_splash;
        self.mode_timer = 0;
    }

    fn initHighScores(self: *Game) void {
        const defaults = [_]struct { s: i32, n: []const u8 }{
            .{ .s = 20000, .n = "--  Acceptable" },
            .{ .s = 10000, .n = "--  Mediocre" },
            .{ .s = 7500, .n = "--  Unsatisfactory" },
            .{ .s = 5000, .n = "--  Meagre" },
            .{ .s = 4000, .n = "--  Poor" },
            .{ .s = 3000, .n = "--  Very poor" },
            .{ .s = 2000, .n = "--  Pathetic" },
            .{ .s = 1000, .n = "--  No hope" },
            .{ .s = 500, .n = "--  Cabbage" },
            .{ .s = 0, .n = "--  Suicidal" },
        };
        for (defaults, 0..) |d, i| {
            var entry = HighScoreEntry{ .score = d.s, .name = @splat(0), .name_len = d.n.len };
            @memcpy(entry.name[0..d.n.len], d.n);
            self.high_scores[i] = entry;
        }
    }

    pub fn startNewGame(self: *Game, demo: bool) void {
        self.demo_mode = demo;
        self.paused = false;
        self.score = 0;
        self.next_extra_life = 5000;
        self.frame = 0;
        self.wave = 0;
        self.lives = 3;
        self.missiles = 3;
        self.gravity = 3;
        self.particle_count = 0;
        self.prng.reset();
        self.terrain.generate(0, &self.prng);
        self.spawnWave(0);
        self.resetLanderOnPad();
        self.renderer.setPaletteIndex(0);
        self.mode = .playing;
    }

    fn resetLanderOnPad(self: *Game) void {
        self.audio.stopAll();
        self.mouse_x = 128;
        self.mouse_y = 128;
        self.fuel = 0x0E00;
        self.lander_dead = false;
        self.lander_killed_flag = false;
        self.lander_airborne = false;
        self.fuel_warn_critical = false;
        self.lander_pitch = 0;
        self.lander_yaw = 0;
        self.kbd_pitch = 0;
        self.kbd_yaw = 0;
        self.lander_x = 0x0400;
        self.lander_y = 0x03CA;
        self.lander_z = 0x0400;
        self.lander_vx = 0;
        self.lander_vy = 0;
        self.lander_vz = 0;
        self.cam_x = 0x0400;
        self.cam_y = 0x0200;
        self.cam_z = 0x0400;
        self.demo_takeoff_ticks = 5;
        self.demo_steer_pitch = 0;
        self.demo_steer_yaw = 0;
        self.demo_pitch_up = false;
        self.demo_yaw_neg = false;
        self.lander_mat = math.Mat3.fromPitchYaw(0, 0);
    }

    /// Exact port of SUB_61E24: spawns all enemy groups for wave `w` and updates gravity & world map.
    fn spawnWave(self: *Game, w: u16) void {
        self.enemy_count = 0;
        const gcount = assets.getWaveGroupCount(w);
        for (0..gcount) |gi| {
            const g = assets.getWaveGroup(w, gi);
            var delay = g.delay_start;
            for (0..g.count) |_| {
                const sh: u4 = @intCast(@min(g.vel_shift, 15));
                const vx: i16 = self.prng.nextWord() >> sh;
                const vz: i16 = self.prng.nextWord() >> sh;
                const wx: i16 = self.prng.nextWord();
                const wz: i16 = self.prng.nextWord();
                const kind: EnemyKind = @enumFromInt(@as(u8, @intCast(g.enemy_kind)));
                self.addEnemy(.{
                    .kind = kind,
                    .x = wx,
                    .y = @bitCast(@as(u16, 0xF100)),
                    .z = wz,
                    .vx = vx,
                    .vy = 0,
                    .vz = vz,
                    .timer = @intCast(delay),
                    .active = false,
                });
                delay +%= g.delay_step;
            }
        }

        // Gravity scales with wave ($61ed6..$61f1c)
        self.gravity = 3;
        if (w >= 2) self.gravity = 4;
        if (w >= 4) self.gravity = 5;
        if (w >= 6) self.gravity = 6;

        // World map changes at wave 4 (map 1) and wave 9 (map 2) ($61efa, $61f1c)
        if (w == 4) self.terrain.generate(1, &self.prng);
        if (w == 9) self.terrain.generate(2, &self.prng);
    }

    fn addEnemy(self: *Game, e_in: Enemy) void {
        if (self.enemy_count < MAX_ENEMIES) {
            var e = e_in;
            if (e.id == 0) {
                e.id = self.next_enemy_id;
                self.next_enemy_id +%= 1;
                if (self.next_enemy_id == 0) self.next_enemy_id = 1;
            }
            self.enemies[self.enemy_count] = e;
            self.enemy_count += 1;
        }
    }

    fn enemyIndexById(self: *const Game, id: u32) ?usize {
        if (id == 0) return null;
        for (0..self.enemy_count) |i| {
            const e = self.enemies[i];
            if (e.id == id and e.active and e.kind != .missile) return i;
        }
        return null;
    }

    fn addParticle(self: *Game, p: Particle) void {
        if (self.particle_count < MAX_PARTICLES) {
            self.particles[self.particle_count] = p;
            self.particle_count += 1;
        }
    }

    fn addScore(self: *Game, pts: i32, popup_pos: ?[3]i16) void {
        self.score += pts;
        if (self.score > self.high_score and !self.demo_mode) {
            self.high_score = self.score;
        }
        if (self.score >= self.next_extra_life) {
            self.next_extra_life += 5000;
            self.lives += 1;
            self.missiles += 1;
            self.audio.playSfx(0x20);
        }
        if (popup_pos) |pos| {
            self.addParticle(.{
                .kind = .score_popup,
                .x = pos[0],
                .y = pos[1],
                .z = pos[2],
                .vx = 0,
                .vy = -12,
                .vz = 0,
                .life = 14,
                .value = pts,
            });
        }
    }

    /// Main fixed-rate simulation & render tick (25 Hz game logic = every 2nd PAL VBL).
    pub fn stepFrame(self: *Game, inp: InputState) void {
        // Apply relative mouse motion
        self.mouse_x = std.math.clamp(self.mouse_x + @as(i16, @intCast(std.math.clamp(inp.mouse_dx, -64, 64))), 1, 255);
        self.mouse_y = std.math.clamp(self.mouse_y + @as(i16, @intCast(std.math.clamp(inp.mouse_dy, -64, 64))), 1, 255);

        if (inp.key_keyboard_mode) self.keyboard_mode = !self.keyboard_mode;

        switch (self.mode) {
            .title_splash => self.stepTitleSplash(inp),
            .menu_lander => self.stepMenuLander(inp),
            .playing => self.stepPlaying(inp),
            .dying => self.stepDying(inp),
            .wave_clear => self.stepWaveClear(inp),
            .game_over => self.stepGameOver(inp),
            .high_scores => self.stepHighScores(inp),
        }
    }

    fn stepTitleSplash(self: *Game, inp: InputState) void {
        self.mode_timer += 1;
        // Fade in from black (palettes 10 -> 0) over first 14 ticks
        if (self.mode_timer < 12) {
            const step = 10 - @min(self.mode_timer, 10);
            self.renderer.setPaletteIndex(step);
        } else {
            self.renderer.setPaletteIndex(0);
        }
        self.renderer.drawTitleScreen();
        if (self.mode_timer > 18) {
            _ = self.renderer.drawText(80, 190, 15, "Press SPACE or CLICK to play");
        }

        if (self.mode_timer > 10 and (inp.lmb or inp.rmb or inp.key_space or inp.key_demo)) {
            if (inp.key_demo) {
                self.startNewGame(true);
            } else {
                self.mode = .menu_lander;
                self.mode_timer = 0;
                self.menu_pitch = 0x4000;
                self.menu_yaw = 0x0800;
                self.menu_z = 0x3C00;
                self.menu_exiting = false;
            }
        } else if (self.mode_timer > 120) {
            self.mode = .menu_lander;
            self.mode_timer = 0;
            self.menu_pitch = 0x4000;
            self.menu_yaw = 0x0800;
            self.menu_z = 0x3C00;
            self.menu_exiting = false;
        }
    }

    fn stepMenuLander(self: *Game, inp: InputState) void {
        self.mode_timer += 1;
        self.renderer.setPaletteIndex(0);
        self.renderer.clearAll();
        self.renderer.drawHudBar(self.score, self.high_score, self.wave, self.lives, self.missiles, true);
        _ = self.renderer.drawText(72, 4, 3, "VIRUS");
        _ = self.renderer.drawText(124, 4, 4, "(ZARCH)  -  David Braben 1988");

        if (self.menu_exiting) {
            self.menu_z +%= 0x0180;
            if (self.menu_z > 0x3200) {
                self.startNewGame(self.demo_mode);
                return;
            }
        } else {
            self.menu_z -%= 0x0080;
            if (self.menu_z < 0x04A0) self.menu_z = 0x04A0;
        }

        self.menu_pitch +%= 0x0500;
        self.menu_yaw +%= 0x0400;
        const m = math.Mat3.fromPitchYaw(self.menu_pitch, self.menu_yaw);
        self.renderer.drawModel(@intFromEnum(assets.ModelId.lander), m, 0, 0, self.menu_z, null, 0, 0, 0, false);

        _ = self.renderer.drawText(66, 152, 15, "LMB: Thrust   RMB: Fire   M: Missile");
        _ = self.renderer.drawText(54, 166, 7, "CLICK or SPACE to Start   D: Demo Mode");
        _ = self.renderer.drawText(66, 180, 5, "P: Pause   S: Mute   F: Fullscreen");

        if (!self.menu_exiting and self.mode_timer > 8) {
            if (inp.lmb or inp.rmb or inp.key_space) {
                self.demo_mode = false;
                self.menu_exiting = true;
            } else if (inp.key_demo or self.mode_timer > 300) {
                self.demo_mode = true;
                self.menu_exiting = true;
            }
        }
    }

    fn updateSharedMatrices(self: *Game) void {
        self.mat_spin_y = math.Mat3.fromPitchYaw(0, self.frame << 10);
        const a: u16 = self.frame << 11;
        self.mat_tumble = math.Mat3.fromPitchYaw(a, a << 1);
        const w_y: u16 = self.frame << 9;
        const w_p: u16 = @bitCast(math.sin16(w_y << 2) >> 2);
        self.mat_wobble = math.Mat3.fromPitchYaw(w_p, w_y);
    }

    fn stepPlaying(self: *Game, inp: InputState) void {
        if (self.paused) {
            self.renderWorldFrame();
            _ = self.renderer.drawText(132, 92, 15, "PAUSED");
            return;
        }

        // Exit demo mode on click or space
        if (self.demo_mode and (inp.lmb or inp.rmb or inp.key_space)) {
            self.startNewGame(false);
            return;
        }

        self.frame +%= 1;
        self.updateSharedMatrices();
        self.renderer.clearBins();
        self.renderer.lander_ground_hit = false;

        self.updateParticles();
        self.updatePlayer(inp);
        self.updateEnemies();
        self.terrain.updateMutatedQueue();

        // Check if player died
        if (self.lander_dead or self.lander_killed_flag or self.renderer.lander_ground_hit) {
            self.triggerPlayerDeath();
            return;
        }

        // Check wave completion ($61f32: no active non-waiting-pest enemies left)
        if (self.isWaveCleared()) {
            self.beginWaveClear();
            return;
        }

        self.renderWorldFrame();
    }

    fn renderWorldFrame(self: *Game) void {
        self.renderer.clearViewport();
        self.renderer.renderLandscapeAndBins(
            &self.terrain,
            self.cam_x,
            self.cam_y,
            self.cam_z,
            self.frame,
            &self.prng,
        );

        // Draw floating score popups on top of 3D view
        for (self.particles[0..self.particle_count]) |p| {
            if (p.kind == .score_popup) {
                const rx: i16 = p.x -% self.cam_x;
                const ry: i16 = p.y -% self.cam_y;
                const rz: i16 = (p.z -% self.cam_z) +% 0x0E00;
                if (rz > 0x0200 and rz < 0x1600) {
                    const sc = render_mod.Renderer.project(rx, ry, rz);
                    var buf: [16]u8 = undefined;
                    const s = std.fmt.bufPrint(&buf, "{d}", .{p.value}) catch "";
                    _ = self.renderer.drawText(sc.x, sc.y + @as(i32, @intCast(render_mod.HUD_HEIGHT)), 15, s);
                }
            }
        }

        // Add player blip (white) to radar and draw radar + gauges + HUD bar
        self.renderer.addRadarBlip(@bitCast(self.lander_x), @bitCast(self.lander_z), 15);
        self.renderer.drawRadarAndGauges(&self.terrain, self.fuel, self.lander_y, self.frame, self.lander_airborne);
        self.renderer.drawHudBar(self.score, self.high_score, self.wave, self.lives, self.missiles, false);

        if (self.demo_mode) {
            _ = self.renderer.drawText(118, 188, 7, "DEMO - CLICK TO PLAY");
        }
    }

    fn triggerPlayerDeath(self: *Game) void {
        self.lander_dead = true;
        self.lander_killed_flag = false;
        self.lander_airborne = true;
        self.fuel = 0;
        self.spawnBigExplosion(self.lander_x, self.lander_y, self.lander_z);
        self.mode = .dying;
        self.mode_timer = 0;
    }

    fn stepDying(self: *Game, inp: InputState) void {
        self.frame +%= 1;
        self.mode_timer += 1;
        self.updateSharedMatrices();
        self.renderer.clearBins();
        self.updateParticles();
        self.updateEnemies();
        self.renderWorldFrame();

        if (self.lives <= 1 and self.mode_timer >= 16) {
            _ = self.renderer.drawText(128, 96, 15, "GAME OVER");
        }

        if (self.mode_timer >= 50 or (self.mode_timer >= 12 and inp.key_space)) {
            if (self.lives > 0) self.lives -= 1;
            if (self.lives == 0) {
                self.audio.stopAll();
                self.mode = .game_over;
                self.mode_timer = 0;
                self.renderer.setPaletteIndex(3);
                self.renderer.dimWhiteViewport();
            } else {
                self.resetLanderOnPad();
                self.mode = .playing;
            }
        }
    }

    fn isWaveCleared(self: *const Game) bool {
        for (self.enemies[0..self.enemy_count]) |e| {
            // $61f48: unspawned Pest ($62a00) does not prevent wave clear
            if (e.kind == .pest and !e.active) continue;
            if (e.kind == .missile) continue;
            return false;
        }
        return true;
    }

    fn beginWaveClear(self: *Game) void {
        self.audio.stopAll();
        self.audio.playSfx(0x28);
        self.audio.playSfx(0x2B);
        self.audio.playSfx(0x2E);

        self.wave += 1;
        self.tally_infected = self.terrain.countInfectedTiles();
        const total = self.terrain.totalLandEstimate();
        self.tally_uninfected = if (total > self.tally_infected) total - self.tally_infected else 0;
        var bonus: u32 = if (self.tally_uninfected > self.tally_infected) self.tally_uninfected - self.tally_infected else 0;
        bonus >>= 2;
        if (self.wave <= 4) {
            const sh: u5 = @intCast(4 - self.wave);
            bonus >>= sh;
        }
        self.tally_bonus = bonus;
        self.tally_remaining = @intCast(bonus);
        self.mode = .wave_clear;
        self.mode_timer = 0;
        self.renderer.setPaletteIndex(3);
    }

    fn stepWaveClear(self: *Game, inp: InputState) void {
        self.mode_timer += 1;
        if (self.tally_remaining > 0) {
            const step = @min(self.tally_remaining, 16);
            self.addScore(step, null);
            self.tally_remaining -= step;
        }

        self.renderer.clearViewport();
        self.renderer.drawHudBar(self.score, self.high_score, self.wave - 1, self.lives, self.missiles, false);
        var buf: [64]u8 = undefined;
        const t1 = std.fmt.bufPrint(&buf, "Attack Wave {d} Completed", .{self.wave}) catch "";
        _ = self.renderer.drawText(88, 76, 15, t1);
        const t2 = std.fmt.bufPrint(&buf, "Infected:   {d}", .{self.tally_infected}) catch "";
        _ = self.renderer.drawText(88, 100, 3, t2);
        const t3 = std.fmt.bufPrint(&buf, "Uninfected: {d}", .{self.tally_uninfected}) catch "";
        _ = self.renderer.drawText(88, 114, 2, t3);
        const t4 = std.fmt.bufPrint(&buf, "Bonus:      {d}", .{self.tally_bonus}) catch "";
        _ = self.renderer.drawText(88, 134, 7, t4);

        if (self.tally_remaining <= 0) {
            _ = self.renderer.drawText(76, 164, 15, "<Press SPACE or CLICK>");
            if (self.mode_timer > 40 and (inp.lmb or inp.rmb or inp.key_space or self.demo_mode)) {
                self.spawnWave(self.wave);
                self.resetLanderOnPad();
                self.renderer.setPaletteIndex(0);
                self.mode = .playing;
            }
        }
    }

    fn stepGameOver(self: *Game, inp: InputState) void {
        self.mode_timer += 1;
        _ = self.renderer.drawText(128, 96, 15, "GAME OVER");
        _ = self.renderer.drawText(76, 174, 15, "<Press SPACE or CLICK>");
        if (self.mode_timer > 25 and (inp.lmb or inp.rmb or inp.key_space or self.mode_timer > 100)) {
            self.insertHighScore();
            self.mode = .high_scores;
            self.mode_timer = 0;
        }
    }

    fn insertHighScore(self: *Game) void {
        if (self.demo_mode or self.score <= self.high_scores[9].score) return;
        var pos: usize = 9;
        while (pos > 0 and self.score > self.high_scores[pos - 1].score) : (pos -= 1) {
            self.high_scores[pos] = self.high_scores[pos - 1];
        }
        var entry = HighScoreEntry{ .score = self.score, .name = @splat(0), .name_len = 6 };
        @memcpy(entry.name[0..6], "PLAYER");
        self.high_scores[pos] = entry;
    }

    fn stepHighScores(self: *Game, inp: InputState) void {
        self.mode_timer += 1;
        self.renderer.setPaletteIndex(3);
        self.renderer.drawTitleScreen();
        self.renderer.dimWhiteViewport();
        _ = self.renderer.drawText(4, 42, 15, "Scores which I have deigned to take note of:");
        var buf: [32]u8 = undefined;
        for (self.high_scores, 0..) |e, i| {
            const y: i32 = 64 + @as(i32, @intCast(i)) * 10;
            const s = std.fmt.bufPrint(&buf, "{d:>6}", .{e.score}) catch "";
            _ = self.renderer.drawText(56, y, 7, s);
            _ = self.renderer.drawText(130, y, 15, e.name[0..e.name_len]);
        }
        _ = self.renderer.drawText(76, 178, 15, "<Press SPACE or CLICK>");

        if (self.mode_timer > 25 and (inp.lmb or inp.rmb or inp.key_space or self.mode_timer > 180)) {
            self.renderer.setPaletteIndex(0);
            self.mode = .title_splash;
            self.mode_timer = 0;
        }
    }

    // =========================================================================
    // Player Lander Controls & Physics (SUB_66718 / SUB_66600 / SUB_664E2)
    // =========================================================================

    fn updatePlayer(self: *Game, inp: InputState) void {
        var target_pitch: u16 = 0;
        var target_yaw: u16 = 0;
        var thrust = false;
        var fire = false;

        if (self.demo_mode) {
            const d = self.computeDemoInput();
            target_pitch = d.pitch;
            target_yaw = d.yaw;
            thrust = d.thrust;
            fire = d.fire;
        } else if (self.keyboard_mode) {
            if (inp.key_pitch_up) self.kbd_pitch = @min(self.kbd_pitch +% 0x0600, 0x7FFF);
            if (inp.key_pitch_dn) self.kbd_pitch = if (self.kbd_pitch > 0x0600) self.kbd_pitch - 0x0600 else 0;
            if (inp.key_yaw_l) self.kbd_yaw -%= 0x0C00;
            if (inp.key_yaw_r) self.kbd_yaw +%= 0x0C00;
            target_pitch = self.kbd_pitch;
            target_yaw = self.kbd_yaw;
            thrust = inp.key_thrust or inp.lmb;
            fire = inp.key_fire or inp.rmb;
        } else {
            const py = math.mouseToPitchYaw(self.mouse_x, self.mouse_y);
            target_pitch = py.pitch;
            target_yaw = py.yaw;
            thrust = inp.lmb or inp.key_thrust;
            fire = inp.rmb or inp.key_fire;
        }

        // Flight ceiling check ($6672a): no thrust above y < -14080 ($c900)
        if (self.lander_y < @as(i16, @bitCast(@as(u16, 0xC900)))) {
            thrust = false;
        }

        // Parked on launchpad -> refuel +25/frame up to $1000 ($66bce)
        if (!thrust and !self.lander_airborne) {
            self.mouse_x = 128;
            self.mouse_y = 128;
            self.kbd_pitch = 0;
            self.audio.playSfx(0x1D);
            self.fuel = @min(self.fuel + 25, 0x1000);
            self.lander_y = 0x03CA;
            self.lander_vy = -self.gravity;
            self.lander_mat = math.Mat3.fromPitchYaw(self.lander_pitch, self.lander_yaw);
            self.finishPlayerFrame(false);
            return;
        }

        self.lander_airborne = true;

        // Smooth attitude tracking ($66756..$6679e)
        self.lander_pitch = trackAngle(self.lander_pitch, target_pitch);
        self.lander_yaw = trackAngle(self.lander_yaw, target_yaw);
        self.lander_mat = math.Mat3.fromPitchYaw(self.lander_pitch, self.lander_yaw);

        // Air drag: v -= v >> 6 ($667c2..$667d2)
        self.lander_vx -%= self.lander_vx >> 6;
        self.lander_vy -%= self.lander_vy >> 6;
        self.lander_vz -%= self.lander_vz >> 6;

        // Thruster ($667d4..$6687c)
        if (thrust) {
            if (self.fuel >= 3) {
                self.fuel -= 3;
                self.audio.playSfx(5);
                self.audio.playSfx(0x36);
                const c1 = self.lander_mat.col1High();
                self.lander_vx -%= c1.x >> 3;
                self.lander_vy -%= c1.y >> 3;
                self.lander_vz -%= c1.z >> 3;

                // Spawn 5 exhaust particles ($6684e..$66876)
                const evx = c1.x +% (self.lander_vx >> 1);
                const evy = c1.y +% (self.lander_vy >> 1);
                const evz = c1.z +% (self.lander_vz >> 1);
                const ex = self.lander_x +% (self.lander_vx >> 1);
                const ey = self.lander_y +% (self.lander_vy >> 1);
                const ez = self.lander_z +% (self.lander_vz >> 1);
                for (0..5) |_| {
                    self.spawnJitteredParticle(.exhaust, ex, ey, ez, evx, evy, evz, 11, 6, 6);
                }
            } else {
                self.fuel = 0;
            }
        }

        // Low-fuel warning sirens ($64b90..$64cde)
        if (self.fuel == 0) {
            self.audio.playSfx(0x1D);
        } else if (self.fuel < 0x0155) {
            if (!self.fuel_warn_critical) {
                self.audio.playSfx(0x1D);
                self.fuel_warn_critical = true;
            }
            self.audio.playSfx(0x22);
        } else if (self.fuel <= 0x02AA) {
            self.fuel_warn_critical = false;
            self.audio.playSfx(0x19);
        }

        // Rapid-fire autocannon ($66880..$668f4)
        if (fire) {
            if (self.fuel >= 1) {
                self.fuel -= 1;
                self.audio.playSfx(10);
                if (self.score > 0) self.score -= 1; // Every round costs 1 point (clamped >= 0)
                const c0 = self.lander_mat.col0High();
                self.spawnJitteredParticle(
                    .player_bullet,
                    self.lander_x +% c0.x,
                    self.lander_y +% c0.y,
                    self.lander_z +% c0.z,
                    c0.x +% self.lander_vx,
                    c0.y +% self.lander_vy,
                    c0.z +% self.lander_vz,
                    14,
                    22,
                    0,
                );
            } else {
                self.fuel = 0;
            }
        }

        // Smart Homing Missile ($668f8..$66936)
        if (inp.key_missile and !self.demo_mode) {
            if (!self.missile_held and self.missiles > 0) {
                self.missiles -= 1;
                self.launchHomingMissile();
                self.missile_held = true;
            }
        } else {
            self.missile_held = false;
        }

        // Integrate position & gravity ($66936..$66946)
        self.lander_x +%= self.lander_vx;
        self.lander_y +%= self.lander_vy;
        self.lander_z +%= self.lander_vz;
        self.lander_vy +%= self.gravity;

        // Ground & scenery collision ($6694e..$66dcc)
        const gs = self.terrain.sampleExact(@bitCast(self.lander_x), @bitCast(self.lander_z));
        const clearance: i16 = (gs.height -% 0x0056) -% self.lander_y;
        if (clearance < 0) {
            // Hit ground: check safe landing on launchpad!
            const speed_sum: i32 = @as(i32, @intCast(@abs(self.lander_vx))) +
                @as(i32, self.lander_vy) +
                @as(i32, @intCast(@abs(self.lander_vz)));
            const ux: u16 = @bitCast(self.lander_x);
            const uz: u16 = @bitCast(self.lander_z);
            const pad_lim = self.terrain.padLimit();
            if (self.lander_vy <= 0x28 and speed_sum <= 0x28 and ux < pad_lim and uz < pad_lim) {
                // Safe landing!
                self.lander_y = 0x03CA;
                self.lander_vx = 0;
                self.lander_vy = 0;
                self.lander_vz = 0;
                self.lander_airborne = false;
            } else {
                self.lander_y -%= 0x0056;
                self.lander_killed_flag = true;
                return;
            }
        } else if (clearance <= 0x0170) {
            // Check scenery collision
            const tp = self.terrain.tilePtrAt(@bitCast(self.lander_x), @bitCast(self.lander_z));
            const obj = tp.* & 0x1F;
            if (obj != 0 and (obj & 0x10) == 0) {
                if ((obj & 0x0F) == 0x0B) {
                    self.terrain.blackoutRadarSector(@bitCast(self.lander_x), @bitCast(self.lander_z));
                }
                tp.* |= 0x10; // destroy scenery
                if ((tp.* & 0x20) != 0 and (obj & 0x0F) < 4) {
                    self.onMutatedTreeDestroyed(self.lander_x, self.lander_y, self.lander_z, true);
                }
                self.lander_killed_flag = true;
                return;
            }
        }

        self.finishPlayerFrame(true);
    }

    fn finishPlayerFrame(self: *Game, spawn_ambient: bool) void {
        // Update camera ($669dc..$66a10)
        self.cam_x = self.lander_x;
        self.cam_y = if (self.lander_y >= 0x0100) 0x0200 else self.lander_y +% 0x0100;
        self.cam_z = self.lander_z;

        const rel_x: i16 = self.lander_x -% self.cam_x;
        const rel_y: i16 = self.lander_y -% self.cam_y;
        const rel_z: i16 = (self.lander_z -% self.cam_z) +% 0x0E00;

        // Queue player lander model in depth bin ($66a18)
        self.renderer.pushBin(render_mod.Renderer.zToBin(rel_z), .{ .model_rot = .{
            .model_idx = @intFromEnum(assets.ModelId.lander),
            .mat = self.lander_mat,
            .rx = rel_x,
            .ry = rel_y,
            .rz = rel_z,
            .is_lander = true,
        } });

        if (!spawn_ambient) return;

        // High-altitude speed dust particles ($66a88..$66b3c) or water splashes/jumping fish ($66b3e..$66bca)
        if (self.lander_y < -0x0D00) {
            const count: usize = if (self.lander_y < -0x2600) 4 else if (self.lander_y < -0x1800) 3 else 2;
            for (0..count) |_| {
                const dx = self.lander_x +% (self.lander_vx << 3) +% (self.prng.nextWord() >> 4);
                const dy = self.lander_y +% (self.lander_vy << 3) +% (self.prng.nextWord() >> 4);
                const dz = self.lander_z +% (self.lander_vz << 3) +% (self.prng.nextWord() >> 4);
                self.addParticle(.{
                    .kind = .air_dust,
                    .x = dx,
                    .y = dy,
                    .z = dz,
                    .vx = 0,
                    .vy = 0,
                    .vz = 0,
                    .life = 30 + (@as(i16, @intCast(self.prng.nextU16() & 15))),
                });
            }
        } else if ((self.frame & 1) == 0) {
            const wx: i16 = self.lander_x +% (self.lander_vx << 3) +% (self.prng.nextWord() >> 5);
            const wz: i16 = self.lander_z +% (self.lander_vz << 3) +% (self.prng.nextWord() >> 5);
            const s = self.terrain.sampleCached(@bitCast(wx), @bitCast(wz));
            if (s.color == 8) {
                const r = self.prng.nextU16();
                if (r >= 0x0C00) {
                    for (0..3) |_| {
                        self.spawnJitteredParticle(.splash, wx, 0x0558, wz, 0, -5, 0, 11, 40, 0);
                    }
                } else {
                    const kind: ParticleKind = if ((r & 4) != 0) .fish_r else .fish_l;
                    const fvx: i16 = if (kind == .fish_r) 0x3C else -0x3C;
                    self.spawnJitteredParticle(kind, wx, 0x0558, wz, fvx, -0x14, 0, 11, 100, 2);
                }
            }
        }
    }

    fn trackAngle(cur: u16, target: u16) u16 {
        var diff: i16 = @bitCast(cur -% target);
        if (diff > 0x2800) diff = 0x2800;
        if (diff < -0x2800) diff = -0x2800;
        return cur -% @as(u16, @bitCast(diff >> 1));
    }

    fn findNearestEnemy(self: *const Game) ?usize {
        var best_idx: ?usize = null;
        var best_dist: u16 = 0x7FFF;
        for (self.enemies[0..self.enemy_count], 0..) |e, i| {
            if (!e.active or e.kind == .missile) continue;
            const d = math.manhattanDist(self.lander_x, self.lander_y, self.lander_z, e.x, e.y, e.z);
            if (d <= best_dist) {
                best_dist = d;
                best_idx = i;
            }
        }
        return best_idx;
    }

    fn launchHomingMissile(self: *Game) void {
        const target_id: u32 = if (self.findNearestEnemy()) |idx| self.enemies[idx].id else 0;
        const c0 = self.lander_mat.col0High();
        self.addEnemy(.{
            .kind = .missile,
            .x = self.lander_x +% c0.x +% c0.x,
            .y = self.lander_y +% c0.y +% c0.y,
            .z = self.lander_z +% c0.z +% c0.z,
            .vx = c0.x +% self.lander_vx,
            .vy = c0.y +% self.lander_vy,
            .vz = c0.z +% self.lander_vz,
            .timer = 120,
            .active = true,
            .steer_pitch = @truncate(self.lander_pitch >> 8),
            .steer_yaw = @truncate(self.lander_yaw >> 8),
            .target_id = target_id,
        });
    }

    /// Exact port of SUB_664E2: built-in Demo Mode autopilot!
    fn computeDemoInput(self: *Game) struct { pitch: u16, yaw: u16, thrust: bool, fire: bool } {
        if (self.demo_takeoff_ticks > 0) {
            self.demo_takeoff_ticks -= 1;
            return .{ .pitch = 0, .yaw = 0, .thrust = true, .fire = false };
        }
        var target_idx = self.enemyIndexById(self.demo_target_id);
        if (target_idx == null or (self.frame & 7) == 0) {
            if (self.findNearestEnemy()) |best| {
                self.demo_target_id = self.enemies[best].id;
                target_idx = best;
            } else {
                self.demo_target_id = 0;
                target_idx = null;
            }
        }
        var tx: i16 = 0x2000;
        var ty: i16 = 0x0100;
        var tz: i16 = 0x2000;
        if (target_idx) |idx| {
            const e = self.enemies[idx];
            tx = e.x +% (e.vx << 2) -% (self.lander_vx << 2);
            ty = e.y +% (e.vy << 2) -% (self.lander_vy << 2);
            tz = e.z +% (e.vz << 2) -% (self.lander_vz << 2);
        }

        const gs = self.terrain.sampleCached(@bitCast(self.lander_x), @bitCast(self.lander_z));
        self.steer3D(
            self.lander_x,
            self.lander_y,
            self.lander_z,
            tx,
            ty,
            tz,
            gs.height,
            &self.demo_steer_pitch,
            &self.demo_steer_yaw,
            &self.demo_pitch_up,
            &self.demo_yaw_neg,
            2,
            7,
        );

        const alt: i16 = gs.height -% self.lander_y;
        const dist = math.manhattanDist(self.lander_x, self.lander_y, self.lander_z, tx, ty, tz);
        var thrust = true;
        if (dist >= 0x3200 and alt >= 0x0600) thrust = false;
        if (self.demo_pitch_up) thrust = false;
        const fire = (dist < 0x0900);

        var pitch: u16 = @as(u16, self.demo_steer_pitch) << 8;
        const yaw: u16 = @as(u16, self.demo_steer_yaw) << 8;
        if (dist >= 0x2800) pitch = 0x2000;
        if (dist >= 0x5A00) {
            pitch = 0x3500;
            thrust = true;
        }
        const pred_alt: i16 = alt -% (self.lander_vy << 2);
        if (pred_alt <= 0x0400) {
            thrust = true;
            pitch = 0x0400;
        }
        return .{ .pitch = pitch, .yaw = yaw, .thrust = thrust, .fire = fire };
    }

    /// Exact port of SUB_63B3C / SUB_63E00: 3D dot-product steering toward (tx, ty, tz).
    fn steer3D(
        self: *const Game,
        px: i16,
        py: i16,
        pz: i16,
        tx: i16,
        ty: i16,
        tz: i16,
        ground_y: i16,
        pitch_b: *u8,
        yaw_b: *u8,
        pitch_up: *bool,
        yaw_neg: *bool,
        p_step: u8,
        y_step: u8,
    ) void {
        _ = self;
        const mat = math.Mat3.fromPitchYaw(@as(u16, pitch_b.*) << 8, @as(u16, yaw_b.*) << 8);
        const dx: i16 = (px -% tx) >> 1;
        const dy: i16 = (py -% ty) >> 1;
        const dz: i16 = (pz -% tz) >> 1;

        if ((ground_y -% py) >= 0x0200) {
            const dot1: i32 = @as(i32, math.mulQ15(mat.m[1] >> 1, dx)) +
                @as(i32, math.mulQ15(mat.m[4] >> 1, dy)) +
                @as(i32, math.mulQ15(mat.m[7] >> 1, dz));
            if (dot1 < 0) {
                pitch_up.* = true;
                pitch_b.* = @min(pitch_b.* +| p_step, 0x3F);
            } else {
                pitch_up.* = false;
                pitch_b.* = pitch_b.* -| p_step;
            }
        } else {
            pitch_up.* = false;
            pitch_b.* = pitch_b.* -| p_step;
        }

        const dot2: i32 = @as(i32, math.mulQ15(mat.m[2] >> 1, dx)) +
            @as(i32, math.mulQ15(mat.m[5] >> 1, dy)) +
            @as(i32, math.mulQ15(mat.m[8] >> 1, dz));
        if (dot2 < 0) {
            yaw_neg.* = true;
            yaw_b.* -%= y_step;
        } else {
            yaw_neg.* = false;
            yaw_b.* +%= y_step;
        }

        if (py < @as(i16, @bitCast(@as(u16, 0xC900)))) {
            pitch_up.* = true;
        }
    }

    // =========================================================================
    // Particles (SUB_60A1C .. SUB_619AF)
    // =========================================================================

    fn spawnJitteredParticle(
        self: *Game,
        kind: ParticleKind,
        x: i16,
        y: i16,
        z: i16,
        vx: i16,
        vy: i16,
        vz: i16,
        vel_shift: u4,
        base_life: i16,
        life_shift: u4,
    ) void {
        const jx: i16 = self.prng.nextWord() >> vel_shift;
        const jy: i16 = self.prng.nextWord() >> vel_shift;
        const jz: i16 = self.prng.nextWord() >> vel_shift;
        var life = base_life;
        if (life_shift > 0) {
            life +%= @intCast((self.prng.nextU16() & 0xFF) >> @as(u3, @truncate(life_shift)));
        }
        self.addParticle(.{
            .kind = kind,
            .x = x +% jx,
            .y = y +% jy,
            .z = z +% jz,
            .vx = vx +% jx,
            .vy = vy +% jy,
            .vz = vz +% jz,
            .life = life,
        });
    }

    fn spawnBigExplosion(self: *Game, x: i16, y: i16, z: i16) void {
        for (0..2) |_| self.spawnJitteredParticle(.debris_3d, x, y, z, 0, -10, 0, 10, 30, 3);
        for (0..30) |_| self.spawnJitteredParticle(.smoke, x, y, z, 0, -8, 0, 13, 10, 2);
        for (0..40) |_| self.spawnJitteredParticle(.explosion_ember, x, y, z, 0, -10, 0, 10, 15, 2);
        for (0..20) |_| self.spawnJitteredParticle(.exhaust, x, y, z, 0, 0, 0, 8, 6, 6);
        self.audio.playSfx(4);
    }

    fn spawnSmallHitExplosion(self: *Game, x: i16, y: i16, z: i16) void {
        self.spawnJitteredParticle(.smoke, x, y, z, 0, -8, 0, 13, 10, 2);
        for (0..4) |_| self.spawnJitteredParticle(.explosion_ember, x, y, z, 0, -10, 0, 10, 12, 4);
        for (0..2) |_| self.spawnJitteredParticle(.exhaust, x, y, z, 0, 0, 0, 8, 6, 6);
        self.audio.playSfx(2);
    }

    fn spawnVirusSpray(self: *Game, x: i16, y: i16, z: i16, vy: i16, count: usize) void {
        const dist = math.manhattanDist(x, y, z, self.lander_x, self.lander_y, self.lander_z);
        for (0..count) |_| {
            if (dist > 0x2300) {
                // Far from player: directly infect nearby ground tile ($61668)
                const ix: u16 = @bitCast(x +% (self.prng.nextWord() >> 4));
                const iz: u16 = @bitCast(z +% (self.prng.nextWord() >> 4));
                self.terrain.infectAt(ix, iz);
            } else {
                self.spawnJitteredParticle(.virus_drop, x, y, z, 0, vy, 0, 10, 128, 0);
            }
        }
    }

    fn onMutatedTreeDestroyed(self: *Game, x: i16, y: i16, z: i16, award_points: bool) void {
        if (award_points) {
            self.addScore(40, .{ x, y, z });
        }
        const dist = math.manhattanDist(x, y, z, self.lander_x, self.lander_y, self.lander_z);
        if (dist <= 0x3C00) self.audio.playSfxDist(0x14, dist);
        self.spawnVirusSpray(x, y, z, -0x2A, if (award_points) 70 else 40);

        // Mutate any nearby Mutant into Super-Mutant! ($6115e)
        for (self.enemies[0..self.enemy_count]) |*e| {
            if (!e.can_mutate) continue;
            const dx = @abs(@as(i32, e.x -% x));
            const dy = @abs(@as(i32, e.y -% y));
            const dz = @abs(@as(i32, e.z -% z));
            if (dx < 0x0800 and dy < 0x0800 and dz < 0x0800) {
                e.can_mutate = false;
                e.kind = .super_mutant;
            }
        }
    }

    fn updateParticles(self: *Game) void {
        var i: usize = 0;
        while (i < self.particle_count) {
            var p = &self.particles[i];
            p.life -= 1;
            if (p.life < 0) {
                self.particle_count -= 1;
                self.particles[i] = self.particles[self.particle_count];
                continue;
            }

            p.x +%= p.vx;
            p.y +%= p.vy;
            p.z +%= p.vz;

            var alive = true;
            switch (p.kind) {
                .exhaust => {
                    p.vy +%= self.gravity;
                    const s = self.terrain.sampleExact(@bitCast(p.x), @bitCast(p.z));
                    const col: u8 = switch (@as(u8, @intCast((@as(u16, @bitCast(p.life)) >> 1) & 7))) {
                        0, 1 => 3,
                        2 => 7,
                        else => 15,
                    };
                    if (p.y > s.height) {
                        if (s.color == 8) {
                            for (0..3) |_| self.spawnJitteredParticle(.splash, p.x, 0x0558, p.z, 0, -5, 0, 11, 40, 0);
                            self.audio.playSfx(7);
                            alive = false;
                        } else {
                            p.y = s.height;
                            p.vy = -(p.vy >> 1);
                            p.vx >>= 1;
                            p.vz >>= 1;
                            self.queueParticleDot(p.x, p.y, p.z, col, null);
                        }
                    } else {
                        self.queueParticleDot(p.x, p.y, p.z, col, s.height);
                    }
                },
                .splash => {
                    p.vy +%= self.gravity;
                    const s = self.terrain.sampleCached(@bitCast(p.x), @bitCast(p.z));
                    const cols = [4]u8{ 5, 15, 1, 6 };
                    const col = cols[(@as(u16, @bitCast(p.vy)) >> 2) & 3];
                    if (p.y > s.height) {
                        alive = false;
                    } else {
                        self.queueParticleDot(p.x, p.y, p.z, col, s.height);
                    }
                },
                .player_bullet => {
                    p.vy +%= self.gravity;
                    // Check enemy hit ($60e74..$60ec8)
                    for (self.enemies[0..self.enemy_count]) |*e| {
                        if (!e.active) continue;
                        if (@abs(@as(i32, e.x -% p.x)) < 0xA0 and
                            @abs(@as(i32, e.y -% p.y)) < 0xA0 and
                            @abs(@as(i32, e.z -% p.z)) < 0xA0)
                        {
                            e.hit_flag = true;
                            alive = false;
                            break;
                        }
                    }
                    if (alive) {
                        const s = self.terrain.sampleExact(@bitCast(p.x), @bitCast(p.z));
                        const diff: i16 = s.height -% p.y;
                        if (diff < 0) {
                            if (s.color == 8) {
                                for (0..16) |_| self.spawnJitteredParticle(.splash, p.x, 0x0558, p.z, 0, -5, 0, 11, 40, 0);
                                self.audio.playSfx(8);
                            } else {
                                self.spawnSmallHitExplosion(p.x, p.y, p.z);
                            }
                            alive = false;
                        } else if (diff < 0x0170) {
                            const tp = self.terrain.tilePtrAt(@bitCast(p.x), @bitCast(p.z));
                            const obj = tp.* & 0x1F;
                            if (obj != 0) {
                                if ((obj & 0x10) != 0) {
                                    self.spawnSmallHitExplosion(p.x, p.y, p.z);
                                } else {
                                    tp.* |= 0x10;
                                    const typ = obj & 0x0F;
                                    if ((tp.* & 0x20) != 0 and typ < 4) {
                                        self.onMutatedTreeDestroyed(p.x, p.y, p.z, true);
                                    } else if (typ == 0x0B) {
                                        self.terrain.blackoutRadarSector(@bitCast(p.x), @bitCast(p.z));
                                        self.spawnSmallHitExplosion(p.x, p.y, p.z);
                                        self.audio.playSfx(3);
                                    } else if (typ == 0x0C) {
                                        // Bonus water beast: 1000 pts + virus puff! ($611d2)
                                        tp.* &= 0xE0;
                                        self.addScore(1000, .{ p.x, p.y, p.z });
                                        self.audio.playSfx(3);
                                        self.spawnVirusSpray(p.x, p.y, p.z, -0x2A, 70);
                                    } else {
                                        self.spawnSmallHitExplosion(p.x, p.y, p.z);
                                        self.audio.playSfx(3);
                                    }
                                }
                                alive = false;
                            }
                        }
                        if (alive) self.queueParticleDot(p.x, p.y, p.z, 15, s.height);
                    }
                },
                .enemy_bullet => {
                    p.vy +%= self.gravity;
                    // Check player hit ($612d2..$6131e)
                    if (!self.lander_dead and
                        @abs(@as(i32, self.lander_x -% p.x)) < 0x60 and
                        @abs(@as(i32, self.lander_y -% p.y)) < 0x60 and
                        @abs(@as(i32, self.lander_z -% p.z)) < 0x60)
                    {
                        if (self.fuel >= 0x0333) {
                            self.fuel -= 0x0333;
                        } else {
                            self.fuel = 0;
                            self.lander_dead = true;
                        }
                        alive = false;
                    }
                    if (alive) {
                        const s = self.terrain.sampleExact(@bitCast(p.x), @bitCast(p.z));
                        const diff: i16 = s.height -% p.y;
                        if (diff < 0) {
                            if (s.color == 8) {
                                for (0..16) |_| self.spawnJitteredParticle(.splash, p.x, 0x0558, p.z, 0, -5, 0, 11, 40, 0);
                                self.audio.playSfx(8);
                            } else {
                                self.spawnSmallHitExplosion(p.x, p.y, p.z);
                            }
                            alive = false;
                        } else if (diff < 0x0170) {
                            const tp = self.terrain.tilePtrAt(@bitCast(p.x), @bitCast(p.z));
                            const obj = tp.* & 0x1F;
                            if (obj != 0) {
                                if ((obj & 0x10) == 0) {
                                    tp.* |= 0x10;
                                    const typ = obj & 0x0F;
                                    if ((tp.* & 0x20) != 0 and typ < 4) {
                                        // Enemy shot mutated tree -> triggers mutation!
                                        self.onMutatedTreeDestroyed(p.x, p.y, p.z, false);
                                    } else if (typ == 0x0B) {
                                        self.terrain.blackoutRadarSector(@bitCast(p.x), @bitCast(p.z));
                                        self.spawnSmallHitExplosion(p.x, p.y, p.z);
                                    } else {
                                        self.spawnSmallHitExplosion(p.x, p.y, p.z);
                                    }
                                } else {
                                    self.spawnSmallHitExplosion(p.x, p.y, p.z);
                                }
                                alive = false;
                            }
                        }
                        if (alive) self.queueParticleDot(p.x, p.y, p.z, 15, s.height);
                    }
                },
                .explosion_ember => {
                    p.vy +%= self.gravity;
                    const s = self.terrain.sampleCached(@bitCast(p.x), @bitCast(p.z));
                    const cols = [8]u8{ 12, 9, 1, 11, 4, 1, 12, 14 };
                    const col = cols[(@as(u16, @bitCast(p.vy)) >> 2) & 7];
                    if (p.y > s.height) {
                        if (s.color == 8) {
                            for (0..3) |_| self.spawnJitteredParticle(.splash, p.x, 0x0558, p.z, 0, -5, 0, 11, 40, 0);
                            alive = false;
                        } else {
                            p.y = s.height;
                            p.vy = -(p.vy >> 1);
                            p.vx >>= 1;
                            p.vz >>= 1;
                            self.queueParticleDot(p.x, p.y, p.z, col, null);
                        }
                    } else {
                        self.queueParticleDot(p.x, p.y, p.z, col, s.height);
                    }
                },
                .smoke => {
                    const cols = [4]u8{ 4, 14, 6, 14 };
                    const col = cols[(@as(u16, @bitCast(p.vx)) >> 2) & 3];
                    self.queueParticleDot(p.x, p.y, p.z, col, null);
                },
                .air_dust => {
                    const cols = [16]u8{ 4, 14, 6, 15, 7, 6, 14, 4, 4, 14, 14, 6, 14, 14, 4, 4 };
                    const col = cols[@as(u16, @bitCast(p.life)) & 15];
                    self.queueParticleDot(p.x, p.y, p.z, col, null);
                },
                .virus_drop => {
                    p.vy +%= self.gravity;
                    const s = self.terrain.sampleCached(@bitCast(p.x), @bitCast(p.z));
                    if (p.y > s.height) {
                        if (s.color == 8) {
                            for (0..3) |_| self.spawnJitteredParticle(.splash, p.x, 0x0558, p.z, 0, -5, 0, 11, 40, 0);
                        } else {
                            self.terrain.infectAt(@bitCast(p.x), @bitCast(p.z));
                        }
                        alive = false;
                    } else {
                        self.queueParticleDot(p.x, p.y, p.z, 3, s.height);
                    }
                },
                .virus_bomb => {
                    const s = self.terrain.sampleCached(@bitCast(p.x), @bitCast(p.z));
                    const dist = math.manhattanDist(p.x, p.y, p.z, self.lander_x, self.lander_y, self.lander_z);
                    if ((s.height -% p.y) <= 0x0080 or dist <= 0x0400) {
                        if (dist <= 0x0400) {
                            if (self.fuel >= 0x0333) {
                                self.fuel -= 0x0333;
                            } else {
                                self.fuel = 0;
                                self.lander_dead = true;
                            }
                        }
                        if (dist <= 0x2300) self.audio.playSfxDist(0x13, dist);
                        self.spawnVirusSpray(p.x, p.y, p.z, -0x2A, if (self.particle_count > 187) 30 else 50);
                        alive = false;
                    } else {
                        self.queueParticleModel(@intFromEnum(assets.ModelId.virus_bomb), self.mat_wobble, p.x, p.y, p.z);
                    }
                },
                .debris_3d => {
                    p.vy +%= self.gravity;
                    const s = self.terrain.sampleCached(@bitCast(p.x), @bitCast(p.z));
                    if (p.y > s.height -% 0x10) {
                        if (s.color == 8) {
                            for (0..12) |_| self.spawnJitteredParticle(.splash, p.x, 0x0558, p.z, 0, -5, 0, 11, 40, 0);
                            alive = false;
                        } else {
                            p.y = s.height -% 0x10;
                            p.vy = -(p.vy >> 1);
                            p.vx >>= 1;
                            p.vz >>= 1;
                        }
                    }
                    if (alive) self.queueParticleModel(@intFromEnum(assets.ModelId.debris), self.mat_tumble, p.x, p.y, p.z);
                },
                .fish_r, .fish_l => {
                    p.vy +%= self.gravity;
                    const s = self.terrain.sampleCached(@bitCast(p.x), @bitCast(p.z));
                    if (p.y > s.height) {
                        if (s.color == 8) {
                            for (0..8) |_| self.spawnJitteredParticle(.splash, p.x, 0x0558, p.z, 0, -5, 0, 11, 40, 0);
                            alive = false;
                        } else {
                            p.y = s.height;
                            p.vx = 0;
                            p.vy = 0;
                            p.vz = 0;
                        }
                    }
                    if (alive) {
                        const mid: assets.ModelId = if (p.kind == .fish_r)
                            (if ((self.frame & 1) != 0) .fish_r0 else .fish_r1)
                        else
                            (if ((self.frame & 1) != 0) .fish_l0 else .fish_l1);
                        self.queueParticleModel(@intFromEnum(mid), self.mat_tumble, p.x, p.y, p.z);
                    }
                },
                .score_popup => {},
            }

            if (!alive) {
                self.particle_count -= 1;
                self.particles[i] = self.particles[self.particle_count];
            } else {
                i += 1;
            }
        }
    }

    fn queueParticleDot(self: *Game, wx: i16, wy: i16, wz: i16, color: u8, ground_y: ?i16) void {
        const dx: u16 = @bitCast(wx -% (self.cam_x -% 0x0580));
        if (dx >= 0x0B00) return;
        const dz: u16 = @bitCast(wz -% (self.cam_z -% 0x0500));
        if (dz >= 0x0A00) return;

        const rx: i32 = @as(i16, @bitCast(dx -% 0x0580));
        const ry: i32 = wy -% self.cam_y;
        const rz: i32 = @as(i32, dz) + 0x0900;
        const bin = render_mod.Renderer.zToBin(@intCast(rz));
        const p = render_mod.Renderer.project(rx, ry, rz);
        self.renderer.pushBin(bin, .{ .particle = .{
            .sx = @intCast(std.math.clamp(p.x, -32000, 32000)),
            .sy = @intCast(std.math.clamp(p.y, -32000, 32000)),
            .color = color,
            .big = false,
        } });

        if (ground_y) |gy| {
            const sp = render_mod.Renderer.project(rx, gy -% self.cam_y, rz);
            self.renderer.pushBin(bin, .{ .particle = .{
                .sx = @intCast(std.math.clamp(sp.x, -32000, 32000)),
                .sy = @intCast(std.math.clamp(sp.y, -32000, 32000)),
                .color = 0, // black vertical ground shadow!
                .big = false,
            } });
        }
    }

    fn queueParticleModel(self: *Game, model_idx: u8, mat: math.Mat3, wx: i16, wy: i16, wz: i16) void {
        const dx: u16 = @bitCast(wx -% (self.cam_x -% 0x0580));
        if (dx >= 0x0B00) return;
        const dz: u16 = @bitCast(wz -% (self.cam_z -% 0x0500));
        if (dz >= 0x0A00) return;
        const rx: i16 = @bitCast(dx -% 0x0580);
        const ry: i16 = wy -% self.cam_y;
        const rz: i16 = @intCast(dz + 0x0900);
        self.renderer.pushBin(render_mod.Renderer.zToBin(rz), .{ .model_rot = .{
            .model_idx = model_idx,
            .mat = mat,
            .rx = rx,
            .ry = ry,
            .rz = rz,
            .is_lander = false,
        } });
    }

    // =========================================================================
    // Enemies & Homing Missiles (SUB_6249A .. SUB_63EC7)
    // =========================================================================

    fn updateEnemies(self: *Game) void {
        var i: usize = 0;
        while (i < self.enemy_count) {
            var e = &self.enemies[i];
            const gs = self.terrain.sampleCached(@bitCast(e.x), @bitCast(e.z));

            // Handle spawn wait delay
            if (!e.active) {
                e.hit_flag = false;
                e.instant_kill = false;
                e.timer -= 1;
                if (e.timer < 0) {
                    e.active = true;
                    switch (e.kind) {
                        .seeder => {
                            e.seeder_state = .cruising;
                            e.timer = 0;
                        },
                        .pest => {
                            e.timer = 0x01FF;
                        },
                        .mutant => {
                            e.mutant_state = .patrol;
                            e.timer = 0x40;
                            e.can_mutate = true;
                        },
                        .fighter => {
                            e.hp = 2;
                            e.damaged = false;
                        },
                        .bomber => {
                            e.steer_yaw = @truncate(self.prng.nextU16());
                        },
                        .attractor => {
                            e.hp = 5;
                        },
                        .mothership => {
                            e.hp = 30;
                            e.y = @bitCast(@as(u16, 0xF101));
                        },
                        else => {},
                    }
                }
                i += 1;
                continue;
            }

            // Ground collision kills enemy (except landed seeder / high-altitude mothership)
            if (e.y >= gs.height and e.kind != .mothership and !(e.kind == .seeder and e.seeder_state == .seeding)) {
                e.hit_flag = true;
                e.instant_kill = true;
            }

            var alive = true;
            var model_id: ?assets.ModelId = null;
            var model_mat = self.mat_spin_y;
            var radar_col: ?u8 = null;

            switch (e.kind) {
                .seeder => {
                    if (e.hit_flag) {
                        const pts: i32 = if (e.seeder_state == .seeding) 50 else 100;
                        self.audio.playSfx(0x12);
                        self.destroyEnemy(e, pts);
                        alive = false;
                    } else {
                        radar_col = 5;
                        switch (e.seeder_state) {
                            .cruising, .waiting => {
                                e.x +%= e.vx;
                                e.y +%= e.vy;
                                e.z +%= e.vz;
                                if (e.timer > 0) {
                                    e.timer -= 1;
                                } else if (gs.height <= 0x0320) {
                                    e.seeder_state = .landing;
                                }
                                const err: i16 = (e.y -% gs.height) +% 0x0280;
                                e.vy -%= err >> 5;
                                e.vy -%= e.vy >> 4;
                                e.vy = std.math.clamp(e.vy, -0x60, 0x60);
                                model_id = .seeder_fly;
                                model_mat = self.mat_spin_y;
                                if (gs.height != terrain_mod.SEA_LEVEL) {
                                    self.spawnVirusSpray(e.x, e.y, e.z, 0, 1);
                                }
                            },
                            .landing => {
                                e.x +%= e.vx;
                                e.y +%= e.vy;
                                e.z +%= e.vz;
                                e.vx -%= e.vx >> 4;
                                e.vz -%= e.vz >> 4;
                                const dist_g: i16 = gs.height -% e.y;
                                if (dist_g <= 0x0086) {
                                    e.seeder_state = .seeding;
                                    e.y = self.terrain.sampleExact(@bitCast(e.x), @bitCast(e.z)).height -% 0x0086;
                                    e.vy = 0;
                                    e.timer = 0x0200;
                                } else {
                                    e.vy = dist_g >> 5;
                                }
                                model_id = .seeder_land;
                                model_mat = self.mat_spin_y;
                            },
                            .seeding => {
                                e.timer -= 1;
                                if (e.timer < 0) {
                                    e.timer = 0x64;
                                    e.vy = -0x10;
                                    e.seeder_state = .takeoff;
                                }
                                self.spawnVirusSpray(e.x, e.y -% 0x5C, e.z, -0x40, 1);
                                model_id = .seeder_land;
                                model_mat = self.mat_identity;
                            },
                            .takeoff => {
                                e.y +%= e.vy;
                                if ((gs.height -% e.y) >= 0x01C0) {
                                    e.vx = @as(i16, @as(i8, @truncate(self.prng.nextWord()))) >> 1;
                                    e.vz = @as(i16, @as(i8, @truncate(self.prng.nextWord()))) >> 1;
                                    e.seeder_state = .cruising;
                                }
                                model_id = .seeder_land;
                                model_mat = self.mat_spin_y;
                            },
                        }
                        if (((self.frame +% @as(u16, @intCast(i))) & 3) == 0) {
                            const d = math.manhattanDist(e.x, e.y, e.z, self.lander_x, self.lander_y, self.lander_z);
                            if (d <= 0x2300) self.audio.playSfxDist(0x10, d);
                        }
                    }
                },
                .pest => {
                    if (e.hit_flag) {
                        self.audio.playSfx(0x0F);
                        self.destroyEnemy(e, 400);
                        alive = false;
                    } else {
                        e.timer -= 1;
                        if (e.timer < 0) {
                            e.vx = -%e.vx;
                            e.vy = -%e.vy;
                            e.vz = -%e.vz;
                            e.timer = 0x01FF;
                        }
                        self.updateHomingDrone(e, 0x80, 0x0B);
                        model_id = .pest;
                        model_mat = self.mat_tumble;
                        radar_col = 13;
                    }
                },
                .mini_drone => {
                    if (e.hit_flag) {
                        self.audio.playSfx(0x35);
                        self.destroyEnemy(e, 150);
                        alive = false;
                    } else {
                        e.timer -= 1;
                        if (e.timer < 0) {
                            e.vx = -%e.vx;
                            e.vy = -%e.vy;
                            e.vz = -%e.vz;
                            e.timer = 0xA9;
                        }
                        self.updateHomingDrone(e, 0x70, 0x33);
                        model_id = .mini_drone;
                        model_mat = self.mat_tumble;
                        radar_col = 3;
                    }
                },
                .mutant => {
                    if (e.hit_flag) {
                        self.destroyEnemy(e, 300);
                        alive = false;
                    } else {
                        radar_col = 11;
                        const dist_p = math.manhattanDist(e.x, e.y, e.z, self.lander_x, self.lander_y, self.lander_z);
                        if (e.mutant_state == .patrol) {
                            if (dist_p <= 0x2800) {
                                e.mutant_state = .chase_player;
                            } else {
                                e.timer -= 1;
                                if (e.timer <= 0) {
                                    e.timer = 0x40;
                                    if (self.terrain.currentMutatedTarget() != null) {
                                        e.mutant_state = .seek_tree;
                                    }
                                }
                                e.x +%= e.vx;
                                e.z +%= e.vz;
                                const floor_y = gs.height -% 0x0400;
                                if (e.y > floor_y) e.y = floor_y;
                            }
                            model_id = .mutant;
                            model_mat = self.mat_identity;
                        } else if (e.mutant_state == .seek_tree) {
                            e.timer -= 1;
                            if (e.timer <= 0) {
                                e.timer = 5;
                                e.mutant_state = .patrol;
                            }
                            if (self.terrain.currentMutatedTarget()) |tgt| {
                                model_mat = self.updateSteeredCraft(e, tgt[0], tgt[1], tgt[2], gs.height, 0x0300, false);
                                const dt = math.manhattanDist(e.x, e.y, e.z, tgt[0], tgt[1], tgt[2]);
                                if (dt <= 0x0A00 and ((self.frame +% @as(u16, @intCast(i))) & 3) == 0) {
                                    self.enemyFireBullet(e, model_mat);
                                }
                            } else {
                                e.mutant_state = .patrol;
                                model_mat = self.mat_identity;
                            }
                            model_id = .mutant;
                        } else {
                            if (dist_p > 0x2300) {
                                e.timer = 5;
                                e.mutant_state = .patrol;
                            } else {
                                model_mat = self.updateSteeredCraft(e, self.lander_x, self.lander_y, self.lander_z, gs.height, 0x0280, false);
                                if (dist_p <= 0x0900 and ((self.frame +% @as(u16, @intCast(i))) & 3) == 0) {
                                    self.enemyFireBullet(e, model_mat);
                                }
                                model_id = .mutant;
                            }
                        }
                    }
                },
                .super_mutant => {
                    if (e.hit_flag) {
                        self.destroyEnemy(e, 500);
                        alive = false;
                    } else {
                        model_mat = self.updateSteeredCraft(e, self.lander_x, self.lander_y, self.lander_z, gs.height, 0x0280, true);
                        const d = math.manhattanDist(e.x, e.y, e.z, self.lander_x, self.lander_y, self.lander_z);
                        self.nudgeTowardPlayer(e, if (d <= 0x1900) 9 else 13);
                        if (d <= 0x0900 and ((self.frame +% @as(u16, @intCast(i))) & 1) == 0) {
                            self.enemyFireBullet(e, model_mat);
                        }
                        model_id = .super_mutant;
                        radar_col = if ((self.frame & 1) != 0) 3 else 11;
                    }
                },
                .fighter => {
                    if (e.hit_flag) {
                        if (e.instant_kill or e.damaged) {
                            self.destroyEnemy(e, if (e.damaged) 700 else 900);
                            alive = false;
                        } else {
                            e.damaged = true;
                            e.hit_flag = false;
                            e.timer = 5;
                            self.addScore(200, .{ e.x, e.y, e.z });
                            self.audio.playSfx(3);
                        }
                    }
                    if (alive) {
                        model_mat = self.updateSteeredCraft(e, self.lander_x, self.lander_y, self.lander_z, gs.height, if (e.damaged) 0x0300 else 0x0380, true);
                        const d = math.manhattanDist(e.x, e.y, e.z, self.lander_x, self.lander_y, self.lander_z);
                        self.nudgeTowardPlayer(e, if (d <= 0x1900) (if (e.damaged) 10 else 9) else 13);
                        if (d <= 0x0900 and (!e.damaged or ((self.frame +% @as(u16, @intCast(i))) & 1) == 0)) {
                            self.enemyFireBullet(e, model_mat);
                        }
                        model_id = if (e.damaged) .fighter_dmg else .fighter;
                        radar_col = if ((self.frame & 1) != 0) 7 else 0;
                    }
                },
                .bomber => {
                    if (e.hit_flag) {
                        self.audio.playSfx(0x18);
                        self.destroyEnemy(e, 800);
                        alive = false;
                    } else {
                        model_mat = math.Mat3.fromPitchYaw(0, @as(u16, e.steer_yaw) << 8);
                        const c0 = model_mat.col0High();
                        e.vx = c0.x;
                        e.vz = c0.z;
                        e.x +%= e.vx;
                        e.y +%= e.vy;
                        e.z +%= e.vz;
                        const err: i16 = (e.y -% gs.height) +% 0x0700;
                        e.vy -%= err >> 5;
                        e.vy -%= e.vy >> 4;
                        e.vy = std.math.clamp(e.vy, -0x60, 0x60);

                        const d = math.manhattanDist(e.x, e.y, e.z, self.lander_x, self.lander_y, self.lander_z);
                        if (d <= 0x2D00) {
                            self.audio.playSfxDist(0x16, d);
                            if (((self.frame +% @as(u16, @intCast(i))) & 7) == 0) {
                                if (d <= 0x0A00 or ((((self.frame +% @as(u16, @intCast(i))) & 15) == 0) and gs.height != terrain_mod.SEA_LEVEL)) {
                                    self.spawnJitteredParticle(.virus_bomb, e.x, e.y, e.z, 0, 0x30, 0, 13, 250, 0);
                                }
                            }
                        } else if (((self.frame +% @as(u16, @intCast(i))) & 15) == 0 and gs.height != terrain_mod.SEA_LEVEL) {
                            // Far bomber quietly infects terrain below
                            const ix: u16 = @bitCast(e.x +% (self.prng.nextWord() >> 4));
                            const iz: u16 = @bitCast(e.z +% (self.prng.nextWord() >> 4));
                            self.terrain.infectAt(ix, iz);
                        }
                        model_id = .bomber;
                        radar_col = if ((self.frame & 1) != 0) 5 else 0;
                    }
                },
                .attractor => {
                    if (e.hit_flag) {
                        e.hp -= 1;
                        if (e.instant_kill or e.hp <= 0) {
                            self.audio.playSfx(0x26);
                            self.destroyEnemy(e, 1000);
                            alive = false;
                        } else {
                            e.hit_flag = false;
                            self.audio.playSfx(3);
                        }
                    }
                    if (alive) {
                        e.x +%= e.vx;
                        e.y +%= e.vy;
                        e.z +%= e.vz;
                        const err: i16 = (e.y -% gs.height) +% 0x0280;
                        e.vy -%= err >> 5;
                        e.vy -%= e.vy >> 4;
                        e.vy = std.math.clamp(e.vy, -0x60, 0x60);

                        const d = math.manhattanDist(e.x, e.y, e.z, self.lander_x, self.lander_y, self.lander_z);
                        if (d <= 0x0B00) {
                            // Pulls player lander slightly toward attractor ($63446)
                            self.lander_vx +%= (e.x -% self.lander_x) >> 6;
                            self.lander_vy +%= (e.y -% self.lander_y) >> 6;
                            self.lander_vz +%= (e.z -% self.lander_z) >> 6;
                            if (d <= 0x0700 and !self.lander_dead) {
                                self.audio.playSfx(0x27);
                                self.queueLightningBeam(e.x, e.y, e.z, self.lander_x, self.lander_y, self.lander_z);
                                if (self.fuel >= 25) {
                                    self.fuel -= 25;
                                } else {
                                    self.fuel = 0;
                                    self.lander_dead = true;
                                }
                            }
                        }
                        if (d <= 0x2800) self.audio.playSfxDist(0x25, d);
                        model_id = .attractor;
                        model_mat = self.mat_spin_y;
                        radar_col = if ((self.frame & 1) != 0) 3 else 0;
                    }
                },
                .mothership => {
                    if (e.hit_flag) {
                        e.hp -= 1;
                        if (e.instant_kill or e.hp <= 0) {
                            self.audio.playSfx(0x32);
                            self.destroyEnemy(e, 2000);
                            alive = false;
                        } else {
                            e.hit_flag = false;
                            self.audio.playSfx(3);
                        }
                    }
                    if (alive) {
                        e.x +%= e.vx;
                        e.z +%= e.vz;
                        const d = math.manhattanDist(e.x, e.y, e.z, self.lander_x, self.lander_y, self.lander_z);
                        if (d <= 0x0B00 and (((self.frame +% @as(u16, @intCast(i))) & 31) == 0) and e.hp >= 10) {
                            e.hp -= 1;
                            self.addEnemy(.{
                                .kind = .mini_drone,
                                .x = e.x,
                                .y = e.y,
                                .z = e.z,
                                .vx = 0,
                                .vy = 0x80,
                                .vz = 0,
                                .timer = 0x01FF,
                                .active = true,
                            });
                        }
                        if (d <= 0x2800) self.audio.playSfxDist(0x31, d);
                        model_id = .mothership;
                        model_mat = self.mat_identity;
                        radar_col = if ((self.frame & 1) != 0) 6 else 0;
                    }
                },
                .missile => {
                    e.timer -= 1;
                    if (e.hit_flag or e.timer <= 0) {
                        self.spawnBigExplosion(e.x, e.y, e.z);
                        alive = false;
                    } else {
                        e.x +%= e.vx;
                        e.y +%= e.vy;
                        e.z +%= e.vz;
                        var tidx = self.enemyIndexById(e.target_id);
                        if (tidx == null) {
                            if (self.findNearestEnemy()) |best| {
                                e.target_id = self.enemies[best].id;
                                tidx = best;
                            } else {
                                e.target_id = 0;
                            }
                        }
                        if (tidx) |idx| {
                            const t = self.enemies[idx];
                            self.steer3D(e.x, e.y, e.z, t.x, t.y, t.z, gs.height, &e.steer_pitch, &e.steer_yaw, &e.steer_pitch_up, &e.steer_yaw_neg, 4, 14);
                        }
                        model_mat = math.Mat3.fromPitchYaw(@as(u16, e.steer_pitch) << 8, @as(u16, e.steer_yaw) << 8);
                        const c0 = model_mat.col0High();
                        e.vx = std.math.clamp((e.vx +% (c0.x >> 2)) -% (e.vx >> 4), -0xA0, 0xA0);
                        e.vy = std.math.clamp((e.vy +% (c0.y >> 2)) -% (e.vy >> 4), -0xA0, 0xA0);
                        e.vz = std.math.clamp((e.vz +% (c0.z >> 2)) -% (e.vz >> 4), -0xA0, 0xA0);

                        if (tidx) |idx| {
                            const t = &self.enemies[idx];
                            if (math.manhattanDist(e.x, e.y, e.z, t.x, t.y, t.z) <= 0x0240) {
                                t.hit_flag = true;
                                t.instant_kill = true;
                                self.spawnBigExplosion(e.x, e.y, e.z);
                                alive = false;
                            }
                        }
                        if (alive) {
                            const d = math.manhattanDist(e.x, e.y, e.z, self.lander_x, self.lander_y, self.lander_z);
                            if (d <= 0x3200) self.audio.playSfxDist(0x1E, d);
                            if (d <= 0x2300) self.spawnJitteredParticle(.smoke, e.x, e.y, e.z, 0, -8, 0, 13, 10, 2);
                            model_id = .missile;
                            radar_col = 15;
                        }
                    }
                },
            }

            if (!alive) {
                self.enemy_count -= 1;
                self.enemies[i] = self.enemies[self.enemy_count];
                continue;
            }

            if (radar_col) |rc| {
                self.renderer.addRadarBlip(@bitCast(e.x), @bitCast(e.z), rc);
            }

            // Check player collision & queue enemy 3D model into depth bin ($62508..$625e0)
            if (model_id) |mid| {
                const dx: u16 = @bitCast(e.x -% (self.cam_x -% 0x0680));
                const dz: u16 = @bitCast(e.z -% (self.cam_z -% 0x0600));
                if (dx < 0x0D00 and dz < 0x0C00) {
                    const rx: i16 = @bitCast(dx -% 0x0680);
                    const ry: i16 = e.y -% self.cam_y;
                    const rz: i16 = @intCast(dz + 0x0800);

                    if (!self.lander_dead and e.kind != .missile) {
                        const lrx = self.lander_x -% self.cam_x;
                        const lry = self.lander_y -% self.cam_y;
                        const lrz: i16 = (self.lander_z -% self.cam_z) +% 0x0E00;
                        if (@abs(@as(i32, lrx -% rx)) < 0xC0 and
                            @abs(@as(i32, lry -% ry)) < 0xC0 and
                            @abs(@as(i32, lrz -% rz)) < 0xC0)
                        {
                            e.hit_flag = true;
                            e.instant_kill = true;
                            self.lander_dead = true;
                        }
                    }

                    self.renderer.pushBin(render_mod.Renderer.zToBin(rz), .{ .model_rot = .{
                        .model_idx = @intFromEnum(mid),
                        .mat = model_mat,
                        .rx = rx,
                        .ry = ry,
                        .rz = rz,
                        .is_lander = false,
                    } });
                }
            }

            i += 1;
        }
    }

    fn destroyEnemy(self: *Game, e: *Enemy, pts: i32) void {
        self.addScore(pts, .{ e.x, e.y, e.z });
        self.spawnBigExplosion(e.x, e.y, e.z);
    }

    fn updateHomingDrone(self: *Game, e: *Enemy, max_spd: i16, sfx_id: u16) void {
        e.x +%= e.vx;
        e.y +%= e.vy;
        e.z +%= e.vz;
        const gs = self.terrain.sampleCached(@bitCast(e.x), @bitCast(e.z));
        const clearance: i16 = (gs.height -% e.y) -% 0x0100;
        if (clearance < 0) e.vy +%= clearance;

        e.vx +%= (self.lander_x -% e.x) >> 7;
        e.vy +%= (self.lander_y -% e.y) >> 7;
        e.vz +%= (self.lander_z -% e.z) >> 7;
        e.vx -%= e.vx >> 6;
        e.vy -%= e.vy >> 6;
        e.vz -%= e.vz >> 6;
        e.vx = std.math.clamp(e.vx, -max_spd, max_spd);
        e.vy = std.math.clamp(e.vy, -max_spd, max_spd);
        e.vz = std.math.clamp(e.vz, -max_spd, max_spd);

        if ((self.frame & 1) == 0) {
            const d = math.manhattanDist(e.x, e.y, e.z, self.lander_x, self.lander_y, self.lander_z);
            if (d <= 0x3C00) {
                self.audio.playSfxDist(sfx_id, d);
                if (d <= 0x2300) self.spawnJitteredParticle(.smoke, e.x, e.y, e.z, 0, -8, 0, 13, 10, 2);
            }
        }
    }

    fn updateSteeredCraft(self: *Game, e: *Enemy, tx: i16, ty: i16, tz: i16, ground_y: i16, min_alt: i16, double_lift: bool) math.Mat3 {
        e.x +%= e.vx;
        e.y +%= e.vy;
        e.z +%= e.vz;
        e.vy +%= self.gravity;
        e.vx -%= e.vx >> 5;
        e.vy -%= e.vy >> 5;
        e.vz -%= e.vz >> 5;

        self.steer3D(e.x, e.y, e.z, tx, ty, tz, ground_y, &e.steer_pitch, &e.steer_yaw, &e.steer_pitch_up, &e.steer_yaw_neg, 2, 7);
        const mat = math.Mat3.fromPitchYaw(@as(u16, e.steer_pitch) << 8, @as(u16, e.steer_yaw) << 8);

        if (!e.steer_pitch_up) self.applyEnemyThrust(e, mat);
        if ((ground_y -% e.y) <= min_alt) {
            self.applyEnemyThrust(e, mat);
            if (double_lift) self.applyEnemyThrust(e, mat);
        }
        return mat;
    }

    fn applyEnemyThrust(self: *Game, e: *Enemy, mat: math.Mat3) void {
        const c1 = mat.col1High();
        const c0 = mat.col0High();
        e.vx -%= (c1.x >> 4) +% (c1.x >> 5) +% (c0.x >> 5);
        e.vy -%= (c1.y >> 4) +% (c1.y >> 5) +% (c0.y >> 5);
        e.vz -%= (c1.z >> 4) +% (c1.z >> 5) +% (c0.z >> 5);
        const d = math.manhattanDist(e.x, e.y, e.z, self.lander_x, self.lander_y, self.lander_z);
        if (d <= 0x2300) {
            self.spawnJitteredParticle(.exhaust, e.x, e.y, e.z, c1.x, c1.y, c1.z, 11, 6, 6);
            self.audio.playSfx(0x0D);
        }
    }

    fn nudgeTowardPlayer(self: *const Game, e: *Enemy, shift: u4) void {
        e.vx +%= (self.lander_x -% e.x) >> shift;
        e.vy +%= (self.lander_y -% e.y) >> shift;
        e.vz +%= (self.lander_z -% e.z) >> shift;
    }

    fn enemyFireBullet(self: *Game, e: *const Enemy, mat: math.Mat3) void {
        if (self.lander_dead) return;
        const bx = mat.m[0] >> 7;
        const by = mat.m[3] >> 7;
        const bz = mat.m[6] >> 7;
        self.spawnJitteredParticle(.enemy_bullet, e.x +% bx, e.y +% by, e.z +% bz, e.vx +% bx, e.vy +% by, e.vz +% bz, 14, 22, 0);
        const d = math.manhattanDist(e.x, e.y, e.z, self.lander_x, self.lander_y, self.lander_z);
        if (d <= 0x3700) self.audio.playSfxDist(9, d);
    }

    fn queueLightningBeam(self: *Game, x0: i16, y0: i16, z0: i16, x1: i16, y1: i16, z1: i16) void {
        const dx: u16 = @bitCast(x0 -% (self.cam_x -% 0x0680));
        const dz: u16 = @bitCast(z0 -% (self.cam_z -% 0x0600));
        if (dx >= 0x0D00 or dz >= 0x0C00) return;
        const rx0: i16 = @bitCast(dx -% 0x0680);
        const ry0: i16 = y0 -% self.cam_y;
        const rz0: i16 = @intCast(dz + 0x0800);
        const rx1: i16 = (x1 -% self.cam_x);
        const ry1: i16 = (y1 -% self.cam_y);
        const rz1: i16 = (z1 -% self.cam_z) +% 0x0E00;
        self.renderer.pushBin(render_mod.Renderer.zToBin(rz0), .{ .beam = .{
            .x0 = rx0,
            .y0 = ry0,
            .z0 = rz0,
            .x1 = rx1,
            .y1 = ry1,
            .z1 = rz1,
        } });
    }
};

test "game initializes and steps in demo mode" {
    var g = try std.testing.allocator.create(Game);
    defer std.testing.allocator.destroy(g);
    g.initInPlace();
    g.startNewGame(true);
    for (0..60) |_| {
        g.stepFrame(.{});
    }
    try std.testing.expect(g.frame > 0);
}

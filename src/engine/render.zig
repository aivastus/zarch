//! Exact 320x200 16-color indexed renderer with 8 checkerboard dithered shades,
//! 10 depth-sort bins, 3D model + shadow projection, lightning beams, radar,
//! fuel/altitude bars, and proportional 8x9 bitmap font.

const std = @import("std");
const assets = @import("assets.zig");
const math = @import("math.zig");
const terrain_mod = @import("terrain.zig");

pub const WIDTH: usize = 320;
pub const HEIGHT: usize = 200;
pub const HUD_HEIGHT: usize = 16;
pub const VIEW_H: usize = HEIGHT - HUD_HEIGHT; // 184 ($b8)

pub const RadarBlip = struct {
    wx: u16,
    wz: u16,
    color: u8,
};

pub const BinEntry = union(enum) {
    model_rot: struct {
        model_idx: u8,
        mat: math.Mat3,
        rx: i16,
        ry: i16,
        rz: i16,
        is_lander: bool,
    },
    model_static: struct {
        model_idx: u8,
        rx: i16,
        ry: i16,
        rz: i16,
    },
    particle: struct {
        sx: i16,
        sy: i16,
        color: u8,
        big: bool,
    },
    beam: struct {
        x0: i16,
        y0: i16,
        z0: i16,
        x1: i16,
        y1: i16,
        z1: i16,
    },
};

const MAX_BIN_ITEMS: usize = 256;
const MAX_BLIPS: usize = 160;

pub const Renderer = struct {
    /// 320x200 4-bit color indices (0..15)
    pixels: [WIDTH * HEIGHT]u8 = @splat(0),
    palette: [16]u32 = undefined,

    /// 10 depth-sort bins (0 = nearest, 9 = farthest) matching $64d94
    bins: [10][MAX_BIN_ITEMS]BinEntry = undefined,
    bin_counts: [10]usize = @splat(0),

    /// Per-frame radar blips ($9ea6)
    blips: [MAX_BLIPS]RadarBlip = undefined,
    blip_count: usize = 0,

    /// Set during lander vertex shadow projection if any vertex dips below ground ($3ca0e)
    lander_ground_hit: bool = false,

    pub fn init(self: *Renderer) void {
        @memset(&self.pixels, 0);
        self.palette = assets.loadPalette(0);
        self.clearBins();
    }

    pub fn setPaletteIndex(self: *Renderer, pal_idx: usize) void {
        self.palette = assets.loadPalette(pal_idx);
    }

    pub fn clearAll(self: *Renderer) void {
        @memset(&self.pixels, 0);
    }

    pub fn clearViewport(self: *Renderer) void {
        @memset(self.pixels[HUD_HEIGHT * WIDTH ..], 0);
    }

    pub fn clearBins(self: *Renderer) void {
        self.bin_counts = @splat(0);
        self.blip_count = 0;
    }

    pub fn addRadarBlip(self: *Renderer, wx: u16, wz: u16, color: u8) void {
        if (self.blip_count < MAX_BLIPS) {
            self.blips[self.blip_count] = .{ .wx = wx, .wz = wz, .color = color };
            self.blip_count += 1;
        }
    }

    /// Computes depth bin index (0..9) from camera-space Z (`(rz - 0x900) >> 8`, clamped 0..9).
    pub fn zToBin(rz: i16) usize {
        const d: i32 = (@as(i32, rz) - 0x0900) >> 8;
        if (d < 0) return 0;
        if (d > 9) return 9;
        return @intCast(d);
    }

    pub fn pushBin(self: *Renderer, bin: usize, entry: BinEntry) void {
        const b = @min(bin, 9);
        const c = self.bin_counts[b];
        if (c < MAX_BIN_ITEMS) {
            self.bins[b][c] = entry;
            self.bin_counts[b] = c + 1;
        }
    }

    /// Blits the original 320x200 title screen ($4f908).
    pub fn drawTitleScreen(self: *Renderer) void {
        @memcpy(&self.pixels, assets.title_screen_raw);
    }

    /// Exact port of SUB_6244A: dims white pixels (15 -> 6) in viewport for overlay legibility.
    pub fn dimWhiteViewport(self: *Renderer) void {
        for (self.pixels[HUD_HEIGHT * WIDTH ..]) |*p| {
            if (p.* == 15) p.* = 6;
        }
    }

    /// Exact perspective projection used throughout Virus:
    ///   sx = (x * 256) / z + 160, sy = (y * 256) / z + 70
    pub inline fn project(rx: i32, ry: i32, rz: i32) struct { x: i32, y: i32 } {
        const z = if (rz <= 16) 16 else rz;
        return .{
            .x = @divTrunc(rx << 8, z) + 160,
            .y = @divTrunc(ry << 8, z) + 70,
        };
    }

    /// Draws a horizontal span in viewport coordinates (y in 0..183, x0..x1 inclusive-exclusive).
    /// Supports colors 0..15 (solid) and 16..23 (checkerboard dither of k and k+8).
    pub fn drawHLineView(self: *Renderer, x_start: i32, x_end: i32, vy: i32, color: u8) void {
        if (vy < 0 or vy >= @as(i32, @intCast(VIEW_H))) return;
        const x0 = @max(@min(x_start, x_end), 0);
        const x1 = @min(@max(x_start, x_end), @as(i32, @intCast(WIDTH)) - 1);
        if (x0 > x1) return;

        const screen_y: usize = @intCast(vy + @as(i32, @intCast(HUD_HEIGHT)));
        const row = self.pixels[screen_y * WIDTH .. (screen_y + 1) * WIDTH];
        const ux0: usize = @intCast(x0);
        const ux1: usize = @intCast(x1);

        if (color < 16) {
            @memset(row[ux0 .. ux1 + 1], color);
        } else {
            const base_c: u8 = color & 7;
            const alt_c: u8 = base_c | 8;
            const y_par: usize = screen_y & 1;
            for (ux0..ux1 + 1) |x| {
                row[x] = if (((x ^ y_par) & 1) == 0) base_c else alt_c;
            }
        }
    }

    /// Draws a horizontal span in full screen coordinates (y in 0..199).
    pub fn drawHLineScreen(self: *Renderer, x_start: i32, x_end: i32, sy: i32, color: u8) void {
        if (sy < 0 or sy >= @as(i32, @intCast(HEIGHT))) return;
        const x0 = @max(@min(x_start, x_end), 0);
        const x1 = @min(@max(x_start, x_end), @as(i32, @intCast(WIDTH)) - 1);
        if (x0 > x1) return;
        const row = self.pixels[@as(usize, @intCast(sy)) * WIDTH .. (@as(usize, @intCast(sy)) + 1) * WIDTH];
        @memset(row[@as(usize, @intCast(x0)) .. @as(usize, @intCast(x1)) + 1], color & 15);
    }

    /// Filled 2D triangle in viewport coordinates (0..319, 0..183).
    pub fn fillTriangle(self: *Renderer, ix0: i32, iy0: i32, ix1: i32, iy1: i32, ix2: i32, iy2: i32, color: u8) void {
        var x0 = ix0;
        var y0 = iy0;
        var x1 = ix1;
        var y1 = iy1;
        var x2 = ix2;
        var y2 = iy2;

        // Sort vertices by Y ascending (y0 <= y1 <= y2)
        if (y0 > y1) {
            std.mem.swap(i32, &x0, &x1);
            std.mem.swap(i32, &y0, &y1);
        }
        if (y0 > y2) {
            std.mem.swap(i32, &x0, &x2);
            std.mem.swap(i32, &y0, &y2);
        }
        if (y1 > y2) {
            std.mem.swap(i32, &x1, &x2);
            std.mem.swap(i32, &y1, &y2);
        }

        if (y2 < 0 or y0 >= @as(i32, @intCast(VIEW_H))) return;
        const total_h = y2 - y0;
        if (total_h == 0) {
            self.drawHLineView(@min(x0, @min(x1, x2)), @max(x0, @max(x1, x2)), y0, color);
            return;
        }

        // Upper half (y0..y1)
        const h1 = y1 - y0;
        if (h1 > 0) {
            const ys = @max(y0, 0);
            const ye = @min(y1, @as(i32, @intCast(VIEW_H)) - 1);
            var y = ys;
            while (y <= ye) : (y += 1) {
                const xa = x0 + @divTrunc((x2 - x0) * (y - y0), total_h);
                const xb = x0 + @divTrunc((x1 - x0) * (y - y0), h1);
                self.drawHLineView(xa, xb, y, color);
            }
        }

        // Lower half (y1..y2)
        const h2 = y2 - y1;
        if (h2 > 0) {
            const ys = @max(y1, 0);
            const ye = @min(y2, @as(i32, @intCast(VIEW_H)) - 1);
            var y = ys;
            while (y <= ye) : (y += 1) {
                const xa = x0 + @divTrunc((x2 - x0) * (y - y0), total_h);
                const xb = x1 + @divTrunc((x2 - x1) * (y - y1), h2);
                self.drawHLineView(xa, xb, y, color);
            }
        }
    }

    pub fn fillQuad(self: *Renderer, x0: i32, y0: i32, x1: i32, y1: i32, x2: i32, y2: i32, x3: i32, y3: i32, color: u8) void {
        self.fillTriangle(x0, y0, x1, y1, x2, y2, color);
        self.fillTriangle(x0, y0, x2, y2, x3, y3, color);
    }

    pub fn plotParticle(self: *Renderer, sx: i32, sy: i32, color: u8, big: bool) void {
        if (sx < 0 or sx >= @as(i32, @intCast(WIDTH)) or sy < 0 or sy >= @as(i32, @intCast(VIEW_H))) return;
        const c = color & 15;
        const y0: usize = @intCast(sy + @as(i32, @intCast(HUD_HEIGHT)));
        const x0: usize = @intCast(sx);
        self.pixels[y0 * WIDTH + x0] = c;
        if (x0 + 1 < WIDTH) self.pixels[y0 * WIDTH + x0 + 1] = c;
        if (big and y0 + 1 < HEIGHT) {
            self.pixels[(y0 + 1) * WIDTH + x0] = c;
            if (x0 + 1 < WIDTH) self.pixels[(y0 + 1) * WIDTH + x0 + 1] = c;
        }
    }

    pub fn drawLineView(self: *Renderer, ix0: i32, iy0: i32, ix1: i32, iy1: i32, color: u8) void {
        var x0 = ix0;
        var y0 = iy0;
        const dx: i32 = @intCast(@abs(ix1 - ix0));
        const dy: i32 = -@as(i32, @intCast(@abs(iy1 - iy0)));
        const sx: i32 = if (ix0 < ix1) 1 else -1;
        const sy: i32 = if (iy0 < iy1) 1 else -1;
        var err = dx + dy;
        var steps: usize = 0;
        while (steps < 400) : (steps += 1) {
            if (x0 >= 0 and x0 < @as(i32, @intCast(WIDTH)) and y0 >= 0 and y0 < @as(i32, @intCast(VIEW_H))) {
                const py: usize = @intCast(y0 + @as(i32, @intCast(HUD_HEIGHT)));
                self.pixels[py * WIDTH + @as(usize, @intCast(x0))] = color & 15;
            }
            if (x0 == ix1 and y0 == iy1) break;
            const e2 = err * 2;
            if (e2 >= dy) {
                err += dy;
                x0 += sx;
            }
            if (e2 <= dx) {
                err += dx;
                y0 += sy;
            }
        }
    }

    /// Exact port of SUB_6741E / SUB_6766A / SUB_6776C: renders a 3D model with optional
    /// rotation, backface culling, and vertical ground-projected shadow.
    pub fn drawModel(
        self: *Renderer,
        model_idx: usize,
        mat: ?math.Mat3,
        rx: i16,
        ry: i16,
        rz: i16,
        terrain: ?*const terrain_mod.Terrain,
        cam_x: i16,
        cam_y: i16,
        cam_z: i16,
        is_lander: bool,
    ) void {
        const model = assets.getModel(model_idx);
        if (rz <= 64) return;

        var proj_x: [32]i32 = undefined;
        var proj_y: [32]i32 = undefined;
        var shad_x: [32]i32 = undefined;
        var shad_y: [32]i32 = undefined;

        const use_rot = model.hasRotation() and mat != null;
        const do_shadow = model.castsShadow() and terrain != null;
        var hit_ground = false;

        for (0..model.nverts) |vi| {
            const v = model.getVert(vi);
            var vx: i32 = v.x;
            var vy: i32 = v.y;
            var vz: i32 = v.z;
            if (use_rot) {
                const tv = mat.?.transform(v.x, v.y, v.z);
                vx = tv.x;
                vy = tv.y;
                vz = tv.z;
            }
            const wx: i32 = @as(i32, rx) + vx;
            const wy: i32 = @as(i32, ry) + vy;
            const wz: i32 = @as(i32, rz) + vz;
            const p = project(wx, wy, wz);
            proj_x[vi] = p.x;
            proj_y[vi] = p.y;

            if (do_shadow) {
                const world_x: u16 = @bitCast(@as(i16, @truncate(wx)) +% cam_x);
                const world_z: u16 = @bitCast(@as(i16, @truncate(wz)) +% cam_z -% 0x0E00);
                const gy = if (use_rot)
                    terrain.?.sampleExact(world_x, world_z).height
                else
                    terrain.?.sampleCached(world_x, world_z).height;
                const rel_gy: i32 = @as(i32, gy -% cam_y);
                if (wy > rel_gy) hit_ground = true;
                const sp = project(wx, rel_gy, wz);
                shad_x[vi] = sp.x;
                shad_y[vi] = sp.y;
            }
        }

        if (is_lander and hit_ground) {
            self.lander_ground_hit = true;
        }

        // First pass: render shadows (color 0)
        if (do_shadow) {
            for (0..model.nfaces) |fi| {
                const f = model.getFace(fi);
                var draw_shad = true;
                if (use_rot) {
                    const rn = mat.?.transform(f.nx, f.ny, f.nz);
                    draw_shad = (rn.y >= 0);
                }
                if (draw_shad) {
                    self.fillTriangle(
                        shad_x[f.v0],
                        shad_y[f.v0],
                        shad_x[f.v1],
                        shad_y[f.v1],
                        shad_x[f.v2],
                        shad_y[f.v2],
                        0,
                    );
                }
            }
        }

        // Second pass: render visible faces (with exact dot(rot_normal, obj_pos) <= 0 culling)
        for (0..model.nfaces) |fi| {
            const f = model.getFace(fi);
            if (use_rot) {
                const rn = mat.?.transform(f.nx, f.ny, f.nz);
                const dot: i32 = @as(i32, math.mulQ15(rn.x, rx)) +
                    @as(i32, math.mulQ15(rn.y, ry)) +
                    @as(i32, math.mulQ15(rn.z, rz));
                if (dot > 0) continue;
            }
            self.fillTriangle(
                proj_x[f.v0],
                proj_y[f.v0],
                proj_x[f.v1],
                proj_y[f.v1],
                proj_x[f.v2],
                proj_y[f.v2],
                f.color,
            );
        }
    }

    /// Exact port of SUB_65174: renders the 12x11 landscape grid back-to-front,
    /// interleaving the 10 depth-sorted bins of scenery, enemies, lander, and particles!
    pub fn renderLandscapeAndBins(
        self: *Renderer,
        terrain: *const terrain_mod.Terrain,
        cam_x: i16,
        cam_y: i16,
        cam_z: i16,
        frame_count: u16,
        prng: *math.Prng,
    ) void {
        const gx0: u16 = (@as(u16, @bitCast(cam_x)) -% 0x0480) & 0xFF00;
        const gz0: u16 = (@as(u16, @bitCast(cam_z)) -% 0x0400) & 0xFF00;
        const base_rx: i16 = -%(@as(i16, @bitCast(@as(u16, @bitCast(cam_x)) -% gx0)));
        const base_rz: i16 = (-%(@as(i16, @bitCast(@as(u16, @bitCast(cam_z)) -% gz0)))) +% 0x0E00;

        // Grid of 13 columns (0..12) x 12 rows (0..11, 0 = near skirt, 11 = far skirt)
        var sx: [12][13]i32 = undefined;
        var sy: [12][13]i32 = undefined;
        var tile_col: [12][13]u8 = undefined;

        const radar_mat = math.Mat3.fromPitchYaw(0, frame_count << 10);

        for (0..12) |row| {
            const is_near = (row == 0);
            const is_far = (row == 11);
            const z_step: i16 = @as(i16, @intCast(row)) - 1;
            const wz: u16 = gz0 +% @as(u16, @bitCast(z_step << 8));
            const rz: i16 = if (is_near)
                0x0900
            else if (is_far)
                0x1300
            else
                base_rz +% ((z_step) << 8);

            for (0..13) |col| {
                const is_left = (col == 0);
                const is_right = (col == 12);
                const x_step: i16 = @as(i16, @intCast(col)) - 1;
                const wx: u16 = gx0 +% @as(u16, @bitCast(x_step << 8));
                const rx: i16 = if (is_left)
                    @as(i16, -0x0580)
                else if (is_right)
                    0x0580
                else
                    base_rx +% (x_step << 8);

                const s = terrain.sampleCached(wx, wz);
                var c = s.color;
                const tb = terrain.tile_map[@as(usize, wz >> 8) * 256 + @as(usize, wx >> 8)];
                if ((tb & 0x20) != 0) {
                    c = assets.virusColor((@as(u16, @bitCast(s.height)) >> 3) & 7);
                }
                tile_col[row][col] = c;

                const rel_y: i16 = s.height -% cam_y;
                const p = project(rx, rel_y, rz);
                sx[row][col] = p.x;
                sy[row][col] = p.y;

                // Queue scenery objects for interior vertices ($651fc -> $64fd4)
                if (!is_near and !is_far and !is_left and !is_right) {
                    const obj = tb & 0x1F;
                    if (obj != 0 and rel_y >= -0x0D00) {
                        const bin = zToBin(rz);
                        if (obj == 0x0B) {
                            // Rotating radar tower: base + spinning dish ($64ec2)
                            self.pushBin(bin, .{ .model_static = .{
                                .model_idx = @intFromEnum(assets.ModelId.radar_base),
                                .rx = rx,
                                .ry = rel_y,
                                .rz = rz,
                            } });
                            self.pushBin(bin, .{ .model_rot = .{
                                .model_idx = @intFromEnum(assets.ModelId.radar_dish),
                                .mat = radar_mat,
                                .rx = rx,
                                .ry = rel_y -% 0x0150,
                                .rz = rz,
                                .is_lander = false,
                            } });
                        } else if (obj == 0x0C) {
                            // Rotating bonus water beast ($64e34)
                            self.pushBin(bin, .{ .model_rot = .{
                                .model_idx = @intFromEnum(assets.ModelId.water_beast),
                                .mat = radar_mat,
                                .rx = rx,
                                .ry = rel_y,
                                .rz = rz,
                                .is_lander = false,
                            } });
                        } else if (assets.sceneryModelIndex(tb)) |m_idx| {
                            self.pushBin(bin, .{ .model_static = .{
                                .model_idx = @intCast(m_idx),
                                .rx = rx,
                                .ry = rel_y,
                                .rz = rz,
                            } });
                        }
                    }
                }
            }
        }

        // Render terrain quads back-to-front (row 10 down to 0) interleaved with depth bins!
        var r_idx: i32 = 10;
        while (r_idx >= 0) : (r_idx -= 1) {
            const r: usize = @intCast(r_idx);
            for (0..12) |c| {
                // Skip far skirt row's color wrap cleanly; quad corners:
                // (r+1, c) -- (r+1, c+1) -- (r, c+1) -- (r, c)
                self.fillQuad(
                    sx[r + 1][c],
                    sy[r + 1][c],
                    sx[r + 1][c + 1],
                    sy[r + 1][c + 1],
                    sx[r][c + 1],
                    sy[r][c + 1],
                    sx[r][c],
                    sy[r][c],
                    tile_col[r + 1][c],
                );
            }

            // Flush depth bin corresponding to this Z slice (r = 9..0)
            if (r < 10) {
                self.flushBin(r, terrain, cam_x, cam_y, cam_z, prng);
            }
        }
    }

    fn flushBin(
        self: *Renderer,
        bin: usize,
        terrain: *const terrain_mod.Terrain,
        cam_x: i16,
        cam_y: i16,
        cam_z: i16,
        prng: *math.Prng,
    ) void {
        const count = self.bin_counts[bin];
        const items = self.bins[bin][0..count];
        const big_part = (bin <= 4); // $654ce: cmp.w #4, d0 -> big 2x2 particles when close!
        for (items) |item| {
            switch (item) {
                .model_rot => |m| {
                    self.drawModel(m.model_idx, m.mat, m.rx, m.ry, m.rz, terrain, cam_x, cam_y, cam_z, m.is_lander);
                },
                .model_static => |m| {
                    self.drawModel(m.model_idx, null, m.rx, m.ry, m.rz, terrain, cam_x, cam_y, cam_z, false);
                },
                .particle => |p| {
                    self.plotParticle(p.sx, p.sy, p.color, p.big or big_part);
                },
                .beam => |b| {
                    // Exact 4-segment jagged 3D lightning beam ($63982)
                    var pts: [5][3]i32 = undefined;
                    pts[0] = .{ b.x0, b.y0, b.z0 };
                    pts[4] = .{ b.x1, b.y1, b.z1 };
                    const dx = @divTrunc(@as(i32, b.x1) - b.x0, 4);
                    const dy = @divTrunc(@as(i32, b.y1) - b.y0, 4);
                    const dz = @divTrunc(@as(i32, b.z1) - b.z0, 4);
                    for (1..4) |k| {
                        const jsh: u4 = if (k == 2) 7 else 8;
                        pts[k] = .{
                            pts[0][0] + dx * @as(i32, @intCast(k)) + (prng.nextWord() >> jsh),
                            pts[0][1] + dy * @as(i32, @intCast(k)) + (prng.nextWord() >> jsh),
                            pts[0][2] + dz * @as(i32, @intCast(k)) + (prng.nextWord() >> jsh),
                        };
                    }
                    for (0..4) |k| {
                        const p0 = project(pts[k][0], pts[k][1], pts[k][2]);
                        const p1 = project(pts[k + 1][0], pts[k + 1][1], pts[k + 1][2]);
                        self.drawLineView(p0.x, p0.y, p1.x, p1.y, 15);
                    }
                },
            }
        }
    }

    /// Exact port of SUB_64ACC: draws the 64x64 top-left radar, blips, fuel bar, and altitude bar.
    pub fn drawRadarAndGauges(
        self: *Renderer,
        terrain: *const terrain_mod.Terrain,
        fuel: u16,
        lander_y: i16,
        frame_count: u16,
        airborne: bool,
    ) void {
        // 64x64 radar at top-left (x=0..63, y=0..63)
        for (0..64) |ry| {
            const dst = self.pixels[ry * WIDTH .. ry * WIDTH + 64];
            const src = terrain.radar_map[ry * 64 .. (ry + 1) * 64];
            @memcpy(dst, src);
        }

        // Draw radar blips (only where radar sector is not blacked out, $64802..$64812)
        for (self.blips[0..self.blip_count]) |b| {
            const rc = terrain_mod.Terrain.worldToRadar(b.wx, b.wz);
            if (terrain.radar_map[rc.y * 64 + rc.x] != 0) {
                const c = b.color & 15;
                self.pixels[rc.y * WIDTH + rc.x] = c;
                if (rc.x + 1 < 64) self.pixels[rc.y * WIDTH + rc.x + 1] = c;
            }
        }

        // Fuel bar (y = HUD_HEIGHT+1..HUD_HEIGHT+2, x = 64 .. 64 + fuel>>4, color 11 orange)
        var show_fuel = (fuel > 0);
        if (airborne and fuel <= 0x02AA) {
            if (fuel < 0x0155) {
                show_fuel = (frame_count & 2) == 0;
            } else {
                show_fuel = (frame_count & 4) == 0;
            }
        }
        if (show_fuel) {
            const fw: i32 = @intCast(fuel >> 4);
            self.drawHLineView(64, 64 + fw, 1, 11);
            self.drawHLineView(64, 64 + fw, 2, 11);
        }

        // Altitude bar (y = HUD_HEIGHT+4..HUD_HEIGHT+5, color 2 green)
        const alt_raw: i32 = (@as(i32, terrain_mod.SEA_LEVEL) - @as(i32, lander_y)) >> 7;
        if (alt_raw >= 0) {
            const aw = @min(alt_raw, 250);
            self.drawHLineView(64, 64 + aw, 4, 2);
            self.drawHLineView(64, 64 + aw, 5, 2);
        }
    }

    /// Exact port of SUB_65908 / SUB_658CC: draws the top 16-scanline HUD bar
    /// (score, lives, smart missiles, wave number, high score).
    pub fn drawHudBar(
        self: *Renderer,
        score: i32,
        high_score: i32,
        wave_num: u16,
        lives: u16,
        missiles: u16,
        full_width: bool,
    ) void {
        const x0: i32 = if (full_width) 0 else 64;
        // Border lines (color 4 dark gray, 14 mid gray, 6 light gray interior)
        self.drawHLineScreen(x0, 319, 0, 4);
        self.drawHLineScreen(x0, 319, 1, 14);
        for (2..14) |y| self.drawHLineScreen(x0, 319, @intCast(y), 6);
        self.drawHLineScreen(x0, 319, 14, 14);
        self.drawHLineScreen(x0, 319, 15, 4);

        if (full_width) return;

        // Labels matching $658a4
        _ = self.drawText(80, 0, 4, "score");
        _ = self.drawText(205, 0, 4, "wave");
        _ = self.drawText(262, 0, 4, "hi-score");

        // Score right-aligned under "score"
        var buf: [16]u8 = undefined;
        const sc_str = std.fmt.bufPrint(&buf, "{d}", .{score}) catch "0";
        const sc_x: i32 = 112 - @as(i32, @intCast(sc_str.len)) * 8;
        _ = self.drawText(@max(66, sc_x), 8, 15, sc_str);

        // Wave number (1-indexed)
        const w_str = std.fmt.bufPrint(&buf, "{d}", .{wave_num + 1}) catch "1";
        _ = self.drawText(218, 8, 15, w_str);

        // High score
        const hi_str = std.fmt.bufPrint(&buf, "{d}", .{high_score}) catch "0";
        _ = self.drawText(262, 8, 15, hi_str);

        // Remaining lives icons (up to 7, glyph 0x7b..0x7e = small lander)
        if (lives > 1) {
            const nl = @min(lives - 1, 7);
            for (0..nl) |i| {
                const lx: i32 = 172 - @as(i32, @intCast(i)) * 8;
                _ = self.drawGlyph(lx, 3, 9, '{');
            }
        }

        // Smart missiles icons (up to 8)
        const nm = @min(missiles, 8);
        for (0..nm) |i| {
            const mx: i32 = 200 - @as(i32, @intCast(i)) * 8;
            _ = self.drawGlyph(mx, 3, 3, 0x7F);
        }
    }

    /// Draws one glyph from the extracted proportional 8x9 bitmap font ($4f4d0) and returns advance width.
    pub fn drawGlyph(self: *Renderer, x: i32, y: i32, color: u8, ch: u8) i32 {
        if (ch < 0x20 or ch >= 0x20 + 108) return 5;
        const idx: usize = ch - 0x20;
        const base = idx * 10;
        const adv: i32 = assets.font_raw[base + 9];
        const c = color & 15;

        for (0..9) |row| {
            const bits = assets.font_raw[base + row];
            if (bits == 0) continue;
            const py = y + @as(i32, @intCast(row));
            if (py < 0 or py >= @as(i32, @intCast(HEIGHT))) continue;
            const dst_row = self.pixels[@as(usize, @intCast(py)) * WIDTH ..];
            for (0..8) |bit| {
                if ((bits & (@as(u8, 0x80) >> @intCast(bit))) != 0) {
                    const px = x + @as(i32, @intCast(bit));
                    if (px >= 0 and px < @as(i32, @intCast(WIDTH))) {
                        dst_row[@intCast(px)] = c;
                    }
                }
            }
        }
        return adv;
    }

    pub fn drawText(self: *Renderer, x: i32, y: i32, color: u8, text: []const u8) i32 {
        var cx = x;
        for (text) |ch| {
            cx += self.drawGlyph(cx, y, color, ch);
        }
        return cx;
    }

    /// Converts the 320x200 indexed framebuffer to XRGB8888 output buffer.
    pub fn blitToXrgb8888(self: *const Renderer, out: []u32) void {
        for (self.pixels, 0..) |idx, i| {
            out[i] = self.palette[idx & 15];
        }
    }
};

test "renderer triangle and font" {
    var r = Renderer{};
    r.init();
    r.fillTriangle(10, 10, 50, 10, 30, 40, 2);
    try std.testing.expectEqual(@as(u8, 2), r.pixels[(HUD_HEIGHT + 20) * WIDTH + 30]);
    const end_x = r.drawText(10, 2, 15, "VIRUS");
    try std.testing.expect(end_x > 30);
}

//! Exact procedural 8-wave Fourier landscape generator, scenery map, virus infection,
//! and 64x64 radar terrain bitmap from Virus ($643d8, $64cea, $656b2, $6584e, $615a0).

const std = @import("std");
const assets = @import("assets.zig");
const math = @import("math.zig");

pub const SEA_LEVEL: i16 = 0x0560;
pub const SHORE_LEVEL: i16 = 0x0510;
pub const LAUNCHPAD_Y: i16 = 0x0420;

pub const TerrainSample = struct {
    height: i16,
    color: u8,
};

pub const Terrain = struct {
    world_id: u16 = 0xFFFF,
    /// 256x256 quantized heightmap ($2ca06): height = (byte << 3) + 0xFD68
    height_map: [256 * 256]u8 = undefined,
    /// 256x256 tile scenery & infection map ($1ca06):
    ///   bit 5 (0x20): virus infected
    ///   bit 4 (0x10): destroyed / ruined
    ///   bits 0..3: scenery object type (1..9 trees/houses, 10 beacon, 11 radar tower, 12 water beast)
    tile_map: [256 * 256]u8 = undefined,
    /// 64x64 4-bit radar terrain map ($96a6): 0 = blacked out (radar tower destroyed)
    radar_map: [64 * 64]u8 = undefined,

    /// Queue of up to 4 recently infected trees for Mutants to seek ($10e4..$10fb)
    mutated_targets: [4]?[3]i16 = .{ null, null, null, null },

    pub fn currentMutatedTarget(self: *const Terrain) ?[3]i16 {
        return self.mutated_targets[0];
    }

    pub fn padLimit(self: *const Terrain) u16 {
        return if (self.world_id == 0) 0x0900 else 0x0A00;
    }

    /// Exact port of SUB_656B2: computes exact height & terrain color at world (x, z).
    pub fn sampleExact(self: *const Terrain, wx: u16, wz: u16) TerrainSample {
        const pad_lim = self.padLimit();
        if (wx < pad_lim and wz < pad_lim) {
            return .{ .height = LAUNCHPAD_Y, .color = launchpadColor(wx, wz) };
        }

        const x: u16 = wx;
        const z: u16 = wz;
        const x2: u16 = x << 1;
        const z2: u16 = z << 1;
        const x4: u16 = x2 << 1;
        const z4: u16 = z2 << 1;

        var sum: i32 = 0;
        // 1. + sin(x - 2z)
        sum += math.sin16(x -% z2);
        // 2. + sin(3x + z)
        sum += math.sin16(x2 +% z +% x);
        // 3. + sin(3z - 2x)
        sum += math.sin16(z2 -% x2 +% z);
        // 4. + 1/2 sin(4x - 5z)
        sum += math.sin16(x4 -% z4 -% z) >> 1;
        // 5. + 1/2 sin(2z - 5x)
        sum += math.sin16(z2 -% x4 -% x) >> 1;
        // 6. + 1/2 sin(6x + 5z)
        sum += math.sin16(x4 +% x2 +% z4 +% z) >> 1;
        // 7. + 1/4 sin(11x - 7z)
        const x11: u16 = (x4 << 1) +% x +% x2;
        sum += math.sin16(x11 -% z4 -% z2 -% z) >> 2;
        // 8. + 1/4 sin(11x + 11z)
        sum += math.sin16((z4 << 1) +% x11 +% z2 +% z) >> 2;

        // 16-bit signed accumulator wrap as in `adda.w d1, a1`
        const sum16: i16 = @truncate(sum);
        var h: i16 = undefined;
        switch (self.world_id) {
            0 => {
                h = (-%(sum16 >> 7)) +% 0x0520;
            },
            1 => {
                h = (sum16 >> 6) +% 0x0700;
            },
            else => {
                var v: i16 = -%(sum16 >> 6);
                if (v >= 0) v = -%v;
                h = v +% 0x0600;
            },
        }

        if (h <= SHORE_LEVEL) {
            return .{ .height = h, .color = 9 };
        } else if (h > SEA_LEVEL) {
            return .{ .height = SEA_LEVEL, .color = 8 };
        } else {
            return .{ .height = h, .color = 7 };
        }
    }

    /// Exact port of SUB_6584E: fast cached lookup from 256x256 heightmap ($2ca06).
    pub fn sampleCached(self: *const Terrain, wx: u16, wz: u16) TerrainSample {
        const pad_lim = self.padLimit();
        if (wx < pad_lim and wz < pad_lim) {
            return .{ .height = LAUNCHPAD_Y, .color = launchpadColor(wx, wz) };
        }
        const tx: usize = wx >> 8;
        const tz: usize = wz >> 8;
        const b: u16 = self.height_map[tz * 256 + tx];
        const h: i16 = @bitCast((b << 3) +% 0xFD68);
        if (h <= SHORE_LEVEL) {
            const band: u8 = @intCast(((@as(u16, @bitCast(h)) >> 3) & 3) + 9);
            return .{ .height = h, .color = band };
        } else if (h >= SEA_LEVEL) {
            return .{ .height = h, .color = 8 };
        } else {
            return .{ .height = h, .color = 7 };
        }
    }

    pub fn launchpadColor(wx: u16, wz: u16) u8 {
        const tx: usize = (wx >> 8) & 0x0F;
        const tz: usize = (wz >> 8) & 0x0F;
        const idx = @min(tz * 8 + tx, assets.launchpad_map_raw.len - 1);
        return assets.launchpad_map_raw[idx];
    }

    pub fn tileAt(self: *const Terrain, wx: u16, wz: u16) u8 {
        const tx: usize = (wx +% 0x80) >> 8;
        const tz: usize = (wz +% 0x80) >> 8;
        return self.tile_map[tz * 256 + tx];
    }

    pub fn tilePtrAt(self: *Terrain, wx: u16, wz: u16) *u8 {
        const tx: usize = (wx +% 0x80) >> 8;
        const tz: usize = (wz +% 0x80) >> 8;
        return &self.tile_map[tz * 256 + tx];
    }

    /// Exact port of SUB_643D8: generates heightmap (if world changed), places all scenery,
    /// launchpad beacons, 64 radar towers, water beast, and renders the 64x64 radar map.
    pub fn generate(self: *Terrain, world_id: u16, prng: *math.Prng) void {
        const changed = (self.world_id != world_id);
        self.world_id = world_id;

        if (changed) {
            for (0..256) |tz| {
                for (0..256) |tx| {
                    const s = self.sampleExact(@intCast(tx << 8), @intCast(tz << 8));
                    const q: u16 = (@as(u16, @bitCast(s.height)) -% 0xFD61) >> 3;
                    self.height_map[tz * 256 + tx] = @truncate(q);
                }
            }
        }

        @memset(&self.tile_map, 0);
        self.mutated_targets = .{ null, null, null, null };

        // Place random scenery on land ($644d2..$6454a)
        const placements = [_]struct { count: usize, kind: u8 }{
            .{ .count = 0x120, .kind = 4 },
            .{ .count = 0x080, .kind = 1 },
            .{ .count = 0x100, .kind = 5 },
            .{ .count = 0x300, .kind = 6 },
            .{ .count = 0x180, .kind = 3 },
            .{ .count = 0x100, .kind = 2 },
            .{ .count = 0x070, .kind = 7 },
            .{ .count = 0x060, .kind = 8 },
            .{ .count = 0x050, .kind = 9 },
        };
        for (placements) |pl| {
            for (0..pl.count + 1) |_| {
                const r = prng.nextU16();
                const tx: u16 = r & 0xFF;
                const tz: u16 = r >> 8;
                const s = self.sampleCached(tx << 8, tz << 8);
                if (s.height <= SHORE_LEVEL and s.height != LAUNCHPAD_Y) {
                    const idx = @as(usize, tz) * 256 + @as(usize, tx);
                    self.tile_map[idx] = (self.tile_map[idx] & 0xE0) | pl.kind;
                }
            }
        }

        // Place optional water beast ($64734)
        {
            const r = prng.nextU16();
            const tx: u16 = r & 0xFF;
            const tz: u16 = r >> 8;
            const s = self.sampleExact(tx << 8, tz << 8);
            if (s.color == 8) {
                self.tile_map[@as(usize, tz) * 256 + @as(usize, tx)] = 0x0C;
            }
        }

        // Launchpad beacons ($6455a)
        self.tile_map[0x0107] = 0x0A;
        self.tile_map[0x0307] = 0x0A;
        self.tile_map[0x0507] = 0x0A;

        // 8x8 grid of 64 rotating radar towers ($6456c..$645aa)
        var rz: usize = 0x06;
        while (rz < 256) : (rz += 0x20) {
            var rx: usize = 0x06;
            while (rx < 256) : (rx += 0x20) {
                self.tile_map[rz * 256 + rx] = 0x0B;
            }
        }

        // Build 64x64 radar terrain bitmap ($645ac..$64724)
        var prev_h: i16 = 0;
        var wz: u32 = 0;
        while (wz < 0x10000) : (wz += 0x0400) {
            var wx: u32 = 0;
            while (wx < 0x10000) : (wx += 0x0400) {
                const s = self.sampleCached(@intCast(wx), @intCast(wz));
                const rcoord = worldToRadar(@intCast(wx), @intCast(wz));
                var col: u8 = 6; // gray launchpad / default
                if (s.color == 8) {
                    col = 8; // blue water
                } else if (s.color == 7 or (s.color >= 9 and s.color <= 12)) {
                    col = if (s.height < prev_h) 10 else 9; // relief-shaded green land!
                }
                self.radar_map[rcoord.y * 64 + rcoord.x] = col;
                prev_h = s.height;
            }
        }
    }

    pub fn worldToRadar(wx: u16, wz: u16) struct { x: usize, y: usize } {
        const rx: usize = @intCast((wx +% 0x8000) >> 10);
        const ry: usize = @intCast((0 -% (wz +% 0x8000)) >> 10);
        return .{ .x = rx & 63, .y = ry & 63 };
    }

    /// Exact port of SUB_615A0: virus particle lands at (wx, wz), infecting the tile
    /// and updating the 64x64 radar bitmap to color 12 (brown/red) if radar is active.
    pub fn infectAt(self: *Terrain, wx: u16, wz: u16) void {
        const gx: u16 = (wx & 0xFF00) +% 0x0100;
        const gz: u16 = (wz & 0xFF00) +% 0x0100;
        const s = self.sampleCached(gx, gz);
        if (s.height > SHORE_LEVEL or s.height == LAUNCHPAD_Y) return;

        const rc = worldToRadar(wx, wz);
        const rp = &self.radar_map[rc.y * 64 + rc.x];
        if (rp.* != 0) {
            rp.* = 12; // infected brown/red on radar (planes 2+3 = 12)
        }

        const tp = self.tilePtrAt(wx, wz);
        tp.* |= 0x20;
        const obj = tp.* & 0x1F;
        if (obj >= 1 and obj < 4) {
            // Mutated tree! Push into first free slot (or slot 3 if full)
            const pos: [3]i16 = .{
                @bitCast(wx),
                s.height -% 0x00B8,
                @bitCast(wz),
            };
            var placed = false;
            for (&self.mutated_targets) |*slot| {
                if (slot.* == null) {
                    slot.* = pos;
                    placed = true;
                    break;
                }
            }
            if (!placed) self.mutated_targets[3] = pos;
        }
    }

    /// Exact port of SUB_64CEA: destroying a radar tower blacks out its 8x8 sector on the radar.
    pub fn blackoutRadarSector(self: *Terrain, wx: u16, wz: u16) void {
        var bx: u16 = ((wx +% 0x1000) & 0xE000) -% 0x1000;
        var bz: u16 = ((wz +% 0x1000) & 0xE000) -% 0x0A00;
        for (0..8) |_| {
            for (0..8) |_| {
                const rc = worldToRadar(bx, bz);
                self.radar_map[rc.y * 64 + rc.x] = 0;
                bx +%= 0x0400;
            }
            bx -%= 0x2000;
            bz +%= 0x0400;
        }
    }

    /// Shift mutated-tree target queue if slot 0 was destroyed or empty.
    pub fn updateMutatedQueue(self: *Terrain) void {
        const t0 = self.mutated_targets[0] orelse {
            if (self.mutated_targets[1] != null or self.mutated_targets[2] != null or self.mutated_targets[3] != null) {
                self.mutated_targets[0] = self.mutated_targets[1];
                self.mutated_targets[1] = self.mutated_targets[2];
                self.mutated_targets[2] = self.mutated_targets[3];
                self.mutated_targets[3] = null;
            }
            return;
        };
        const t = self.tileAt(@bitCast(t0[0]), @bitCast(t0[2]));
        const obj = t & 0x1F;
        if (obj == 0 or (obj & 0x10) != 0) {
            self.mutated_targets[0] = self.mutated_targets[1];
            self.mutated_targets[1] = self.mutated_targets[2];
            self.mutated_targets[2] = self.mutated_targets[3];
            self.mutated_targets[3] = null;
        }
    }

    pub fn countInfectedTiles(self: *const Terrain) u32 {
        var count: u32 = 0;
        for (self.tile_map) |b| {
            if ((b & 0x20) != 0) count += 1;
        }
        return count;
    }

    pub fn totalLandEstimate(self: *const Terrain) u32 {
        return switch (self.world_id) {
            0 => 0x9000,
            1 => 0x64BA,
            else => 0xCB89,
        };
    }
};

test "terrain generation and launchpad" {
    var prng = math.Prng{};
    var t = Terrain{};
    t.generate(0, &prng);
    const pad = t.sampleCached(0x0400, 0x0400);
    try std.testing.expectEqual(LAUNCHPAD_Y, pad.height);
    try std.testing.expectEqual(@as(u8, 15), pad.color); // white "H" center
}

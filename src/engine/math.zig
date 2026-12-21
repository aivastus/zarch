//! Exact fixed-point 3D math, LUTs, rotation matrices, and PRNG from Virus ($604aa, $66600).

const std = @import("std");
const assets = @import("assets.zig");

/// 3x3 Q15 rotation matrix (matching $1084..$1095 layout in Virus).
pub const Mat3 = struct {
    m: [9]i16 = .{ 32767, 0, 0, 0, 32767, 0, 0, 0, 32767 },

    /// Exact port of SUB_604AA: builds rotation matrix from 16-bit (pitch, yaw) angles.
    ///   [  cp*cy   -sp*cy    sy  ]
    ///   [   sp       cp       0  ]
    ///   [ -cp*sy    sp*sy    cy  ]
    pub fn fromPitchYaw(pitch: u16, yaw: u16) Mat3 {
        const sp = sin16(pitch);
        const cp = cos16(pitch);
        const sy = sin16(yaw);
        const cy = cos16(yaw);
        return .{
            .m = .{
                mulQ15(cp, cy),
                -%mulQ15(sp, cy),
                sy,
                sp,
                cp,
                0,
                -%mulQ15(cp, sy),
                mulQ15(sp, sy),
                cy,
            },
        };
    }

    pub fn transform(self: Mat3, x: i16, y: i16, z: i16) struct { x: i16, y: i16, z: i16 } {
        const rx = mulQ15(self.m[0], x) +% mulQ15(self.m[1], y) +% mulQ15(self.m[2], z);
        const ry = mulQ15(self.m[3], x) +% mulQ15(self.m[4], y) +% mulQ15(self.m[5], z);
        const rz = mulQ15(self.m[6], x) +% mulQ15(self.m[7], y) +% mulQ15(self.m[8], z);
        return .{ .x = rx, .y = ry, .z = rz };
    }

    /// High byte of column 0 (nose/forward direction, -128..+127).
    pub fn col0High(self: Mat3) struct { x: i16, y: i16, z: i16 } {
        return .{
            .x = @as(i16, @as(i8, @truncate(self.m[0] >> 8))),
            .y = @as(i16, @as(i8, @truncate(self.m[3] >> 8))),
            .z = @as(i16, @as(i8, @truncate(self.m[6] >> 8))),
        };
    }

    /// High byte of column 1 (down/thruster direction, -128..+127).
    pub fn col1High(self: Mat3) struct { x: i16, y: i16, z: i16 } {
        return .{
            .x = @as(i16, @as(i8, @truncate(self.m[1] >> 8))),
            .y = @as(i16, @as(i8, @truncate(self.m[4] >> 8))),
            .z = @as(i16, @as(i8, @truncate(self.m[7] >> 8))),
        };
    }
};

/// Exact 68000 `muls.w d0, d1; swap d1; add.w d1, d1` (Q15 signed multiply).
pub inline fn mulQ15(a: i16, b: i16) i16 {
    const prod: i32 = @as(i32, a) * @as(i32, b);
    const hi: i16 = @truncate(prod >> 16);
    return hi +% hi;
}

/// Exact 1024-entry sin lookup ($4dbd0): angle u16 -> index (angle >> 6).
pub inline fn sin16(angle: u16) i16 {
    const idx: usize = @intCast(angle >> 6);
    return assets.readI16LE(assets.sin_lut_raw, idx * 2);
}

pub inline fn cos16(angle: u16) i16 {
    return sin16(angle +% 0x4000);
}

/// Exact 64-bit Fibonacci-swap PRNG used throughout Virus ($101a, $101e).
pub const Prng = struct {
    s0: u32 = 0x1234_ABDF,
    s1: u32 = 0x5678_E7F2,

    pub fn reset(self: *Prng) void {
        self.s0 = 0x1234_ABDF;
        self.s1 = 0x5678_E7F2;
    }

    /// Returns the 16-bit signed random word matching:
    ///   move.l $101a, d0; move.l $101e, d1; add.l d1, $101a; swap d0; move.l d0, $101e
    pub fn nextWord(self: *Prng) i16 {
        const d0 = self.s0;
        const d1 = self.s1;
        self.s0 = d0 +% d1;
        const swapped = (d0 >> 16) | (d0 << 16);
        self.s1 = swapped;
        return @bitCast(@as(u16, @truncate(swapped)));
    }

    pub fn nextU16(self: *Prng) u16 {
        return @bitCast(self.nextWord());
    }
};

/// Exact port of SUB_66600: converts Amiga mouse coordinates (mx, my) centered at (128, 128)
/// into target (pitch, yaw) u16 angles using the original atan ($4e3d0) and sqrt ($4e4d0) LUTs.
pub fn mouseToPitchYaw(mx: i16, my: i16) struct { pitch: u16, yaw: u16 } {
    var d0: i16 = (mx -% 128) << 8;
    var d1: i16 = (my -% 128) << 8;
    var d2: u16 = 0;

    if (d0 < 0) {
        d2 ^= 0x6000;
        d0 = -%d0;
    }
    if (d1 < 0) {
        d2 ^= 0xE000;
        d1 = -%d1;
    }

    const ax: u32 = @as(u16, @bitCast(d0));
    const ay: u32 = @as(u16, @bitCast(d1));

    var angle: u16 = 0;
    if (ax == ay) {
        angle = 0x2000;
    } else {
        var maj = ax;
        var min = ay;
        if (maj < min) {
            d2 ^= 0x2000;
            const tmp = maj;
            maj = min;
            min = tmp;
        }
        if (maj != 0) {
            const ratio: u32 = @min(0xFFFF, (min << 16) / maj);
            const idx: usize = @intCast((ratio >> 9) & 0x7F);
            angle = assets.readU16LE(assets.atan_lut_raw, idx * 2);
        }
    }

    if ((d2 & 0x2000) != 0) {
        d2 +%= 0x2000;
        angle = 0 -% angle;
    }
    const yaw: u16 = angle +% d2;

    const r2: u32 = ax * ax + ay * ay;
    const sqrt_idx: usize = @intCast(((r2 >> 16) >> 5) & 0x7FF);
    var pitch: u16 = assets.readU16LE(assets.sqrt_lut_raw, sqrt_idx * 2);
    if (pitch >= 0x4000) pitch = 0x3FFF;
    pitch <<= 1;

    return .{ .pitch = pitch, .yaw = yaw };
}

/// Wrapping 16-bit Manhattan distance used everywhere in Virus (clamped to 0x7FFF).
pub fn manhattanDist(x0: i16, y0: i16, z0: i16, x1: i16, y1: i16, z1: i16) u16 {
    const dx: u32 = @abs(@as(i32, x0 -% x1));
    const dy: u32 = @abs(@as(i32, y0 -% y1));
    const dz: u32 = @abs(@as(i32, z0 -% z1));
    const sum = dx + dy + dz;
    return if (sum >= 0x7FFF) 0x7FFF else @intCast(sum);
}

test "rotation matrix identity at zero angles" {
    const m = Mat3.fromPitchYaw(0, 0);
    // cos(0) = 32767 -> mulQ15(32767, 32767) = 32766
    try std.testing.expect(m.m[0] > 32700);
    try std.testing.expect(m.m[4] > 32700);
    try std.testing.expect(m.m[8] > 32700);
    try std.testing.expectEqual(@as(i16, 0), m.m[1]);
}

//! Embedded original binary assets extracted from Virus.adf via tools/extract_virus.py.

const std = @import("std");

pub const title_screen_raw: []const u8 = @embedFile("title_screen.bin");
pub const palettes_raw: []const u8 = @embedFile("palettes.bin");
pub const sin_lut_raw: []const u8 = @embedFile("sin_lut.bin");
pub const atan_lut_raw: []const u8 = @embedFile("atan_lut.bin");
pub const sqrt_lut_raw: []const u8 = @embedFile("sqrt_lut.bin");
pub const font_raw: []const u8 = @embedFile("font.bin");
pub const launchpad_map_raw: []const u8 = @embedFile("launchpad_map.bin");
pub const virus_colors_raw: []const u8 = @embedFile("virus_colors.bin");
pub const models_raw: []const u8 = @embedFile("models.bin");
pub const scenery_table_raw: []const u8 = @embedFile("scenery_table.bin");
pub const audio_waves_raw: []const u8 = @embedFile("audio_waves.bin");
pub const audio_sfx_raw: []const u8 = @embedFile("audio_sfx.bin");
pub const waves_raw: []const u8 = @embedFile("waves.bin");

pub const ModelId = enum(u8) {
    debris = 0,
    mini_drone = 1,
    lander = 2,
    water_beast = 3,
    pest = 4,
    mutant = 5,
    super_mutant = 6,
    seeder_fly = 7,
    seeder_land = 8,
    bomber = 9,
    virus_bomb = 10,
    fighter = 11,
    fighter_dmg = 12,
    radar_dish = 13,
    radar_base = 14,
    attractor = 15,
    missile = 16,
    mothership = 17,
    fish_r0 = 18,
    fish_r1 = 19,
    fish_l0 = 20,
    fish_l1 = 21,
};

pub const Vec3i16 = struct {
    x: i16,
    y: i16,
    z: i16,
};

pub const Face = struct {
    nx: i16,
    ny: i16,
    nz: i16,
    v0: u8,
    v1: u8,
    v2: u8,
    color: u8,
};

pub const ModelView = struct {
    flags: u16,
    nverts: usize,
    nfaces: usize,
    verts_off: usize,
    faces_off: usize,

    pub fn hasRotation(self: ModelView) bool {
        return (self.flags & 0x0100) != 0;
    }

    pub fn castsShadow(self: ModelView) bool {
        return (self.flags & 0x0200) != 0;
    }

    pub fn getVert(self: ModelView, idx: usize) Vec3i16 {
        const base = self.verts_off + idx * 6;
        return .{
            .x = readI16LE(models_raw, base),
            .y = readI16LE(models_raw, base + 2),
            .z = readI16LE(models_raw, base + 4),
        };
    }

    pub fn getFace(self: ModelView, idx: usize) Face {
        const base = self.faces_off + idx * 10;
        return .{
            .nx = readI16LE(models_raw, base),
            .ny = readI16LE(models_raw, base + 2),
            .nz = readI16LE(models_raw, base + 4),
            .v0 = models_raw[base + 6],
            .v1 = models_raw[base + 7],
            .v2 = models_raw[base + 8],
            .color = models_raw[base + 9],
        };
    }
};

pub fn getModel(index: usize) ModelView {
    const off = readU32LE(models_raw, 4 + index * 4);
    const flags = readU16LE(models_raw, off);
    const nverts = readU16LE(models_raw, off + 2);
    const nfaces = readU16LE(models_raw, off + 4);
    const verts_off = off + 8;
    const faces_off = verts_off + @as(usize, nverts) * 6;
    return .{
        .flags = flags,
        .nverts = nverts,
        .nfaces = nfaces,
        .verts_off = verts_off,
        .faces_off = faces_off,
    };
}

pub fn getModelById(id: ModelId) ModelView {
    return getModel(@intFromEnum(id));
}

pub fn sceneryModelIndex(tile_byte: u8) ?usize {
    const idx = tile_byte & 0x3F;
    const m = scenery_table_raw[idx];
    if (m == 0xFF) return null;
    return m;
}

pub fn readU16LE(buf: []const u8, off: usize) u16 {
    return std.mem.readInt(u16, buf[off..][0..2], .little);
}

pub fn readI16LE(buf: []const u8, off: usize) i16 {
    return std.mem.readInt(i16, buf[off..][0..2], .little);
}

pub fn readU32LE(buf: []const u8, off: usize) u32 {
    return std.mem.readInt(u32, buf[off..][0..4], .little);
}

/// Converts a 12-bit Amiga RGB444 word (`0x0RGB`) into `XRGB8888`.
pub fn rgb444ToXrgb8888(w: u16) u32 {
    const r4: u32 = (w >> 8) & 0xF;
    const g4: u32 = (w >> 4) & 0xF;
    const b4: u32 = w & 0xF;
    const r = (r4 << 4) | r4;
    const g = (g4 << 4) | g4;
    const b = (b4 << 4) | b4;
    return 0xFF00_0000 | (r << 16) | (g << 8) | b;
}

pub fn loadPalette(pal_idx: usize) [16]u32 {
    var out: [16]u32 = undefined;
    const base = pal_idx * 32;
    for (0..16) |i| {
        out[i] = rgb444ToXrgb8888(readU16LE(palettes_raw, base + i * 2));
    }
    return out;
}

pub fn virusColor(idx: usize) u8 {
    return @intCast(readU16LE(virus_colors_raw, (idx & 7) * 2));
}

pub const WaveGroup = struct {
    count: u16,
    delay_start: u16,
    delay_step: u16,
    vel_shift: u16,
    enemy_kind: u16,
};

pub fn getWaveGroupCount(wave_idx: usize) usize {
    const w = wave_idx & 15;
    const off = readU16LE(waves_raw, 2 + w * 2);
    return readU16LE(waves_raw, off);
}

pub fn getWaveGroup(wave_idx: usize, group_idx: usize) WaveGroup {
    const w = wave_idx & 15;
    const off = readU16LE(waves_raw, 2 + w * 2) + 2 + group_idx * 10;
    return .{
        .count = readU16LE(waves_raw, off),
        .delay_start = readU16LE(waves_raw, off + 2),
        .delay_step = readU16LE(waves_raw, off + 4),
        .vel_shift = readU16LE(waves_raw, off + 6),
        .enemy_kind = readU16LE(waves_raw, off + 8),
    };
}

test "extracted assets integrity" {
    try std.testing.expectEqual(@as(usize, 64000), title_screen_raw.len);
    try std.testing.expectEqual(@as(usize, 576), palettes_raw.len);
    try std.testing.expectEqual(@as(usize, 2048), sin_lut_raw.len);
    const lander = getModelById(.lander);
    try std.testing.expectEqual(@as(usize, 9), lander.nverts);
    try std.testing.expectEqual(@as(usize, 9), lander.nfaces);
    try std.testing.expect(lander.hasRotation());
    try std.testing.expect(lander.castsShadow());
}

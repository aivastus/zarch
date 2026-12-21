//! Faithful 4-channel PAL Amiga Paula audio engine ($5821e..$584df).
//! Uses the 9 original raw 8-bit signed PCM waveforms and 56 chained SFX descriptors.

const std = @import("std");
const assets = @import("assets.zig");

pub const SAMPLE_RATE: u32 = 44100;
pub const PAL_VBL_HZ: u32 = 50;
pub const SAMPLES_PER_VBL: usize = SAMPLE_RATE / PAL_VBL_HZ; // 882 stereo frames
const PAULA_CLOCK: f64 = 3_546_895.0;

const SfxDesc = struct {
    duration: u16,
    sfx_id: i16,
    priority: i16,
    next_sfx: u16,
    vol_fixed: i16,
    vol_delta: i16,
    wave_off: u16, // byte offset into $58458 table (0, 6, 12, ..., 48)
    per_fixed: u16,
    per_delta: i16,
};

fn readSfx(idx: usize) SfxDesc {
    const i = if (idx < 56) idx else 0;
    const base = i * 18;
    return .{
        .duration = assets.readU16LE(assets.audio_sfx_raw, base),
        .sfx_id = assets.readI16LE(assets.audio_sfx_raw, base + 2),
        .priority = assets.readI16LE(assets.audio_sfx_raw, base + 4),
        .next_sfx = assets.readU16LE(assets.audio_sfx_raw, base + 6),
        .vol_fixed = assets.readI16LE(assets.audio_sfx_raw, base + 8),
        .vol_delta = assets.readI16LE(assets.audio_sfx_raw, base + 10),
        .wave_off = assets.readU16LE(assets.audio_sfx_raw, base + 12),
        .per_fixed = assets.readU16LE(assets.audio_sfx_raw, base + 14),
        .per_delta = assets.readI16LE(assets.audio_sfx_raw, base + 16),
    };
}

fn getWaveSlice(wave_off: u16) []const u8 {
    const num_waves = assets.readU32LE(assets.audio_waves_raw, 0);
    const wave_idx = @min(@as(usize, (wave_off & 0x7FFF) / 6), @as(usize, num_waves) - 1);
    const meta_off = 4 + wave_idx * 8;
    const pcm_off = assets.readU32LE(assets.audio_waves_raw, meta_off);
    const pcm_len = assets.readU32LE(assets.audio_waves_raw, meta_off + 4);
    const data_start = 4 + @as(usize, num_waves) * 8;
    return assets.audio_waves_raw[data_start + pcm_off .. data_start + pcm_off + pcm_len];
}

const Channel = struct {
    duration: u16 = 0,
    sfx_id: i16 = 0,
    priority: i16 = 0,
    next_sfx: u16 = 0,
    vol_fixed: i16 = 0,
    vol_delta: i16 = 0,
    wave_off: u16 = 0, // bit 15 = started
    per_fixed: u16 = 0,
    per_delta: i16 = 0,

    // Paula hardware playback state
    dma_active: bool = false,
    hw_vol: u16 = 0, // 0..63
    hw_period: u16 = 256,
    phase: f64 = 0.0,
    pcm: []const u8 = &.{},
};

pub const AudioEngine = struct {
    channels: [4]Channel = .{ .{}, .{}, .{}, .{} },
    muted: bool = false,
    lp_l: f32 = 0.0,
    lp_r: f32 = 0.0,

    pub fn stopAll(self: *AudioEngine) void {
        for (&self.channels) |*ch| {
            ch.* = .{};
        }
    }

    /// Exact port of SUB_58258 (trigger SFX at full volume).
    pub fn playSfx(self: *AudioEngine, sfx_idx: u16) void {
        self.triggerInternal(sfx_idx, 0);
    }

    /// Exact port of SUB_58240 (distance-attenuated SFX).
    /// Distance d1 adjusts volume: `vol_adj = -((d1 - 0x2000) >> 2)` (clamped if too far).
    pub fn playSfxDist(self: *AudioEngine, sfx_idx: u16, dist: u16) void {
        if (self.muted) return;
        const raw: i32 = @as(i32, dist) - 0x2000;
        const adj: i16 = @truncate((-raw) >> 2);
        self.triggerInternal(sfx_idx, adj);
    }

    fn triggerInternal(self: *AudioEngine, sfx_idx: u16, vol_offset: i16) void {
        if (self.muted or sfx_idx >= 56) return;
        const desc = readSfx(sfx_idx);
        const match_id: i16 = @as(i16, @as(i8, @truncate(desc.sfx_id)));

        // Check if same sfx_id already playing on any channel (low byte match)
        for (&self.channels) |*ch| {
            const ch_id: i16 = @as(i16, @as(i8, @truncate(ch.sfx_id)));
            if (ch.duration != 0 and ch_id == match_id) {
                if ((desc.next_sfx & 0x8000) != 0) {
                    if ((desc.next_sfx & 0x4000) != 0) return;
                    ch.vol_fixed = desc.vol_fixed +% vol_offset;
                    return;
                }
                const same_wave = (ch.wave_off & 0x7FFF) == (desc.wave_off & 0x7FFF);
                const old_wave_hi: u16 = if (same_wave) (ch.wave_off & 0x8000) else 0;
                loadChannel(ch, desc, vol_offset);
                ch.wave_off |= old_wave_hi;
                return;
            }
        }

        // Find a free channel ($582ac..$582e6)
        for (&self.channels) |*ch| {
            if (ch.duration == 0) {
                loadChannel(ch, desc, vol_offset);
                return;
            }
        }

        // Steal lowest-priority channel if desc.priority >= lowest priority ($582ea..$58374)
        var best_idx: usize = 0;
        var lowest_prio: i16 = self.channels[0].priority;
        for (1..4) |i| {
            if (self.channels[i].priority < lowest_prio) {
                lowest_prio = self.channels[i].priority;
                best_idx = i;
            }
        }
        if (desc.priority >= lowest_prio) {
            loadChannel(&self.channels[best_idx], desc, vol_offset);
        }
    }

    fn loadChannel(ch: *Channel, desc: SfxDesc, vol_offset: i16) void {
        ch.duration = desc.duration;
        ch.sfx_id = desc.sfx_id;
        ch.priority = desc.priority;
        ch.next_sfx = desc.next_sfx;
        ch.vol_fixed = desc.vol_fixed +% vol_offset;
        ch.vol_delta = desc.vol_delta;
        ch.wave_off = desc.wave_off & 0x7FFF;
        ch.per_fixed = desc.per_fixed;
        ch.per_delta = desc.per_delta;
    }

    /// Exact 50 Hz PAL VBL tick ($58376..$58456).
    pub fn tickVbl(self: *AudioEngine) void {
        for (&self.channels) |*ch| {
            if (ch.duration == 0) continue;

            var loops: usize = 0;
            while (loops < 4) : (loops += 1) {
                if ((ch.wave_off & 0x8000) == 0) {
                    // Start DMA with waveform
                    ch.pcm = getWaveSlice(ch.wave_off);
                    ch.phase = 0.0;
                    ch.hw_period = @as(u16, ch.per_fixed >> 8) +% 0x7C;
                    ch.dma_active = true;
                    ch.wave_off |= 0x8000;
                }

                ch.duration -%= 1;
                if (ch.duration == 0) {
                    const nxt = ch.next_sfx & 0x00FF;
                    if (nxt != 0 and nxt < 56) {
                        const nd = readSfx(nxt);
                        const same_wave = (ch.wave_off & 0x7FFF) == (nd.wave_off & 0x7FFF);
                        ch.duration = nd.duration;
                        ch.sfx_id = nd.sfx_id;
                        ch.priority = nd.priority;
                        ch.next_sfx = nd.next_sfx;
                        ch.vol_delta = nd.vol_delta;
                        ch.wave_off = if (same_wave) (nd.wave_off | 0x8000) else (nd.wave_off & 0x7FFF);
                        ch.per_fixed = nd.per_fixed;
                        ch.per_delta = nd.per_delta;
                        continue;
                    } else {
                        ch.duration = 0;
                        ch.sfx_id = 0;
                        ch.dma_active = false;
                        break;
                    }
                }

                ch.vol_fixed +%= ch.vol_delta;
                if (ch.vol_fixed < 0) {
                    ch.duration = 0;
                    ch.sfx_id = 0;
                    ch.dma_active = false;
                    break;
                }
                if (ch.vol_fixed >= 0x1000) ch.vol_fixed = 0x0FFF;
                ch.hw_vol = @intCast(@as(u16, @bitCast(ch.vol_fixed)) >> 6);

                if (ch.per_delta != 0) {
                    ch.per_fixed = @bitCast(@as(i16, @bitCast(ch.per_fixed)) +% ch.per_delta);
                    ch.hw_period = @as(u16, ch.per_fixed >> 8) +% 0x7C;
                }
                break;
            }
        }
    }

    /// Mix one 50 Hz PAL VBL chunk (882 stereo i16 frames) with Amiga LRRL panning + soft low-pass.
    pub fn mixVbl(self: *AudioEngine, out_stereo: []i16) void {
        self.tickVbl();
        const frames = out_stereo.len / 2;

        // Amiga hard-stereo with 70% separation (Ch 0,3 -> Left; Ch 1,2 -> Right)
        const pan_l = [4]f32{ 0.85, 0.15, 0.15, 0.85 };
        const pan_r = [4]f32{ 0.15, 0.85, 0.85, 0.15 };

        for (0..frames) |f| {
            var acc_l: f32 = 0.0;
            var acc_r: f32 = 0.0;

            for (&self.channels, 0..) |*ch, ci| {
                if (!ch.dma_active or ch.pcm.len == 0 or ch.hw_vol == 0) continue;
                const period: f64 = @floatFromInt(@max(ch.hw_period, 124));
                const step = PAULA_CLOCK / (period * @as(f64, SAMPLE_RATE));

                const idx: usize = @intFromFloat(ch.phase);
                const s8: i8 = @bitCast(ch.pcm[idx % ch.pcm.len]);
                const amp: f32 = (@as(f32, @floatFromInt(s8)) / 128.0) * (@as(f32, @floatFromInt(ch.hw_vol)) / 64.0);
                acc_l += amp * pan_l[ci];
                acc_r += amp * pan_r[ci];

                ch.phase += step;
                const flen: f64 = @floatFromInt(ch.pcm.len);
                if (ch.phase >= flen) ch.phase = @mod(ch.phase, flen);
            }

            // Gentle Amiga A500 RC low-pass filter (~7 kHz)
            self.lp_l += 0.55 * (acc_l - self.lp_l);
            self.lp_r += 0.55 * (acc_r - self.lp_r);

            const sl: i32 = @intFromFloat(std.math.clamp(self.lp_l * 14000.0, -32767.0, 32767.0));
            const sr: i32 = @intFromFloat(std.math.clamp(self.lp_r * 14000.0, -32767.0, 32767.0));
            out_stereo[f * 2] = @intCast(sl);
            out_stereo[f * 2 + 1] = @intCast(sr);
        }
    }
};

test "audio engine mixes sfx cleanly" {
    var audio = AudioEngine{};
    audio.playSfx(10); // autocannon shot
    var buf: [SAMPLES_PER_VBL * 2]i16 = undefined;
    audio.mixVbl(&buf);
    var energy: i64 = 0;
    for (buf) |s| energy += @abs(s);
    try std.testing.expect(energy > 0);
}

pub const assets = @import("assets.zig");
pub const audio = @import("audio.zig");
pub const game = @import("game.zig");
pub const math = @import("math.zig");
pub const render = @import("render.zig");
pub const terrain = @import("terrain.zig");

pub const NATIVE_W = render.WIDTH;
pub const NATIVE_H = render.HEIGHT;
pub const AUDIO_SAMPLE_RATE = audio.SAMPLE_RATE;
pub const PAL_VBL_HZ = audio.PAL_VBL_HZ;
pub const AUDIO_SAMPLES_PER_VBL = audio.SAMPLES_PER_VBL;
pub const Game = game.Game;
pub const InputState = game.InputState;
pub const GameMode = game.GameMode;

test {
    _ = assets;
    _ = math;
    _ = audio;
    _ = terrain;
    _ = render;
    _ = game;
}

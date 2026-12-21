# Virus (Zarch) Amiga — Reverse-Engineering Map

Complete reverse-engineering reference for **David Braben's *Virus* (1988, Amiga OCS, assembled 20/8/88 from `AmVir9`)**, extracted directly from `Virus.adf` (`VIRUS - Quartex`).

---

## 1. Disk & Executable Unpacking

`Virus.adf` (901,120 bytes, Amiga OFS `DOS\0`) contains:
- `s/startup-sequence` — displays `s/message` and executes `VIRUS`
- `virus` (102,684 bytes) — 2-hunk Amiga executable (`HUNK_CODE` 102,608 B + `HUNK_BSS` 4 B)

### Stage 1 Loader & ByteKiller Decruncher
1. `hunk0 + 0x00..0x83`: Enters Supervisor mode, disables DMA/interrupts, copies `0x6420` longs from `hunk0 + 0x84` to `$000100`, jumps to `$000124`.
2. `$000124..$00020b`: Classic backwards **ByteKiller** decruncher reading from `$00020c` (`crunched_len = 0x18F14`, `uncrunched_len = 0x6F000`, `xor_checksum = 0xF9D2F8B3`) into `$001000..$06FFFF` (454,656 bytes), verifies `checksum == 0`, and jumps to `$001000` (`jmp $63ec8`).

---

## 2. Unpacked 512 KB Chip RAM Memory Map

| Address Range | Size | Contents |
|---|---|---|
| `$01000`–`$01005` | 6 B | Entry trampoline (`jmp $63ec8`) |
| `$01006`–`$010FF` | ~250 B | Core globals: framebuffer ptrs, PRNG seeds (`$101a`, `$101e`), score (`$103e`), extra-life threshold (`$1046`), lander pos/vel (`$1060..$106b`), camera (`$107e..$1083`), rotation matrices (`$1084`, `$109c`, `$10ae`, `$10c0`, `$10d2`), mutated-tree queue (`$10e4..$10fb`) |
| `$01104`–`$0168F` | ~1.4 KB | Projected vertex buffer (`8 B/vert`: `(sx, sy, shadow_sx, shadow_sy)`) & landscape tile screen grid |
| `$016AC`–`$096A5` | 32 KB | 10 depth-sort bins (`$16AC`..`$96A4`, `0xCCC` = 3,276 bytes per bin) |
| `$096A6`–`$09EA5` | 2 KB | `64×64×4bpp` Radar terrain bitmap (4 bitplanes, 8 bytes/plane/row) |
| `$09EA6`–`$0A2A5` | 1 KB | Per-frame radar blip list (`(x, z, color)` × 6 B) |
| `$0A2A6`–`$0BD03` | ~6.7 KB | Particle array (max 375 particles × 18 bytes) |
| `$0BD04`–`$0C703` | 2.5 KB | Enemy / missile array (max 128 entities × 20 bytes) |
| `$0CA06`–`$1CA05` | 64 KB | Precomputed polygon edge-slope table (`dx / dy` for `dx, dy ∈ [-64..+63]`, center `$14b06`) |
| `$1CA06`–`$2CA05` | 64 KB | `256×256` tile scenery & infection map (`bit 5` = virus infected, `bit 4` = destroyed, `bits 0..3` = scenery ID `0..12`) |
| `$2CA06`–`$3CA05` | 64 KB | `256×256` quantized landscape heightmap (`y = (byte << 3) + 0xFD68`) |
| `$3CA06`–`$3CA65` | 96 B | State flags & double-buffered Copperlists (`$3ca1e`, `$3ca42`) |
| `$3CA66`–`$4A54F` | 56 KB | 9 raw 8-bit signed PCM audio waveforms |
| `$4B548`–`$4D96F` | 9.2 KB | 43 3D polygonal models (player lander, 10+ enemies/missiles/fish, intact/mutated/destroyed scenery) |
| `$4D970`–`$4F4CF` | 7 KB | Pixel/span masks, 1024-entry Q15 `sin` LUT (`$4dbd0`), 128-entry `atan` LUT (`$4e3d0`), 2048-entry `sqrt` LUT (`$4e4d0`) |
| `$4F4D0`–`$4F907` | 1,080 B | 108 proportional `8×9` bitmap font glyphs (`0x20..0x8B`, 10 bytes/glyph) |
| `$4F908`–`$57607` | 32,000 B | `320×200×4bpp` planar *VIRUS* title screen |
| `$57608`–`$57847` | 576 B | In-game & title 16-color Amiga RGB444 palettes + brightness fade steps |
| `$5788A`–`$57D15` | 1.2 KB | 12 per-color fast particle pixel plotters |
| `$57D4E`–`$584DF` | 1.9 KB | 56 SFX envelope descriptors (`$57d4e`), pointer table (`$5813e`), 4-channel Paula audio engine (`$5821e`), 9-entry waveform table (`$58458`) |
| `$584E0`–`$604A9` | 32 KB | Font renderers, screen swap/Blitter clear, 24 unrolled horizontal span fillers (`0..15` solid, `16..23` checkerboard dither of `k` & `k+8`) |
| `$604AA`–`$682C7` | 32 KB | Complete 68000 game engine (~110 subroutines) |

---

## 3. Core Subsystems

### 3.1 Display & Rendering (`320×200`, 16 Colors + 8 Dithered Shades)
- **Top HUD bar**: `Y = 0..15` (16 scanlines: score, lives, missiles, wave, high score).
- **3D Viewport**: `320×184` (`Y = 16..199`, buffer pointer `$100a = $1006 + $280`).
- **Projection**: `sx = (x * 256) / z + 160`, `sy = (y * 256) / z + 70` (Y increases downward).
- **Landscape Grid (`$65174`)**: `10×10` visible tile window (with skirt rows/cols) rendered back-to-front (`row = 10..0`), interleaving 10 Z-sorted object/particle bins (`$64d94`).
- **3D Models (`$6735a..$6776b`)**: Header `(flags: u16, nverts-1: u16, nfaces-1: u16, face_off: u16)`. Vertices are `(x, y, z)` `i16`. Faces are `(nx, ny, nz: i16, v0_ptr, v1_ptr, v2_ptr: u32, color: u32)`.
  - `flags & 0x0100`: Rotate by 3×3 matrix and backface-cull via `dot(rot_normal, obj_pos) <= 0`.
  - `flags & 0x0200`: Project vertices vertically onto `ground_y` and render downward-facing polygons (`rot_ny >= 0`) as black (`color 0`) shadows.

### 3.2 Procedural Fourier Landscape (`$656b2` / `$643d8`)
World space is `0..65535` (`256×256` wrapping tiles of `$100` units each).
- **Launchpad**: `x < $0900 && z < $0900` (map 0) or `< $0A00` (maps 1–2) is flat at `y = $0420` with an `8×8` white `"H"` helipad tile pattern (`$657b4`).
- **Terrain Height**: Sum of 8 2D sine waves from the 1024-entry Q15 `sin` LUT:
  `sin(x-2z) + sin(3x+z) + sin(-2x+3z) + ½sin(4x-5z) + ½sin(-5x+2z) + ½sin(6x+5z) + ¼sin(11x-7z) + ¼sin(11x+11z)`
  - **Map 0** (Waves 1–4): `y = -(sum >> 7) + $0520`
  - **Map 1** (Waves 5–9): `y = +(sum >> 6) + $0700` (more water, steeper peaks)
  - **Map 2** (Waves 10+): `y = -(sum >> 6) + $0600` (wait: `neg` + `neg` -> `abs` or inverted valleys: `if -(sum>>6) >= 0 then neg` = `-abs(sum>>6) + $0600`!)
  - **Sea Level**: Clamped at `y = $0560` (color `8` blue); shore `y ∈ ($0510..$0560)` (color `7` yellow); land `y <= $0510` (colors `9..12`, or infected colors from `$65578`).
- **Scenery (`$644c0`)**: Randomly places 9 types of trees/houses/buildings on land, 3 launchpad beacons (`0x0a`), a regular `8×8` grid of 64 rotating radar towers (`0x0b`, every `$20` tiles), and a hidden bonus water creature (`0x0c`). Destroying a radar tower blacks out its `8×8` pixel sector on the `64×64` radar map (`$64cea`).

### 3.3 Lander Flight Model & Controls (`$66600`, `$66718`)
- **Polar Mouse Mapping (`$66600`)**: Mouse cursor `(mx - 128, my - 128)` converts via `atan` (`$4e3d0`) and `sqrt` (`$4e4d0`) into target `(pitch, yaw)`. Keyboard mode uses `A/Z` (pitch), `< / >` (yaw), `?` (thrust), `Ctrl` (fire), `M` (homing missile).
- **Attitude Smoothing**: `angle -= clamp(angle - target, -$2800, +$2800) >> 1`.
- **Physics**:
  - Drag: `v -= v >> 6` per axis per frame.
  - Gravity: `vy += gravity` (`3, 4, 5, 6` scaling with wave number).
  - Thrust (LMB, disabled above ceiling `y < $c900` or when fuel = 0): `fuel -= 3`, `v -= col1(rot) >> 3`, emits 5 exhaust particles, plays SFX `#5` + `#54`.
  - Autocannon (RMB): `fuel -= 1`, `score -= 1`, fires bullet at `pos + col0(rot)` with velocity `v + col0(rot)`, plays SFX `#10`.
  - Homing Missile (`M`): Decrements missile count (`$c9f0`), locks onto nearest enemy (`$663f0`), launches `$637fc`.
  - Safe Landing: Touching launchpad (`x < $800 && z < $800`) with `vy <= $28` and `|vx| + |vy| + |vz| <= $28` parks the lander and refuels `+25/frame` up to `$1000`.

### 3.4 Enemies & Attack Waves (`$619b0..$61e23`, `$6249a..$63ec7`)
| Type | Handler | HP | Score | Model(s) | Radar | Behavior |
|---|---|---|---|---|---|---|
| **Seeder** | `$62694` | 1 | 100 / 50 | `$4c9ba`, `$4cb5e` | Cyan | Cruises dropping virus particles; lands on high ground to seed heavily |
| **Pest / Drone** | `$62a00` | 1 | 400 | `$4c65e` | Pink | Homing pursuit toward player; reverses velocity every 511 frames |
| **Mutant** | `$62b60` | 1 | 300 | `$4c73a` | Orange | Hunts mutated trees (or player within `$2800`); shooting a mutated tree within `±$800` mutates it into a **Super-Mutant** (`$62e1e`, 500 pts, `$4c87a`, flashing orange/red) |
| **Fighter** | `$62f2a` | 2 | 200+700 (900) | `$4cf48`, `$4d088` | Flash Yellow | Agile 3D pursuit + rapid cannon fire |
| **Bomber** | `$631fa` | 1 | 800 | `$4cd8a` | Flash Cyan | Fast high-altitude flight dropping 3D virus bombs (`$4ce66`) |
| **Attractor** | `$633a4` | 5 | 1000 | `$4d30a` | Flash Red | Fires jagged 3D lightning beam draining 25 fuel/frame within `$700` |
| **Mothership** | `$635a6` | 30 | 2000 | `$4d606` | Flash Gray | High-altitude carrier spawning Mini-Drones (`$636b8`, 150 pts, `$4b58e`) |
| **Homing Missile** | `$637fc` | — | — | `$4d47c` | White | Player-fired missile tracking nearest enemy |

### 3.5 4-Channel Paula Audio Engine (`$5821e..$584df`)
- 9 raw 8-bit signed PCM waveforms (`$3ca66..$4a546`), 56 chained envelope descriptors (`$57d4e..$5813d`).
- 50 Hz VBL tick updates 4 priority-allocated channels:
  - Volume: `vol += dvol` (`0..$0FFF`), Paula volume `= vol >> 6` (`0..63`).
  - Period: `per += dper`, Paula period `= (per >> 8) + 0x7C` (PAL Paula clock `3,546,895 Hz`).
  - Distance-attenuated SFX entry (`$58240`) shifts pitch/volume by Manhattan distance from player.

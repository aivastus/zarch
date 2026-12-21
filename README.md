# Virus (Zarch, 1988) — Native Reverse-Engineered macOS Zig Port

A faithful, clean-room native **Zig + SDL3** reverse-engineering of **David Braben's 1988 Amiga OCS classic *Virus*** (the Amiga port of *Zarch*, assembled 20/8/88 from `AmVir9`), driven directly by original assets deterministically extracted from `Virus.adf` (all 43 3D models, 9 raw 8-bit PCM Paula waveforms, 56 SFX descriptors, 18 palettes, 108 proportional font glyphs, 320×200 title screen, 16 attack waves, and fixed-point math LUTs).

See [docs/REVERSE_ENGINEERING.md](docs/REVERSE_ENGINEERING.md) for the complete 68000 binary unpacking & subsystem reverse-engineering map.

## Requirements

- **Zig** `0.17.x` (tested with `0.17.1`)
- **Python 3** (standard library only, for `tools/extract_virus.py`)
- **SDL3** (`brew install sdl3`)
- `Virus.adf` (placed at `artifact/Virus.adf` or `~/Downloads/Virus.adf`)

## Quick Start (macOS)

```bash
# 1. Extract all original assets from Virus.adf (verifies ByteKiller checksum == 0)
python3 tools/extract_virus.py

# 2. Run unit tests & build native macOS binary
zig build test
zig build -Doptimize=ReleaseFast

# 3. Play natively on macOS!
./zig-out/bin/virus
```

### Command-Line Options

```bash
./zig-out/bin/virus             # Launch at original title screen -> spinning lander menu
./zig-out/bin/virus --play      # Jump straight onto the launchpad
./zig-out/bin/virus --demo      # Launch directly into built-in Demo Mode autopilot
./zig-out/bin/virus --no-audio  # Disable Paula SFX audio
./zig-out/bin/virus --headless --frames=150 --demo --dump-ppm=work/out.ppm
```

### Controls

- **Mouse:** Polar pitch/yaw steering (`Tab` releases/re-captures relative mouse mode)
- **Left Mouse Button / `Shift` / `/`:** Thruster (hold to climb/fly; land gently on the `"H"` launchpad to refuel)
- **Right Mouse Button / `Ctrl` / `X`:** Rapid-fire autocannon (`-1` point per round)
- **`M` / Middle Click / `Return`:** Launch homing missile
- **`K`:** Toggle Keyboard flight mode (`A`/`Z` or `Up`/`Down` pitch, `,`/`.` or `Left`/`Right` yaw)
- **`D`:** Toggle Demo Mode autopilot
- **`P`:** Pause / Resume
- **`S`:** Mute / Unmute 4-channel Paula audio
- **`F`:** Toggle Fullscreen
- **`Esc`:** Quit

# Virus (Zarch, 1988) — Native macOS Reverse-Engineered Port (Swift/Metal 3D + Zig/SDL3)

A faithful, clean-room reverse-engineering of **David Braben's 1988 Amiga OCS classic *Virus*** (the Amiga port of *Zarch*, assembled 20/8/88 from `AmVir9`), driven directly by original assets deterministically extracted from `Virus.adf` (all 43 3D models, 9 raw 8-bit PCM Paula waveforms, 56 SFX descriptors, 18 palettes, 108 proportional font glyphs, 320×200 title screen, 16 attack waves, and fixed-point math LUTs).

Two native macOS implementations and a WebGL2 browser port are included:
1. **Native Swift + Metal 3D macOS App (`macos/` → `Virus.app`)** — Hardware-accelerated `MTKView` with 4× MSAA, `depth32Float` Z-buffer, Zarch-inspired directional 3D lighting, atmospheric fog over an extended 36×36 GPU horizon (toggleable to classic 10×10), 60/120 Hz interpolated rendering over the 25 Hz Amiga simulation, and real-time `AVAudioEngine` 4-channel PAL Paula audio.
2. **2026 HD WebGL2 Browser Port (`web/` → `aivastus.github.io/zarch`)** — Zero-dependency pure JavaScript + WebGL2 (GLSL 300 es) + WebAudio 4-channel Paula port matching the 2026 HD Metal renderer (live `H` toggle to Classic 1988, Pointer Lock mouse flight, keyboard & touch controls).
3. **Native Zig + SDL3 Software Port (`src/`)** — Exact 320×200 indexed Amiga painter's-algorithm software rasterizer with integer fixed-point math.

See [docs/REVERSE_ENGINEERING.md](docs/REVERSE_ENGINEERING.md) for the complete 68000 binary unpacking & subsystem reverse-engineering map, and [docs/ENGINEERING_NOTES.md](docs/ENGINEERING_NOTES.md) for the full 2026 HD graphics architecture, original 1988 bug fixes, and cross-platform/browser lessons learned.

## Quick Start — Native Swift + Metal 3D `Virus.app` (macOS 14+)

Requires **Xcode / Swift 6** and **Python 3** (standard library only), plus `Virus.adf` at `artifact/Virus.adf` or `~/Downloads/Virus.adf`:

```bash
# 1. Extract all original assets from Virus.adf (verifies ByteKiller checksum == 0)
python3 tools/extract_virus.py

# 2. Build, bundle, icon-generate, and ad-hoc sign Virus.app
./tools/build_macos_app.sh

# 3. Launch the native Metal 3D macOS app!
open macos/build/Virus.app
```

### Metal 3D & WebGL2 2026 HD Enhancements

- **`H`** (or **View → Toggle 2026 HD Remaster**): Live-toggle between **2026 HD** (~78,000-triangle watertight edge-stitched `8→4→2→1` $C^2$ Cubic B-Spline GPU terrain with checkerboard-free organic biomes and fractured granite cliffs, GTA VI-grade optical water with 7-octave analytical waves, Snell seafloor refraction, Beer-Lambert absorption, chromatic `F2-F1` Voronoi caustics, emerald crest SSS, bank reflection occlusion & smooth shoreline blending, procedural wind-swaying conifers/palms/ferns, twilight-lit cottages, lantern gazebo, retro-futuristic rockets & parabolic radar, HDR Chaikin-smoothed missile/fighter/bomber ribbon trails, `rgba16Float` 4×MSAA HDR + 5-mip Karis/Dual-Kawase Bloom + ACES Filmic tone mapping, 2048×2048 world-texel-snapped directional sun shadow map with 16-tap IGN-rotated Poisson PCF, Rayleigh + Mie twilight sky dome with cirrus wisps & exponential valley height fog, off-screen aspect-aware frustum culling with zero pop-in, extrapolated pixel-art title, 256×256 relief radar, and 64×64 chamfered Virus HUD typography) and **Classic 1988** mode.
- **`B`** (or **View → Toggle HDR Dual-Kawase Bloom**): Toggle HDR Bloom ON/OFF live.
- **`G`** (or **View → Toggle 2048×2048 Soft Shadow Map**): Toggle real-time directional PCF soft shadows ON/OFF live.
- **`V`** (or **View → Toggle Extended 3D Horizon**): In Classic mode, switch between 36×36 GPU horizon and classic 10×10 Amiga carpet.
- **`L`** (or **View → Toggle Zarch Directional Lighting**): In Classic mode, switch between sunlit hemisphere 3D shading and pure flat Amiga palette colors.
- Offscreen Metal GPU verification render:
  ```bash
  macos/build/Virus.app/Contents/MacOS/Virus --headless-png work/hd_demo.png --demo --frames 300
  macos/build/Virus.app/Contents/MacOS/Virus --headless-png work/classic_demo.png --demo --frames 300 --classic
  ```

## Quick Start — 2026 HD WebGL2 Browser Bundle (`aivastus.github.io/zarch`)

```bash
# Build single-file WebGL2 + WebAudio bundle (web/dist/zarch.js, ~331 KB with gzipped assets)
python3 tools/build_web_bundle.py --version 11 --deploy ../aivastus.github.io/zarch
```

## Quick Start — Native Zig + SDL3 Port

Requires **Zig `0.17.x`** (tested with `0.17.1`) and **SDL3** (`brew install sdl3`):

```bash
# 1. Extract assets (if not already done)
python3 tools/extract_virus.py

# 2. Run unit tests & build native macOS binary
zig build test
zig build -Doptimize=ReleaseFast

# 3. Play natively on macOS!
./zig-out/bin/virus
```

### Command-Line Options (Zig / Metal)

```bash
./zig-out/bin/virus             # Launch at original title screen -> spinning lander menu
./zig-out/bin/virus --play      # Jump straight onto the launchpad
./zig-out/bin/virus --demo      # Launch directly into built-in Demo Mode autopilot
./zig-out/bin/virus --no-audio  # Disable Paula SFX audio
./zig-out/bin/virus --headless --frames=150 --demo --dump-ppm=work/out.ppm
```

### Controls

- **PS5 DualSense / Gamepad *(Native Metal App & WebGL2 — Safari, Chrome & Firefox macOS)*:**
  - **Left or Right Stick:** 360° analog polar tilt steering (release stick to smoothly auto-level hover for easy `"H"` pad landings)
  - **`R1` / `L1` / `✕` (Cross):** Thruster (with haptic rumble on native macOS)
  - **`R2` / `□` (Square) / `○` (Circle):** Autocannon
  - **`L2` / `△` (Triangle):** Launch homing missile
  - **Any button** on title/menu/demo triggers **Press to Play**
  - **`Options`:** Pause / Resume · **Touchpad / D-pad Up:** Toggle **2026 HD ↔ Classic 1988** · **D-pad Down:** Demo Mode · **D-pad Left:** Mute Audio · **D-pad Right:** Cheat Mode (Infinite Lives & Missiles)
  - DualSense lightbar *(native macOS)* reflects lander status (emerald flight, amber-red low fuel, orange explosion flash)
- **iPhone / Mobile Touch *(WebGL2)*:**
  - **Touch & Drag anywhere:** Floating virtual thumbstick + Thrust with automatic level-hover stabilization on release
  - **Top-Right / Bottom-Right corners:** Rapid-fire autocannon
  - **Top-Left / Bottom-Left corners:** Launch homing missile
- **Mouse:** Polar pitch/yaw steering (`Tab` releases/re-captures relative mouse mode)
- **Left Mouse Button / `Shift` / `/`:** Thruster (hold to climb/fly; land gently on the `"H"` launchpad to refuel)
- **Right Mouse Button / `Ctrl` / `X`:** Rapid-fire autocannon (`-1` point per round)
- **`M` / Middle Click / `Return`:** Launch homing missile
- **`K`:** Toggle Keyboard flight mode (`A`/`Z` or `Up`/`Down` pitch, `,`/`.` or `Left`/`Right` yaw)
- **`D`:** Toggle Demo Mode autopilot
- **`V`:** Toggle Extended 3D Horizon *(Classic mode)*
- **`L`:** Toggle Zarch Directional Lighting *(Classic mode)*
- **`C`:** Toggle Cheat Mode — Infinite Lives & Missiles
- **`P`:** Pause / Resume
- **`S`:** Mute / Unmute 4-channel Paula audio
- **`F`:** Toggle Fullscreen
- **`Esc`:** Quit (or release mouse capture in Metal app; `⌘Q` quits)

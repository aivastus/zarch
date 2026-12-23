# Virus (Zarch) — Engineering Notes, Architecture & Lessons Learned

This document records the engineering decisions, original 1988 bugs discovered during porting, 2026 HD graphics techniques, and hard-won platform/browser debugging lessons accumulated while building and refining all three ports of David Braben's 1988 Amiga classic *Virus* (*Zarch*):

- **Native Zig + SDL3** (`src/`) — exact 320×200 software painter's-algorithm port.
- **Native Swift + Metal 3D** (`macos/` → `Virus.app`) — hardware-accelerated 2026 HD & Classic 1988 macOS app with `AVAudioEngine` Paula audio and DualSense haptics.
- **Zero-Dependency WebGL2 + WebAudio** (`web/` → `aivastus.github.io/zarch`) — single-file browser bundle (`zarch.js`) maintaining feature & visual parity with the Metal 2026 HD renderer.

For the 68000 binary unpacking, memory map, and subsystem formulas extracted from `Virus.adf`, see [REVERSE_ENGINEERING.md](REVERSE_ENGINEERING.md).

---

## 1. Original 1988 Amiga Logic Bugs Discovered & Fixed

Reverse-engineering the 68000 engine (`$604AA–$682C7`) surfaced several genuine bugs in the original game logic and edge cases exposed by 60/120 Hz interpolated rendering:

| Area | Original Behavior / Bug | Fix Applied |
|---|---|---|
| **Homing Missile & Demo Targeting** | Nearest-enemy search could skip valid targets or lock onto inactive/invalid slots; demo autopilot could stall when chasing targets across the `65536` world wrap seam. | Normalized wrap-safe Manhattan distance across all active combat enemies; ignored inactive pests and fellow missiles. |
| **Bomber Infection Rate** | Bombers dropped 3D virus bombs with inconsistent mutation/infection updates under rapid wave progression. | Fixed virus bomb ground impact & tile infection flag (`bit 5`) propagation and radar sync. |
| **Patrolling Mutants** | Mutants could lose their patrol/target lock or fail to transition cleanly into Super-Mutants when nearby mutated trees were shot. | Fixed mutant patrol state transitions and Super-Mutant escalation within `±$0800`. |
| **Launchpad Landing Bounds** | Asymmetric boundary check near `(0, 0)` wrapping edges caused unexpected crashes when landing near the outer pad rim. | Aligned safe-landing bounds with the rendered launchpad plateau (`x < padLimit && z < padLimit`, soft `vy` and speed threshold). |
| **Paula SFX Chaining** | Chained 50 Hz envelope descriptors could drop or cut off the next stage when channel priority overlapped. | Implemented exact 4-channel priority allocation and descriptor chaining in both Swift `AVAudioEngine` and JS WebAudio. |
| **HUD Palette & High Scores** | Game-over palette dimming leaked onto HUD elements; high scores didn't persist across sessions. | Isolated HUD palette from world dimming and added persistent high-score storage. |
| **Wave Clear / Game Over Shaking** | Running 60/120 Hz interpolation (`alpha ∈ [0, 1]`) after the 25 Hz simulation froze on Wave Clear or Game Over caused the 3D Lander / enemies to oscillate back and forth between `prev` and `curr` every frame. | Added `freezeInterpolationSnapshot()` on mode transition and forced `alpha = 1.0` when paused, on Wave Clear, or on Game Over. |
| **Demo Autopilot Wingtip Shudder** | Original `steer3D` used bang-bang sign flips (`yaw ± 7` every tick) even when already aligned with the target, causing visible 12.5 Hz wingtip vibration in Demo Mode. | Replaced bang-bang flips with a proportional deadband in `steer3D` (both Swift and JS), making demo flight rock-steady while preserving identical combat maneuvering. |
| **Flying Huts & Leaping Fish** | After $C^2$ terrain smoothing, huts perched on steep cliff edges could overhang empty air; leaping lake fish could spawn/arc unnaturally high. | Cached exact CPU $C^2$ B-spline surface heights (`smoothSurfaceY`) for every tile, extended buried stone foundations (`y = +115`) and tree roots (`y = +44..48`), culled non-water scenery on submerged rims, and constrained fish to natural brief lake arcs. |

---

## 2. Multi-Port Architecture & Parity

### Decoupled 25 Hz Simulation + 60/120 Hz Wrap-Safe Interpolation
- All gameplay physics, AI, wave tables (16 waves, cycling infinitely with increasing gravity/speed), PRNG (`VirusPrng`), and terrain Fourier heights run at the exact original **25 Hz** rate in Q15 / 16-bit wrapping world coordinates (`0..65535`, `256×256` tiles of `256` units).
- Rendering runs at display refresh rate (`60/120 Hz`), interpolating every entity, camera, and sky scroll using signed 16-bit wrap-safe deltas (`lerpWrap16`, `lerpAngleRad`) so crossing `65535 → 0` never snaps or glitches.

### Zero-Dependency Single-File WebGL2 Bundle
- `tools/build_web_bundle.py` gzips all extracted binary assets (`assets/*`, ~120 KB raw → ~51 KB gzipped) into base64 inside a single self-contained IIFE (`web/dist/zarch.js`, ~331 KB), decompressed at startup via the native browser `DecompressionStream('gzip')`.
- Use `--version N --deploy ../aivastus.github.io/zarch` to bump the `<script src="zarch.js?v=N">` cache-buster cleanly on every release.
- Live toggle via **`H`** switches instantaneously between **2026 HD** and **Classic 1988** in both the Metal app and the browser.

### Metal ↔ WebGL2 Shader Parity Notes
- **Coordinate System:** Virus camera space has `+X` right, **`+Y` down**, `+Z` forward, with `fy = 2.56`, `fx = fy / aspect`, vertical offset `cy = +0.14`, `near = 96.0`, `far = 22000.0`.
- **Clip Depth Convention:** Metal uses NDC `z ∈ [0, 1]` while WebGL2 uses `z ∈ [-1, 1]`. Both `makeVirusProjection` and `makeLightViewProj` (and shadow map sampling `curDepth = proj.z * 0.5 + 0.5` in GLSL vs `lNdc.z` in MSL) must keep their depth conventions aligned.
- **Matrix Layout:** Both `simd_float3x3` (Swift) and `gl.uniformMatrix3fv(..., false, arr)` (WebGL2) are column-major.

---

## 3. 2026 HD Rendering Pipeline & Graphics Lessons Learned

### SIGGRAPH #1 — HDR Pipeline, Dual-Kawase Bloom & ACES Filmic Tone Mapping
- 3D scene renders into an offscreen **4× MSAA `RGBA16F`** target, resolved to a linear HDR texture.
- Bright-pass prefilter uses **Karis weighting** (suppressing single-pixel firefly shimmering) followed by a **5-mip Dual-Kawase** 13-tap downsample + 9-tap tent additive upsample pyramid (`B` toggle).
- Final composite applies **ACES Filmic** tone mapping + subtle vignette + sRGB gamma.

### SIGGRAPH #2 — World-Texel-Snapped Soft Directional Shadows
- **2048×2048** directional sun shadow map covering a `±5400`-unit orthographic frustum centered ahead of the camera (`z = 4200`), snapped to **world-space shadow texel increments** so shadows never shimmer/crawl as the camera flies.
- Fragment shaders sample with **16-tap Poisson Disk PCF**, rotated per-pixel via Jimenez **Interleaved Gradient Noise (IGN)**, with slope-scaled normal-offset bias and smooth 8% frustum border fade (`G` toggle).
- Foliage vertex shaders share the exact same `applyWindSway()` function in both the main pass and shadow pass so swaying trees cast synchronized moving shadows.

### SIGGRAPH #3 — Rayleigh + Mie Twilight Atmosphere & Horizon Continuity
- Physically-based Chapman-airmass **Rayleigh** deep twilight indigo + **Henyey-Greenstein Mie** amber-rose dusk scatter (`g = 0.68`) + procedural scrolling backlit cirrus wisps + dual-layer twinkling stars + exponential valley height fog.
- **Lesson Learned (Horizon Seam on `menuLander`):** During gameplay, terrain hides `rayDir.y > 0` (below horizon). On the empty `menuLander` screen, clamping `upness = max(-rayDir.y, 0.0)` created a sharp horizontal seam and a flat bright blue-purple slab across the entire lower half of the screen. Replacing the cusp with `smoothAlt = sqrt(rayDir.y * rayDir.y + 0.0020)` and smoothly fading `below = max(rayDir.y, 0.0)` into `zenithDeep * 1.25` via `smoothstep(0.0, 0.36, below)` keeps gameplay sky unchanged while producing a seamless cosmic twilight backdrop on the menu screen.
- **Lesson Learned (`menuLander` Fog & Dimming):** On startup, the spinning Lander zooms in from `z = 0x3C00` (`15,360`), which exceeded the gameplay fog ceiling (`11,800`), rendering it completely invisible for the first ~3 seconds. Pushing `fogParams` to `[28000, 64000]` and disabling world dimming (`dim = 1.0`) in `menuLander` keeps the incoming Lander crisp from frame 1.

### SIGGRAPH #4 + GTA VI Optical Water & Smooth Lakes
- **Lesson Learned (Catmull-Rom Overshoot → $C^2$ Cubic B-Spline):** Interpolating the pre-clamped terrain heightmap with Catmull-Rom splines caused negative overshoot on steep Wave 2 cliff drops, producing blocky square lake borders and floating yellow sand dots in deep water.
- **Solution:** Store **unclamped** Fourier bathymetry in channel `G` of an `RG32F` 256×256 height texture (with clamped surface in `R`), evaluate a strictly convex-hull **$C^2$ Uniform Cubic B-Spline** on the unclamped bathymetry, and clamp `min(bathy, 1376.0)` *after* interpolation. This guarantees zero overshoot and naturally rounded, organic lakes and riverbanks.
- **Optical Water Shading:**
  - 7-octave non-harmonic directional trochoidal waves (`evaluateOceanWaves`) with analytical derivatives + dual-scrolling micro-capillary ripples.
  - Physical **Snell refraction** (`IOR = 1.333`) computing refracted ray length through true depth for **Beer-Lambert** RGB absorption (`sigma = (0.032, 0.0102, 0.0044)`).
  - Dual-layer chromatic **`F2 - F1` Voronoi caustics** projected onto the refracted sandy/pebbled seafloor.
  - Backlit emerald-turquoise **wave-crest subsurface scattering (SSS)**.
  - Local bathymetry gradient `bankSlope` driving **cliff-base splash foam** and **bank reflection occlusion** so steep cliff banks naturally shadow water reflections.
  - Schlick Fresnel (`F0 = 0.02`) mirroring the Rayleigh/Mie sky and animated cirrus clouds, plus dual-lobe sunset glitter sparkles.

### Terrain + Water Combining & Watertight Stitched Multi-LOD Mesh
- **Lesson Learned (LOD T-Junction Cracks):** Mixing non-power-of-2 LOD divisions (`6×6` next to `4×4`, `4×4` next to `2×2`, `2×2` next to `1×1`) without stitching created hanging T-vertices along ring borders where steep cliffs or waves opened subtle pinhole cracks.
- **Solution:** Built a strictly nested power-of-2 terrain grid (`8×8` ultra foreground → `4×4` inner → `2×2` mid → `1×1` outer, covering `dx ∈ [-40, 40), dz ∈ [-14, 44)`). Every `div >= 2` tile is emitted as `2×2` sub-blocks radiating from each block's center vertex; whenever an edge borders a `div / 2` neighbor, that edge omits its midpoint and emits 1 triangle instead of 2. This handles straight borders and corners uniformly with **zero T-junctions** at identical triangle count (~78k tris).
- **Lesson Learned (Shoreline Artifacts):**
  1. Adding `±4.5`-unit noise `coastWarp` directly to bathymetry caused water to climb up sloped cliffs and punched flat dry-land blobs inside lakes.
  2. A hard binary `if (isWater)` shader branch caused 1-pixel aliased seams where normals, albedo, roughness, and Fresnel reflections jumped discontinuously at `depth = 0.05`.
  3. Computing terrain vertex normals from clamped `min(bathy, 1376.0)` flattened land normals by ~50% right at the waterline, creating a shading kink along cliff bases.
  4. Starting vertex wave displacement at `hb.y > 1375.5` snapped land vertices vertically by `0.5` units into water.
- **Solution:** Compute land normals from **unclamped** bathymetry (`hb.y`), start wave displacement strictly at `hb.y > 1376.0` with gentle near-bank damping (`smoothstep(0.0, 48.0, waterDepth)`), evaluate the launchpad mask exact per-fragment, keep exact $C^2$ bathymetry for the waterline (moving organic noise strictly to the wet-sand collar), and blend land and water smoothly across `waterMask = smoothstep(0.0, 5.0, fragDepth)` with Fresnel reflections fading smoothly from `0.0` at the water's edge.

### SIGGRAPH #5 — Procedural Scenery, Grounding, Ribbons & Authentic Virus Typography
- Replaced coarse original scenery primitives with bespoke procedural meshes (layered wind-swaying conifers, curved tropical palms, fern rosettes, twilight-lit cottages with glowing windows, lantern gazebo, retro-futuristic launchpad rockets, parabolic radar dish with beacon) while subdividing/beveling all craft and alien models.
- Added **Chaikin-smoothed HDR aerodynamic ribbon trails** for homing missiles, fighters, and bombers (intentionally omitting Lander side contrails since the Lander already features a bottom thruster plume).
- Reconstructed a **64×64 9×-supersampled chamfered HD font atlas** directly from the original 1988 `assets/font.bin` bitmaps (authentic Virus letterforms instead of generic rounded UI fonts), paired with beveled Amiga tactical HUD chrome and mathematically centered `centerTextY` card layouts.

### Zero Pop-In / Off-Screen Entity Culling
- **Lesson Learned:** Fixed tile loops (`dz ∈ [-12, 30)`, `dx ∈ [-22, 22)`, `rz ∈ [260, 8400]`) caused visible pop-in on all four screen boundaries: tall foreground trees/radars vanished before leaving the bottom edge (`rz = 260`), widescreen displays clipped scenery inside the left/right edges, and distant scenery popped in 3,400 units *before* the `11,800` full-fog horizon.
- **Solution:** Extended scenery, enemy, particle, and ribbon culling to `rz ∈ [48, 12200]` (`dz ∈ [-14, 36)` — behind the `near = 96` clip plane to past 100% fog opacity) with dynamic aspect-aware per-row horizontal spans (`maxRx = max(rz, 256) * (aspect / 2.56) + 920`), while capping shadow-map casting at `rz < 9600` (matching the shadow frustum) for zero wasted shadow work.

---

## 4. Platform & Browser Gotchas (Hard-Won Lessons)

### 1. WebGL2 `gl.depthMask(false)` Silently Disables `gl.clear(gl.DEPTH_BUFFER_BIT)`
- **Symptom:** On real macOS Chrome and Firefox (Apple M1 Pro Metal ANGLE), the spinning Lander on `menuLander` gradually disappeared until only a tiny cyan wingtip sliver remained!
- **Root Cause:** Per OpenGL ES 3.0 §4.2.3, `gl.clear(gl.DEPTH_BUFFER_BIT)` obeys the depth write mask and is a **complete no-op** when `gl.depthMask(false)` is active. Because `flush2DOverlay()` set `gl.depthMask(false)` at the end of every frame, any subsequent frame that skipped the shadow pass (`menuLander`, Classic 1988 mode, or HD mode with shadows disabled) **never cleared its depth buffer**—causing the spinning Lander to permanently carve a depth wall that occluded itself on later frames.
- **Fix:** Explicitly restore `gl.colorMask(true, true, true, true)` and `gl.depthMask(true)` before *every* `gl.clear(...)` call (including initial `shadowFbo` clear, HDR MSAA FBO clear, and swapchain clear).

### 2. iPhone Safari WebAudio Silence & Suspend Traps
- **Root Cause:** iOS Safari mutes WebAudio under the hardware Silent Switch by default, rejects audio contexts created outside a user gesture, and suspends `ScriptProcessorNode` callbacks if nothing is connected to its input!
- **Fix (`web/js/paula_audio.js`):**
  - Set `navigator.audioSession.type = 'playback'` when available so sound plays even with the iPhone silent switch on.
  - Unlock `AudioContext` synchronously inside `touchstart`, `touchend`, and `click` handlers (playing a 1-sample silent buffer + calling `ctx.resume()`).
  - Feed a zero-gain `ConstantSourceNode` into `ScriptProcessorNode(1024, 1, 2)` so WebKit never suspends the audio callback.

### 3. iPhone Touch Flight Controls & Ergonomics
- Relative mouse steering is unusable on touchscreens without stabilization.
- Added a **floating virtual thumbstick** (wherever the flight thumb lands) with smooth **auto-level hover stabilization** on release (matching DualSense feel), plus **multi-touch corner firing zones** (top-right / bottom-right corners fire autocannon; top-left / bottom-left corners launch homing missiles) and universal **`PRESS TO PLAY`** prompts across desktop, controller, and mobile.

### 4. PS5 DualSense: macOS Firefox Raw HID vs Chrome/Safari Standard Mapping
- **Root Cause:** On macOS, Chrome and Safari expose the PS5 DualSense with `gp.mapping === 'standard'`, whereas **Firefox** exposes raw HID (`gp.mapping !== 'standard'`). In Firefox's raw HID layout:
  - `axes[3]` and `axes[4]` are **L2 and R2 analog triggers resting at `-1.0`** (reading `axes[3]` as Right Stick Y forced full-up pitch continuously!).
  - Right Stick is actually `axes[2]` (X) and `axes[5]` (Y).
  - Face buttons are rotated: `Square = 0`, `Cross = 1`, `Circle = 2`, `Triangle = 3`, `L1 = 4`, `R1 = 5`, `L2 = 6`, `R2 = 7`, `Share/Create = 8`, `Options = 9`, `PS = 12`, `Touchpad = 13`.
- **Fix:** Branch on `gp.mapping === 'standard'` in `web/js/main.js`, remap controls consistently across native Metal and WebGL2 (`R1`/`L1` fly, `R2` fire, `L2` missile, left or right stick steer with smooth auto-level on release), and allow *any* controller button press (including `R1`/`R2`/`L1`/`L2`) to trigger `PRESS TO PLAY`.

### 5. Firefox & Chrome Edge-to-Edge Fullscreen
- Sizing `#glcanvas` with `width: 100%; height: 100%` inside normal flow left small browser/scrollbar margins on Firefox and Chrome in fullscreen.
- **Fix:** Pin `#glcanvas` with `position: fixed; inset: 0;`, request fullscreen on `document.documentElement` with `{ navigationUI: 'hide' }` (with fallback), listen to `fullscreenchange` / `webkitfullscreenchange`, and sync `canvas.width`/`canvas.height` inside `resize()` every animation frame.

### 6. Verification & Packaging Discipline
- **Headless Visual Verification:** Both renderers support deterministic automated screenshot capture:
  - Native Metal: `macos/build/Virus.app/Contents/MacOS/Virus --headless-png work/out.png --demo --frames 300`
  - WebGL2: Headless Chrome (`--headless=new --enable-webgl --ignore-gpu-blocklist`) stepping real `requestAnimationFrame` frames (critical—jumping directly to frame $N$ in one call hides cross-frame state bugs like the `depthMask(false)` trap!).
- **macOS Case-Insensitive APFS vs Git Index:** Always match exact git-tracked casing (e.g. `macos/Sources/VirusMetal/HdGeometry.swift`) when staging files so edits are never silently skipped.

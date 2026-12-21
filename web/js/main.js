// Virus (Zarch, 1988) — 2026 HD WebGL2 Browser Entry Point
import { VirusAssets } from './assets.js';
import { PaulaAudioEngine } from './paula_audio.js';
import { VirusGameEngine, GameMode } from './game_engine.js';
import { WebGLVirusRenderer } from './webgl_renderer.js';

async function boot() {
  const statusEl = document.getElementById('loading');
  const canvas = document.getElementById('glcanvas');

  try {
    const assets = await VirusAssets.load();
    const audio = new PaulaAudioEngine(assets);
    const game = new VirusGameEngine(assets, audio);
    const renderer = new WebGLVirusRenderer(canvas, assets);

    const params = new URLSearchParams(window.location.search);
    if (params.get('classic') === '1') renderer.hdMode = false;
    if (params.get('demo') === '1') game.startNewGame(true);
    else if (params.get('play') === '1') game.startNewGame(false);

    if (statusEl) statusEl.remove();

    // Expose hook for automated browser verification
    window.__VIRUS__ = { game, renderer, audio };

    // Resize canvas crisply to full viewport/fullscreen * DPR (capped at 2 for 120fps WebGL2 smoothness)
    function resize() {
      const dpr = Math.min(window.devicePixelRatio || 1, 2);
      const cw = canvas.clientWidth || window.innerWidth;
      const ch = canvas.clientHeight || window.innerHeight;
      const w = Math.max(320, Math.round(cw * dpr));
      const h = Math.max(200, Math.round(ch * dpr));
      if (canvas.width !== w || canvas.height !== h) {
        canvas.width = w;
        canvas.height = h;
      }
    }
    window.addEventListener('resize', resize);
    document.addEventListener('fullscreenchange', resize);
    document.addEventListener('webkitfullscreenchange', resize);
    resize();

    function toggleFullscreen() {
      const fsEl = document.fullscreenElement || document.webkitFullscreenElement;
      if (!fsEl) {
        const el = document.documentElement;
        if (el.requestFullscreen) {
          el.requestFullscreen({ navigationUI: 'hide' }).catch(() => {
            el.requestFullscreen().catch(() => {});
          });
        } else if (el.webkitRequestFullscreen) {
          el.webkitRequestFullscreen();
        }
      } else {
        if (document.exitFullscreen) document.exitFullscreen().catch(() => {});
        else if (document.webkitExitFullscreen) document.webkitExitFullscreen();
      }
    }

    // Input state
    const held = new Set();
    let lmb = false, rmb = false, midBtn = false;
    let mouseAccX = 0, mouseAccY = 0;
    let demoEdge = false, kbdEdge = false;
    let lastClientX = null, lastClientY = null;

    function syncButtons() {
      document.title = renderer.hdMode
        ? 'Virus (Zarch) — 2026 HD WebGL2'
        : 'Virus (Zarch) — Classic 1988';
    }
    syncButtons();

    function unlockAudio() {
      audio.ensureStarted();
    }

    canvas.addEventListener('contextmenu', (e) => e.preventDefault());

    canvas.addEventListener('mousedown', (e) => {
      e.preventDefault();
      unlockAudio();
      touchModeActive = false;
      gpModeActive = false;
      if (e.button === 0) lmb = true;
      else if (e.button === 2) rmb = true;
      else if (e.button === 1) midBtn = true;

      if (game.mode === GameMode.playing && !game.paused && !game.demoMode && !game.keyboardMode) {
        if (document.pointerLockElement !== canvas && canvas.requestPointerLock) {
          try { canvas.requestPointerLock(); } catch (_) {}
        }
      }
    });

    window.addEventListener('mouseup', (e) => {
      if (e.button === 0) lmb = false;
      else if (e.button === 2) rmb = false;
      else if (e.button === 1) midBtn = false;
    });

    window.addEventListener('mousemove', (e) => {
      if (document.pointerLockElement === canvas) {
        mouseAccX += e.movementX * 0.45;
        mouseAccY += e.movementY * 0.45;
      } else if (game.mode === GameMode.playing && !game.demoMode && !game.keyboardMode && (lmb || rmb)) {
        if (lastClientX !== null) {
          mouseAccX += (e.clientX - lastClientX) * 0.45;
          mouseAccY += (e.clientY - lastClientY) * 0.45;
        }
        lastClientX = e.clientX;
        lastClientY = e.clientY;
      } else {
        lastClientX = e.clientX;
        lastClientY = e.clientY;
      }
    });

    document.addEventListener('pointerlockchange', () => {
      const locked = document.pointerLockElement === canvas;
      if (!locked) { lmb = false; rmb = false; }
    });

    // Multi-touch controls for iPhone / iPad browsers:
    // - Top-right & bottom-right corners: autocannon (ordinary shots)
    // - Top-left & bottom-left corners: homing missile
    // - Center / elsewhere: floating virtual thumbstick + thruster with auto-level stabilization on release!
    const activeTouches = new Map();
    let touchModeActive = false;
    let touchThrust = false, touchFire = false, touchMissile = false, touchStartPulse = false;
    let touchTargetX = 0, touchTargetY = 0;
    let touchSmoothX = 0, touchSmoothY = 0;

    function classifyTouchRole(clientX, clientY) {
      const rect = canvas.getBoundingClientRect();
      const nx = (clientX - rect.left) / Math.max(rect.width, 1);
      const ny = (clientY - rect.top) / Math.max(rect.height, 1);
      const isCornerY = (ny <= 0.34 || ny >= 0.66);
      if (isCornerY && nx >= 0.74) return 'fire';
      if (isCornerY && nx <= 0.26) return 'missile';
      return 'steer';
    }

    function syncTouchFlags() {
      touchThrust = false;
      touchFire = false;
      touchMissile = false;
      let hasSteer = false;
      for (const info of activeTouches.values()) {
        if (info.role === 'steer') {
          touchThrust = true;
          hasSteer = true;
        } else if (info.role === 'fire') {
          touchFire = true;
        } else if (info.role === 'missile') {
          touchMissile = true;
        }
      }
      if (!hasSteer) {
        touchTargetX = 0;
        touchTargetY = 0;
      }
    }

    canvas.addEventListener('touchstart', (e) => {
      e.preventDefault();
      unlockAudio();
      touchModeActive = true;
      if (game.paused) {
        game.paused = false;
        return;
      }
      if (game.mode !== GameMode.playing || game.demoMode) {
        touchStartPulse = true;
        return;
      }
      for (const t of e.changedTouches) {
        const role = classifyTouchRole(t.clientX, t.clientY);
        activeTouches.set(t.identifier, {
          role,
          originX: t.clientX,
          originY: t.clientY,
          x: t.clientX,
          y: t.clientY,
        });
      }
      syncTouchFlags();
    }, { passive: false });

    canvas.addEventListener('touchmove', (e) => {
      e.preventDefault();
      const stickRadius = Math.max(54, Math.min(86, Math.min(window.innerWidth, window.innerHeight) * 0.16));
      for (const t of e.changedTouches) {
        const info = activeTouches.get(t.identifier);
        if (!info) continue;
        info.x = t.clientX;
        info.y = t.clientY;
        if (info.role === 'steer') {
          let dx = t.clientX - info.originX;
          let dy = -(t.clientY - info.originY); // +up matches PS5 thumbstick
          const dist = Math.hypot(dx, dy);
          // Floating origin follows thumb smoothly past stickRadius so reversing direction is instant
          if (dist > stickRadius) {
            const excess = dist - stickRadius;
            info.originX += (dx / dist) * excess;
            info.originY -= (dy / dist) * excess;
            dx = t.clientX - info.originX;
            dy = -(t.clientY - info.originY);
          }
          const rawMag = Math.min(1.0, Math.hypot(dx, dy) / stickRadius);
          const dz = 0.10;
          if (rawMag > dz) {
            const s = ((rawMag - dz) / (1.0 - dz)) / Math.max(rawMag, 0.0001);
            touchTargetX = (dx / stickRadius) * s;
            touchTargetY = (dy / stickRadius) * s;
          } else {
            touchTargetX = 0;
            touchTargetY = 0;
          }
        }
      }
    }, { passive: false });

    function onTouchEndOrCancel(e) {
      e.preventDefault();
      unlockAudio(); // iOS Safari frequently completes AudioContext unlock on touchend
      for (const t of e.changedTouches) {
        activeTouches.delete(t.identifier);
      }
      syncTouchFlags();
    }
    canvas.addEventListener('touchend', onTouchEndOrCancel, { passive: false });
    canvas.addEventListener('touchcancel', onTouchEndOrCancel, { passive: false });
    window.addEventListener('click', unlockAudio);

    window.addEventListener('keydown', (e) => {
      unlockAudio();
      if (e.code === 'Space' || e.code.startsWith('Arrow') || e.code === 'Tab') {
        e.preventDefault();
      }
      held.add(e.code);
      if (e.repeat) return;

      if (e.code === 'Tab' && document.pointerLockElement === canvas) {
        document.exitPointerLock?.();
      } else if (e.code === 'KeyP') {
        if (game.mode === GameMode.playing) {
          game.paused = !game.paused;
          if (game.paused) audio.stopAll();
        }
      } else if (e.code === 'KeyS') {
        audio.setMuted(!audio.muted);
        syncButtons();
      } else if (e.code === 'KeyD') {
        demoEdge = true;
        if (game.mode === GameMode.playing) game.demoMode = !game.demoMode;
        syncButtons();
      } else if (e.code === 'KeyK') {
        kbdEdge = true;
      } else if (e.code === 'KeyH') {
        renderer.hdMode = !renderer.hdMode;
        syncButtons();
      } else if (e.code === 'KeyB') {
        renderer.hdrBloom = !renderer.hdrBloom;
      } else if (e.code === 'KeyG') {
        renderer.softShadows = !renderer.softShadows;
      } else if (e.code === 'KeyC') {
        game.cheatInfiniteLives = !game.cheatInfiniteLives;
      } else if (e.code === 'KeyV') {
        renderer.extendedHorizon = !renderer.extendedHorizon;
      } else if (e.code === 'KeyL') {
        renderer.zarchLighting = !renderer.zarchLighting;
      } else if (e.code === 'KeyF') {
        toggleFullscreen();
      }
    });

    window.addEventListener('keyup', (e) => {
      held.delete(e.code);
    });

    window.addEventListener('blur', () => {
      held.clear();
      lmb = false; rmb = false; midBtn = false;
    });

    // HTML5 Gamepad API (PS5 DualSense / Xbox controller — supports both W3C 'standard'
    // mapping in Safari/Chrome AND macOS Firefox raw HID DualSense mapping!)
    let gpSmoothX = 0, gpSmoothY = 0;
    let gpPrevPause = false, gpPrevCheat = false, gpPrevBtnMask = 0;
    let gpModeActive = false;

    function pollGamepad() {
      const pads = navigator.getGamepads ? navigator.getGamepads() : [];
      let gp = null;
      for (const p of pads) { if (p && p.connected) { gp = p; break; } }
      if (!gp) {
        gpSmoothX = 0; gpSmoothY = 0;
        gpPrevPause = false; gpPrevCheat = false; gpPrevBtnMask = 0;
        return { active: false };
      }

      const isStandard = gp.mapping === 'standard';
      const lx = gp.axes[0] || 0, ly = -(gp.axes[1] || 0);
      const lMag = Math.hypot(lx, ly);
      // Only read Right Stick on standard mapping (on Firefox raw HID, axes[3]/axes[4] are analog triggers resting at -1.0!)
      let rawX = lx, rawY = ly, mag = lMag;
      if (isStandard && gp.axes.length >= 4) {
        const rx = gp.axes[2] || 0, ry = -(gp.axes[3] || 0);
        const rMag = Math.hypot(rx, ry);
        if (rMag > lMag) { rawX = rx; rawY = ry; mag = rMag; }
      }

      const dz = 0.13;
      let tx = 0, ty = 0;
      if (mag > dz) {
        const s = Math.min(1.0, (mag - dz) / (1.0 - dz)) / mag;
        tx = rawX * s;
        ty = rawY * s;
      }
      gpSmoothX += (tx - gpSmoothX) * 0.55;
      gpSmoothY += (ty - gpSmoothY) * 0.55;

      const btn = (i) => !!(gp.buttons[i] && (gp.buttons[i].pressed || gp.buttons[i].value > 0.18));
      const bL1 = btn(4);
      const bR1 = btn(5);
      const bL2 = btn(6);
      const bR2 = btn(7);
      // Face button indices differ between W3C 'standard' (Cross=0, Circle=1, Square=2, Tri=3)
      // and macOS Firefox raw HID DualSense (Square=0, Cross=1, Circle=2, Tri=3)
      const bCross = isStandard ? btn(0) : btn(1);
      const bCircle = isStandard ? btn(1) : btn(2);
      const bSquare = isStandard ? btn(2) : btn(0);
      const bTriangle = btn(3);

      // Requested ergonomic DualSense layout:
      //   R1 / L1 (or Cross): Fly / Thruster
      //   R2 (or Square): Fire (Autocannon)
      //   L2 (or Circle / Triangle): Homing Missile
      const thrust = bR1 || bL1 || bCross;
      const fire = bR2 || bSquare;
      const missile = bL2 || bCircle || bTriangle;
      const pauseNow = btn(9);         // Options/Start
      const cheatNow = btn(15);        // D-pad Right

      let btnMask = 0;
      const maxBtns = Math.min(gp.buttons.length, 24);
      for (let i = 0; i < maxBtns; i++) {
        if (btn(i)) btnMask |= (1 << i);
      }
      const newlyPressed = (btnMask & ~gpPrevBtnMask) !== 0;

      if (pauseNow && !gpPrevPause && game.mode === GameMode.playing) {
        game.paused = !game.paused;
        if (game.paused) audio.stopAll();
      }
      if (cheatNow && !gpPrevCheat) {
        game.cheatInfiniteLives = !game.cheatInfiniteLives;
      }
      const spacePulse = newlyPressed && (game.mode !== GameMode.playing || game.demoMode);
      gpPrevPause = pauseNow;
      gpPrevCheat = cheatNow;
      gpPrevBtnMask = btnMask;

      if (mag > dz || btnMask !== 0) {
        gpModeActive = true;
        touchModeActive = false;
      }

      return {
        active: true,
        stickX: gpSmoothX,
        stickY: gpSmoothY,
        thrust, fire, missile,
        space: spacePulse,
      };
    }

    function consumeInput() {
      const dx = Math.trunc(mouseAccX);
      const dy = Math.trunc(mouseAccY);
      mouseAccX -= dx;
      mouseAccY -= dy;
      const gp = pollGamepad();
      if (gp.active && (gp.thrust || gp.fire || gp.missile || gp.space)) unlockAudio();

      // Smooth low-pass damping for touch virtual thumbstick (auto-levels cleanly to 0 when released!)
      const touchHasTilt = Math.hypot(touchTargetX, touchTargetY) > 0.001;
      const tAlpha = touchHasTilt ? 0.36 : 0.45;
      touchSmoothX += (touchTargetX - touchSmoothX) * tAlpha;
      touchSmoothY += (touchTargetY - touchSmoothY) * tAlpha;
      if (Math.hypot(touchSmoothX, touchSmoothY) < 0.004) {
        touchSmoothX = 0;
        touchSmoothY = 0;
      }

      // Use auto-leveling stabilizer whenever playing on PS5/gamepad OR iPhone touch!
      if (!gp.active) gpModeActive = false;
      const useGamepadStabilizer = gp.active && gpModeActive;
      const useTouchStabilizer = !useGamepadStabilizer && touchModeActive;
      const stickX = useGamepadStabilizer ? (gp.stickX || 0) : (useTouchStabilizer ? touchSmoothX : 0);
      const stickY = useGamepadStabilizer ? (gp.stickY || 0) : (useTouchStabilizer ? touchSmoothY : 0);

      const inp = {
        mouseDx: dx,
        mouseDy: dy,
        lmb: lmb || touchThrust || touchStartPulse,
        rmb: rmb || touchFire,
        keyPitchUp: held.has('KeyA') || held.has('ArrowUp'),
        keyPitchDn: held.has('KeyZ') || held.has('ArrowDown'),
        keyYawL: held.has('Comma') || held.has('ArrowLeft'),
        keyYawR: held.has('Period') || held.has('ArrowRight'),
        keyThrust: held.has('Slash') || held.has('ShiftLeft') || held.has('ShiftRight') || !!gp.thrust || touchThrust,
        keyFire: held.has('ControlLeft') || held.has('ControlRight') || held.has('KeyX') || !!gp.fire || touchFire,
        keyMissile: held.has('KeyM') || held.has('Enter') || midBtn || !!gp.missile || touchMissile,
        keySpace: held.has('Space') || !!gp.space || touchStartPulse,
        keyDemo: demoEdge,
        keyKeyboardMode: kbdEdge,
        gamepadActive: useGamepadStabilizer || useTouchStabilizer,
        gamepadStickX: stickX,
        gamepadStickY: stickY,
      };
      demoEdge = false;
      kbdEdge = false;
      touchStartPulse = false;
      return inp;
    }

    // 25 Hz exact Amiga simulation stepped inside 60/120 Hz interpolated WebGL2 RAF loop
    const simDt = 1.0 / 25.0;
    let lastTs = performance.now() * 0.001;
    let simAccum = 0;

    function frameLoop(tsMs) {
      resize();
      const now = tsMs * 0.001;
      const dt = Math.min(Math.max(now - lastTs, 0), 0.12);
      lastTs = now;
      simAccum += dt;

      while (simAccum >= simDt) {
        simAccum -= simDt;
        game.stepFrame(consumeInput());
      }

      const alpha = Math.max(0, Math.min(1, simAccum / simDt));
      renderer.draw(game, alpha);
      requestAnimationFrame(frameLoop);
    }

    requestAnimationFrame(frameLoop);
  } catch (err) {
    console.error(err);
    if (statusEl) {
      statusEl.textContent = `Error starting Virus WebGL2: ${err.message || err}`;
    }
  }
}

boot();

// Virus (Zarch, 1988) — 2026 HD WebGL2 Browser Entry Point
import { VirusAssets } from './assets.js';
import { PaulaAudioEngine } from './paula_audio.js';
import { VirusGameEngine, GameMode } from './game_engine.js';
import { WebGLVirusRenderer } from './webgl_renderer.js';

async function boot() {
  const statusEl = document.getElementById('loading');
  const canvas = document.getElementById('glcanvas');
  const toolbar = document.getElementById('toolbar');
  const helpModal = document.getElementById('help-modal');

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

    // Resize canvas crisply to viewport * DPR (capped at 2 for 120fps WebGL2 smoothness)
    function resize() {
      const dpr = Math.min(window.devicePixelRatio || 1, 2);
      const w = Math.max(320, Math.floor(window.innerWidth * dpr));
      const h = Math.max(200, Math.floor(window.innerHeight * dpr));
      if (canvas.width !== w || canvas.height !== h) {
        canvas.width = w;
        canvas.height = h;
      }
    }
    window.addEventListener('resize', resize);
    resize();

    // Input state
    const held = new Set();
    let lmb = false, rmb = false, midBtn = false;
    let mouseAccX = 0, mouseAccY = 0;
    let demoEdge = false, kbdEdge = false;
    let lastClientX = null, lastClientY = null;

    const btnHD = document.getElementById('btn-hd');
    const btnDemo = document.getElementById('btn-demo');
    const btnAudio = document.getElementById('btn-audio');
    const btnHelp = document.getElementById('btn-help');
    const btnFS = document.getElementById('btn-fs');
    const btnCloseHelp = document.getElementById('btn-close-help');

    function syncButtons() {
      if (btnHD) btnHD.textContent = renderer.hdMode ? '2026 HD' : '1988 Classic';
      if (btnDemo) btnDemo.textContent = game.demoMode ? 'Demo: ON' : 'Demo';
      if (btnAudio) btnAudio.textContent = audio.muted ? 'Audio: OFF' : 'Audio: ON';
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
      if (helpModal && !helpModal.hidden) return;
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
      if (toolbar) toolbar.classList.toggle('hidden', locked);
      if (!locked) { lmb = false; rmb = false; }
    });

    // Touch controls for mobile / iPad browsers
    let touchId = null, lastTouchX = 0, lastTouchY = 0;
    canvas.addEventListener('touchstart', (e) => {
      e.preventDefault();
      unlockAudio();
      if (game.mode !== GameMode.playing || game.demoMode) {
        lmb = true;
        setTimeout(() => { lmb = false; }, 120);
        return;
      }
      if (e.touches.length === 1) {
        const t = e.touches[0];
        touchId = t.identifier;
        lastTouchX = t.clientX;
        lastTouchY = t.clientY;
        lmb = true;
      } else if (e.touches.length >= 2) {
        rmb = true;
      }
    }, { passive: false });

    canvas.addEventListener('touchmove', (e) => {
      e.preventDefault();
      for (const t of e.touches) {
        if (t.identifier === touchId) {
          mouseAccX += (t.clientX - lastTouchX) * 0.6;
          mouseAccY += (t.clientY - lastTouchY) * 0.6;
          lastTouchX = t.clientX;
          lastTouchY = t.clientY;
        }
      }
    }, { passive: false });

    canvas.addEventListener('touchend', (e) => {
      if (e.touches.length < 2) rmb = false;
      if (e.touches.length === 0) { lmb = false; touchId = null; }
    });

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
        if (!document.fullscreenElement) document.documentElement.requestFullscreen?.().catch(() => {});
        else document.exitFullscreen?.().catch(() => {});
      } else if (e.code === 'Escape' && helpModal && !helpModal.hidden) {
        helpModal.hidden = true;
      }
    });

    window.addEventListener('keyup', (e) => {
      held.delete(e.code);
    });

    window.addEventListener('blur', () => {
      held.clear();
      lmb = false; rmb = false; midBtn = false;
    });

    // Floating toolbar buttons
    if (btnHD) btnHD.addEventListener('click', (e) => {
      e.stopPropagation(); unlockAudio();
      renderer.hdMode = !renderer.hdMode; syncButtons();
    });
    if (btnDemo) btnDemo.addEventListener('click', (e) => {
      e.stopPropagation(); unlockAudio();
      if (game.mode === GameMode.playing) game.demoMode = !game.demoMode;
      else game.startNewGame(true);
      syncButtons();
    });
    if (btnAudio) btnAudio.addEventListener('click', (e) => {
      e.stopPropagation(); unlockAudio();
      audio.setMuted(!audio.muted); syncButtons();
    });
    if (btnFS) btnFS.addEventListener('click', (e) => {
      e.stopPropagation();
      if (!document.fullscreenElement) document.documentElement.requestFullscreen?.().catch(() => {});
      else document.exitFullscreen?.().catch(() => {});
    });
    if (btnHelp && helpModal) btnHelp.addEventListener('click', (e) => {
      e.stopPropagation();
      helpModal.hidden = !helpModal.hidden;
    });
    if (btnCloseHelp && helpModal) btnCloseHelp.addEventListener('click', (e) => {
      e.stopPropagation();
      helpModal.hidden = true;
    });

    // HTML5 Gamepad API (PS5 DualSense / Xbox controller with calibrated flight & low-pass smoothing)
    let gpSmoothX = 0, gpSmoothY = 0;
    let gpPrevPause = false, gpPrevCheat = false, gpPrevStart = false;

    function pollGamepad() {
      const pads = navigator.getGamepads ? navigator.getGamepads() : [];
      let gp = null;
      for (const p of pads) { if (p && p.connected) { gp = p; break; } }
      if (!gp) {
        gpSmoothX = 0; gpSmoothY = 0;
        gpPrevPause = false; gpPrevCheat = false; gpPrevStart = false;
        return { active: false };
      }

      const rawX = gp.axes[0] || 0;
      const rawY = -(gp.axes[1] || 0); // +up matches macOS GamepadInput
      const mag = Math.hypot(rawX, rawY);
      const dz = 0.13;
      let tx = 0, ty = 0;
      if (mag > dz) {
        const s = Math.min(1.0, (mag - dz) / (1.0 - dz)) / mag;
        tx = rawX * s;
        ty = rawY * s;
      }
      gpSmoothX += (tx - gpSmoothX) * 0.55;
      gpSmoothY += (ty - gpSmoothY) * 0.55;

      const btn = (i) => !!(gp.buttons[i] && (gp.buttons[i].pressed || gp.buttons[i].value > 0.20));
      const thrust = btn(7) || btn(0); // R2 or Cross/A
      const fire = btn(6) || btn(2);   // L2 or Square/X
      const missile = btn(5) || btn(1); // R1 or Circle/B
      const pauseNow = btn(9);         // Options/Start
      const cheatNow = btn(15);        // D-pad Right
      const startNow = btn(0) || btn(9);

      if (pauseNow && !gpPrevPause && game.mode === GameMode.playing) {
        game.paused = !game.paused;
        if (game.paused) audio.stopAll();
      }
      if (cheatNow && !gpPrevCheat) {
        game.cheatInfiniteLives = !game.cheatInfiniteLives;
      }
      const spacePulse = startNow && !gpPrevStart && game.mode !== GameMode.playing;
      gpPrevPause = pauseNow;
      gpPrevCheat = cheatNow;
      gpPrevStart = startNow;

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
      const inp = {
        mouseDx: dx,
        mouseDy: dy,
        lmb,
        rmb,
        keyPitchUp: held.has('KeyA') || held.has('ArrowUp'),
        keyPitchDn: held.has('KeyZ') || held.has('ArrowDown'),
        keyYawL: held.has('Comma') || held.has('ArrowLeft'),
        keyYawR: held.has('Period') || held.has('ArrowRight'),
        keyThrust: held.has('Slash') || held.has('ShiftLeft') || held.has('ShiftRight') || !!gp.thrust,
        keyFire: held.has('ControlLeft') || held.has('ControlRight') || held.has('KeyX') || !!gp.fire,
        keyMissile: held.has('KeyM') || held.has('Enter') || midBtn || !!gp.missile,
        keySpace: held.has('Space') || !!gp.space,
        keyDemo: demoEdge,
        keyKeyboardMode: kbdEdge,
        gamepadActive: gp.active && (Math.hypot(gp.stickX, gp.stickY) > 0.02 || gp.thrust || gp.fire || gp.missile),
        gamepadStickX: gp.stickX || 0,
        gamepadStickY: gp.stickY || 0,
      };
      demoEdge = false;
      kbdEdge = false;
      return inp;
    }

    // 25 Hz exact Amiga simulation stepped inside 60/120 Hz interpolated WebGL2 RAF loop
    const simDt = 1.0 / 25.0;
    let lastTs = performance.now() * 0.001;
    let simAccum = 0;

    function frameLoop(tsMs) {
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

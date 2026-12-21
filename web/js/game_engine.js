// Complete Virus (Zarch, 1988) simulation in pure JavaScript (25Hz tick, 60/120Hz interpolated)
import { ModelId } from './assets.js';
import {
  Mat3Fixed, VirusPrng, mouseToPitchYaw, manhattanDist,
  mulQ15, sin16, toI16, toU16, toI8,
} from './math.js';
import { VirusTerrain, SEA_LEVEL } from './terrain.js';

export const GameMode = Object.freeze({
  titleSplash: 0,
  menuLander: 1,
  playing: 2,
  dying: 3,
  waveClear: 4,
  gameOver: 5,
  highScores: 6,
});

export const EnemyKind = Object.freeze({
  seeder: 0, pest: 1, mutant: 2, fighter: 3, bomber: 4,
  attractor: 5, mothership: 6, miniDrone: 7, missile: 8, superMutant: 9,
});

const DEFAULT_HIGH_SCORES = [
  { score: 20000, name: '--  Acceptable' },
  { score: 10000, name: '--  Mediocre' },
  { score: 7500, name: '--  Unsatisfactory' },
  { score: 5000, name: '--  Meagre' },
  { score: 4000, name: '--  Poor' },
  { score: 3000, name: '--  Very poor' },
  { score: 2000, name: '--  Pathetic' },
  { score: 1000, name: '--  No hope' },
  { score: 500, name: '--  Cabbage' },
  { score: 0, name: '--  Suicidal' },
];

export class VirusGameEngine {
  constructor(assets, audio) {
    this.assets = assets;
    this.audio = audio;
    this.terrain = new VirusTerrain(assets);
    this.prng = new VirusPrng();

    this.mode = GameMode.titleSplash;
    this.modeTimer = 0;
    this.paletteIndex = 0;

    this.frame = 0;
    this.wave = 0;
    this.score = 0;
    this.highScore = 20000;
    this.nextExtraLife = 5000;
    this.lives = 3;
    this.missiles = 3;
    this.gravity = 3;
    this.fuel = 0x0E00;

    this.mouseX = 128;
    this.mouseY = 128;
    this.keyboardMode = false;
    this.demoMode = false;
    this.cheatInfiniteLives = false;
    this.paused = false;
    this.missileHeld = false;
    this.fuelWarnCritical = false;

    this.landerX = 0x0400; this.landerY = 0x03CA; this.landerZ = 0x0400;
    this.prevLanderX = 0x0400; this.prevLanderY = 0x03CA; this.prevLanderZ = 0x0400;
    this.landerVx = 0; this.landerVy = 0; this.landerVz = 0;
    this.landerPitch = 0; this.landerYaw = 0;
    this.prevLanderPitch = 0; this.prevLanderYaw = 0;
    this.kbdPitch = 0; this.kbdYaw = 0;
    this.landerMat = Mat3Fixed.fromPitchYaw(0, 0, assets);
    this.landerAirborne = false;
    this.landerDead = false;
    this.landerKilledFlag = false;
    this.landerThrusting = false;

    this.flashLightX = 0; this.flashLightY = 0; this.flashLightZ = 0;
    this.flashLightIntensity = 0;

    this.camX = 0x0400; this.camY = 0x0200; this.camZ = 0x0400;
    this.prevCamX = 0x0400; this.prevCamY = 0x0200; this.prevCamZ = 0x0400;

    this.demoTakeoffTicks = 5;
    this.demoSteerPitch = 0;
    this.demoSteerYaw = 0;
    this.demoPitchUp = false;
    this.demoYawNeg = false;
    this.demoTargetId = 0;
    this.nextEnemyId = 1;

    this.menuPitch = 0x4000; this.prevMenuPitch = 0x4000;
    this.menuYaw = 0x0800; this.prevMenuYaw = 0x0800;
    this.menuZ = 0x3C00; this.prevMenuZ = 0x3C00;
    this.menuExiting = false;

    this.tallyInfected = 0;
    this.tallyUninfected = 0;
    this.tallyBonus = 0;
    this.tallyRemaining = 0;

    this.matIdentity = Mat3Fixed.fromPitchYaw(0, 0, assets);
    this.matSpinY = this.matIdentity;
    this.matTumble = this.matIdentity;
    this.matWobble = this.matIdentity;

    this.particles = [];
    this.enemies = [];
    this.beams = [];
    this.blips = [];
    this.highScores = DEFAULT_HIGH_SCORES.map((e) => ({ ...e }));

    this.loadPersistedHighScores();
    this.prng.reset();
    this.terrain.generate(0, this.prng);
    this.spawnWave(0);
  }

  allocEnemyId() {
    const id = this.nextEnemyId >>> 0;
    this.nextEnemyId = ((this.nextEnemyId + 1) >>> 0) || 1;
    return id;
  }

  enemyIndex(id) {
    if (!id) return -1;
    for (let i = 0; i < this.enemies.length; i++) {
      const e = this.enemies[i];
      if (e.id === id && e.active && e.kind !== EnemyKind.missile) return i;
    }
    return -1;
  }

  loadPersistedHighScores() {
    try {
      const raw = localStorage.getItem('VirusHighScoresV1');
      if (!raw) return;
      const arr = JSON.parse(raw);
      if (Array.isArray(arr) && arr.length === 10) {
        this.highScores = arr.map((x) => ({ score: Number(x.score) | 0, name: String(x.name || 'PLAYER') }));
        this.highScore = Math.max(this.highScore, this.highScores[0].score);
      }
    } catch (_) {}
  }

  savePersistedHighScores() {
    try {
      localStorage.setItem('VirusHighScoresV1', JSON.stringify(this.highScores));
    } catch (_) {}
  }

  startNewGame(demo) {
    this.demoMode = !!demo;
    this.paused = false;
    this.score = 0;
    this.nextExtraLife = 5000;
    this.frame = 0;
    this.wave = 0;
    this.lives = 3;
    this.missiles = 3;
    this.gravity = 3;
    this.particles.length = 0;
    this.beams.length = 0;
    this.prng.reset();
    this.terrain.generate(0, this.prng);
    this.spawnWave(0);
    this.resetLanderOnPad();
    this.paletteIndex = 0;
    this.mode = GameMode.playing;
  }

  resetLanderOnPad() {
    this.audio.stopAll();
    this.mouseX = 128; this.mouseY = 128;
    this.fuel = 0x0E00;
    this.landerDead = false;
    this.landerKilledFlag = false;
    this.landerAirborne = false;
    this.landerThrusting = false;
    this.fuelWarnCritical = false;
    this.landerPitch = 0; this.landerYaw = 0;
    this.prevLanderPitch = 0; this.prevLanderYaw = 0;
    this.kbdPitch = 0; this.kbdYaw = 0;
    this.landerX = 0x0400; this.landerY = 0x03CA; this.landerZ = 0x0400;
    this.prevLanderX = 0x0400; this.prevLanderY = 0x03CA; this.prevLanderZ = 0x0400;
    this.landerVx = 0; this.landerVy = 0; this.landerVz = 0;
    this.camX = 0x0400; this.camY = 0x0200; this.camZ = 0x0400;
    this.prevCamX = 0x0400; this.prevCamY = 0x0200; this.prevCamZ = 0x0400;
    this.demoTakeoffTicks = 5;
    this.demoSteerPitch = 0; this.demoSteerYaw = 0;
    this.demoPitchUp = false; this.demoYawNeg = false;
    this.demoTargetId = 0;
    this.landerMat = Mat3Fixed.fromPitchYaw(0, 0, this.assets);
  }

  spawnWave(w) {
    this.enemies.length = 0;
    const groups = this.assets.waves[w & 15];
    for (const g of groups) {
      let delay = g.delayStart;
      for (let k = 0; k < g.count; k++) {
        const sh = Math.min(g.velShift, 15);
        const vx = this.prng.nextWord() >> sh;
        const vz = this.prng.nextWord() >> sh;
        const wx = this.prng.nextWord();
        const wz = this.prng.nextWord();
        const y = toI16(0xF100);
        if (this.enemies.length < 128) {
          this.enemies.push({
            id: this.allocEnemyId(),
            kind: g.enemyKind,
            x: wx, y, z: wz, prevX: wx, prevY: y, prevZ: wz,
            vx, vy: 0, vz, timer: delay, hp: 1,
            active: false, hitFlag: false, instantKill: false,
            canMutate: false, damaged: false,
            seederState: 'waiting', mutantState: 'waiting',
            steerPitch: 0, steerYaw: 0, steerPitchUp: false, steerYawNeg: false,
            targetId: 0, modelId: null, modelMat: this.matIdentity, radarColor: null,
          });
        }
        delay = toI16(delay + g.delayStep);
      }
    }
    this.gravity = 3;
    if (w >= 2) this.gravity = 4;
    if (w >= 4) this.gravity = 5;
    if (w >= 6) this.gravity = 6;
    if (w === 4) this.terrain.generate(1, this.prng);
    if (w === 9) this.terrain.generate(2, this.prng);
  }

  addScore(pts, popupPos = null) {
    this.score += pts;
    if (this.score > this.highScore && !this.demoMode) this.highScore = this.score;
    if (this.score >= this.nextExtraLife) {
      this.nextExtraLife += 5000;
      this.lives++;
      this.missiles++;
      this.audio.playSfx(0x20);
    }
    if (popupPos && this.particles.length < 375) {
      this.particles.push({
        kind: 'scorePopup',
        x: popupPos[0], y: popupPos[1], z: popupPos[2],
        prevX: popupPos[0], prevY: popupPos[1], prevZ: popupPos[2],
        vx: 0, vy: -12, vz: 0, life: 16, value: pts, color: 15, groundY: null,
      });
    }
  }

  freezeInterpolationSnapshot() {
    this.landerThrusting = false;
    this.prevLanderX = this.landerX; this.prevLanderY = this.landerY; this.prevLanderZ = this.landerZ;
    this.prevLanderPitch = this.landerPitch; this.prevLanderYaw = this.landerYaw;
    this.prevCamX = this.camX; this.prevCamY = this.camY; this.prevCamZ = this.camZ;
    for (const p of this.particles) { p.prevX = p.x; p.prevY = p.y; p.prevZ = p.z; }
    for (const e of this.enemies) { e.prevX = e.x; e.prevY = e.y; e.prevZ = e.z; }
  }

  stepFrame(inp) {
    this.flashLightIntensity *= 0.82;
    if (this.flashLightIntensity < 0.01) this.flashLightIntensity = 0;
    const dx = Math.max(-64, Math.min(64, inp.mouseDx | 0));
    const dy = Math.max(-64, Math.min(64, inp.mouseDy | 0));
    this.mouseX = Math.max(1, Math.min(255, this.mouseX + dx));
    this.mouseY = Math.max(1, Math.min(255, this.mouseY + dy));
    if (inp.keyKeyboardMode) this.keyboardMode = !this.keyboardMode;

    switch (this.mode) {
      case GameMode.titleSplash: this.stepTitleSplash(inp); break;
      case GameMode.menuLander: this.stepMenuLander(inp); break;
      case GameMode.playing: this.stepPlaying(inp); break;
      case GameMode.dying: this.stepDying(inp); break;
      case GameMode.waveClear: this.stepWaveClear(inp); break;
      case GameMode.gameOver: this.stepGameOver(inp); break;
      case GameMode.highScores: this.stepHighScores(inp); break;
    }
  }

  stepTitleSplash(inp) {
    this.modeTimer++;
    this.paletteIndex = this.modeTimer < 12 ? (10 - Math.min(this.modeTimer, 10)) : 0;
    if (this.modeTimer > 10 && (inp.lmb || inp.rmb || inp.keySpace || inp.keyDemo)) {
      if (inp.keyDemo) this.startNewGame(true);
      else this.enterMenuLander();
    } else if (this.modeTimer > 110) {
      this.enterMenuLander();
    }
  }

  enterMenuLander() {
    this.mode = GameMode.menuLander;
    this.modeTimer = 0;
    this.paletteIndex = 0;
    this.menuPitch = 0x4000; this.prevMenuPitch = 0x4000;
    this.menuYaw = 0x0800; this.prevMenuYaw = 0x0800;
    this.menuZ = 0x3C00; this.prevMenuZ = 0x3C00;
    this.menuExiting = false;
  }

  stepMenuLander(inp) {
    this.modeTimer++;
    this.paletteIndex = 0;
    this.prevMenuPitch = this.menuPitch;
    this.prevMenuYaw = this.menuYaw;
    this.prevMenuZ = this.menuZ;

    if (this.menuExiting) {
      this.menuZ = toI16(this.menuZ + 0x0180);
      if (this.menuZ > 0x3200) {
        this.startNewGame(this.demoMode);
        return;
      }
    } else {
      this.menuZ = toI16(this.menuZ - 0x0080);
      if (this.menuZ < 0x04A0) this.menuZ = 0x04A0;
    }
    this.menuPitch = toU16(this.menuPitch + 0x0500);
    this.menuYaw = toU16(this.menuYaw + 0x0400);

    if (!this.menuExiting && this.modeTimer > 8) {
      if (inp.lmb || inp.rmb || inp.keySpace) {
        this.demoMode = false;
        this.menuExiting = true;
      } else if (inp.keyDemo || this.modeTimer > 300) {
        this.demoMode = true;
        this.menuExiting = true;
      }
    }
  }

  updateSharedMatrices() {
    this.matSpinY = Mat3Fixed.fromPitchYaw(0, toU16(this.frame << 10), this.assets);
    const a = toU16(this.frame << 11);
    this.matTumble = Mat3Fixed.fromPitchYaw(a, toU16(a << 1), this.assets);
    const wy = toU16(this.frame << 9);
    const wp = toU16(sin16(toU16(wy << 2), this.assets) >> 2);
    this.matWobble = Mat3Fixed.fromPitchYaw(wp, wy, this.assets);
  }

  stepPlaying(inp) {
    if (this.paused) return;
    if (this.demoMode && (inp.lmb || inp.rmb || inp.keySpace)) {
      this.startNewGame(false);
      return;
    }

    this.frame = toU16(this.frame + 1);
    this.updateSharedMatrices();
    this.beams.length = 0;
    this.blips.length = 0;

    this.prevLanderX = this.landerX; this.prevLanderY = this.landerY; this.prevLanderZ = this.landerZ;
    this.prevLanderPitch = this.landerPitch; this.prevLanderYaw = this.landerYaw;
    this.prevCamX = this.camX; this.prevCamY = this.camY; this.prevCamZ = this.camZ;

    this.updateParticles();
    this.updatePlayer(inp);
    this.updateEnemies();
    this.terrain.updateMutatedQueue();

    this.blips.push({ wx: this.landerX & 0xFFFF, wz: this.landerZ & 0xFFFF, color: 15 });

    if (this.landerDead || this.landerKilledFlag) {
      this.triggerPlayerDeath();
      return;
    }
    if (this.isWaveCleared()) {
      this.beginWaveClear();
    }
  }

  triggerPlayerDeath() {
    this.landerDead = true;
    this.landerKilledFlag = false;
    this.landerAirborne = true;
    this.landerThrusting = false;
    this.fuel = 0;
    this.spawnBigExplosion(this.landerX, this.landerY, this.landerZ);
    this.mode = GameMode.dying;
    this.modeTimer = 0;
  }

  stepDying(inp) {
    this.frame = toU16(this.frame + 1);
    this.modeTimer++;
    this.updateSharedMatrices();
    this.beams.length = 0;
    this.blips.length = 0;
    this.prevCamX = this.camX; this.prevCamY = this.camY; this.prevCamZ = this.camZ;
    this.updateParticles();
    this.updateEnemies();

    if (this.modeTimer >= 50 || (this.modeTimer >= 12 && inp.keySpace)) {
      if (!this.cheatInfiniteLives && this.lives > 0) this.lives--;
      if (!this.cheatInfiniteLives && this.lives === 0) {
        this.audio.stopAll();
        this.freezeInterpolationSnapshot();
        this.mode = GameMode.gameOver;
        this.modeTimer = 0;
        this.paletteIndex = 3;
      } else {
        this.resetLanderOnPad();
        this.mode = GameMode.playing;
      }
    }
  }

  isWaveCleared() {
    for (const e of this.enemies) {
      if (e.kind === EnemyKind.pest && !e.active) continue;
      if (e.kind === EnemyKind.missile) continue;
      return false;
    }
    return true;
  }

  beginWaveClear() {
    this.audio.stopAll();
    this.audio.playSfx(0x28); this.audio.playSfx(0x2B); this.audio.playSfx(0x2E);
    this.freezeInterpolationSnapshot();
    this.wave++;
    this.tallyInfected = this.terrain.countInfectedTiles();
    const total = this.terrain.totalLandEstimate;
    this.tallyUninfected = Math.max(0, total - this.tallyInfected);
    let bonus = Math.max(0, this.tallyUninfected - this.tallyInfected) >> 2;
    if (this.wave <= 4) bonus >>= (4 - this.wave);
    this.tallyBonus = bonus;
    this.tallyRemaining = bonus;
    this.mode = GameMode.waveClear;
    this.modeTimer = 0;
    this.paletteIndex = 3;
  }

  stepWaveClear(inp) {
    this.modeTimer++;
    if (this.tallyRemaining > 0) {
      const step = Math.min(this.tallyRemaining, 16);
      this.addScore(step);
      this.tallyRemaining -= step;
    }
    if (this.tallyRemaining <= 0 && this.modeTimer > 40 && (inp.lmb || inp.rmb || inp.keySpace || this.demoMode)) {
      this.spawnWave(this.wave);
      this.resetLanderOnPad();
      this.paletteIndex = 0;
      this.mode = GameMode.playing;
    }
  }

  stepGameOver(inp) {
    this.modeTimer++;
    if (this.modeTimer > 25 && (inp.lmb || inp.rmb || inp.keySpace || this.modeTimer > 100)) {
      this.insertHighScore();
      this.mode = GameMode.highScores;
      this.modeTimer = 0;
    }
  }

  insertHighScore() {
    if (this.demoMode || this.score <= this.highScores[9].score) return;
    let pos = 9;
    while (pos > 0 && this.score > this.highScores[pos - 1].score) {
      this.highScores[pos] = this.highScores[pos - 1];
      pos--;
    }
    this.highScores[pos] = { score: this.score, name: 'PLAYER' };
    this.savePersistedHighScores();
  }

  stepHighScores(inp) {
    this.modeTimer++;
    this.paletteIndex = 3;
    if (this.modeTimer > 25 && (inp.lmb || inp.rmb || inp.keySpace || this.modeTimer > 180)) {
      this.paletteIndex = 0;
      this.mode = GameMode.titleSplash;
      this.modeTimer = 0;
    }
  }

  updatePlayer(inp) {
    let targetPitch = 0, targetYaw = 0, thrust = false, fire = false;

    if (this.demoMode) {
      const d = this.computeDemoInput();
      targetPitch = d.pitch; targetYaw = d.yaw;
      thrust = d.thrust; fire = d.fire;
    } else if (inp.gamepadActive) {
      // Calibrated dual-stick / DualSense flight: max 50 deg tilt (0x238E), smooth precision curve, yaw hold on release
      const sx = inp.gamepadStickX || 0;
      const sy = inp.gamepadStickY || 0;
      const mag = Math.min(1.0, Math.hypot(sx, sy));
      const curved = Math.pow(mag, 1.75);
      targetPitch = Math.round(curved * 0x238E);
      if (mag > 0.08) {
        const ang = Math.atan2(sx, sy);
        targetYaw = toU16(Math.round(ang * (65536.0 / (Math.PI * 2.0))));
      } else {
        targetYaw = this.landerYaw;
      }
      thrust = inp.keyThrust || inp.lmb;
      fire = inp.keyFire || inp.rmb;
    } else if (this.keyboardMode) {
      if (inp.keyPitchUp) this.kbdPitch = Math.min(toU16(this.kbdPitch + 0x0600), 0x7FFF);
      if (inp.keyPitchDn) this.kbdPitch = this.kbdPitch > 0x0600 ? this.kbdPitch - 0x0600 : 0;
      if (inp.keyYawL) this.kbdYaw = toU16(this.kbdYaw - 0x0C00);
      if (inp.keyYawR) this.kbdYaw = toU16(this.kbdYaw + 0x0C00);
      targetPitch = this.kbdPitch; targetYaw = this.kbdYaw;
      thrust = inp.keyThrust || inp.lmb;
      fire = inp.keyFire || inp.rmb;
    } else {
      const py = mouseToPitchYaw(this.mouseX, this.mouseY, this.assets);
      targetPitch = py.pitch; targetYaw = py.yaw;
      thrust = inp.lmb || inp.keyThrust;
      fire = inp.rmb || inp.keyFire;
    }

    if (this.landerY < toI16(0xC900)) thrust = false;

    if (!thrust && !this.landerAirborne) {
      this.mouseX = 128; this.mouseY = 128; this.kbdPitch = 0;
      this.landerThrusting = false;
      this.audio.playSfx(0x1D);
      this.fuel = Math.min(this.fuel + 25, 0x1000);
      this.landerY = 0x03CA;
      this.landerVy = -this.gravity;
      this.landerMat = Mat3Fixed.fromPitchYaw(this.landerPitch, this.landerYaw, this.assets);
      this.updateCamera();
      return;
    }

    this.landerAirborne = true;
    this.landerPitch = this.trackAngle(this.landerPitch, targetPitch);
    this.landerYaw = this.trackAngle(this.landerYaw, targetYaw);
    this.landerMat = Mat3Fixed.fromPitchYaw(this.landerPitch, this.landerYaw, this.assets);

    this.landerVx = toI16(this.landerVx - (this.landerVx >> 6));
    this.landerVy = toI16(this.landerVy - (this.landerVy >> 6));
    this.landerVz = toI16(this.landerVz - (this.landerVz >> 6));

    this.landerThrusting = false;
    if (thrust) {
      if (this.fuel >= 3) {
        this.landerThrusting = true;
        this.fuel -= 3;
        this.audio.playSfx(5); this.audio.playSfx(0x36);
        const c1 = this.landerMat.col1High();
        this.landerVx = toI16(this.landerVx - (c1.x >> 3));
        this.landerVy = toI16(this.landerVy - (c1.y >> 3));
        this.landerVz = toI16(this.landerVz - (c1.z >> 3));

        const evx = toI16(c1.x + (this.landerVx >> 1));
        const evy = toI16(c1.y + (this.landerVy >> 1));
        const evz = toI16(c1.z + (this.landerVz >> 1));
        const ex = toI16(this.landerX + (this.landerVx >> 1));
        const ey = toI16(this.landerY + (this.landerVy >> 1));
        const ez = toI16(this.landerZ + (this.landerVz >> 1));
        for (let k = 0; k < 5; k++) {
          this.spawnJitteredParticle('exhaust', ex, ey, ez, evx, evy, evz, 11, 6, 6);
        }
      } else {
        this.fuel = 0;
      }
    }

    if (this.fuel === 0) {
      this.audio.playSfx(0x1D);
    } else if (this.fuel < 0x0155) {
      if (!this.fuelWarnCritical) { this.audio.playSfx(0x1D); this.fuelWarnCritical = true; }
      this.audio.playSfx(0x22);
    } else if (this.fuel <= 0x02AA) {
      this.fuelWarnCritical = false;
      this.audio.playSfx(0x19);
    }

    if (fire) {
      if (this.fuel >= 1) {
        this.fuel -= 1;
        this.audio.playSfx(10);
        if (this.score > 0) this.score -= 1;
        const c0 = this.landerMat.col0High();
        this.spawnJitteredParticle(
          'playerBullet',
          toI16(this.landerX + c0.x), toI16(this.landerY + c0.y), toI16(this.landerZ + c0.z),
          toI16(c0.x + this.landerVx), toI16(c0.y + this.landerVy), toI16(c0.z + this.landerVz),
          14, 22, 0
        );
      } else {
        this.fuel = 0;
      }
    }

    if (inp.keyMissile && !this.demoMode) {
      if (!this.missileHeld && (this.missiles > 0 || this.cheatInfiniteLives)) {
        if (!this.cheatInfiniteLives) this.missiles--;
        this.launchHomingMissile();
        this.missileHeld = true;
      }
    } else {
      this.missileHeld = false;
    }

    this.landerX = toI16(this.landerX + this.landerVx);
    this.landerY = toI16(this.landerY + this.landerVy);
    this.landerZ = toI16(this.landerZ + this.landerVz);
    this.landerVy = toI16(this.landerVy + this.gravity);

    const gs = this.terrain.sampleExact(this.landerX & 0xFFFF, this.landerZ & 0xFFFF);
    const clearance = toI16(toI16(gs.height - 0x0056) - this.landerY);
    if (clearance < 0) {
      const speedSum = Math.abs(this.landerVx) + this.landerVy + Math.abs(this.landerVz);
      const ux = this.landerX & 0xFFFF;
      const uz = this.landerZ & 0xFFFF;
      if (this.landerVy <= 0x28 && speedSum <= 0x28 && ux < this.terrain.padLimit && uz < this.terrain.padLimit) {
        this.landerY = 0x03CA;
        this.landerVx = 0; this.landerVy = 0; this.landerVz = 0;
        this.landerAirborne = false;
      } else {
        this.landerY = toI16(this.landerY - 0x0056);
        this.landerKilledFlag = true;
        this.updateCamera();
        return;
      }
    } else if (clearance <= 0x0170) {
      const tidx = this.terrain.tileIndexAt(this.landerX & 0xFFFF, this.landerZ & 0xFFFF);
      const obj = this.terrain.tileMap[tidx] & 0x1F;
      if (obj !== 0 && (obj & 0x10) === 0) {
        if ((obj & 0x0F) === 0x0B) {
          this.terrain.blackoutRadarSector(this.landerX & 0xFFFF, this.landerZ & 0xFFFF);
        }
        this.terrain.tileMap[tidx] |= 0x10;
        if ((this.terrain.tileMap[tidx] & 0x20) !== 0 && (obj & 0x0F) < 4) {
          this.onMutatedTreeDestroyed(this.landerX, this.landerY, this.landerZ, true);
        }
        this.landerKilledFlag = true;
        this.updateCamera();
        return;
      }
    }

    this.updateCamera();
    this.spawnAmbientParticles();
  }

  updateCamera() {
    this.camX = this.landerX;
    this.camY = this.landerY >= 0x0100 ? 0x0200 : toI16(this.landerY + 0x0100);
    this.camZ = this.landerZ;
  }

  spawnAmbientParticles() {
    if (this.landerY < -0x0D00) {
      const cnt = this.landerY < -0x2600 ? 4 : (this.landerY < -0x1800 ? 3 : 2);
      for (let k = 0; k < cnt && this.particles.length < 375; k++) {
        const dx = toI16(this.landerX + (this.landerVx << 3) + (this.prng.nextWord() >> 4));
        const dy = toI16(this.landerY + (this.landerVy << 3) + (this.prng.nextWord() >> 4));
        const dz = toI16(this.landerZ + (this.landerVz << 3) + (this.prng.nextWord() >> 4));
        this.particles.push({
          kind: 'airDust', x: dx, y: dy, z: dz, prevX: dx, prevY: dy, prevZ: dz,
          vx: 0, vy: 0, vz: 0, life: 30 + (this.prng.nextU16() & 15), value: 0, color: 15, groundY: null,
        });
      }
    } else if ((this.frame & 1) === 0) {
      const wx = toI16(this.landerX + (this.landerVx << 3) + (this.prng.nextWord() >> 5));
      const wz = toI16(this.landerZ + (this.landerVz << 3) + (this.prng.nextWord() >> 5));
      if (this.terrain.sampleCached(wx & 0xFFFF, wz & 0xFFFF).color === 8) {
        const r = this.prng.nextU16();
        if (r >= 0x0C00) {
          for (let k = 0; k < 3; k++) this.spawnJitteredParticle('splash', wx, 0x0558, wz, 0, -5, 0, 11, 40, 0);
        } else {
          const kind = (r & 4) !== 0 ? 'fishR' : 'fishL';
          const fvx = kind === 'fishR' ? 0x2A : -0x2A;
          this.spawnJitteredParticle(kind, wx, 0x055A, wz, fvx, -0x0F, 0, 13, 24, 3);
        }
      }
    }
  }

  trackAngle(cur, target) {
    let diff = toI16(cur - target);
    if (diff > 0x2800) diff = 0x2800;
    if (diff < -0x2800) diff = -0x2800;
    return toU16(cur - (diff >> 1));
  }

  findNearestEnemy() {
    let best = -1, bestDist = 0x7FFF;
    for (let i = 0; i < this.enemies.length; i++) {
      const e = this.enemies[i];
      if (!e.active || e.kind === EnemyKind.missile) continue;
      const d = manhattanDist(this.landerX, this.landerY, this.landerZ, e.x, e.y, e.z);
      if (d <= bestDist) { bestDist = d; best = i; }
    }
    return best;
  }

  launchHomingMissile() {
    const idx = this.findNearestEnemy();
    const targetId = idx >= 0 ? this.enemies[idx].id : 0;
    const c0 = this.landerMat.col0High();
    const mx = toI16(this.landerX + c0.x + c0.x);
    const my = toI16(this.landerY + c0.y + c0.y);
    const mz = toI16(this.landerZ + c0.z + c0.z);
    if (this.enemies.length < 128) {
      this.enemies.push({
        id: this.allocEnemyId(),
        kind: EnemyKind.missile,
        x: mx, y: my, z: mz, prevX: mx, prevY: my, prevZ: mz,
        vx: toI16(c0.x + this.landerVx), vy: toI16(c0.y + this.landerVy), vz: toI16(c0.z + this.landerVz),
        timer: 120, hp: 1, active: true, hitFlag: false, instantKill: false,
        canMutate: false, damaged: false, seederState: 'waiting', mutantState: 'waiting',
        steerPitch: (this.landerPitch >>> 8) & 0xFF,
        steerYaw: (this.landerYaw >>> 8) & 0xFF,
        steerPitchUp: false, steerYawNeg: false,
        targetId, modelId: ModelId.missile, modelMat: this.landerMat, radarColor: 15,
      });
    }
  }

  computeDemoInput() {
    if (this.demoTakeoffTicks > 0) {
      this.demoTakeoffTicks--;
      return { pitch: 0, yaw: 0, thrust: true, fire: false };
    }
    let idx = this.enemyIndex(this.demoTargetId);
    if (idx < 0 || (this.frame & 7) === 0) {
      const best = this.findNearestEnemy();
      if (best >= 0) {
        this.demoTargetId = this.enemies[best].id;
        idx = best;
      } else {
        this.demoTargetId = 0;
        idx = -1;
      }
    }
    let tx = 0x2000, ty = 0x0100, tz = 0x2000;
    if (idx >= 0) {
      const e = this.enemies[idx];
      tx = toI16(e.x + (e.vx << 2) - (this.landerVx << 2));
      ty = toI16(e.y + (e.vy << 2) - (this.landerVy << 2));
      tz = toI16(e.z + (e.vz << 2) - (this.landerVz << 2));
    }
    const gs = this.terrain.sampleCached(this.landerX & 0xFFFF, this.landerZ & 0xFFFF);
    const st = {
      pitchB: this.demoSteerPitch, yawB: this.demoSteerYaw,
      pitchUp: this.demoPitchUp, yawNeg: this.demoYawNeg,
    };
    this.steer3D(this.landerX, this.landerY, this.landerZ, tx, ty, tz, gs.height, st, 2, 7);
    this.demoSteerPitch = st.pitchB; this.demoSteerYaw = st.yawB;
    this.demoPitchUp = st.pitchUp; this.demoYawNeg = st.yawNeg;

    const alt = toI16(gs.height - this.landerY);
    const dist = manhattanDist(this.landerX, this.landerY, this.landerZ, tx, ty, tz);
    let thrust = true;
    if (dist >= 0x3200 && alt >= 0x0600) thrust = false;
    if (this.demoPitchUp) thrust = false;
    const fire = dist < 0x0900;

    let pitch = (this.demoSteerPitch << 8) & 0xFFFF;
    const yaw = (this.demoSteerYaw << 8) & 0xFFFF;
    if (dist >= 0x2800) pitch = 0x2000;
    if (dist >= 0x5A00) { pitch = 0x3500; thrust = true; }
    const predAlt = toI16(alt - (this.landerVy << 2));
    if (predAlt <= 0x0400) { thrust = true; pitch = 0x0400; }
    return { pitch, yaw, thrust, fire };
  }

  steer3D(px, py, pz, tx, ty, tz, groundY, st, pStep, yStep) {
    const mat = Mat3Fixed.fromPitchYaw((st.pitchB << 8) & 0xFFFF, (st.yawB << 8) & 0xFFFF, this.assets);
    const dx = toI16(px - tx) >> 1;
    const dy = toI16(py - ty) >> 1;
    const dz = toI16(pz - tz) >> 1;
    const distMag = Math.max(Math.hypot(dx, dy, dz), 32.0);
    const m = mat.m;
    if (toI16(groundY - py) >= 0x0200) {
      const dot1 = mulQ15(m[1] >> 1, dx) + mulQ15(m[4] >> 1, dy) + mulQ15(m[7] >> 1, dz);
      // Proportional deadband prevents 12.5Hz bang-bang pitch chatter when already lined up
      const pRatio = Math.abs(dot1) / Math.max(distMag * 0.09, 12.0);
      const pDelta = pRatio < 0.22 ? 0 : Math.max(1, Math.min(pStep, Math.round(pStep * pRatio)));
      if (dot1 < 0) {
        st.pitchUp = pDelta > 0;
        st.pitchB = Math.min(0x3F, (st.pitchB + pDelta) & 0xFF);
      } else {
        st.pitchUp = false;
        st.pitchB = st.pitchB > pDelta ? st.pitchB - pDelta : 0;
      }
    } else {
      st.pitchUp = false;
      st.pitchB = st.pitchB > pStep ? st.pitchB - pStep : 0;
    }
    const dot2 = mulQ15(m[2] >> 1, dx) + mulQ15(m[5] >> 1, dy) + mulQ15(m[8] >> 1, dz);
    // Proportional yaw deadband eliminates ±10° wingtip oscillation when cruising straight in demo mode!
    const yRatio = Math.abs(dot2) / Math.max(distMag * 0.14, 16.0);
    const yDelta = yRatio < 0.18 ? 0 : Math.max(1, Math.min(yStep, Math.round(yStep * yRatio)));
    if (dot2 < 0) {
      st.yawNeg = yDelta > 0;
      st.yawB = (st.yawB - yDelta) & 0xFF;
    } else {
      st.yawNeg = false;
      st.yawB = (st.yawB + yDelta) & 0xFF;
    }
    if (py < toI16(0xC900)) st.pitchUp = true;
  }

  spawnJitteredParticle(kind, x, y, z, vx, vy, vz, velShift, baseLife, lifeShift) {
    if (this.particles.length >= 375) return;
    const jx = this.prng.nextWord() >> velShift;
    const jy = this.prng.nextWord() >> velShift;
    const jz = this.prng.nextWord() >> velShift;
    let life = baseLife;
    if (lifeShift > 0) life += (this.prng.nextU16() & 0xFF) >> lifeShift;
    const px = toI16(x + jx), py = toI16(y + jy), pz = toI16(z + jz);
    this.particles.push({
      kind, x: px, y: py, z: pz, prevX: px, prevY: py, prevZ: pz,
      vx: toI16(vx + jx), vy: toI16(vy + jy), vz: toI16(vz + jz),
      life, value: 0, color: 15, groundY: null,
    });
  }

  spawnBigExplosion(x, y, z) {
    this.flashLightX = x; this.flashLightY = y; this.flashLightZ = z; this.flashLightIntensity = 1.0;
    for (let k = 0; k < 2; k++) this.spawnJitteredParticle('debris3D', x, y, z, 0, -10, 0, 10, 30, 3);
    for (let k = 0; k < 30; k++) this.spawnJitteredParticle('smoke', x, y, z, 0, -8, 0, 13, 10, 2);
    for (let k = 0; k < 40; k++) this.spawnJitteredParticle('explosionEmber', x, y, z, 0, -10, 0, 10, 15, 2);
    for (let k = 0; k < 20; k++) this.spawnJitteredParticle('exhaust', x, y, z, 0, 0, 0, 8, 6, 6);
    this.audio.playSfx(4);
  }

  spawnSmallHitExplosion(x, y, z) {
    this.spawnJitteredParticle('smoke', x, y, z, 0, -8, 0, 13, 10, 2);
    for (let k = 0; k < 4; k++) this.spawnJitteredParticle('explosionEmber', x, y, z, 0, -10, 0, 10, 12, 4);
    for (let k = 0; k < 2; k++) this.spawnJitteredParticle('exhaust', x, y, z, 0, 0, 0, 8, 6, 6);
    this.audio.playSfx(2);
  }

  spawnVirusSpray(x, y, z, vy, count) {
    const dist = manhattanDist(x, y, z, this.landerX, this.landerY, this.landerZ);
    for (let k = 0; k < count; k++) {
      if (dist > 0x2300) {
        const ix = (x + (this.prng.nextWord() >> 4)) & 0xFFFF;
        const iz = (z + (this.prng.nextWord() >> 4)) & 0xFFFF;
        this.terrain.infectAt(ix, iz);
      } else {
        this.spawnJitteredParticle('virusDrop', x, y, z, 0, vy, 0, 10, 128, 0);
      }
    }
  }

  onMutatedTreeDestroyed(x, y, z, awardPoints) {
    if (awardPoints) this.addScore(40, [x, y, z]);
    const dist = manhattanDist(x, y, z, this.landerX, this.landerY, this.landerZ);
    if (dist <= 0x3C00) this.audio.playSfxDist(0x14, dist);
    this.spawnVirusSpray(x, y, z, -0x2A, awardPoints ? 70 : 40);
    for (const e of this.enemies) {
      if (!e.canMutate) continue;
      if (Math.abs(toI16(e.x - x)) < 0x0800 && Math.abs(toI16(e.y - y)) < 0x0800 && Math.abs(toI16(e.z - z)) < 0x0800) {
        e.canMutate = false;
        e.kind = EnemyKind.superMutant;
      }
    }
  }

  updateParticles() {
    let i = 0;
    while (i < this.particles.length) {
      const p = this.particles[i];
      p.life--;
      if (p.life < 0) {
        this.particles[i] = this.particles[this.particles.length - 1];
        this.particles.pop();
        continue;
      }
      p.prevX = p.x; p.prevY = p.y; p.prevZ = p.z;
      p.x = toI16(p.x + p.vx);
      p.y = toI16(p.y + p.vy);
      p.z = toI16(p.z + p.vz);
      p.groundY = null;

      let alive = true;
      const px = p.x, py = p.y, pz = p.z;

      switch (p.kind) {
        case 'exhaust': {
          p.vy = toI16(p.vy + this.gravity);
          const s = this.terrain.sampleExact(px & 0xFFFF, pz & 0xFFFF);
          const band = ((p.life & 0xFFFF) >>> 1) & 7;
          p.color = band <= 1 ? 3 : (band === 2 ? 7 : 15);
          if (py > s.height) {
            if (s.color === 8) {
              for (let k = 0; k < 3; k++) this.spawnJitteredParticle('splash', px, 0x0558, pz, 0, -5, 0, 11, 40, 0);
              this.audio.playSfx(7);
              alive = false;
            } else {
              p.y = s.height; p.vy = toI16(-(p.vy >> 1)); p.vx >>= 1; p.vz >>= 1;
            }
          } else { p.groundY = s.height; }
          break;
        }
        case 'splash': {
          p.vy = toI16(p.vy + this.gravity);
          const s = this.terrain.sampleCached(px & 0xFFFF, pz & 0xFFFF);
          const cols = [5, 15, 1, 6];
          p.color = cols[((p.vy & 0xFFFF) >>> 2) & 3];
          if (py > s.height) alive = false; else p.groundY = s.height;
          break;
        }
        case 'playerBullet': {
          p.vy = toI16(p.vy + this.gravity);
          p.color = 15;
          for (const e of this.enemies) {
            if (!e.active) continue;
            if (Math.abs(toI16(e.x - px)) < 0xA0 && Math.abs(toI16(e.y - py)) < 0xA0 && Math.abs(toI16(e.z - pz)) < 0xA0) {
              e.hitFlag = true;
              alive = false;
              break;
            }
          }
          if (alive) {
            const s = this.terrain.sampleExact(px & 0xFFFF, pz & 0xFFFF);
            const diff = toI16(s.height - py);
            if (diff < 0) {
              if (s.color === 8) {
                for (let k = 0; k < 16; k++) this.spawnJitteredParticle('splash', px, 0x0558, pz, 0, -5, 0, 11, 40, 0);
                this.audio.playSfx(8);
              } else { this.spawnSmallHitExplosion(px, py, pz); }
              alive = false;
            } else if (diff < 0x0170) {
              const tidx = this.terrain.tileIndexAt(px & 0xFFFF, pz & 0xFFFF);
              const obj = this.terrain.tileMap[tidx] & 0x1F;
              if (obj !== 0) {
                if ((obj & 0x10) !== 0) {
                  this.spawnSmallHitExplosion(px, py, pz);
                } else {
                  this.terrain.tileMap[tidx] |= 0x10;
                  const typ = obj & 0x0F;
                  if ((this.terrain.tileMap[tidx] & 0x20) !== 0 && typ < 4) {
                    this.onMutatedTreeDestroyed(px, py, pz, true);
                  } else if (typ === 0x0B) {
                    this.terrain.blackoutRadarSector(px & 0xFFFF, pz & 0xFFFF);
                    this.spawnSmallHitExplosion(px, py, pz);
                    this.audio.playSfx(3);
                  } else if (typ === 0x0C) {
                    this.terrain.tileMap[tidx] &= 0xE0;
                    this.addScore(1000, [px, py, pz]);
                    this.audio.playSfx(3);
                    this.spawnVirusSpray(px, py, pz, -0x2A, 70);
                  } else {
                    this.spawnSmallHitExplosion(px, py, pz);
                    this.audio.playSfx(3);
                  }
                }
                alive = false;
              }
            }
            if (alive) p.groundY = s.height;
          }
          break;
        }
        case 'enemyBullet': {
          p.vy = toI16(p.vy + this.gravity);
          p.color = 15;
          if (!this.landerDead && Math.abs(toI16(this.landerX - px)) < 0x60 && Math.abs(toI16(this.landerY - py)) < 0x60 && Math.abs(toI16(this.landerZ - pz)) < 0x60) {
            if (this.fuel >= 0x0333) this.fuel -= 0x0333; else { this.fuel = 0; this.landerDead = true; }
            alive = false;
          }
          if (alive) {
            const s = this.terrain.sampleExact(px & 0xFFFF, pz & 0xFFFF);
            const diff = toI16(s.height - py);
            if (diff < 0) {
              if (s.color === 8) {
                for (let k = 0; k < 16; k++) this.spawnJitteredParticle('splash', px, 0x0558, pz, 0, -5, 0, 11, 40, 0);
                this.audio.playSfx(8);
              } else { this.spawnSmallHitExplosion(px, py, pz); }
              alive = false;
            } else if (diff < 0x0170) {
              const tidx = this.terrain.tileIndexAt(px & 0xFFFF, pz & 0xFFFF);
              const obj = this.terrain.tileMap[tidx] & 0x1F;
              if (obj !== 0) {
                if ((obj & 0x10) === 0) {
                  this.terrain.tileMap[tidx] |= 0x10;
                  const typ = obj & 0x0F;
                  if ((this.terrain.tileMap[tidx] & 0x20) !== 0 && typ < 4) {
                    this.onMutatedTreeDestroyed(px, py, pz, false);
                  } else if (typ === 0x0B) {
                    this.terrain.blackoutRadarSector(px & 0xFFFF, pz & 0xFFFF);
                    this.spawnSmallHitExplosion(px, py, pz);
                  } else { this.spawnSmallHitExplosion(px, py, pz); }
                } else { this.spawnSmallHitExplosion(px, py, pz); }
                alive = false;
              }
            }
            if (alive) p.groundY = s.height;
          }
          break;
        }
        case 'explosionEmber': {
          p.vy = toI16(p.vy + this.gravity);
          const s = this.terrain.sampleCached(px & 0xFFFF, pz & 0xFFFF);
          const cols = [12, 9, 1, 11, 4, 1, 12, 14];
          p.color = cols[((p.vy & 0xFFFF) >>> 2) & 7];
          if (py > s.height) {
            if (s.color === 8) {
              for (let k = 0; k < 3; k++) this.spawnJitteredParticle('splash', px, 0x0558, pz, 0, -5, 0, 11, 40, 0);
              alive = false;
            } else {
              p.y = s.height; p.vy = toI16(-(p.vy >> 1)); p.vx >>= 1; p.vz >>= 1;
            }
          } else { p.groundY = s.height; }
          break;
        }
        case 'smoke': {
          const cols = [4, 14, 6, 14];
          p.color = cols[((p.vx & 0xFFFF) >>> 2) & 3];
          break;
        }
        case 'airDust': {
          const cols = [4, 14, 6, 15, 7, 6, 14, 4, 4, 14, 14, 6, 14, 14, 4, 4];
          p.color = cols[p.life & 15];
          break;
        }
        case 'virusDrop': {
          p.vy = toI16(p.vy + this.gravity);
          p.color = 3;
          const s = this.terrain.sampleCached(px & 0xFFFF, pz & 0xFFFF);
          if (py > s.height) {
            if (s.color === 8) {
              for (let k = 0; k < 3; k++) this.spawnJitteredParticle('splash', px, 0x0558, pz, 0, -5, 0, 11, 40, 0);
            } else {
              this.terrain.infectAt(px & 0xFFFF, pz & 0xFFFF);
            }
            alive = false;
          } else { p.groundY = s.height; }
          break;
        }
        case 'virusBomb': {
          const s = this.terrain.sampleCached(px & 0xFFFF, pz & 0xFFFF);
          const dist = manhattanDist(px, py, pz, this.landerX, this.landerY, this.landerZ);
          if (toI16(s.height - py) <= 0x0080 || dist <= 0x0400) {
            if (dist <= 0x0400) {
              if (this.fuel >= 0x0333) this.fuel -= 0x0333; else { this.fuel = 0; this.landerDead = true; }
            }
            if (dist <= 0x2300) this.audio.playSfxDist(0x13, dist);
            this.spawnVirusSpray(px, py, pz, -0x2A, this.particles.length > 187 ? 30 : 50);
            alive = false;
          }
          break;
        }
        case 'debris3D': {
          p.vy = toI16(p.vy + this.gravity);
          const s = this.terrain.sampleCached(px & 0xFFFF, pz & 0xFFFF);
          if (py > toI16(s.height - 0x10)) {
            if (s.color === 8) {
              for (let k = 0; k < 12; k++) this.spawnJitteredParticle('splash', px, 0x0558, pz, 0, -5, 0, 11, 40, 0);
              alive = false;
            } else {
              p.y = toI16(s.height - 0x10); p.vy = toI16(-(p.vy >> 1)); p.vx >>= 1; p.vz >>= 1;
            }
          }
          break;
        }
        case 'fishR':
        case 'fishL': {
          p.vy = toI16(p.vy + this.gravity);
          const s = this.terrain.sampleCached(px & 0xFFFF, pz & 0xFFFF);
          if (py >= SEA_LEVEL || py > s.height) {
            if (s.color === 8) {
              for (let k = 0; k < 6; k++) this.spawnJitteredParticle('splash', px, 0x0558, pz, 0, -5, 0, 11, 28, 0);
            }
            alive = false;
          }
          break;
        }
        case 'scorePopup': break;
      }

      if (!alive) {
        this.particles[i] = this.particles[this.particles.length - 1];
        this.particles.pop();
      } else {
        i++;
      }
    }
  }

  updateEnemies() {
    let i = 0;
    while (i < this.enemies.length) {
      const e = this.enemies[i];
      e.prevX = e.x; e.prevY = e.y; e.prevZ = e.z;
      e.modelId = null;
      e.radarColor = null;

      const gs = this.terrain.sampleCached(e.x & 0xFFFF, e.z & 0xFFFF);

      if (!e.active) {
        e.hitFlag = false;
        e.instantKill = false;
        e.timer--;
        if (e.timer < 0) {
          e.active = true;
          if (e.kind === EnemyKind.seeder) { e.seederState = 'cruising'; e.timer = 0; }
          else if (e.kind === EnemyKind.pest) { e.timer = 0x01FF; }
          else if (e.kind === EnemyKind.mutant) { e.mutantState = 'patrol'; e.timer = 0x40; e.canMutate = true; }
          else if (e.kind === EnemyKind.fighter) { e.hp = 2; e.damaged = false; }
          else if (e.kind === EnemyKind.bomber) { e.steerYaw = this.prng.nextU16() & 0xFF; }
          else if (e.kind === EnemyKind.attractor) { e.hp = 5; }
          else if (e.kind === EnemyKind.mothership) { e.hp = 30; e.y = toI16(0xF101); }
        }
        i++;
        continue;
      }

      if (e.y >= gs.height && e.kind !== EnemyKind.mothership && !(e.kind === EnemyKind.seeder && e.seederState === 'seeding')) {
        e.hitFlag = true;
        e.instantKill = true;
      }

      let alive = true;
      switch (e.kind) {
        case EnemyKind.seeder: {
          if (e.hitFlag) {
            this.audio.playSfx(0x12);
            this.destroyEnemy(e, e.seederState === 'seeding' ? 50 : 100);
            alive = false;
          } else {
            e.radarColor = 5;
            if (e.seederState === 'cruising' || e.seederState === 'waiting') {
              e.x = toI16(e.x + e.vx); e.y = toI16(e.y + e.vy); e.z = toI16(e.z + e.vz);
              if (e.timer > 0) e.timer--;
              else if (gs.height <= 0x0320) e.seederState = 'landing';
              const err = toI16(toI16(e.y - gs.height) + 0x0280);
              e.vy = toI16(e.vy - (err >> 5));
              e.vy = toI16(e.vy - (e.vy >> 4));
              e.vy = Math.max(-0x60, Math.min(0x60, e.vy));
              e.modelId = ModelId.seederFly; e.modelMat = this.matSpinY;
              if (gs.height !== SEA_LEVEL) this.spawnVirusSpray(e.x, e.y, e.z, 0, 1);
            } else if (e.seederState === 'landing') {
              e.x = toI16(e.x + e.vx); e.y = toI16(e.y + e.vy); e.z = toI16(e.z + e.vz);
              e.vx = toI16(e.vx - (e.vx >> 4)); e.vz = toI16(e.vz - (e.vz >> 4));
              const dg = toI16(gs.height - e.y);
              if (dg <= 0x0086) {
                e.seederState = 'seeding';
                e.y = toI16(this.terrain.sampleExact(e.x & 0xFFFF, e.z & 0xFFFF).height - 0x0086);
                e.vy = 0; e.timer = 0x0200;
              } else { e.vy = dg >> 5; }
              e.modelId = ModelId.seederLand; e.modelMat = this.matSpinY;
            } else if (e.seederState === 'seeding') {
              e.timer--;
              if (e.timer < 0) { e.timer = 0x64; e.vy = -0x10; e.seederState = 'takeoff'; }
              this.spawnVirusSpray(e.x, toI16(e.y - 0x5C), e.z, -0x40, 1);
              e.modelId = ModelId.seederLand; e.modelMat = this.matIdentity;
            } else {
              e.y = toI16(e.y + e.vy);
              if (toI16(gs.height - e.y) >= 0x01C0) {
                e.vx = toI8(this.prng.nextWord()) >> 1;
                e.vz = toI8(this.prng.nextWord()) >> 1;
                e.seederState = 'cruising';
              }
              e.modelId = ModelId.seederLand; e.modelMat = this.matSpinY;
            }
            if (((this.frame + i) & 3) === 0) {
              const d = manhattanDist(e.x, e.y, e.z, this.landerX, this.landerY, this.landerZ);
              if (d <= 0x2300) this.audio.playSfxDist(0x10, d);
            }
          }
          break;
        }
        case EnemyKind.pest: {
          if (e.hitFlag) { this.audio.playSfx(0x0F); this.destroyEnemy(e, 400); alive = false; }
          else {
            e.timer--;
            if (e.timer < 0) { e.vx = toI16(-e.vx); e.vy = toI16(-e.vy); e.vz = toI16(-e.vz); e.timer = 0x01FF; }
            this.updateHomingDrone(e, 0x80, 0x0B);
            e.modelId = ModelId.pest; e.modelMat = this.matTumble; e.radarColor = 13;
          }
          break;
        }
        case EnemyKind.miniDrone: {
          if (e.hitFlag) { this.audio.playSfx(0x35); this.destroyEnemy(e, 150); alive = false; }
          else {
            e.timer--;
            if (e.timer < 0) { e.vx = toI16(-e.vx); e.vy = toI16(-e.vy); e.vz = toI16(-e.vz); e.timer = 0xA9; }
            this.updateHomingDrone(e, 0x70, 0x33);
            e.modelId = ModelId.miniDrone; e.modelMat = this.matTumble; e.radarColor = 3;
          }
          break;
        }
        case EnemyKind.mutant: {
          if (e.hitFlag) { this.destroyEnemy(e, 300); alive = false; }
          else {
            e.radarColor = 11;
            const dp = manhattanDist(e.x, e.y, e.z, this.landerX, this.landerY, this.landerZ);
            if (e.mutantState === 'patrol' || e.mutantState === 'waiting') {
              if (dp <= 0x2800) { e.mutantState = 'chasePlayer'; }
              else {
                e.timer--;
                if (e.timer <= 0) {
                  e.timer = 0x40;
                  if (this.terrain.currentMutatedTarget) e.mutantState = 'seekTree';
                }
                e.x = toI16(e.x + e.vx); e.z = toI16(e.z + e.vz);
                const fl = toI16(gs.height - 0x0400);
                if (e.y > fl) e.y = fl;
              }
              e.modelId = ModelId.mutant; e.modelMat = this.matIdentity;
            } else if (e.mutantState === 'seekTree') {
              e.timer--;
              if (e.timer <= 0) { e.timer = 5; e.mutantState = 'patrol'; }
              const tgt = this.terrain.currentMutatedTarget;
              if (tgt) {
                const mat = this.updateSteeredCraft(e, tgt[0], tgt[1], tgt[2], gs.height, 0x0300, false);
                const dt = manhattanDist(e.x, e.y, e.z, tgt[0], tgt[1], tgt[2]);
                if (dt <= 0x0A00 && ((this.frame + i) & 3) === 0) this.enemyFireBullet(e, mat);
                e.modelId = ModelId.mutant; e.modelMat = mat;
              } else {
                e.mutantState = 'patrol'; e.modelId = ModelId.mutant; e.modelMat = this.matIdentity;
              }
            } else {
              if (dp > 0x2300) { e.timer = 5; e.mutantState = 'patrol'; e.modelId = ModelId.mutant; e.modelMat = this.matIdentity; }
              else {
                const mat = this.updateSteeredCraft(e, this.landerX, this.landerY, this.landerZ, gs.height, 0x0280, false);
                if (dp <= 0x0900 && ((this.frame + i) & 3) === 0) this.enemyFireBullet(e, mat);
                e.modelId = ModelId.mutant; e.modelMat = mat;
              }
            }
          }
          break;
        }
        case EnemyKind.superMutant: {
          if (e.hitFlag) { this.destroyEnemy(e, 500); alive = false; }
          else {
            const mat = this.updateSteeredCraft(e, this.landerX, this.landerY, this.landerZ, gs.height, 0x0280, true);
            const d = manhattanDist(e.x, e.y, e.z, this.landerX, this.landerY, this.landerZ);
            this.nudgeTowardPlayer(e, d <= 0x1900 ? 9 : 13);
            if (d <= 0x0900 && ((this.frame + i) & 1) === 0) this.enemyFireBullet(e, mat);
            e.modelId = ModelId.superMutant; e.modelMat = mat;
            e.radarColor = (this.frame & 1) !== 0 ? 3 : 11;
          }
          break;
        }
        case EnemyKind.fighter: {
          if (e.hitFlag) {
            if (e.instantKill || e.damaged) { this.destroyEnemy(e, e.damaged ? 700 : 900); alive = false; }
            else { e.damaged = true; e.hitFlag = false; e.timer = 5; this.addScore(200, [e.x, e.y, e.z]); this.audio.playSfx(3); }
          }
          if (alive) {
            const mat = this.updateSteeredCraft(e, this.landerX, this.landerY, this.landerZ, gs.height, e.damaged ? 0x0300 : 0x0380, true);
            const d = manhattanDist(e.x, e.y, e.z, this.landerX, this.landerY, this.landerZ);
            this.nudgeTowardPlayer(e, d <= 0x1900 ? (e.damaged ? 10 : 9) : 13);
            if (d <= 0x0900 && (!e.damaged || ((this.frame + i) & 1) === 0)) this.enemyFireBullet(e, mat);
            e.modelId = e.damaged ? ModelId.fighterDmg : ModelId.fighter;
            e.modelMat = mat;
            e.radarColor = (this.frame & 1) !== 0 ? 7 : 0;
          }
          break;
        }
        case EnemyKind.bomber: {
          if (e.hitFlag) { this.audio.playSfx(0x18); this.destroyEnemy(e, 800); alive = false; }
          else {
            const mat = Mat3Fixed.fromPitchYaw(0, (e.steerYaw << 8) & 0xFFFF, this.assets);
            const c0 = mat.col0High();
            e.vx = c0.x; e.vz = c0.z;
            e.x = toI16(e.x + e.vx); e.y = toI16(e.y + e.vy); e.z = toI16(e.z + e.vz);
            const err = toI16(toI16(e.y - gs.height) + 0x0700);
            e.vy = toI16(e.vy - (err >> 5)); e.vy = toI16(e.vy - (e.vy >> 4));
            e.vy = Math.max(-0x60, Math.min(0x60, e.vy));
            const d = manhattanDist(e.x, e.y, e.z, this.landerX, this.landerY, this.landerZ);
            if (d <= 0x2D00) {
              this.audio.playSfxDist(0x16, d);
              if (((this.frame + i) & 7) === 0) {
                if (d <= 0x0A00 || (((this.frame + i) & 15) === 0 && gs.height !== SEA_LEVEL)) {
                  this.spawnJitteredParticle('virusBomb', e.x, e.y, e.z, 0, 0x30, 0, 13, 250, 0);
                }
              }
            } else if (((this.frame + i) & 15) === 0 && gs.height !== SEA_LEVEL) {
              this.terrain.infectAt((e.x + (this.prng.nextWord() >> 4)) & 0xFFFF, (e.z + (this.prng.nextWord() >> 4)) & 0xFFFF);
            }
            e.modelId = ModelId.bomber; e.modelMat = mat;
            e.radarColor = (this.frame & 1) !== 0 ? 5 : 0;
          }
          break;
        }
        case EnemyKind.attractor: {
          if (e.hitFlag) {
            e.hp--;
            if (e.instantKill || e.hp <= 0) { this.audio.playSfx(0x26); this.destroyEnemy(e, 1000); alive = false; }
            else { e.hitFlag = false; this.audio.playSfx(3); }
          }
          if (alive) {
            e.x = toI16(e.x + e.vx); e.y = toI16(e.y + e.vy); e.z = toI16(e.z + e.vz);
            const err = toI16(toI16(e.y - gs.height) + 0x0280);
            e.vy = toI16(e.vy - (err >> 5)); e.vy = toI16(e.vy - (e.vy >> 4));
            e.vy = Math.max(-0x60, Math.min(0x60, e.vy));
            const d = manhattanDist(e.x, e.y, e.z, this.landerX, this.landerY, this.landerZ);
            if (d <= 0x0B00) {
              this.landerVx = toI16(this.landerVx + (toI16(e.x - this.landerX) >> 6));
              this.landerVy = toI16(this.landerVy + (toI16(e.y - this.landerY) >> 6));
              this.landerVz = toI16(this.landerVz + (toI16(e.z - this.landerZ) >> 6));
              if (d <= 0x0700 && !this.landerDead) {
                this.audio.playSfx(0x27);
                this.beams.push({ x0: e.x, y0: e.y, z0: e.z, x1: this.landerX, y1: this.landerY, z1: this.landerZ });
                if (this.fuel >= 25) this.fuel -= 25; else { this.fuel = 0; this.landerDead = true; }
              }
            }
            if (d <= 0x2800) this.audio.playSfxDist(0x25, d);
            e.modelId = ModelId.attractor; e.modelMat = this.matSpinY;
            e.radarColor = (this.frame & 1) !== 0 ? 3 : 0;
          }
          break;
        }
        case EnemyKind.mothership: {
          if (e.hitFlag) {
            e.hp--;
            if (e.instantKill || e.hp <= 0) { this.audio.playSfx(0x32); this.destroyEnemy(e, 2000); alive = false; }
            else { e.hitFlag = false; this.audio.playSfx(3); }
          }
          if (alive) {
            e.x = toI16(e.x + e.vx); e.z = toI16(e.z + e.vz);
            const d = manhattanDist(e.x, e.y, e.z, this.landerX, this.landerY, this.landerZ);
            if (d <= 0x0B00 && ((this.frame + i) & 31) === 0 && e.hp >= 10 && this.enemies.length < 128) {
              e.hp--;
              this.enemies.push({
                id: this.allocEnemyId(), kind: EnemyKind.miniDrone,
                x: e.x, y: e.y, z: e.z, prevX: e.x, prevY: e.y, prevZ: e.z,
                vx: 0, vy: 0x80, vz: 0, timer: 0x01FF, hp: 1, active: true,
                hitFlag: false, instantKill: false, canMutate: false, damaged: false,
                seederState: 'waiting', mutantState: 'waiting',
                steerPitch: 0, steerYaw: 0, steerPitchUp: false, steerYawNeg: false,
                targetId: 0, modelId: ModelId.miniDrone, modelMat: this.matTumble, radarColor: 3,
              });
            }
            if (d <= 0x2800) this.audio.playSfxDist(0x31, d);
            e.modelId = ModelId.mothership; e.modelMat = this.matIdentity;
            e.radarColor = (this.frame & 1) !== 0 ? 6 : 0;
          }
          break;
        }
        case EnemyKind.missile: {
          e.timer--;
          if (e.hitFlag || e.timer <= 0) {
            this.spawnBigExplosion(e.x, e.y, e.z);
            alive = false;
          } else {
            e.x = toI16(e.x + e.vx); e.y = toI16(e.y + e.vy); e.z = toI16(e.z + e.vz);
            let tidx = this.enemyIndex(e.targetId);
            if (tidx < 0) {
              const best = this.findNearestEnemy();
              if (best >= 0) { e.targetId = this.enemies[best].id; tidx = best; }
              else { e.targetId = 0; }
            }
            if (tidx >= 0) {
              const t = this.enemies[tidx];
              const st = { pitchB: e.steerPitch, yawB: e.steerYaw, pitchUp: e.steerPitchUp, yawNeg: e.steerYawNeg };
              this.steer3D(e.x, e.y, e.z, t.x, t.y, t.z, gs.height, st, 4, 14);
              e.steerPitch = st.pitchB; e.steerYaw = st.yawB; e.steerPitchUp = st.pitchUp; e.steerYawNeg = st.yawNeg;
            }
            const mat = Mat3Fixed.fromPitchYaw((e.steerPitch << 8) & 0xFFFF, (e.steerYaw << 8) & 0xFFFF, this.assets);
            const c0 = mat.col0High();
            e.vx = Math.max(-0xA0, Math.min(0xA0, toI16(toI16(e.vx + (c0.x >> 2)) - (e.vx >> 4))));
            e.vy = Math.max(-0xA0, Math.min(0xA0, toI16(toI16(e.vy + (c0.y >> 2)) - (e.vy >> 4))));
            e.vz = Math.max(-0xA0, Math.min(0xA0, toI16(toI16(e.vz + (c0.z >> 2)) - (e.vz >> 4))));
            if (tidx >= 0) {
              const t = this.enemies[tidx];
              if (manhattanDist(e.x, e.y, e.z, t.x, t.y, t.z) <= 0x0240) {
                t.hitFlag = true; t.instantKill = true;
                this.spawnBigExplosion(e.x, e.y, e.z);
                alive = false;
              }
            }
            if (alive) {
              const d = manhattanDist(e.x, e.y, e.z, this.landerX, this.landerY, this.landerZ);
              if (d <= 0x3200) this.audio.playSfxDist(0x1E, d);
              if (d <= 0x2300) this.spawnJitteredParticle('smoke', e.x, e.y, e.z, 0, -8, 0, 13, 10, 2);
              e.modelId = ModelId.missile; e.modelMat = mat; e.radarColor = 15;
            }
          }
          break;
        }
      }

      if (!alive) {
        this.enemies[i] = this.enemies[this.enemies.length - 1];
        this.enemies.pop();
        continue;
      }

      if (e.radarColor !== null) {
        this.blips.push({ wx: e.x & 0xFFFF, wz: e.z & 0xFFFF, color: e.radarColor });
      }
      if (!this.landerDead && e.kind !== EnemyKind.missile) {
        if (Math.abs(toI16(this.landerX - e.x)) < 0xC0 &&
            Math.abs(toI16(this.landerY - e.y)) < 0xC0 &&
            Math.abs(toI16(this.landerZ - e.z)) < 0xC0) {
          e.hitFlag = true; e.instantKill = true; this.landerDead = true;
        }
      }
      i++;
    }
  }

  destroyEnemy(e, pts) {
    this.addScore(pts, [e.x, e.y, e.z]);
    this.spawnBigExplosion(e.x, e.y, e.z);
  }

  updateHomingDrone(e, maxSpd, sfxId) {
    e.x = toI16(e.x + e.vx); e.y = toI16(e.y + e.vy); e.z = toI16(e.z + e.vz);
    const gs = this.terrain.sampleCached(e.x & 0xFFFF, e.z & 0xFFFF);
    const cl = toI16(toI16(gs.height - e.y) - 0x0100);
    if (cl < 0) e.vy = toI16(e.vy + cl);
    e.vx = toI16(e.vx + (toI16(this.landerX - e.x) >> 7));
    e.vy = toI16(e.vy + (toI16(this.landerY - e.y) >> 7));
    e.vz = toI16(e.vz + (toI16(this.landerZ - e.z) >> 7));
    e.vx = toI16(e.vx - (e.vx >> 6)); e.vy = toI16(e.vy - (e.vy >> 6)); e.vz = toI16(e.vz - (e.vz >> 6));
    e.vx = Math.max(-maxSpd, Math.min(maxSpd, e.vx));
    e.vy = Math.max(-maxSpd, Math.min(maxSpd, e.vy));
    e.vz = Math.max(-maxSpd, Math.min(maxSpd, e.vz));
    if ((this.frame & 1) === 0) {
      const d = manhattanDist(e.x, e.y, e.z, this.landerX, this.landerY, this.landerZ);
      if (d <= 0x3C00) {
        this.audio.playSfxDist(sfxId, d);
        if (d <= 0x2300) this.spawnJitteredParticle('smoke', e.x, e.y, e.z, 0, -8, 0, 13, 10, 2);
      }
    }
  }

  updateSteeredCraft(e, tx, ty, tz, groundY, minAlt, doubleLift) {
    e.x = toI16(e.x + e.vx); e.y = toI16(e.y + e.vy); e.z = toI16(e.z + e.vz);
    e.vy = toI16(e.vy + this.gravity);
    e.vx = toI16(e.vx - (e.vx >> 5)); e.vy = toI16(e.vy - (e.vy >> 5)); e.vz = toI16(e.vz - (e.vz >> 5));
    const st = { pitchB: e.steerPitch, yawB: e.steerYaw, pitchUp: e.steerPitchUp, yawNeg: e.steerYawNeg };
    this.steer3D(e.x, e.y, e.z, tx, ty, tz, groundY, st, 2, 7);
    e.steerPitch = st.pitchB; e.steerYaw = st.yawB; e.steerPitchUp = st.pitchUp; e.steerYawNeg = st.yawNeg;
    const mat = Mat3Fixed.fromPitchYaw((e.steerPitch << 8) & 0xFFFF, (e.steerYaw << 8) & 0xFFFF, this.assets);
    if (!e.steerPitchUp) this.applyEnemyThrust(e, mat);
    if (toI16(groundY - e.y) <= minAlt) {
      this.applyEnemyThrust(e, mat);
      if (doubleLift) this.applyEnemyThrust(e, mat);
    }
    return mat;
  }

  applyEnemyThrust(e, mat) {
    const c1 = mat.col1High(), c0 = mat.col0High();
    e.vx = toI16(e.vx - ((c1.x >> 4) + (c1.x >> 5) + (c0.x >> 5)));
    e.vy = toI16(e.vy - ((c1.y >> 4) + (c1.y >> 5) + (c0.y >> 5)));
    e.vz = toI16(e.vz - ((c1.z >> 4) + (c1.z >> 5) + (c0.z >> 5)));
    const d = manhattanDist(e.x, e.y, e.z, this.landerX, this.landerY, this.landerZ);
    if (d <= 0x2300) {
      this.spawnJitteredParticle('exhaust', e.x, e.y, e.z, c1.x, c1.y, c1.z, 11, 6, 6);
      this.audio.playSfx(0x0D);
    }
  }

  nudgeTowardPlayer(e, shift) {
    e.vx = toI16(e.vx + (toI16(this.landerX - e.x) >> shift));
    e.vy = toI16(e.vy + (toI16(this.landerY - e.y) >> shift));
    e.vz = toI16(e.vz + (toI16(this.landerZ - e.z) >> shift));
  }

  enemyFireBullet(e, mat) {
    if (this.landerDead) return;
    const c0 = mat.col0High();
    const d = manhattanDist(e.x, e.y, e.z, this.landerX, this.landerY, this.landerZ);
    if (d <= 0x3C00) this.audio.playSfxDist(10, d);
    this.spawnJitteredParticle(
      'enemyBullet',
      toI16(e.x + c0.x), toI16(e.y + c0.y), toI16(e.z + c0.z),
      toI16(c0.x + e.vx), toI16(c0.y + e.vy), toI16(c0.z + e.vz),
      14, 22, 0
    );
  }
}

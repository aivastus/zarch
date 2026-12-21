// Real-time WebAudio 4-channel PAL Amiga Paula synthesizer (exact Virus SFX driver $5821e..$584df)
import { toI16, toI8 } from './math.js';

const PAL_CLOCK = 3546895.0;

function makeChannel() {
  return {
    duration: 0, sfxId: 0, priority: 0, nextSfx: 0,
    volFixed: 0, volDelta: 0, waveOff: 0, perFixed: 0, perDelta: 0,
    dmaActive: false, hwVol: 0, hwPeriod: 256, phase: 0, waveIdx: 0,
  };
}

export class PaulaAudioEngine {
  constructor(assets) {
    this.assets = assets;
    this.channels = [makeChannel(), makeChannel(), makeChannel(), makeChannel()];
    this.vblSampleCounter = 0;
    this.lpL = 0;
    this.lpR = 0;
    this.muted = false;
    this.ctx = null;
    this.node = null;
    this.keepAliveSrc = null;
    this.keepAliveGain = null;
    this.sampleRate = 44100;
  }

  ensureStarted() {
    // Allow game audio on iOS 17+ even when hardware silent switch is toggled
    try {
      if (navigator.audioSession && navigator.audioSession.type !== 'playback') {
        navigator.audioSession.type = 'playback';
      }
    } catch (_) {}

    const AC = window.AudioContext || window.webkitAudioContext;
    if (!AC) return;

    if (!this.ctx) {
      try {
        const ctx = new AC();
        this.ctx = ctx;
        this.sampleRate = ctx.sampleRate || 44100;
        // iOS Safari requires >=1 input channel connected to a live source so WebKit never culls onaudioprocess
        const bufSize = 1024;
        const node = ctx.createScriptProcessor(bufSize, 1, 2);
        node.onaudioprocess = (ev) => {
          const outL = ev.outputBuffer.getChannelData(0);
          const outR = ev.outputBuffer.getChannelData(1);
          this.render(outL, outR, outL.length);
        };
        const gain = ctx.createGain();
        gain.gain.value = 0.0;
        if (typeof ctx.createConstantSource === 'function') {
          const src = ctx.createConstantSource();
          src.offset.value = 0.0;
          src.connect(gain);
          src.start(0);
          this.keepAliveSrc = src;
        }
        gain.connect(node);
        node.connect(ctx.destination);
        this.keepAliveGain = gain;
        this.node = node;
      } catch (_) {
        return;
      }
    }

    // Unlock/resume on iOS Safari (handles both 'suspended' and 'interrupted' states!)
    try {
      if (this.ctx.state !== 'running') {
        this.ctx.resume().catch(() => {});
        const silentBuf = this.ctx.createBuffer(1, 1, this.sampleRate);
        const unlockSrc = this.ctx.createBufferSource();
        unlockSrc.buffer = silentBuf;
        unlockSrc.connect(this.ctx.destination);
        unlockSrc.start(0);
      }
    } catch (_) {}
  }

  setMuted(m) {
    this.muted = m;
    if (m) this.stopAll();
  }

  stopAll() {
    this.channels = [makeChannel(), makeChannel(), makeChannel(), makeChannel()];
  }

  playSfx(sfxIdx) {
    this.triggerInternal(sfxIdx, 0);
  }

  playSfxDist(sfxIdx, dist) {
    const raw = dist - 0x2000;
    const adj = toI16((-raw) >> 2);
    this.triggerInternal(sfxIdx, adj);
  }

  triggerInternal(sfxIdx, volOffset) {
    if (this.muted || sfxIdx < 0 || sfxIdx >= this.assets.audioSfx.length) return;
    const desc = this.assets.audioSfx[sfxIdx];
    const matchId = toI8(desc.sfxId);

    for (let i = 0; i < 4; i++) {
      const ch = this.channels[i];
      if (ch.duration !== 0 && toI8(ch.sfxId) === matchId) {
        if ((desc.nextSfx & 0x8000) !== 0) {
          if ((desc.nextSfx & 0x4000) !== 0) return;
          ch.volFixed = toI16(desc.volFixed + volOffset);
          return;
        }
        const sameWave = (ch.waveOff & 0x7FFF) === (desc.waveOff & 0x7FFF);
        const oldHi = sameWave ? (ch.waveOff & 0x8000) : 0;
        this.loadChannel(ch, desc, volOffset);
        ch.waveOff |= oldHi;
        return;
      }
    }

    for (let i = 0; i < 4; i++) {
      if (this.channels[i].duration === 0) {
        this.loadChannel(this.channels[i], desc, volOffset);
        return;
      }
    }

    let best = 0, low = this.channels[0].priority;
    for (let i = 1; i < 4; i++) {
      if (this.channels[i].priority < low) {
        low = this.channels[i].priority;
        best = i;
      }
    }
    if (desc.priority >= low) {
      this.loadChannel(this.channels[best], desc, volOffset);
    }
  }

  loadChannel(ch, desc, volOffset) {
    ch.duration = desc.duration;
    ch.sfxId = desc.sfxId;
    ch.priority = desc.priority;
    ch.nextSfx = desc.nextSfx;
    ch.volFixed = toI16(desc.volFixed + volOffset);
    ch.volDelta = desc.volDelta;
    ch.waveOff = desc.waveOff & 0x7FFF;
    ch.perFixed = desc.perFixed;
    ch.perDelta = desc.perDelta;
  }

  tickVbl() {
    for (let i = 0; i < 4; i++) {
      const ch = this.channels[i];
      if (ch.duration === 0) continue;
      let loops = 0;
      while (loops < 4) {
        loops++;
        if ((ch.waveOff & 0x8000) === 0) {
          const wIdx = Math.min(Math.floor((ch.waveOff & 0x7FFF) / 6), this.assets.audioWaves.length - 1);
          ch.waveIdx = wIdx;
          ch.phase = 0;
          ch.hwPeriod = Math.max((((ch.perFixed >>> 8) + 0x7C) & 0xFFFF), 124);
          ch.dmaActive = true;
          ch.waveOff |= 0x8000;
        }
        ch.duration = (ch.duration - 1) & 0xFFFF;
        if (ch.duration === 0) {
          const nxt = ch.nextSfx & 0xFF;
          if (nxt !== 0 && nxt < this.assets.audioSfx.length) {
            const nd = this.assets.audioSfx[nxt];
            const sameWave = (ch.waveOff & 0x7FFF) === (nd.waveOff & 0x7FFF);
            ch.duration = nd.duration;
            ch.sfxId = nd.sfxId;
            ch.priority = nd.priority;
            ch.nextSfx = nd.nextSfx;
            ch.volDelta = nd.volDelta;
            ch.waveOff = sameWave ? (nd.waveOff | 0x8000) : (nd.waveOff & 0x7FFF);
            ch.perFixed = nd.perFixed;
            ch.perDelta = nd.perDelta;
            continue;
          } else {
            ch.duration = 0;
            ch.sfxId = 0;
            ch.dmaActive = false;
            break;
          }
        }
        ch.volFixed = toI16(ch.volFixed + ch.volDelta);
        if (ch.volFixed < 0) {
          ch.duration = 0;
          ch.sfxId = 0;
          ch.dmaActive = false;
          break;
        }
        if (ch.volFixed >= 0x1000) ch.volFixed = 0x0FFF;
        ch.hwVol = ((ch.volFixed & 0xFFFF) >>> 6) / 64.0;

        if (ch.perDelta !== 0) {
          ch.perFixed = (toI16(ch.perFixed) + ch.perDelta) & 0xFFFF;
          ch.hwPeriod = Math.max((((ch.perFixed >>> 8) + 0x7C) & 0xFFFF), 124);
        }
        break;
      }
    }
  }

  render(left, right, frames) {
    if (this.muted) {
      left.fill(0);
      right.fill(0);
      return;
    }
    const panL = [0.85, 0.15, 0.15, 0.85];
    const panR = [0.15, 0.85, 0.85, 0.15];
    const samplesPerVbl = Math.max(1, Math.round(this.sampleRate / 50.0));
    const waves = this.assets.audioWaves;

    for (let f = 0; f < frames; f++) {
      if (this.vblSampleCounter <= 0) {
        this.tickVbl();
        this.vblSampleCounter = samplesPerVbl;
      }
      this.vblSampleCounter--;

      let accL = 0, accR = 0;
      for (let ci = 0; ci < 4; ci++) {
        const ch = this.channels[ci];
        if (!ch.dmaActive || ch.hwVol <= 0) continue;
        const pcm = waves[ch.waveIdx];
        if (!pcm || pcm.length === 0) continue;
        const step = PAL_CLOCK / (ch.hwPeriod * this.sampleRate);
        const idx = Math.floor(ch.phase) % pcm.length;
        const amp = (pcm[idx] / 128.0) * ch.hwVol;
        accL += amp * panL[ci];
        accR += amp * panR[ci];
        ch.phase += step;
        if (ch.phase >= pcm.length) ch.phase %= pcm.length;
      }

      this.lpL += 0.55 * (accL - this.lpL);
      this.lpR += 0.55 * (accR - this.lpR);
      left[f] = Math.max(-0.95, Math.min(0.95, this.lpL * 0.42));
      right[f] = Math.max(-0.95, Math.min(0.95, this.lpR * 0.42));
    }
  }
}

import AVFoundation
import Foundation

/// Native macOS AVAudioEngine 4-channel PAL Amiga Paula synthesizer ($5821e..$584df).
final class PaulaAudioEngine {
    static let sampleRate: Double = 44100.0
    static let palClock: Double = 3_546_895.0
    static let samplesPerVbl: Int = 882 // 44100 / 50 Hz

    struct Channel {
        var duration: UInt16 = 0
        var sfxId: Int16 = 0
        var priority: Int16 = 0
        var nextSfx: UInt16 = 0
        var volFixed: Int16 = 0
        var volDelta: Int16 = 0
        var waveOff: UInt16 = 0
        var perFixed: UInt16 = 0
        var perDelta: Int16 = 0

        var dmaActive = false
        var hwVol: Float = 0
        var hwPeriod: Double = 256
        var phase: Double = 0
        var waveIdx: Int = 0
    }

    private let assets: VirusAssets
    private let lock = NSLock()
    private var channels = [Channel(), Channel(), Channel(), Channel()]
    private var vblSampleCounter: Int = 0
    private var lpL: Float = 0
    private var lpR: Float = 0
    private var avEngine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?

    var muted: Bool = false {
        didSet {
            if muted { stopAll() }
        }
    }

    init(assets: VirusAssets) {
        self.assets = assets
    }

    func start() {
        let engine = AVAudioEngine()
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 2) else { return }

        let node = AVAudioSourceNode(format: fmt) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            guard let self = self else { return noErr }
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard abl.count >= 2,
                  let ptrL = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let ptrR = abl[1].mData?.assumingMemoryBound(to: Float.self)
            else { return noErr }

            self.render(left: ptrL, right: ptrR, frames: Int(frameCount))
            return noErr
        }

        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: fmt)
        do {
            try engine.start()
            self.avEngine = engine
            self.sourceNode = node
        } catch {
            print("AVAudioEngine start failed: \(error)")
        }
    }

    func stop() {
        avEngine?.stop()
        avEngine = nil
        sourceNode = nil
    }

    func stopAll() {
        lock.lock()
        channels = [Channel(), Channel(), Channel(), Channel()]
        lock.unlock()
    }

    func playSfx(_ sfxIdx: Int) {
        triggerInternal(sfxIdx, volOffset: 0)
    }

    func playSfxDist(_ sfxIdx: Int, dist: UInt16) {
        let raw = Int32(dist) - 0x2000
        let adj = Int16(truncatingIfNeeded: (-raw) >> 2)
        triggerInternal(sfxIdx, volOffset: adj)
    }

    private func triggerInternal(_ sfxIdx: Int, volOffset: Int16) {
        if muted || sfxIdx < 0 || sfxIdx >= assets.audioSfx.count { return }
        let desc = assets.audioSfx[sfxIdx]
        let matchId = Int16(Int8(truncatingIfNeeded: desc.sfxId))

        lock.lock()
        defer { lock.unlock() }

        // Match existing sfxId (compare low byte matching 68000 CMP.B)
        for i in 0..<4 {
            if channels[i].duration != 0 && Int16(Int8(truncatingIfNeeded: channels[i].sfxId)) == matchId {
                if (desc.nextSfx & 0x8000) != 0 {
                    if (desc.nextSfx & 0x4000) != 0 { return }
                    channels[i].volFixed = desc.volFixed &+ volOffset
                    return
                }
                let sameWave = (channels[i].waveOff & 0x7FFF) == (desc.waveOff & 0x7FFF)
                let oldHi = sameWave ? (channels[i].waveOff & 0x8000) : 0
                loadChannel(&channels[i], desc, volOffset)
                channels[i].waveOff |= oldHi
                return
            }
        }

        // Free channel
        for i in 0..<4 {
            if channels[i].duration == 0 {
                loadChannel(&channels[i], desc, volOffset)
                return
            }
        }

        // Steal lowest priority
        var best = 0
        var low = channels[0].priority
        for i in 1..<4 where channels[i].priority < low {
            low = channels[i].priority
            best = i
        }
        if desc.priority >= low {
            loadChannel(&channels[best], desc, volOffset)
        }
    }

    private func loadChannel(_ ch: inout Channel, _ desc: SfxDesc, _ volOffset: Int16) {
        ch.duration = desc.duration
        ch.sfxId = desc.sfxId
        ch.priority = desc.priority
        ch.nextSfx = desc.nextSfx
        ch.volFixed = desc.volFixed &+ volOffset
        ch.volDelta = desc.volDelta
        ch.waveOff = desc.waveOff & 0x7FFF
        ch.perFixed = desc.perFixed
        ch.perDelta = desc.perDelta
    }

    private func tickVblLocked() {
        for i in 0..<4 {
            if channels[i].duration == 0 { continue }
            var loops = 0
            while loops < 4 {
                loops += 1
                if (channels[i].waveOff & 0x8000) == 0 {
                    let wIdx = min(Int((channels[i].waveOff & 0x7FFF) / 6), assets.audioWaves.count - 1)
                    channels[i].waveIdx = wIdx
                    channels[i].phase = 0
                    channels[i].hwPeriod = Double(max(UInt16(channels[i].perFixed >> 8) &+ 0x7C, 124))
                    channels[i].dmaActive = true
                    channels[i].waveOff |= 0x8000
                }
                channels[i].duration &-= 1
                if channels[i].duration == 0 {
                    let nxt = Int(channels[i].nextSfx & 0xFF)
                    if nxt != 0 && nxt < assets.audioSfx.count {
                        let nd = assets.audioSfx[nxt]
                        let sameWave = (channels[i].waveOff & 0x7FFF) == (nd.waveOff & 0x7FFF)
                        channels[i].duration = nd.duration
                        channels[i].sfxId = nd.sfxId
                        channels[i].priority = nd.priority
                        channels[i].nextSfx = nd.nextSfx
                        channels[i].volDelta = nd.volDelta
                        channels[i].waveOff = sameWave ? (nd.waveOff | 0x8000) : (nd.waveOff & 0x7FFF)
                        channels[i].perFixed = nd.perFixed
                        channels[i].perDelta = nd.perDelta
                        continue
                    } else {
                        channels[i].duration = 0
                        channels[i].sfxId = 0
                        channels[i].dmaActive = false
                        break
                    }
                }
                channels[i].volFixed &+= channels[i].volDelta
                if channels[i].volFixed < 0 {
                    channels[i].duration = 0
                    channels[i].sfxId = 0
                    channels[i].dmaActive = false
                    break
                }
                if channels[i].volFixed >= 0x1000 { channels[i].volFixed = 0x0FFF }
                channels[i].hwVol = Float(UInt16(bitPattern: channels[i].volFixed) >> 6) / 64.0

                if channels[i].perDelta != 0 {
                    channels[i].perFixed = UInt16(bitPattern: Int16(bitPattern: channels[i].perFixed) &+ channels[i].perDelta)
                    channels[i].hwPeriod = Double(max(UInt16(channels[i].perFixed >> 8) &+ 0x7C, 124))
                }
                break
            }
        }
    }

    private func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        if muted {
            for f in 0..<frames { left[f] = 0; right[f] = 0 }
            return
        }

        let panL: [Float] = [0.85, 0.15, 0.15, 0.85]
        let panR: [Float] = [0.15, 0.85, 0.85, 0.15]

        lock.lock()
        defer { lock.unlock() }

        for f in 0..<frames {
            if vblSampleCounter <= 0 {
                tickVblLocked()
                vblSampleCounter = Self.samplesPerVbl
            }
            vblSampleCounter -= 1

            var accL: Float = 0
            var accR: Float = 0
            for ci in 0..<4 {
                if !channels[ci].dmaActive || channels[ci].hwVol <= 0 { continue }
                let pcm = assets.audioWaves[channels[ci].waveIdx]
                if pcm.isEmpty { continue }
                let step = Self.palClock / (channels[ci].hwPeriod * Self.sampleRate)
                let idx = Int(channels[ci].phase) % pcm.count
                let amp = (Float(pcm[idx]) / 128.0) * channels[ci].hwVol
                accL += amp * panL[ci]
                accR += amp * panR[ci]

                channels[ci].phase += step
                let flen = Double(pcm.count)
                if channels[ci].phase >= flen {
                    channels[ci].phase.formTruncatingRemainder(dividingBy: flen)
                }
            }

            lpL += 0.55 * (accL - lpL)
            lpR += 0.55 * (accR - lpR)
            left[f] = max(-0.95, min(0.95, lpL * 0.42))
            right[f] = max(-0.95, min(0.95, lpR * 0.42))
        }
    }
}

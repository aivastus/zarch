import Foundation
import simd

enum GameMode {
    case titleSplash
    case menuLander
    case playing
    case dying
    case waveClear
    case gameOver
    case highScores
}

struct InputState {
    var mouseDx: Int32 = 0
    var mouseDy: Int32 = 0
    var lmb = false
    var rmb = false
    var keyPitchUp = false
    var keyPitchDn = false
    var keyYawL = false
    var keyYawR = false
    var keyThrust = false
    var keyFire = false
    var keyMissile = false
    var keySpace = false
    var keyDemo = false
    var keyKeyboardMode = false
    var gamepadActive = false
    var gamepadStickX: Float = 0 // -1..+1 (+right)
    var gamepadStickY: Float = 0 // -1..+1 (+up)
}

enum ParticleKind {
    case exhaust, splash, playerBullet, enemyBullet, explosionEmber, smoke
    case airDust, virusDrop, virusBomb, debris3D, fishR, fishL, scorePopup
}

struct Particle {
    var kind: ParticleKind
    var x: Int16, y: Int16, z: Int16
    var prevX: Int16, prevY: Int16, prevZ: Int16
    var vx: Int16, vy: Int16, vz: Int16
    var life: Int16
    var value: Int32 = 0
    var color: UInt8 = 15
    var groundY: Int16? = nil
}

enum EnemyKind: UInt8 {
    case seeder = 0, pest = 1, mutant = 2, fighter = 3, bomber = 4
    case attractor = 5, mothership = 6, miniDrone = 7, missile = 8, superMutant = 9
}

enum SeederState { case waiting, cruising, landing, seeding, takeoff }
enum MutantState { case waiting, patrol, seekTree, chasePlayer }

struct Enemy {
    var id: UInt32 = 0
    var kind: EnemyKind
    var x: Int16, y: Int16, z: Int16
    var prevX: Int16, prevY: Int16, prevZ: Int16
    var vx: Int16, vy: Int16, vz: Int16
    var timer: Int16
    var hp: Int16 = 1
    var active = false
    var hitFlag = false
    var instantKill = false
    var canMutate = false
    var damaged = false
    var seederState: SeederState = .waiting
    var mutantState: MutantState = .waiting
    var steerPitch: UInt8 = 0
    var steerYaw: UInt8 = 0
    var steerPitchUp = false
    var steerYawNeg = false
    var targetId: UInt32 = 0

    // Render snapshot
    var modelId: ModelId? = nil
    var modelMat: Mat3Fixed = Mat3Fixed()
    var radarColor: UInt8? = nil
}

struct LightningBeam {
    var x0: Int16, y0: Int16, z0: Int16
    var x1: Int16, y1: Int16, z1: Int16
}

struct RadarBlip {
    var wx: UInt16
    var wz: UInt16
    var color: UInt8
}

struct HighScoreEntry {
    var score: Int32
    var name: String
}

final class VirusGameEngine {
    let assets: VirusAssets
    let terrain: VirusTerrain
    let audio: PaulaAudioEngine

    var mode: GameMode = .titleSplash
    var modeTimer: Int = 0
    var paletteIndex: Int = 0

    var prng = VirusPrng()
    var frame: UInt16 = 0
    var wave: UInt16 = 0
    var score: Int32 = 0
    var highScore: Int32 = 20000
    var nextExtraLife: Int32 = 5000
    var lives: UInt16 = 3
    var missiles: UInt16 = 3
    var gravity: Int16 = 3
    var fuel: UInt16 = 0x0E00

    var mouseX: Int16 = 128
    var mouseY: Int16 = 128
    var keyboardMode = false
    var demoMode = false
    var cheatInfiniteLives = false
    var paused = false
    var missileHeld = false
    var fuelWarnCritical = false

    // Lander state + previous frame for 120Hz Metal interpolation
    var landerX: Int16 = 0x0400, landerY: Int16 = 0x03CA, landerZ: Int16 = 0x0400
    var prevLanderX: Int16 = 0x0400, prevLanderY: Int16 = 0x03CA, prevLanderZ: Int16 = 0x0400
    var landerVx: Int16 = 0, landerVy: Int16 = 0, landerVz: Int16 = 0
    var landerPitch: UInt16 = 0, landerYaw: UInt16 = 0
    var prevLanderPitch: UInt16 = 0, prevLanderYaw: UInt16 = 0
    var kbdPitch: UInt16 = 0, kbdYaw: UInt16 = 0
    var landerMat = Mat3Fixed()
    var landerAirborne = false
    var landerDead = false
    var landerKilledFlag = false
    var landerThrusting = false

    // Dynamic explosion point-light state for 2026 Metal PBR lighting
    var flashLightX: Int16 = 0
    var flashLightY: Int16 = 0
    var flashLightZ: Int16 = 0
    var flashLightIntensity: Float = 0.0

    // Camera + previous frame
    var camX: Int16 = 0x0400, camY: Int16 = 0x0200, camZ: Int16 = 0x0400
    var prevCamX: Int16 = 0x0400, prevCamY: Int16 = 0x0200, prevCamZ: Int16 = 0x0400

    // Demo autopilot
    var demoTakeoffTicks: Int = 5
    var demoSteerPitch: UInt8 = 0
    var demoSteerYaw: UInt8 = 0
    var demoPitchUp = false
    var demoYawNeg = false
    var demoTargetId: UInt32 = 0
    var nextEnemyId: UInt32 = 1

    // Menu spinning lander
    var menuPitch: UInt16 = 0x4000, prevMenuPitch: UInt16 = 0x4000
    var menuYaw: UInt16 = 0x0800, prevMenuYaw: UInt16 = 0x0800
    var menuZ: Int16 = 0x3C00, prevMenuZ: Int16 = 0x3C00
    var menuExiting = false

    // Wave tally
    var tallyInfected = 0
    var tallyUninfected = 0
    var tallyBonus = 0
    var tallyRemaining = 0

    // Shared animated matrices
    var matSpinY = Mat3Fixed()
    var matTumble = Mat3Fixed()
    var matWobble = Mat3Fixed()
    var matIdentity = Mat3Fixed()

    var particles: [Particle] = []
    var enemies: [Enemy] = []
    var beams: [LightningBeam] = []
    var blips: [RadarBlip] = []

    var highScores: [HighScoreEntry] = [
        HighScoreEntry(score: 20000, name: "--  Acceptable"),
        HighScoreEntry(score: 10000, name: "--  Mediocre"),
        HighScoreEntry(score: 7500, name: "--  Unsatisfactory"),
        HighScoreEntry(score: 5000, name: "--  Meagre"),
        HighScoreEntry(score: 4000, name: "--  Poor"),
        HighScoreEntry(score: 3000, name: "--  Very poor"),
        HighScoreEntry(score: 2000, name: "--  Pathetic"),
        HighScoreEntry(score: 1000, name: "--  No hope"),
        HighScoreEntry(score: 500, name: "--  Cabbage"),
        HighScoreEntry(score: 0, name: "--  Suicidal"),
    ]

    init(assets: VirusAssets, audio: PaulaAudioEngine) {
        self.assets = assets
        self.terrain = VirusTerrain(assets: assets)
        self.audio = audio
        self.matIdentity = Mat3Fixed.fromPitchYaw(0, 0, assets: assets)
        self.particles.reserveCapacity(375)
        self.enemies.reserveCapacity(128)
        self.prng.reset()
        self.loadPersistedHighScores()
        self.terrain.generate(worldId: 0, prng: &self.prng)
        self.spawnWave(0)
    }

    private func allocEnemyId() -> UInt32 {
        let id = nextEnemyId
        nextEnemyId &+= 1
        if nextEnemyId == 0 { nextEnemyId = 1 }
        return id
    }

    private func enemyIndex(forId id: UInt32) -> Int? {
        guard id != 0 else { return nil }
        return enemies.firstIndex(where: { $0.id == id && $0.active && $0.kind != .missile })
    }

    private func loadPersistedHighScores() {
        let defaults = UserDefaults.standard
        if let saved = defaults.array(forKey: "VirusHighScores") as? [[String: Any]], saved.count == 10 {
            var loaded: [HighScoreEntry] = []
            for item in saved {
                if let sc = item["score"] as? Int, let nm = item["name"] as? String {
                    loaded.append(HighScoreEntry(score: Int32(sc), name: nm))
                }
            }
            if loaded.count == 10 {
                highScores = loaded
                highScore = max(highScore, loaded[0].score)
            }
        }
    }

    private func savePersistedHighScores() {
        let payload: [[String: Any]] = highScores.map { ["score": Int($0.score), "name": $0.name] }
        UserDefaults.standard.set(payload, forKey: "VirusHighScores")
    }

    func startNewGame(demo: Bool) {
        demoMode = demo
        paused = false
        score = 0
        nextExtraLife = 5000
        frame = 0
        wave = 0
        lives = 3
        missiles = 3
        gravity = 3
        particles.removeAll(keepingCapacity: true)
        beams.removeAll(keepingCapacity: true)
        prng.reset()
        terrain.generate(worldId: 0, prng: &prng)
        spawnWave(0)
        resetLanderOnPad()
        paletteIndex = 0
        mode = .playing
    }

    func resetLanderOnPad() {
        audio.stopAll()
        mouseX = 128; mouseY = 128
        fuel = 0x0E00
        landerDead = false
        landerKilledFlag = false
        landerAirborne = false
        fuelWarnCritical = false
        landerPitch = 0; landerYaw = 0
        prevLanderPitch = 0; prevLanderYaw = 0
        kbdPitch = 0; kbdYaw = 0
        landerX = 0x0400; landerY = 0x03CA; landerZ = 0x0400
        prevLanderX = landerX; prevLanderY = landerY; prevLanderZ = landerZ
        landerVx = 0; landerVy = 0; landerVz = 0
        camX = 0x0400; camY = 0x0200; camZ = 0x0400
        prevCamX = camX; prevCamY = camY; prevCamZ = camZ
        demoTakeoffTicks = 5
        demoSteerPitch = 0; demoSteerYaw = 0
        demoPitchUp = false; demoYawNeg = false
        landerMat = Mat3Fixed.fromPitchYaw(0, 0, assets: assets)
    }

    func spawnWave(_ w: UInt16) {
        enemies.removeAll(keepingCapacity: true)
        let groups = assets.waves[Int(w & 15)]
        for g in groups {
            var delay = g.delayStart
            for _ in 0..<g.count {
                let sh = min(g.velShift, 15)
                let vx = prng.nextWord() >> sh
                let vz = prng.nextWord() >> sh
                let wx = prng.nextWord()
                let wz = prng.nextWord()
                let kind = EnemyKind(rawValue: g.enemyKind) ?? .seeder
                let y = Int16(bitPattern: 0xF100)
                if enemies.count < 128 {
                    enemies.append(Enemy(
                        id: allocEnemyId(),
                        kind: kind, x: wx, y: y, z: wz, prevX: wx, prevY: y, prevZ: wz,
                        vx: vx, vy: 0, vz: vz, timer: delay
                    ))
                }
                delay &+= g.delayStep
            }
        }
        gravity = 3
        if w >= 2 { gravity = 4 }
        if w >= 4 { gravity = 5 }
        if w >= 6 { gravity = 6 }
        if w == 4 { terrain.generate(worldId: 1, prng: &prng) }
        if w == 9 { terrain.generate(worldId: 2, prng: &prng) }
    }

    func addScore(_ pts: Int32, popupPos: SIMD3<Int16>? = nil) {
        score += pts
        if score > highScore && !demoMode { highScore = score }
        if score >= nextExtraLife {
            nextExtraLife += 5000
            lives += 1
            missiles += 1
            audio.playSfx(0x20)
        }
        if let pos = popupPos, particles.count < 375 {
            particles.append(Particle(
                kind: .scorePopup, x: pos.x, y: pos.y, z: pos.z,
                prevX: pos.x, prevY: pos.y, prevZ: pos.z,
                vx: 0, vy: -12, vz: 0, life: 16, value: pts, color: 15
            ))
        }
    }

    func stepFrame(_ inp: InputState) {
        flashLightIntensity *= 0.82
        if flashLightIntensity < 0.01 { flashLightIntensity = 0.0 }
        mouseX = max(1, min(255, mouseX &+ Int16(max(-64, min(64, inp.mouseDx)))))
        mouseY = max(1, min(255, mouseY &+ Int16(max(-64, min(64, inp.mouseDy)))))
        if inp.keyKeyboardMode { keyboardMode.toggle() }

        switch mode {
        case .titleSplash: stepTitleSplash(inp)
        case .menuLander: stepMenuLander(inp)
        case .playing: stepPlaying(inp)
        case .dying: stepDying(inp)
        case .waveClear: stepWaveClear(inp)
        case .gameOver: stepGameOver(inp)
        case .highScores: stepHighScores(inp)
        }
    }

    private func stepTitleSplash(_ inp: InputState) {
        modeTimer += 1
        paletteIndex = modeTimer < 12 ? (10 - min(modeTimer, 10)) : 0
        if modeTimer > 10 && (inp.lmb || inp.rmb || inp.keySpace || inp.keyDemo) {
            if inp.keyDemo {
                startNewGame(demo: true)
            } else {
                enterMenuLander()
            }
        } else if modeTimer > 110 {
            enterMenuLander()
        }
    }

    func enterMenuLander() {
        mode = .menuLander
        modeTimer = 0
        paletteIndex = 0
        menuPitch = 0x4000; prevMenuPitch = 0x4000
        menuYaw = 0x0800; prevMenuYaw = 0x0800
        menuZ = 0x3C00; prevMenuZ = 0x3C00
        menuExiting = false
    }

    private func stepMenuLander(_ inp: InputState) {
        modeTimer += 1
        paletteIndex = 0
        prevMenuPitch = menuPitch
        prevMenuYaw = menuYaw
        prevMenuZ = menuZ

        if menuExiting {
            menuZ &+= 0x0180
            if menuZ > 0x3200 {
                startNewGame(demo: demoMode)
                return
            }
        } else {
            menuZ &-= 0x0080
            if menuZ < 0x04A0 { menuZ = 0x04A0 }
        }
        menuPitch &+= 0x0500
        menuYaw &+= 0x0400

        if !menuExiting && modeTimer > 8 {
            if inp.lmb || inp.rmb || inp.keySpace {
                demoMode = false
                menuExiting = true
            } else if inp.keyDemo || modeTimer > 300 {
                demoMode = true
                menuExiting = true
            }
        }
    }

    private func updateSharedMatrices() {
        matSpinY = Mat3Fixed.fromPitchYaw(0, frame &<< 10, assets: assets)
        let a = frame &<< 11
        matTumble = Mat3Fixed.fromPitchYaw(a, a &<< 1, assets: assets)
        let wy = frame &<< 9
        let wp = UInt16(bitPattern: sin16(wy &<< 2, assets) >> 2)
        matWobble = Mat3Fixed.fromPitchYaw(wp, wy, assets: assets)
    }

    private func stepPlaying(_ inp: InputState) {
        if paused { return }
        if demoMode && (inp.lmb || inp.rmb || inp.keySpace) {
            startNewGame(demo: false)
            return
        }

        frame &+= 1
        updateSharedMatrices()
        beams.removeAll(keepingCapacity: true)
        blips.removeAll(keepingCapacity: true)

        prevLanderX = landerX; prevLanderY = landerY; prevLanderZ = landerZ
        prevLanderPitch = landerPitch; prevLanderYaw = landerYaw
        prevCamX = camX; prevCamY = camY; prevCamZ = camZ

        updateParticles()
        updatePlayer(inp)
        updateEnemies()
        terrain.updateMutatedQueue()

        blips.append(RadarBlip(wx: UInt16(bitPattern: landerX), wz: UInt16(bitPattern: landerZ), color: 15))

        if landerDead || landerKilledFlag {
            triggerPlayerDeath()
            return
        }

        if isWaveCleared() {
            beginWaveClear()
            return
        }
    }

    private func triggerPlayerDeath() {
        landerDead = true
        landerKilledFlag = false
        landerAirborne = true
        fuel = 0
        spawnBigExplosion(landerX, landerY, landerZ)
        mode = .dying
        modeTimer = 0
    }

    private func stepDying(_ inp: InputState) {
        frame &+= 1
        modeTimer += 1
        updateSharedMatrices()
        beams.removeAll(keepingCapacity: true)
        blips.removeAll(keepingCapacity: true)
        prevCamX = camX; prevCamY = camY; prevCamZ = camZ
        updateParticles()
        updateEnemies()

        if modeTimer >= 50 || (modeTimer >= 12 && inp.keySpace) {
            if !cheatInfiniteLives && lives > 0 { lives -= 1 }
            if !cheatInfiniteLives && lives == 0 {
                audio.stopAll()
                freezeInterpolationSnapshot()
                mode = .gameOver
                modeTimer = 0
                paletteIndex = 3
            } else {
                resetLanderOnPad()
                mode = .playing
            }
        }
    }

    private func isWaveCleared() -> Bool {
        for e in enemies {
            if e.kind == .pest && !e.active { continue }
            if e.kind == .missile { continue }
            return false
        }
        return true
    }

    private func freezeInterpolationSnapshot() {
        landerThrusting = false
        prevLanderX = landerX; prevLanderY = landerY; prevLanderZ = landerZ
        prevLanderPitch = landerPitch; prevLanderYaw = landerYaw
        prevCamX = camX; prevCamY = camY; prevCamZ = camZ
        for i in 0..<particles.count {
            particles[i].prevX = particles[i].x
            particles[i].prevY = particles[i].y
            particles[i].prevZ = particles[i].z
        }
        for i in 0..<enemies.count {
            enemies[i].prevX = enemies[i].x
            enemies[i].prevY = enemies[i].y
            enemies[i].prevZ = enemies[i].z
        }
    }

    private func beginWaveClear() {
        audio.stopAll()
        audio.playSfx(0x28); audio.playSfx(0x2B); audio.playSfx(0x2E)
        freezeInterpolationSnapshot()
        wave += 1
        tallyInfected = terrain.countInfectedTiles()
        let total = terrain.totalLandEstimate
        tallyUninfected = max(0, total - tallyInfected)
        var bonus = max(0, tallyUninfected - tallyInfected) >> 2
        if wave <= 4 { bonus >>= Int(4 - wave) }
        tallyBonus = bonus
        tallyRemaining = bonus
        mode = .waveClear
        modeTimer = 0
        paletteIndex = 3
    }

    private func stepWaveClear(_ inp: InputState) {
        modeTimer += 1
        if tallyRemaining > 0 {
            let step = min(tallyRemaining, 16)
            addScore(Int32(step))
            tallyRemaining -= step
        }
        if tallyRemaining <= 0 && modeTimer > 40 && (inp.lmb || inp.rmb || inp.keySpace || demoMode) {
            spawnWave(wave)
            resetLanderOnPad()
            paletteIndex = 0
            mode = .playing
        }
    }

    private func stepGameOver(_ inp: InputState) {
        modeTimer += 1
        if modeTimer > 25 && (inp.lmb || inp.rmb || inp.keySpace || modeTimer > 100) {
            insertHighScore()
            mode = .highScores
            modeTimer = 0
        }
    }

    private func insertHighScore() {
        if demoMode || score <= highScores[9].score { return }
        var pos = 9
        while pos > 0 && score > highScores[pos - 1].score {
            highScores[pos] = highScores[pos - 1]
            pos -= 1
        }
        highScores[pos] = HighScoreEntry(score: score, name: "PLAYER")
        savePersistedHighScores()
    }

    private func stepHighScores(_ inp: InputState) {
        modeTimer += 1
        paletteIndex = 3
        if modeTimer > 25 && (inp.lmb || inp.rmb || inp.keySpace || modeTimer > 180) {
            paletteIndex = 0
            mode = .titleSplash
            modeTimer = 0
        }
    }

    // MARK: - Player Lander Physics ($66718)

    private func updatePlayer(_ inp: InputState) {
        var targetPitch: UInt16 = 0
        var targetYaw: UInt16 = 0
        var thrust = false
        var fire = false

        if demoMode {
            let d = computeDemoInput()
            targetPitch = d.pitch; targetYaw = d.yaw
            thrust = d.thrust; fire = d.fire
        } else if keyboardMode {
            if inp.keyPitchUp { kbdPitch = min(kbdPitch &+ 0x0600, 0x7FFF) }
            if inp.keyPitchDn { kbdPitch = kbdPitch > 0x0600 ? kbdPitch - 0x0600 : 0 }
            if inp.keyYawL { kbdYaw &-= 0x0C00 }
            if inp.keyYawR { kbdYaw &+= 0x0C00 }
            targetPitch = kbdPitch; targetYaw = kbdYaw
            thrust = inp.keyThrust || inp.lmb
            fire = inp.keyFire || inp.rmb
        } else if inp.gamepadActive {
            // Direct analog polar stick steering:
            // - Max tilt capped at ~50 deg (0x238E) so full deflection cruises fast while still providing
            //   strong upward lift and never flipping upside down into the ground!
            // - Releasing stick keeps current yaw locked and smoothly levels pitch to 0 deg for easy hover/landing.
            let mag = min(1.0, hypot(inp.gamepadStickX, inp.gamepadStickY))
            if mag > 0.01 {
                let maxPitch: Float = Float(0x238E) // ~50 degrees
                targetPitch = UInt16(max(0.0, min(maxPitch, mag * maxPitch)))
                let yawRad = atan2(-inp.gamepadStickY, inp.gamepadStickX)
                let yawNorm = yawRad < 0 ? (yawRad + Float.pi * 2.0) : yawRad
                targetYaw = UInt16(truncatingIfNeeded: Int32(yawNorm * (65536.0 / (Float.pi * 2.0))))
            } else {
                targetPitch = 0
                targetYaw = landerYaw
            }
            thrust = inp.lmb || inp.keyThrust
            fire = inp.rmb || inp.keyFire
        } else {
            let py = mouseToPitchYaw(mouseX, mouseY, assets: assets)
            targetPitch = py.pitch; targetYaw = py.yaw
            thrust = inp.lmb || inp.keyThrust
            fire = inp.rmb || inp.keyFire
        }

        if landerY < Int16(bitPattern: 0xC900) { thrust = false }

        if !thrust && !landerAirborne {
            mouseX = 128; mouseY = 128; kbdPitch = 0
            audio.playSfx(0x1D)
            fuel = min(fuel + 25, 0x1000)
            landerY = 0x03CA
            landerVy = -gravity
            landerMat = Mat3Fixed.fromPitchYaw(landerPitch, landerYaw, assets: assets)
            updateCamera()
            return
        }

        landerAirborne = true
        if inp.gamepadActive && !demoMode {
            landerPitch = trackAngle(landerPitch, targetPitch, maxStep: 0x0C00, shift: 2)
            landerYaw = trackAngle(landerYaw, targetYaw, maxStep: 0x1600, shift: 2)
        } else {
            landerPitch = trackAngle(landerPitch, targetPitch)
            landerYaw = trackAngle(landerYaw, targetYaw)
        }
        landerMat = Mat3Fixed.fromPitchYaw(landerPitch, landerYaw, assets: assets)

        landerVx &-= landerVx >> 6
        landerVy &-= landerVy >> 6
        landerVz &-= landerVz >> 6

        landerThrusting = false
        if thrust {
            if fuel >= 3 {
                landerThrusting = true
                fuel -= 3
                audio.playSfx(5); audio.playSfx(0x36)
                let c1 = landerMat.col1High()
                landerVx &-= c1.x >> 3
                landerVy &-= c1.y >> 3
                landerVz &-= c1.z >> 3

                let evx = c1.x &+ (landerVx >> 1)
                let evy = c1.y &+ (landerVy >> 1)
                let evz = c1.z &+ (landerVz >> 1)
                let ex = landerX &+ (landerVx >> 1)
                let ey = landerY &+ (landerVy >> 1)
                let ez = landerZ &+ (landerVz >> 1)
                for _ in 0..<5 {
                    spawnJitteredParticle(.exhaust, ex, ey, ez, evx, evy, evz, 11, 6, 6)
                }
            } else {
                fuel = 0
            }
        }

        if fuel == 0 {
            audio.playSfx(0x1D)
        } else if fuel < 0x0155 {
            if !fuelWarnCritical {
                audio.playSfx(0x1D)
                fuelWarnCritical = true
            }
            audio.playSfx(0x22)
        } else if fuel <= 0x02AA {
            fuelWarnCritical = false
            audio.playSfx(0x19)
        }

        if fire {
            if fuel >= 1 {
                fuel -= 1
                audio.playSfx(10)
                if score > 0 { score -= 1 }
                let c0 = landerMat.col0High()
                spawnJitteredParticle(
                    .playerBullet,
                    landerX &+ c0.x, landerY &+ c0.y, landerZ &+ c0.z,
                    c0.x &+ landerVx, c0.y &+ landerVy, c0.z &+ landerVz,
                    14, 22, 0
                )
            } else {
                fuel = 0
            }
        }

        if inp.keyMissile && !demoMode {
            if !missileHeld && (cheatInfiniteLives || missiles > 0) {
                if !cheatInfiniteLives { missiles -= 1 }
                launchHomingMissile()
                missileHeld = true
            }
        } else {
            missileHeld = false
        }

        landerX &+= landerVx
        landerY &+= landerVy
        landerZ &+= landerVz
        landerVy &+= gravity

        // Ground & scenery collision
        let gs = terrain.sampleExact(UInt16(bitPattern: landerX), UInt16(bitPattern: landerZ))
        let clearance = (gs.height &- 0x0056) &- landerY
        if clearance < 0 {
            let speedSum = abs(Int32(landerVx)) + Int32(landerVy) + abs(Int32(landerVz))
            let ux = UInt16(bitPattern: landerX)
            let uz = UInt16(bitPattern: landerZ)
            if landerVy <= 0x28 && speedSum <= 0x28 && ux < terrain.padLimit && uz < terrain.padLimit {
                landerY = 0x03CA
                landerVx = 0; landerVy = 0; landerVz = 0
                landerAirborne = false
            } else {
                landerY &-= 0x0056
                landerKilledFlag = true
                updateCamera()
                return
            }
        } else if clearance <= 0x0170 {
            let tidx = terrain.tileIndexAt(UInt16(bitPattern: landerX), UInt16(bitPattern: landerZ))
            let obj = terrain.tileMap[tidx] & 0x1F
            if obj != 0 && (obj & 0x10) == 0 {
                if (obj & 0x0F) == 0x0B {
                    terrain.blackoutRadarSector(UInt16(bitPattern: landerX), UInt16(bitPattern: landerZ))
                }
                terrain.tileMap[tidx] |= 0x10
                if (terrain.tileMap[tidx] & 0x20) != 0 && (obj & 0x0F) < 4 {
                    onMutatedTreeDestroyed(landerX, landerY, landerZ, awardPoints: true)
                }
                landerKilledFlag = true
                updateCamera()
                return
            }
        }

        updateCamera()
        spawnAmbientParticles()
    }

    private func updateCamera() {
        camX = landerX
        camY = landerY >= 0x0100 ? 0x0200 : landerY &+ 0x0100
        camZ = landerZ
    }

    private func spawnAmbientParticles() {
        if landerY < -0x0D00 {
            let cnt = landerY < -0x2600 ? 4 : (landerY < -0x1800 ? 3 : 2)
            for _ in 0..<cnt where particles.count < 375 {
                let dx = landerX &+ (landerVx &<< 3) &+ (prng.nextWord() >> 4)
                let dy = landerY &+ (landerVy &<< 3) &+ (prng.nextWord() >> 4)
                let dz = landerZ &+ (landerVz &<< 3) &+ (prng.nextWord() >> 4)
                particles.append(Particle(
                    kind: .airDust, x: dx, y: dy, z: dz, prevX: dx, prevY: dy, prevZ: dz,
                    vx: 0, vy: 0, vz: 0, life: 30 + Int16(prng.nextU16() & 15), color: 15
                ))
            }
        } else if (frame & 1) == 0 {
            let wx = landerX &+ (landerVx &<< 3) &+ (prng.nextWord() >> 5)
            let wz = landerZ &+ (landerVz &<< 3) &+ (prng.nextWord() >> 5)
            if terrain.sampleCached(UInt16(bitPattern: wx), UInt16(bitPattern: wz)).color == 8 {
                let r = prng.nextU16()
                if r >= 0x0C00 {
                    for _ in 0..<3 {
                        spawnJitteredParticle(.splash, wx, 0x0558, wz, 0, -5, 0, 11, 40, 0)
                    }
                } else {
                    let kind: ParticleKind = (r & 4) != 0 ? .fishR : .fishL
                    let fvx: Int16 = kind == .fishR ? 0x2A : -0x2A
                    spawnJitteredParticle(kind, wx, 0x055A, wz, fvx, -0x0F, 0, 13, 24, 3)
                }
            }
        }
    }

    private func trackAngle(_ cur: UInt16, _ target: UInt16, maxStep: Int16 = 0x2800, shift: Int = 1) -> UInt16 {
        var diff = Int16(bitPattern: cur &- target)
        if diff > maxStep { diff = maxStep }
        if diff < -maxStep { diff = -maxStep }
        return cur &- UInt16(bitPattern: diff >> shift)
    }

    private func findNearestEnemy() -> Int? {
        var best: Int? = nil
        var bestDist: UInt16 = 0x7FFF
        for (i, e) in enemies.enumerated() where e.active && e.kind != .missile {
            let d = manhattanDist(landerX, landerY, landerZ, e.x, e.y, e.z)
            if d <= bestDist { bestDist = d; best = i }
        }
        return best
    }

    private func launchHomingMissile() {
        let targetId: UInt32 = findNearestEnemy().map { enemies[$0].id } ?? 0
        let c0 = landerMat.col0High()
        let mx = landerX &+ c0.x &+ c0.x
        let my = landerY &+ c0.y &+ c0.y
        let mz = landerZ &+ c0.z &+ c0.z
        if enemies.count < 128 {
            var e = Enemy(
                id: allocEnemyId(),
                kind: .missile, x: mx, y: my, z: mz, prevX: mx, prevY: my, prevZ: mz,
                vx: c0.x &+ landerVx, vy: c0.y &+ landerVy, vz: c0.z &+ landerVz, timer: 120
            )
            e.active = true
            e.steerPitch = UInt8(truncatingIfNeeded: landerPitch >> 8)
            e.steerYaw = UInt8(truncatingIfNeeded: landerYaw >> 8)
            e.targetId = targetId
            enemies.append(e)
        }
    }

    private func computeDemoInput() -> (pitch: UInt16, yaw: UInt16, thrust: Bool, fire: Bool) {
        if demoTakeoffTicks > 0 {
            demoTakeoffTicks -= 1
            return (0, 0, true, false)
        }
        var targetIdx = enemyIndex(forId: demoTargetId)
        if targetIdx == nil || (frame & 7) == 0 {
            if let best = findNearestEnemy() {
                demoTargetId = enemies[best].id
                targetIdx = best
            } else {
                demoTargetId = 0
                targetIdx = nil
            }
        }
        var tx: Int16 = 0x2000, ty: Int16 = 0x0100, tz: Int16 = 0x2000
        if let idx = targetIdx {
            let e = enemies[idx]
            tx = e.x &+ (e.vx &<< 2) &- (landerVx &<< 2)
            ty = e.y &+ (e.vy &<< 2) &- (landerVy &<< 2)
            tz = e.z &+ (e.vz &<< 2) &- (landerVz &<< 2)
        }
        let gs = terrain.sampleCached(UInt16(bitPattern: landerX), UInt16(bitPattern: landerZ))
        steer3D(landerX, landerY, landerZ, tx, ty, tz, gs.height,
                &demoSteerPitch, &demoSteerYaw, &demoPitchUp, &demoYawNeg, 2, 7)

        let alt = gs.height &- landerY
        let dist = manhattanDist(landerX, landerY, landerZ, tx, ty, tz)
        var thrust = true
        if dist >= 0x3200 && alt >= 0x0600 { thrust = false }
        if demoPitchUp { thrust = false }
        let fire = dist < 0x0900

        var pitch = UInt16(demoSteerPitch) << 8
        let yaw = UInt16(demoSteerYaw) << 8
        if dist >= 0x2800 { pitch = 0x2000 }
        if dist >= 0x5A00 { pitch = 0x3500; thrust = true }
        let predAlt = alt &- (landerVy &<< 2)
        if predAlt <= 0x0400 { thrust = true; pitch = 0x0400 }
        return (pitch, yaw, thrust, fire)
    }

    private func steer3D(
        _ px: Int16, _ py: Int16, _ pz: Int16,
        _ tx: Int16, _ ty: Int16, _ tz: Int16,
        _ groundY: Int16,
        _ pitchB: inout UInt8, _ yawB: inout UInt8,
        _ pitchUp: inout Bool, _ yawNeg: inout Bool,
        _ pStep: UInt8, _ yStep: UInt8
    ) {
        let mat = Mat3Fixed.fromPitchYaw(UInt16(pitchB) << 8, UInt16(yawB) << 8, assets: assets)
        let dx = (px &- tx) >> 1
        let dy = (py &- ty) >> 1
        let dz = (pz &- tz) >> 1
        let distMag = max(sqrt(Float(Int32(dx) * Int32(dx) + Int32(dy) * Int32(dy) + Int32(dz) * Int32(dz))), 32.0)
        if (groundY &- py) >= 0x0200 {
            let dot1 = Int32(mulQ15(mat.m.1 >> 1, dx)) + Int32(mulQ15(mat.m.4 >> 1, dy)) + Int32(mulQ15(mat.m.7 >> 1, dz))
            let pRatio = Float(abs(dot1)) / max(distMag * 0.09, 12.0)
            let pDelta: UInt8 = pRatio < 0.22 ? 0 : UInt8(max(1, min(Int(pStep), Int((Float(pStep) * pRatio).rounded()))))
            if dot1 < 0 {
                pitchUp = pDelta > 0
                pitchB = min(0x3F, pitchB &+ pDelta)
            } else {
                pitchUp = false
                pitchB = pitchB > pDelta ? pitchB - pDelta : 0
            }
        } else {
            pitchUp = false
            pitchB = pitchB > pStep ? pitchB - pStep : 0
        }
        let dot2 = Int32(mulQ15(mat.m.2 >> 1, dx)) + Int32(mulQ15(mat.m.5 >> 1, dy)) + Int32(mulQ15(mat.m.8 >> 1, dz))
        let yRatio = Float(abs(dot2)) / max(distMag * 0.14, 16.0)
        let yDelta: UInt8 = yRatio < 0.18 ? 0 : UInt8(max(1, min(Int(yStep), Int((Float(yStep) * yRatio).rounded()))))
        if dot2 < 0 {
            yawNeg = yDelta > 0
            yawB &-= yDelta
        } else {
            yawNeg = false
            yawB &+= yDelta
        }
        if py < Int16(bitPattern: 0xC900) { pitchUp = true }
    }

    // MARK: - Particles

    private func spawnJitteredParticle(
        _ kind: ParticleKind, _ x: Int16, _ y: Int16, _ z: Int16,
        _ vx: Int16, _ vy: Int16, _ vz: Int16,
        _ velShift: Int, _ baseLife: Int16, _ lifeShift: Int
    ) {
        guard particles.count < 375 else { return }
        let jx = prng.nextWord() >> velShift
        let jy = prng.nextWord() >> velShift
        let jz = prng.nextWord() >> velShift
        var life = baseLife
        if lifeShift > 0 { life &+= Int16((prng.nextU16() & 0xFF) >> lifeShift) }
        let px = x &+ jx, py = y &+ jy, pz = z &+ jz
        particles.append(Particle(
            kind: kind, x: px, y: py, z: pz, prevX: px, prevY: py, prevZ: pz,
            vx: vx &+ jx, vy: vy &+ jy, vz: vz &+ jz, life: life
        ))
    }

    private func spawnBigExplosion(_ x: Int16, _ y: Int16, _ z: Int16) {
        flashLightX = x; flashLightY = y; flashLightZ = z; flashLightIntensity = 1.0
        for _ in 0..<2 { spawnJitteredParticle(.debris3D, x, y, z, 0, -10, 0, 10, 30, 3) }
        for _ in 0..<30 { spawnJitteredParticle(.smoke, x, y, z, 0, -8, 0, 13, 10, 2) }
        for _ in 0..<40 { spawnJitteredParticle(.explosionEmber, x, y, z, 0, -10, 0, 10, 15, 2) }
        for _ in 0..<20 { spawnJitteredParticle(.exhaust, x, y, z, 0, 0, 0, 8, 6, 6) }
        audio.playSfx(4)
    }

    private func spawnSmallHitExplosion(_ x: Int16, _ y: Int16, _ z: Int16) {
        spawnJitteredParticle(.smoke, x, y, z, 0, -8, 0, 13, 10, 2)
        for _ in 0..<4 { spawnJitteredParticle(.explosionEmber, x, y, z, 0, -10, 0, 10, 12, 4) }
        for _ in 0..<2 { spawnJitteredParticle(.exhaust, x, y, z, 0, 0, 0, 8, 6, 6) }
        audio.playSfx(2)
    }

    private func spawnVirusSpray(_ x: Int16, _ y: Int16, _ z: Int16, vy: Int16, count: Int) {
        let dist = manhattanDist(x, y, z, landerX, landerY, landerZ)
        for _ in 0..<count {
            if dist > 0x2300 {
                let ix = UInt16(bitPattern: x &+ (prng.nextWord() >> 4))
                let iz = UInt16(bitPattern: z &+ (prng.nextWord() >> 4))
                terrain.infectAt(ix, iz)
            } else {
                spawnJitteredParticle(.virusDrop, x, y, z, 0, vy, 0, 10, 128, 0)
            }
        }
    }

    private func onMutatedTreeDestroyed(_ x: Int16, _ y: Int16, _ z: Int16, awardPoints: Bool) {
        if awardPoints { addScore(40, popupPos: SIMD3<Int16>(x, y, z)) }
        let dist = manhattanDist(x, y, z, landerX, landerY, landerZ)
        if dist <= 0x3C00 { audio.playSfxDist(0x14, dist: dist) }
        spawnVirusSpray(x, y, z, vy: -0x2A, count: awardPoints ? 70 : 40)

        for i in 0..<enemies.count where enemies[i].canMutate {
            let e = enemies[i]
            if abs(Int32(e.x &- x)) < 0x0800 && abs(Int32(e.y &- y)) < 0x0800 && abs(Int32(e.z &- z)) < 0x0800 {
                enemies[i].canMutate = false
                enemies[i].kind = .superMutant
            }
        }
    }

    private func updateParticles() {
        var i = 0
        while i < particles.count {
            particles[i].life -= 1
            if particles[i].life < 0 {
                particles.swapAt(i, particles.count - 1)
                particles.removeLast()
                continue
            }
            particles[i].prevX = particles[i].x
            particles[i].prevY = particles[i].y
            particles[i].prevZ = particles[i].z
            particles[i].x &+= particles[i].vx
            particles[i].y &+= particles[i].vy
            particles[i].z &+= particles[i].vz
            particles[i].groundY = nil

            var alive = true
            let px = particles[i].x, py = particles[i].y, pz = particles[i].z

            switch particles[i].kind {
            case .exhaust:
                particles[i].vy &+= gravity
                let s = terrain.sampleExact(UInt16(bitPattern: px), UInt16(bitPattern: pz))
                let band = (UInt16(bitPattern: particles[i].life) >> 1) & 7
                particles[i].color = band <= 1 ? 3 : (band == 2 ? 7 : 15)
                if py > s.height {
                    if s.color == 8 {
                        for _ in 0..<3 { spawnJitteredParticle(.splash, px, 0x0558, pz, 0, -5, 0, 11, 40, 0) }
                        audio.playSfx(7)
                        alive = false
                    } else {
                        particles[i].y = s.height
                        particles[i].vy = -(particles[i].vy >> 1)
                        particles[i].vx >>= 1; particles[i].vz >>= 1
                    }
                } else {
                    particles[i].groundY = s.height
                }

            case .splash:
                particles[i].vy &+= gravity
                let s = terrain.sampleCached(UInt16(bitPattern: px), UInt16(bitPattern: pz))
                let cols: [UInt8] = [5, 15, 1, 6]
                particles[i].color = cols[Int((UInt16(bitPattern: particles[i].vy) >> 2) & 3)]
                if py > s.height { alive = false } else { particles[i].groundY = s.height }

            case .playerBullet:
                particles[i].vy &+= gravity
                particles[i].color = 15
                for ei in 0..<enemies.count where enemies[ei].active {
                    let e = enemies[ei]
                    if abs(Int32(e.x &- px)) < 0xA0 && abs(Int32(e.y &- py)) < 0xA0 && abs(Int32(e.z &- pz)) < 0xA0 {
                        enemies[ei].hitFlag = true
                        alive = false
                        break
                    }
                }
                if alive {
                    let s = terrain.sampleExact(UInt16(bitPattern: px), UInt16(bitPattern: pz))
                    let diff = s.height &- py
                    if diff < 0 {
                        if s.color == 8 {
                            for _ in 0..<16 { spawnJitteredParticle(.splash, px, 0x0558, pz, 0, -5, 0, 11, 40, 0) }
                            audio.playSfx(8)
                        } else {
                            spawnSmallHitExplosion(px, py, pz)
                        }
                        alive = false
                    } else if diff < 0x0170 {
                        let tidx = terrain.tileIndexAt(UInt16(bitPattern: px), UInt16(bitPattern: pz))
                        let obj = terrain.tileMap[tidx] & 0x1F
                        if obj != 0 {
                            if (obj & 0x10) != 0 {
                                spawnSmallHitExplosion(px, py, pz)
                            } else {
                                terrain.tileMap[tidx] |= 0x10
                                let typ = obj & 0x0F
                                if (terrain.tileMap[tidx] & 0x20) != 0 && typ < 4 {
                                    onMutatedTreeDestroyed(px, py, pz, awardPoints: true)
                                } else if typ == 0x0B {
                                    terrain.blackoutRadarSector(UInt16(bitPattern: px), UInt16(bitPattern: pz))
                                    spawnSmallHitExplosion(px, py, pz)
                                    audio.playSfx(3)
                                } else if typ == 0x0C {
                                    terrain.tileMap[tidx] &= 0xE0
                                    addScore(1000, popupPos: SIMD3<Int16>(px, py, pz))
                                    audio.playSfx(3)
                                    spawnVirusSpray(px, py, pz, vy: -0x2A, count: 70)
                                } else {
                                    spawnSmallHitExplosion(px, py, pz)
                                    audio.playSfx(3)
                                }
                            }
                            alive = false
                        }
                    }
                    if alive { particles[i].groundY = s.height }
                }

            case .enemyBullet:
                particles[i].vy &+= gravity
                particles[i].color = 15
                if !landerDead && abs(Int32(landerX &- px)) < 0x60 && abs(Int32(landerY &- py)) < 0x60 && abs(Int32(landerZ &- pz)) < 0x60 {
                    if fuel >= 0x0333 { fuel -= 0x0333 } else { fuel = 0; landerDead = true }
                    alive = false
                }
                if alive {
                    let s = terrain.sampleExact(UInt16(bitPattern: px), UInt16(bitPattern: pz))
                    let diff = s.height &- py
                    if diff < 0 {
                        if s.color == 8 {
                            for _ in 0..<16 { spawnJitteredParticle(.splash, px, 0x0558, pz, 0, -5, 0, 11, 40, 0) }
                            audio.playSfx(8)
                        } else {
                            spawnSmallHitExplosion(px, py, pz)
                        }
                        alive = false
                    } else if diff < 0x0170 {
                        let tidx = terrain.tileIndexAt(UInt16(bitPattern: px), UInt16(bitPattern: pz))
                        let obj = terrain.tileMap[tidx] & 0x1F
                        if obj != 0 {
                            if (obj & 0x10) == 0 {
                                terrain.tileMap[tidx] |= 0x10
                                let typ = obj & 0x0F
                                if (terrain.tileMap[tidx] & 0x20) != 0 && typ < 4 {
                                    onMutatedTreeDestroyed(px, py, pz, awardPoints: false)
                                } else if typ == 0x0B {
                                    terrain.blackoutRadarSector(UInt16(bitPattern: px), UInt16(bitPattern: pz))
                                    spawnSmallHitExplosion(px, py, pz)
                                } else {
                                    spawnSmallHitExplosion(px, py, pz)
                                }
                            } else {
                                spawnSmallHitExplosion(px, py, pz)
                            }
                            alive = false
                        }
                    }
                    if alive { particles[i].groundY = s.height }
                }

            case .explosionEmber:
                particles[i].vy &+= gravity
                let s = terrain.sampleCached(UInt16(bitPattern: px), UInt16(bitPattern: pz))
                let cols: [UInt8] = [12, 9, 1, 11, 4, 1, 12, 14]
                particles[i].color = cols[Int((UInt16(bitPattern: particles[i].vy) >> 2) & 7)]
                if py > s.height {
                    if s.color == 8 {
                        for _ in 0..<3 { spawnJitteredParticle(.splash, px, 0x0558, pz, 0, -5, 0, 11, 40, 0) }
                        alive = false
                    } else {
                        particles[i].y = s.height
                        particles[i].vy = -(particles[i].vy >> 1)
                        particles[i].vx >>= 1; particles[i].vz >>= 1
                    }
                } else {
                    particles[i].groundY = s.height
                }

            case .smoke:
                let cols: [UInt8] = [4, 14, 6, 14]
                particles[i].color = cols[Int((UInt16(bitPattern: particles[i].vx) >> 2) & 3)]

            case .airDust:
                let cols: [UInt8] = [4, 14, 6, 15, 7, 6, 14, 4, 4, 14, 14, 6, 14, 14, 4, 4]
                particles[i].color = cols[Int(UInt16(bitPattern: particles[i].life) & 15)]

            case .virusDrop:
                particles[i].vy &+= gravity
                particles[i].color = 3
                let s = terrain.sampleCached(UInt16(bitPattern: px), UInt16(bitPattern: pz))
                if py > s.height {
                    if s.color == 8 {
                        for _ in 0..<3 { spawnJitteredParticle(.splash, px, 0x0558, pz, 0, -5, 0, 11, 40, 0) }
                    } else {
                        terrain.infectAt(UInt16(bitPattern: px), UInt16(bitPattern: pz))
                    }
                    alive = false
                } else {
                    particles[i].groundY = s.height
                }

            case .virusBomb:
                let s = terrain.sampleCached(UInt16(bitPattern: px), UInt16(bitPattern: pz))
                let dist = manhattanDist(px, py, pz, landerX, landerY, landerZ)
                if (s.height &- py) <= 0x0080 || dist <= 0x0400 {
                    if dist <= 0x0400 {
                        if fuel >= 0x0333 { fuel -= 0x0333 } else { fuel = 0; landerDead = true }
                    }
                    if dist <= 0x2300 { audio.playSfxDist(0x13, dist: dist) }
                    spawnVirusSpray(px, py, pz, vy: -0x2A, count: particles.count > 187 ? 30 : 50)
                    alive = false
                }

            case .debris3D:
                particles[i].vy &+= gravity
                let s = terrain.sampleCached(UInt16(bitPattern: px), UInt16(bitPattern: pz))
                if py > s.height &- 0x10 {
                    if s.color == 8 {
                        for _ in 0..<12 { spawnJitteredParticle(.splash, px, 0x0558, pz, 0, -5, 0, 11, 40, 0) }
                        alive = false
                    } else {
                        particles[i].y = s.height &- 0x10
                        particles[i].vy = -(particles[i].vy >> 1)
                        particles[i].vx >>= 1; particles[i].vz >>= 1
                    }
                }

            case .fishR, .fishL:
                particles[i].vy &+= gravity
                let s = terrain.sampleCached(UInt16(bitPattern: px), UInt16(bitPattern: pz))
                if py >= VirusTerrain.seaLevel || py > s.height {
                    if s.color == 8 {
                        for _ in 0..<6 { spawnJitteredParticle(.splash, px, 0x0558, pz, 0, -5, 0, 11, 28, 0) }
                    }
                    alive = false
                }

            case .scorePopup:
                break
            }

            if !alive {
                particles.swapAt(i, particles.count - 1)
                particles.removeLast()
            } else {
                i += 1
            }
        }
    }

    // MARK: - Enemies

    private func updateEnemies() {
        var i = 0
        while i < enemies.count {
            enemies[i].prevX = enemies[i].x
            enemies[i].prevY = enemies[i].y
            enemies[i].prevZ = enemies[i].z
            enemies[i].modelId = nil
            enemies[i].radarColor = nil

            let gs = terrain.sampleCached(UInt16(bitPattern: enemies[i].x), UInt16(bitPattern: enemies[i].z))

            if !enemies[i].active {
                enemies[i].hitFlag = false
                enemies[i].instantKill = false
                enemies[i].timer -= 1
                if enemies[i].timer < 0 {
                    enemies[i].active = true
                    switch enemies[i].kind {
                    case .seeder: enemies[i].seederState = .cruising; enemies[i].timer = 0
                    case .pest: enemies[i].timer = 0x01FF
                    case .mutant: enemies[i].mutantState = .patrol; enemies[i].timer = 0x40; enemies[i].canMutate = true
                    case .fighter: enemies[i].hp = 2; enemies[i].damaged = false
                    case .bomber: enemies[i].steerYaw = UInt8(truncatingIfNeeded: prng.nextU16())
                    case .attractor: enemies[i].hp = 5
                    case .mothership: enemies[i].hp = 30; enemies[i].y = Int16(bitPattern: 0xF101)
                    default: break
                    }
                }
                i += 1
                continue
            }

            if enemies[i].y >= gs.height && enemies[i].kind != .mothership && !(enemies[i].kind == .seeder && enemies[i].seederState == .seeding) {
                enemies[i].hitFlag = true
                enemies[i].instantKill = true
            }

            var alive = true
            switch enemies[i].kind {
            case .seeder:
                if enemies[i].hitFlag {
                    let pts: Int32 = enemies[i].seederState == .seeding ? 50 : 100
                    audio.playSfx(0x12)
                    destroyEnemy(enemies[i], pts)
                    alive = false
                } else {
                    enemies[i].radarColor = 5
                    switch enemies[i].seederState {
                    case .cruising, .waiting:
                        enemies[i].x &+= enemies[i].vx
                        enemies[i].y &+= enemies[i].vy
                        enemies[i].z &+= enemies[i].vz
                        if enemies[i].timer > 0 { enemies[i].timer -= 1 }
                        else if gs.height <= 0x0320 { enemies[i].seederState = .landing }
                        let err = (enemies[i].y &- gs.height) &+ 0x0280
                        enemies[i].vy &-= err >> 5
                        enemies[i].vy &-= enemies[i].vy >> 4
                        enemies[i].vy = max(-0x60, min(0x60, enemies[i].vy))
                        enemies[i].modelId = .seederFly
                        enemies[i].modelMat = matSpinY
                        if gs.height != VirusTerrain.seaLevel {
                            spawnVirusSpray(enemies[i].x, enemies[i].y, enemies[i].z, vy: 0, count: 1)
                        }
                    case .landing:
                        enemies[i].x &+= enemies[i].vx
                        enemies[i].y &+= enemies[i].vy
                        enemies[i].z &+= enemies[i].vz
                        enemies[i].vx &-= enemies[i].vx >> 4
                        enemies[i].vz &-= enemies[i].vz >> 4
                        let dg = gs.height &- enemies[i].y
                        if dg <= 0x0086 {
                            enemies[i].seederState = .seeding
                            enemies[i].y = terrain.sampleExact(UInt16(bitPattern: enemies[i].x), UInt16(bitPattern: enemies[i].z)).height &- 0x0086
                            enemies[i].vy = 0
                            enemies[i].timer = 0x0200
                        } else {
                            enemies[i].vy = dg >> 5
                        }
                        enemies[i].modelId = .seederLand
                        enemies[i].modelMat = matSpinY
                    case .seeding:
                        enemies[i].timer -= 1
                        if enemies[i].timer < 0 {
                            enemies[i].timer = 0x64
                            enemies[i].vy = -0x10
                            enemies[i].seederState = .takeoff
                        }
                        spawnVirusSpray(enemies[i].x, enemies[i].y &- 0x5C, enemies[i].z, vy: -0x40, count: 1)
                        enemies[i].modelId = .seederLand
                        enemies[i].modelMat = matIdentity
                    case .takeoff:
                        enemies[i].y &+= enemies[i].vy
                        if (gs.height &- enemies[i].y) >= 0x01C0 {
                            enemies[i].vx = Int16(Int8(truncatingIfNeeded: prng.nextWord())) >> 1
                            enemies[i].vz = Int16(Int8(truncatingIfNeeded: prng.nextWord())) >> 1
                            enemies[i].seederState = .cruising
                        }
                        enemies[i].modelId = .seederLand
                        enemies[i].modelMat = matSpinY
                    }
                    if ((Int(frame) + i) & 3) == 0 {
                        let d = manhattanDist(enemies[i].x, enemies[i].y, enemies[i].z, landerX, landerY, landerZ)
                        if d <= 0x2300 { audio.playSfxDist(0x10, dist: d) }
                    }
                }

            case .pest:
                if enemies[i].hitFlag {
                    audio.playSfx(0x0F); destroyEnemy(enemies[i], 400); alive = false
                } else {
                    enemies[i].timer -= 1
                    if enemies[i].timer < 0 {
                        enemies[i].vx = 0 &- enemies[i].vx
                        enemies[i].vy = 0 &- enemies[i].vy
                        enemies[i].vz = 0 &- enemies[i].vz
                        enemies[i].timer = 0x01FF
                    }
                    updateHomingDrone(&enemies[i], maxSpd: 0x80, sfxId: 0x0B)
                    enemies[i].modelId = .pest
                    enemies[i].modelMat = matTumble
                    enemies[i].radarColor = 13
                }

            case .miniDrone:
                if enemies[i].hitFlag {
                    audio.playSfx(0x35); destroyEnemy(enemies[i], 150); alive = false
                } else {
                    enemies[i].timer -= 1
                    if enemies[i].timer < 0 {
                        enemies[i].vx = 0 &- enemies[i].vx
                        enemies[i].vy = 0 &- enemies[i].vy
                        enemies[i].vz = 0 &- enemies[i].vz
                        enemies[i].timer = 0xA9
                    }
                    updateHomingDrone(&enemies[i], maxSpd: 0x70, sfxId: 0x33)
                    enemies[i].modelId = .miniDrone
                    enemies[i].modelMat = matTumble
                    enemies[i].radarColor = 3
                }

            case .mutant:
                if enemies[i].hitFlag {
                    destroyEnemy(enemies[i], 300); alive = false
                } else {
                    enemies[i].radarColor = 11
                    let dp = manhattanDist(enemies[i].x, enemies[i].y, enemies[i].z, landerX, landerY, landerZ)
                    switch enemies[i].mutantState {
                    case .patrol, .waiting:
                        if dp <= 0x2800 {
                            enemies[i].mutantState = .chasePlayer
                        } else {
                            enemies[i].timer -= 1
                            if enemies[i].timer <= 0 {
                                enemies[i].timer = 0x40
                                if terrain.currentMutatedTarget != nil {
                                    enemies[i].mutantState = .seekTree
                                }
                            }
                            enemies[i].x &+= enemies[i].vx; enemies[i].z &+= enemies[i].vz
                            let fl = gs.height &- 0x0400
                            if enemies[i].y > fl { enemies[i].y = fl }
                        }
                        enemies[i].modelId = .mutant
                        enemies[i].modelMat = matIdentity
                    case .seekTree:
                        enemies[i].timer -= 1
                        if enemies[i].timer <= 0 { enemies[i].timer = 5; enemies[i].mutantState = .patrol }
                        if let tgt = terrain.currentMutatedTarget {
                            let mat = updateSteeredCraft(&enemies[i], tgt.x, tgt.y, tgt.z, gs.height, 0x0300, false)
                            let dt = manhattanDist(enemies[i].x, enemies[i].y, enemies[i].z, tgt.x, tgt.y, tgt.z)
                            if dt <= 0x0A00 && ((Int(frame) + i) & 3) == 0 { enemyFireBullet(enemies[i], mat) }
                            enemies[i].modelId = .mutant
                            enemies[i].modelMat = mat
                        } else {
                            enemies[i].mutantState = .patrol
                            enemies[i].modelId = .mutant
                            enemies[i].modelMat = matIdentity
                        }
                    case .chasePlayer:
                        if dp > 0x2300 {
                            enemies[i].timer = 5; enemies[i].mutantState = .patrol
                        } else {
                            let mat = updateSteeredCraft(&enemies[i], landerX, landerY, landerZ, gs.height, 0x0280, false)
                            if dp <= 0x0900 && ((Int(frame) + i) & 3) == 0 { enemyFireBullet(enemies[i], mat) }
                            enemies[i].modelId = .mutant
                            enemies[i].modelMat = mat
                        }
                    }
                }

            case .superMutant:
                if enemies[i].hitFlag {
                    destroyEnemy(enemies[i], 500); alive = false
                } else {
                    let mat = updateSteeredCraft(&enemies[i], landerX, landerY, landerZ, gs.height, 0x0280, true)
                    let d = manhattanDist(enemies[i].x, enemies[i].y, enemies[i].z, landerX, landerY, landerZ)
                    nudgeTowardPlayer(&enemies[i], shift: d <= 0x1900 ? 9 : 13)
                    if d <= 0x0900 && ((Int(frame) + i) & 1) == 0 { enemyFireBullet(enemies[i], mat) }
                    enemies[i].modelId = .superMutant
                    enemies[i].modelMat = mat
                    enemies[i].radarColor = (frame & 1) != 0 ? 3 : 11
                }

            case .fighter:
                if enemies[i].hitFlag {
                    if enemies[i].instantKill || enemies[i].damaged {
                        destroyEnemy(enemies[i], enemies[i].damaged ? 700 : 900); alive = false
                    } else {
                        enemies[i].damaged = true; enemies[i].hitFlag = false; enemies[i].timer = 5
                        addScore(200, popupPos: SIMD3<Int16>(enemies[i].x, enemies[i].y, enemies[i].z))
                        audio.playSfx(3)
                    }
                }
                if alive {
                    let mat = updateSteeredCraft(&enemies[i], landerX, landerY, landerZ, gs.height, enemies[i].damaged ? 0x0300 : 0x0380, true)
                    let d = manhattanDist(enemies[i].x, enemies[i].y, enemies[i].z, landerX, landerY, landerZ)
                    nudgeTowardPlayer(&enemies[i], shift: d <= 0x1900 ? (enemies[i].damaged ? 10 : 9) : 13)
                    if d <= 0x0900 && (!enemies[i].damaged || ((Int(frame) + i) & 1) == 0) { enemyFireBullet(enemies[i], mat) }
                    enemies[i].modelId = enemies[i].damaged ? .fighterDmg : .fighter
                    enemies[i].modelMat = mat
                    enemies[i].radarColor = (frame & 1) != 0 ? 7 : 0
                }

            case .bomber:
                if enemies[i].hitFlag {
                    audio.playSfx(0x18); destroyEnemy(enemies[i], 800); alive = false
                } else {
                    let mat = Mat3Fixed.fromPitchYaw(0, UInt16(enemies[i].steerYaw) << 8, assets: assets)
                    let c0 = mat.col0High()
                    enemies[i].vx = c0.x; enemies[i].vz = c0.z
                    enemies[i].x &+= enemies[i].vx; enemies[i].y &+= enemies[i].vy; enemies[i].z &+= enemies[i].vz
                    let err = (enemies[i].y &- gs.height) &+ 0x0700
                    enemies[i].vy &-= err >> 5
                    enemies[i].vy &-= enemies[i].vy >> 4
                    enemies[i].vy = max(-0x60, min(0x60, enemies[i].vy))
                    let d = manhattanDist(enemies[i].x, enemies[i].y, enemies[i].z, landerX, landerY, landerZ)
                    if d <= 0x2D00 {
                        audio.playSfxDist(0x16, dist: d)
                        if ((Int(frame) + i) & 7) == 0 {
                            if d <= 0x0A00 || (((Int(frame) + i) & 15) == 0 && gs.height != VirusTerrain.seaLevel) {
                                spawnJitteredParticle(.virusBomb, enemies[i].x, enemies[i].y, enemies[i].z, 0, 0x30, 0, 13, 250, 0)
                            }
                        }
                    } else if ((Int(frame) + i) & 15) == 0 && gs.height != VirusTerrain.seaLevel {
                        terrain.infectAt(UInt16(bitPattern: enemies[i].x &+ (prng.nextWord() >> 4)),
                                         UInt16(bitPattern: enemies[i].z &+ (prng.nextWord() >> 4)))
                    }
                    enemies[i].modelId = .bomber
                    enemies[i].modelMat = mat
                    enemies[i].radarColor = (frame & 1) != 0 ? 5 : 0
                }

            case .attractor:
                if enemies[i].hitFlag {
                    enemies[i].hp -= 1
                    if enemies[i].instantKill || enemies[i].hp <= 0 {
                        audio.playSfx(0x26); destroyEnemy(enemies[i], 1000); alive = false
                    } else {
                        enemies[i].hitFlag = false; audio.playSfx(3)
                    }
                }
                if alive {
                    enemies[i].x &+= enemies[i].vx; enemies[i].y &+= enemies[i].vy; enemies[i].z &+= enemies[i].vz
                    let err = (enemies[i].y &- gs.height) &+ 0x0280
                    enemies[i].vy &-= err >> 5; enemies[i].vy &-= enemies[i].vy >> 4
                    enemies[i].vy = max(-0x60, min(0x60, enemies[i].vy))
                    let d = manhattanDist(enemies[i].x, enemies[i].y, enemies[i].z, landerX, landerY, landerZ)
                    if d <= 0x0B00 {
                        landerVx &+= (enemies[i].x &- landerX) >> 6
                        landerVy &+= (enemies[i].y &- landerY) >> 6
                        landerVz &+= (enemies[i].z &- landerZ) >> 6
                        if d <= 0x0700 && !landerDead {
                            audio.playSfx(0x27)
                            beams.append(LightningBeam(x0: enemies[i].x, y0: enemies[i].y, z0: enemies[i].z,
                                                       x1: landerX, y1: landerY, z1: landerZ))
                            if fuel >= 25 { fuel -= 25 } else { fuel = 0; landerDead = true }
                        }
                    }
                    if d <= 0x2800 { audio.playSfxDist(0x25, dist: d) }
                    enemies[i].modelId = .attractor
                    enemies[i].modelMat = matSpinY
                    enemies[i].radarColor = (frame & 1) != 0 ? 3 : 0
                }

            case .mothership:
                if enemies[i].hitFlag {
                    enemies[i].hp -= 1
                    if enemies[i].instantKill || enemies[i].hp <= 0 {
                        audio.playSfx(0x32); destroyEnemy(enemies[i], 2000); alive = false
                    } else {
                        enemies[i].hitFlag = false; audio.playSfx(3)
                    }
                }
                if alive {
                    enemies[i].x &+= enemies[i].vx; enemies[i].z &+= enemies[i].vz
                    let d = manhattanDist(enemies[i].x, enemies[i].y, enemies[i].z, landerX, landerY, landerZ)
                    if d <= 0x0B00 && ((Int(frame) + i) & 31) == 0 && enemies[i].hp >= 10 && enemies.count < 128 {
                        enemies[i].hp -= 1
                        var md = Enemy(id: allocEnemyId(), kind: .miniDrone, x: enemies[i].x, y: enemies[i].y, z: enemies[i].z,
                                       prevX: enemies[i].x, prevY: enemies[i].y, prevZ: enemies[i].z,
                                       vx: 0, vy: 0x80, vz: 0, timer: 0x01FF)
                        md.active = true
                        enemies.append(md)
                    }
                    if d <= 0x2800 { audio.playSfxDist(0x31, dist: d) }
                    enemies[i].modelId = .mothership
                    enemies[i].modelMat = matIdentity
                    enemies[i].radarColor = (frame & 1) != 0 ? 6 : 0
                }

            case .missile:
                enemies[i].timer -= 1
                if enemies[i].hitFlag || enemies[i].timer <= 0 {
                    spawnBigExplosion(enemies[i].x, enemies[i].y, enemies[i].z); alive = false
                } else {
                    enemies[i].x &+= enemies[i].vx; enemies[i].y &+= enemies[i].vy; enemies[i].z &+= enemies[i].vz
                    var tidx = enemyIndex(forId: enemies[i].targetId)
                    if tidx == nil {
                        // Original target died: re-acquire nearest active enemy (never target player lander!)
                        if let best = findNearestEnemy() {
                            enemies[i].targetId = enemies[best].id
                            tidx = best
                        } else {
                            enemies[i].targetId = 0
                        }
                    }
                    if let idx = tidx {
                        let tx = enemies[idx].x, ty = enemies[idx].y, tz = enemies[idx].z
                        var sp = enemies[i].steerPitch
                        var sy = enemies[i].steerYaw
                        var spu = enemies[i].steerPitchUp
                        var syn = enemies[i].steerYawNeg
                        steer3D(enemies[i].x, enemies[i].y, enemies[i].z, tx, ty, tz, gs.height,
                                &sp, &sy, &spu, &syn, 4, 14)
                        enemies[i].steerPitch = sp
                        enemies[i].steerYaw = sy
                        enemies[i].steerPitchUp = spu
                        enemies[i].steerYawNeg = syn
                    }
                    let mat = Mat3Fixed.fromPitchYaw(UInt16(enemies[i].steerPitch) << 8, UInt16(enemies[i].steerYaw) << 8, assets: assets)
                    let c0 = mat.col0High()
                    enemies[i].vx = max(-0xA0, min(0xA0, (enemies[i].vx &+ (c0.x >> 2)) &- (enemies[i].vx >> 4)))
                    enemies[i].vy = max(-0xA0, min(0xA0, (enemies[i].vy &+ (c0.y >> 2)) &- (enemies[i].vy >> 4)))
                    enemies[i].vz = max(-0xA0, min(0xA0, (enemies[i].vz &+ (c0.z >> 2)) &- (enemies[i].vz >> 4)))
                    if let idx = tidx {
                        let tx = enemies[idx].x, ty = enemies[idx].y, tz = enemies[idx].z
                        if manhattanDist(enemies[i].x, enemies[i].y, enemies[i].z, tx, ty, tz) <= 0x0240 {
                            enemies[idx].hitFlag = true; enemies[idx].instantKill = true
                            spawnBigExplosion(enemies[i].x, enemies[i].y, enemies[i].z); alive = false
                        }
                    }
                    if alive {
                        let d = manhattanDist(enemies[i].x, enemies[i].y, enemies[i].z, landerX, landerY, landerZ)
                        if d <= 0x3200 { audio.playSfxDist(0x1E, dist: d) }
                        if d <= 0x2300 { spawnJitteredParticle(.smoke, enemies[i].x, enemies[i].y, enemies[i].z, 0, -8, 0, 13, 10, 2) }
                        enemies[i].modelId = .missile
                        enemies[i].modelMat = mat
                        enemies[i].radarColor = 15
                    }
                }
            }

            if !alive {
                enemies.swapAt(i, enemies.count - 1)
                enemies.removeLast()
                continue
            }

            if let rc = enemies[i].radarColor {
                blips.append(RadarBlip(wx: UInt16(bitPattern: enemies[i].x), wz: UInt16(bitPattern: enemies[i].z), color: rc))
            }

            // Player-enemy body collision
            if !landerDead && enemies[i].kind != .missile {
                if abs(Int32(landerX &- enemies[i].x)) < 0xC0 &&
                   abs(Int32(landerY &- enemies[i].y)) < 0xC0 &&
                   abs(Int32(landerZ &- enemies[i].z)) < 0xC0 {
                    enemies[i].hitFlag = true
                    enemies[i].instantKill = true
                    landerDead = true
                }
            }
            i += 1
        }
    }

    private func destroyEnemy(_ e: Enemy, _ pts: Int32) {
        addScore(pts, popupPos: SIMD3<Int16>(e.x, e.y, e.z))
        spawnBigExplosion(e.x, e.y, e.z)
    }

    private func updateHomingDrone(_ e: inout Enemy, maxSpd: Int16, sfxId: Int) {
        e.x &+= e.vx; e.y &+= e.vy; e.z &+= e.vz
        let gs = terrain.sampleCached(UInt16(bitPattern: e.x), UInt16(bitPattern: e.z))
        let cl = (gs.height &- e.y) &- 0x0100
        if cl < 0 { e.vy &+= cl }
        e.vx &+= (landerX &- e.x) >> 7
        e.vy &+= (landerY &- e.y) >> 7
        e.vz &+= (landerZ &- e.z) >> 7
        e.vx &-= e.vx >> 6; e.vy &-= e.vy >> 6; e.vz &-= e.vz >> 6
        e.vx = max(-maxSpd, min(maxSpd, e.vx))
        e.vy = max(-maxSpd, min(maxSpd, e.vy))
        e.vz = max(-maxSpd, min(maxSpd, e.vz))
        if (frame & 1) == 0 {
            let d = manhattanDist(e.x, e.y, e.z, landerX, landerY, landerZ)
            if d <= 0x3C00 {
                audio.playSfxDist(sfxId, dist: d)
                if d <= 0x2300 { spawnJitteredParticle(.smoke, e.x, e.y, e.z, 0, -8, 0, 13, 10, 2) }
            }
        }
    }

    private func updateSteeredCraft(
        _ e: inout Enemy, _ tx: Int16, _ ty: Int16, _ tz: Int16,
        _ groundY: Int16, _ minAlt: Int16, _ doubleLift: Bool
    ) -> Mat3Fixed {
        e.x &+= e.vx; e.y &+= e.vy; e.z &+= e.vz
        e.vy &+= gravity
        e.vx &-= e.vx >> 5; e.vy &-= e.vy >> 5; e.vz &-= e.vz >> 5
        steer3D(e.x, e.y, e.z, tx, ty, tz, groundY,
                &e.steerPitch, &e.steerYaw, &e.steerPitchUp, &e.steerYawNeg, 2, 7)
        let mat = Mat3Fixed.fromPitchYaw(UInt16(e.steerPitch) << 8, UInt16(e.steerYaw) << 8, assets: assets)
        if !e.steerPitchUp { applyEnemyThrust(&e, mat) }
        if (groundY &- e.y) <= minAlt {
            applyEnemyThrust(&e, mat)
            if doubleLift { applyEnemyThrust(&e, mat) }
        }
        return mat
    }

    private func applyEnemyThrust(_ e: inout Enemy, _ mat: Mat3Fixed) {
        let c1 = mat.col1High(), c0 = mat.col0High()
        e.vx &-= (c1.x >> 4) &+ (c1.x >> 5) &+ (c0.x >> 5)
        e.vy &-= (c1.y >> 4) &+ (c1.y >> 5) &+ (c0.y >> 5)
        e.vz &-= (c1.z >> 4) &+ (c1.z >> 5) &+ (c0.z >> 5)
        let d = manhattanDist(e.x, e.y, e.z, landerX, landerY, landerZ)
        if d <= 0x2300 {
            spawnJitteredParticle(.exhaust, e.x, e.y, e.z, c1.x, c1.y, c1.z, 11, 6, 6)
            audio.playSfx(0x0D)
        }
    }

    private func nudgeTowardPlayer(_ e: inout Enemy, shift: Int) {
        e.vx &+= (landerX &- e.x) >> shift
        e.vy &+= (landerY &- e.y) >> shift
        e.vz &+= (landerZ &- e.z) >> shift
    }

    private func enemyFireBullet(_ e: Enemy, _ mat: Mat3Fixed) {
        if landerDead { return }
        let bx = mat.m.0 >> 7, by = mat.m.3 >> 7, bz = mat.m.6 >> 7
        spawnJitteredParticle(.enemyBullet, e.x &+ bx, e.y &+ by, e.z &+ bz, e.vx &+ bx, e.vy &+ by, e.vz &+ bz, 14, 22, 0)
        let d = manhattanDist(e.x, e.y, e.z, landerX, landerY, landerZ)
        if d <= 0x3700 { audio.playSfxDist(9, dist: d) }
    }
}

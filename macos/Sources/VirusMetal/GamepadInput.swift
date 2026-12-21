import CoreHaptics
import Foundation
import GameController

/// Native Apple GameController + CoreHaptics support for PS5 DualSense (USB-C / Bluetooth),
/// Xbox, Nintendo Switch Pro, and MFi controllers.
final class GamepadManager {
    private(set) var connectedName: String? = nil
    private var controller: GCController?
    private var hapticEngine: CHHapticEngine?

    // Edge-triggered button tracking
    private var prevPause = false
    private var prevToggleHD = false
    private var prevDemo = false
    private var prevAudio = false
    private var prevCheat = false
    private var lastHapticTime: CFAbsoluteTime = 0

    // Smooth low-pass stick state so steering feels weighty & silky, never twitchy
    private var smoothStickX: Float = 0
    private var smoothStickY: Float = 0

    // Whether gamepad was the most recently used input device (suppresses mouse cursor grab)
    private(set) var activeForFlight = false

    var onConnectionChanged: ((String?) -> Void)?
    var onTogglePause: (() -> Void)?
    var onToggleHD: (() -> Void)?
    var onToggleDemo: (() -> Void)?
    var onToggleMute: (() -> Void)?
    var onToggleCheat: (() -> Void)?

    struct Sample {
        var active: Bool = false
        var hasStick: Bool = false
        var stickX: Float = 0       // -1..+1 (+right)
        var stickY: Float = 0       // -1..+1 (+up)
        var thrust: Bool = false
        var fire: Bool = false
        var missile: Bool = false
        var confirm: Bool = false
    }

    func start() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(controllerDidConnect(_:)),
            name: .GCControllerDidConnect, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(controllerDidDisconnect(_:)),
            name: .GCControllerDidDisconnect, object: nil
        )
        GCController.startWirelessControllerDiscovery {}

        if let existing = GCController.controllers().first(where: { $0.extendedGamepad != nil }) {
            attach(existing)
        }
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        hapticEngine?.stop(completionHandler: nil)
        hapticEngine = nil
        controller = nil
    }

    func markMouseUsed() {
        activeForFlight = false
    }

    @objc private func controllerDidConnect(_ note: Notification) {
        guard let c = note.object as? GCController, c.extendedGamepad != nil else { return }
        attach(c)
    }

    @objc private func controllerDidDisconnect(_ note: Notification) {
        guard let c = note.object as? GCController, c === controller else { return }
        hapticEngine?.stop(completionHandler: nil)
        hapticEngine = nil
        controller = nil
        connectedName = nil
        activeForFlight = false
        if let other = GCController.controllers().first(where: { $0.extendedGamepad != nil }) {
            attach(other)
        } else {
            onConnectionChanged?(nil)
        }
    }

    private func attach(_ c: GCController) {
        controller = c
        connectedName = c.vendorName ?? "Gamepad"
        activeForFlight = true

        // Keep DualSense L2/R2 adaptive triggers completely light with zero artificial stiffness
        if let ds = c.physicalInputProfile as? GCDualSenseGamepad {
            ds.rightTrigger.setModeOff()
            ds.leftTrigger.setModeOff()
        }

        // Start CoreHaptics engine on controller if supported (PS5 DualSense native haptics!)
        if let haptics = c.haptics, let engine = haptics.createEngine(withLocality: .default) {
            do {
                try engine.start()
                hapticEngine = engine
            } catch {
                hapticEngine = nil
            }
        }

        setLightbar(r: 0.15, g: 0.92, b: 0.38)
        playRumble(intensity: 0.45, sharpness: 0.5, duration: 0.10)
        onConnectionChanged?(connectedName)
    }

    func setLightbar(r: Float, g: Float, b: Float) {
        controller?.light?.color = GCColor(red: r, green: g, blue: b)
    }

    func playRumble(intensity: Float, sharpness: Float, duration: Double) {
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastHapticTime < 0.045 { return }
        guard let engine = hapticEngine else { return }
        lastHapticTime = now
        let ev = CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: max(0.05, min(1.0, intensity))),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: max(0.05, min(1.0, sharpness))),
            ],
            relativeTime: 0,
            duration: duration
        )
        do {
            let pat = try CHHapticPattern(events: [ev], parameters: [])
            let player = try engine.makePlayer(with: pat)
            try player.start(atTime: 0)
        } catch {
            try? engine.start()
        }
    }

    /// Update DualSense lightbar & rumble feedback from live game state.
    func updateFeedback(game: VirusGameEngine) {
        guard controller != nil else { return }
        if game.flashLightIntensity > 0.65 {
            setLightbar(r: 1.0, g: 0.55, b: 0.12)
            playRumble(intensity: min(1.0, game.flashLightIntensity), sharpness: 0.35, duration: 0.16)
        } else if game.mode == .dying {
            setLightbar(r: 1.0, g: 0.15, b: 0.10)
        } else if game.mode == .playing {
            if game.demoMode {
                setLightbar(r: 0.18, g: 0.72, b: 1.0)
            } else if game.fuel <= 0x02AA && game.landerAirborne {
                let blink = (game.frame & 4) == 0
                setLightbar(r: 1.0, g: blink ? 0.12 : 0.45, b: 0.08)
            } else if game.landerThrusting {
                setLightbar(r: 0.35, g: 1.0, b: 0.45)
                playRumble(intensity: 0.20, sharpness: 0.18, duration: 0.06)
            } else {
                setLightbar(r: 0.12, g: 0.85, b: 0.34)
            }
        } else {
            setLightbar(r: 0.20, g: 0.60, b: 1.0)
        }
    }

    /// Poll current PS5 DualSense / extended gamepad state for one 25 Hz simulation tick.
    func poll() -> Sample {
        guard let gp = controller?.extendedGamepad else { return Sample() }

        // Edge-triggered utility buttons
        let pauseNow = gp.buttonMenu.isPressed
        if pauseNow && !prevPause { onTogglePause?() }
        prevPause = pauseNow

        var touchNow = gp.buttonOptions?.isPressed ?? false
        if let ds = controller?.physicalInputProfile as? GCDualSenseGamepad {
            touchNow = touchNow || ds.touchpadButton.isPressed
        }
        let hdNow = touchNow || gp.dpad.up.isPressed
        if hdNow && !prevToggleHD { onToggleHD?() }
        prevToggleHD = hdNow

        let demoNow = gp.dpad.down.isPressed
        if demoNow && !prevDemo { onToggleDemo?() }
        prevDemo = demoNow

        let muteNow = gp.dpad.left.isPressed
        if muteNow && !prevAudio { onToggleMute?() }
        prevAudio = muteNow

        let cheatNow = gp.dpad.right.isPressed
        if cheatNow && !prevCheat { onToggleCheat?() }
        prevCheat = cheatNow

        // Use whichever thumbstick has larger deflection (works naturally for left- or right-stick pilots)
        let lx = gp.leftThumbstick.xAxis.value
        let ly = gp.leftThumbstick.yAxis.value
        let rx = gp.rightThumbstick.xAxis.value
        let ry = gp.rightThumbstick.yAxis.value
        let lMag = hypot(lx, ly)
        let rMag = hypot(rx, ry)
        let rawX = lMag >= rMag ? lx : rx
        let rawY = lMag >= rMag ? ly : ry
        let rawMag = max(lMag, rMag)

        // Smooth circular deadzone + precision curve + low-pass damping for calm, controllable flight
        let deadzone: Float = 0.14
        var targetX: Float = 0
        var targetY: Float = 0
        var hasStick = false
        if rawMag > deadzone {
            let normMag = min(1.0, (rawMag - deadzone) / (1.0 - deadzone))
            let curved = pow(normMag, 1.75)
            targetX = (rawX / rawMag) * curved
            targetY = (rawY / rawMag) * curved
            hasStick = true
        }

        // Smooth damping toward target stick position (quicker return to level hover)
        let alpha: Float = hasStick ? 0.36 : 0.45
        smoothStickX += (targetX - smoothStickX) * alpha
        smoothStickY += (targetY - smoothStickY) * alpha
        if hypot(smoothStickX, smoothStickY) < 0.004 {
            smoothStickX = 0
            smoothStickY = 0
        }

        // PS5 DualSense button mapping:
        //   R1 / L1 / Cross (buttonA): Fly / Thruster
        //   R2 / Square (buttonX): Fire (Autocannon)
        //   L2 / Circle (buttonB) / Triangle (buttonY): Homing Missile
        let thrust = gp.rightShoulder.isPressed || gp.leftShoulder.isPressed || gp.buttonA.isPressed
        let fire = gp.rightTrigger.value > 0.15 || gp.buttonX.isPressed
        let missile = gp.leftTrigger.value > 0.15 || gp.buttonB.isPressed || gp.buttonY.isPressed
        let confirm = thrust || fire || missile || pauseNow || touchNow ||
                      gp.dpad.up.isPressed || gp.dpad.down.isPressed ||
                      gp.dpad.left.isPressed || gp.dpad.right.isPressed

        if hasStick || thrust || fire || missile || pauseNow || hdNow || demoNow {
            activeForFlight = true
        }

        return Sample(
            active: activeForFlight,
            hasStick: hasStick,
            stickX: smoothStickX,
            stickY: smoothStickY,
            thrust: thrust,
            fire: fire,
            missile: missile,
            confirm: confirm
        )
    }
}

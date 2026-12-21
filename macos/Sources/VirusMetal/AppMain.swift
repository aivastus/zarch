import AppKit
import CoreGraphics
import Foundation
import Metal
import MetalKit
import QuartzCore

final class VirusMetalView: MTKView, MTKViewDelegate {
    let game: VirusGameEngine
    let renderer: MetalRenderer
    let gamepad = GamepadManager()

    private var lastTime: CFTimeInterval = CACurrentMediaTime()
    private var simAccum: Double = 0
    private let simDt: Double = 1.0 / 25.0 // Authentic 25 Hz Virus simulation tick

    // Input state
    private var mouseAccX: Float = 0
    private var mouseAccY: Float = 0
    private var lmb = false
    private var rmb = false
    private var heldKeys: Set<UInt16> = []
    private var demoEdge = false
    private var kbdEdge = false
    private var mouseGrabbed = false
    private var userUngrabbed = false

    init(frame: NSRect, device: MTLDevice, game: VirusGameEngine, renderer: MetalRenderer) {
        self.game = game
        self.renderer = renderer
        super.init(frame: frame, device: device)

        self.colorPixelFormat = .bgra8Unorm
        self.depthStencilPixelFormat = .depth32Float
        self.sampleCount = renderer.sampleCount
        self.clearColor = MTLClearColor(red: 0.012, green: 0.016, blue: 0.042, alpha: 1.0)
        self.clearDepth = 1.0
        self.preferredFramesPerSecond = 120
        self.enableSetNeedsDisplay = false
        self.isPaused = false
        self.delegate = self

        let tracking = NSTrackingArea(
            rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(tracking)

        gamepad.onConnectionChanged = { [weak self] _ in
            DispatchQueue.main.async { self?.updateWindowTitle() }
        }
        gamepad.onTogglePause = { [weak self] in
            guard let self = self, self.game.mode == .playing else { return }
            self.game.paused.toggle()
            if self.game.paused { self.game.audio.stopAll() }
        }
        gamepad.onToggleHD = { [weak self] in
            guard let self = self else { return }
            self.renderer.hdMode.toggle()
            self.updateWindowTitle()
        }
        gamepad.onToggleDemo = { [weak self] in
            guard let self = self else { return }
            if self.game.mode == .playing { self.game.demoMode.toggle() }
            else { self.game.startNewGame(demo: true) }
        }
        gamepad.onToggleMute = { [weak self] in
            self?.game.audio.muted.toggle()
        }
        gamepad.onToggleCheat = { [weak self] in
            guard let self = self else { return }
            self.game.cheatInfiniteLives.toggle()
            self.updateWindowTitle()
        }
        gamepad.start()
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override var acceptsFirstResponder: Bool { true }

    func setMouseGrab(_ grab: Bool) {
        if mouseGrabbed == grab { return }
        mouseGrabbed = grab
        if grab {
            CGAssociateMouseAndMouseCursorPosition(0)
            NSCursor.hide()
        } else {
            CGAssociateMouseAndMouseCursorPosition(1)
            NSCursor.unhide()
        }
    }

    func toggleMouseGrab() {
        userUngrabbed.toggle()
        if userUngrabbed { setMouseGrab(false) }
    }

    // MARK: - Mouse Input
    override func mouseMoved(with event: NSEvent) {
        if abs(event.deltaX) > 2 || abs(event.deltaY) > 2 {
            gamepad.markMouseUsed()
        }
        mouseAccX += Float(event.deltaX) * 0.45
        mouseAccY += Float(event.deltaY) * 0.45
    }
    override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func rightMouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func otherMouseDragged(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseDown(with event: NSEvent) { gamepad.markMouseUsed(); lmb = true }
    override func mouseUp(with event: NSEvent) { lmb = false }
    override func rightMouseDown(with event: NSEvent) { gamepad.markMouseUsed(); rmb = true }
    override func rightMouseUp(with event: NSEvent) { rmb = false }
    override func otherMouseDown(with event: NSEvent) { heldKeys.insert(46) } // M
    override func otherMouseUp(with event: NSEvent) { heldKeys.remove(46) }

    // MARK: - Keyboard Input
    override func keyDown(with event: NSEvent) {
        let code = event.keyCode
        heldKeys.insert(code)
        if !event.isARepeat {
            switch code {
            case 53: // Esc
                setMouseGrab(false)
                NSApp.terminate(nil)
            case 48: // Tab
                toggleMouseGrab()
            case 35: // P
                if game.mode == .playing {
                    game.paused.toggle()
                    if game.paused { game.audio.stopAll() }
                }
            case 1: // S
                game.audio.muted.toggle()
            case 2: // D
                demoEdge = true
                if game.mode == .playing { game.demoMode.toggle() }
            case 40: // K
                kbdEdge = true
            case 8: // C: toggle Cheat Mode (Infinite Lives)
                game.cheatInfiniteLives.toggle()
                updateWindowTitle()
            case 11: // B: toggle HDR Dual-Kawase Bloom
                renderer.hdrBloom.toggle()
                updateWindowTitle()
            case 5: // G: toggle 2048x2048 Soft Shadow Map
                renderer.softShadows.toggle()
                updateWindowTitle()
            case 4: // H: toggle 2026 HD High-Poly Metal vs Classic 1988
                renderer.hdMode.toggle()
                updateWindowTitle()
            case 9: // V: toggle GPU extended horizon vs classic 10x10
                renderer.extendedHorizon.toggle()
                updateWindowTitle()
            case 37: // L: toggle Zarch directional 3D lighting vs flat Amiga
                renderer.zarchLighting.toggle()
                updateWindowTitle()
            case 3: // F: fullscreen
                window?.toggleFullScreen(nil)
            default:
                break
            }
        }
    }

    override func keyUp(with event: NSEvent) {
        heldKeys.remove(event.keyCode)
    }

    override func flagsChanged(with event: NSEvent) {
        // Shift = thrust, Ctrl = fire
        if event.modifierFlags.contains(.shift) { heldKeys.insert(56) } else { heldKeys.remove(56) }
        if event.modifierFlags.contains(.control) { heldKeys.insert(59) } else { heldKeys.remove(59) }
    }

    func updateWindowTitle() {
        let gpTag = gamepad.connectedName.map { " · \($0)" } ?? ""
        let cheatTag = game.cheatInfiniteLives ? " · CHEAT: INF LIVES/MISSILES" : ""
        if renderer.hdMode {
            let bloomTag = renderer.hdrBloom ? "HDR Bloom" : "ACES"
            let shadTag = renderer.softShadows ? " · Soft Shadows" : ""
            window?.title = "Virus (Zarch) — Metal 2026 HD [\(bloomTag)\(shadTag) · 4×MSAA\(gpTag)\(cheatTag)]"
        } else {
            let h = renderer.extendedHorizon ? "36×36 Horizon" : "Classic 10×10"
            let l = renderer.zarchLighting ? "Zarch 3D Lit" : "Amiga Flat"
            window?.title = "Virus (Zarch) — Classic 1988 [\(h) · \(l)\(gpTag)\(cheatTag)]"
        }
    }

    private func consumeInput() -> InputState {
        let dx = Int32(mouseAccX)
        let dy = Int32(mouseAccY)
        mouseAccX -= Float(dx)
        mouseAccY -= Float(dy)

        let gp = gamepad.poll()

        let inp = InputState(
            mouseDx: dx,
            mouseDy: dy,
            lmb: lmb || gp.thrust || gp.confirm,
            rmb: rmb || gp.fire,
            keyPitchUp: heldKeys.contains(0) || heldKeys.contains(126),     // A / Up
            keyPitchDn: heldKeys.contains(6) || heldKeys.contains(125),     // Z / Down
            keyYawL: heldKeys.contains(43) || heldKeys.contains(123),       // , / Left
            keyYawR: heldKeys.contains(47) || heldKeys.contains(124),       // . / Right
            keyThrust: heldKeys.contains(44) || heldKeys.contains(56) || gp.thrust,      // / / Shift / R2
            keyFire: heldKeys.contains(59) || heldKeys.contains(7) || gp.fire,           // Ctrl / X / R1
            keyMissile: heldKeys.contains(46) || heldKeys.contains(36) || gp.missile,    // M / Return / L1
            keySpace: heldKeys.contains(49) || gp.confirm,                               // Space / Cross
            keyDemo: demoEdge,
            keyKeyboardMode: kbdEdge,
            gamepadActive: gp.active,
            gamepadStickX: gp.stickX,
            gamepadStickY: gp.stickY
        )
        demoEdge = false
        kbdEdge = false
        return inp
    }

    // MARK: - MTKViewDelegate
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let dt = min(max(now - lastTime, 0.0), 0.12)
        lastTime = now
        simAccum += dt

        let wantGrab = !userUngrabbed &&
            !gamepad.activeForFlight &&
            (window?.isKeyWindow ?? false) &&
            game.mode == .playing && !game.paused && !game.demoMode && !game.keyboardMode
        setMouseGrab(wantGrab)

        while simAccum >= simDt {
            simAccum -= simDt
            game.stepFrame(consumeInput())
            gamepad.updateFeedback(game: game)
        }

        let alpha = Float(min(max(simAccum / simDt, 0.0), 1.0))
        guard let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable
        else { return }
        renderer.draw(game: game, alpha: alpha, passDescriptor: pass, viewportSize: view.drawableSize, drawable: drawable)
    }
}

final class VirusAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!
    var metalView: VirusMetalView!
    var assets: VirusAssets!
    var audio: PaulaAudioEngine!
    var game: VirusGameEngine!
    var renderer: MetalRenderer!

    let startDemo: Bool
    let startPlay: Bool

    init(startDemo: Bool, startPlay: Bool) {
        self.startDemo = startDemo
        self.startPlay = startPlay
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            assets = try VirusAssets()
            audio = PaulaAudioEngine(assets: assets)
            game = VirusGameEngine(assets: assets, audio: audio)
            if startDemo { game.startNewGame(demo: true) }
            else if startPlay { game.startNewGame(demo: false) }

            guard let device = MTLCreateSystemDefaultDevice() else {
                fatalError("No Metal GPU device available on this Mac.")
            }
            renderer = try MetalRenderer(device: device, assets: assets)

            let rect = NSRect(x: 0, y: 0, width: 1120, height: 840)
            window = NSWindow(
                contentRect: rect,
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.delegate = self
            window.center()
            window.collectionBehavior = [.fullScreenPrimary]

            metalView = VirusMetalView(frame: rect, device: device, game: game, renderer: renderer)
            window.contentView = metalView
            metalView.updateWindowTitle()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(metalView)

            buildMenus()
            audio.start()
            NSApp.activate(ignoringOtherApps: true)
        } catch {
            fatalError("Failed to initialize Virus Metal app: \(error)")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        metalView?.gamepad.stop()
        metalView?.setMouseGrab(false)
        audio?.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func windowDidResignKey(_ notification: Notification) {
        metalView?.setMouseGrab(false)
    }

    private func buildMenus() {
        let mainMenu = NSMenu()

        // App menu
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Virus (Zarch)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Quit Virus", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // Game menu
        let gameItem = NSMenuItem()
        let gameMenu = NSMenu(title: "Game")
        gameMenu.addItem(withTitle: "New Game", action: #selector(menuNewGame), keyEquivalent: "n")
        gameMenu.addItem(withTitle: "Demo Mode", action: #selector(menuDemoMode), keyEquivalent: "d")
        gameMenu.addItem(withTitle: "Pause / Resume", action: #selector(menuPause), keyEquivalent: "p")
        gameMenu.addItem(withTitle: "Cheat Mode: Infinite Lives & Missiles (C)", action: #selector(menuCheat), keyEquivalent: "c")
        gameMenu.addItem(NSMenuItem.separator())
        gameMenu.addItem(withTitle: "Mute Paula Audio", action: #selector(menuMute), keyEquivalent: "s")
        gameMenu.addItem(withTitle: "Release / Capture Mouse", action: #selector(menuMouse), keyEquivalent: "")
        gameItem.submenu = gameMenu
        mainMenu.addItem(gameItem)

        // View menu
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(withTitle: "Toggle 2026 HD Remaster (H)", action: #selector(menuHDMode), keyEquivalent: "h")
        viewMenu.addItem(withTitle: "Toggle HDR Dual-Kawase Bloom (B)", action: #selector(menuBloom), keyEquivalent: "b")
        viewMenu.addItem(withTitle: "Toggle 2048×2048 Soft Shadow Map (G)", action: #selector(menuShadows), keyEquivalent: "g")
        viewMenu.addItem(NSMenuItem.separator())
        viewMenu.addItem(withTitle: "Toggle Extended 3D Horizon (V)", action: #selector(menuHorizon), keyEquivalent: "v")
        viewMenu.addItem(withTitle: "Toggle Zarch Directional Lighting (L)", action: #selector(menuLighting), keyEquivalent: "l")
        viewMenu.addItem(NSMenuItem.separator())
        viewMenu.addItem(withTitle: "Toggle Full Screen", action: #selector(menuFullscreen), keyEquivalent: "f")
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func menuNewGame() { game.startNewGame(demo: false) }
    @objc private func menuDemoMode() { game.startNewGame(demo: true) }
    @objc private func menuPause() { game.paused.toggle(); if game.paused { audio.stopAll() } }
    @objc private func menuCheat() { game.cheatInfiniteLives.toggle(); metalView.updateWindowTitle() }
    @objc private func menuMute() { audio.muted.toggle() }
    @objc private func menuMouse() { metalView.toggleMouseGrab() }
    @objc private func menuHDMode() { renderer.hdMode.toggle(); metalView.updateWindowTitle() }
    @objc private func menuBloom() { renderer.hdrBloom.toggle(); metalView.updateWindowTitle() }
    @objc private func menuShadows() { renderer.softShadows.toggle(); metalView.updateWindowTitle() }
    @objc private func menuHorizon() { renderer.extendedHorizon.toggle(); metalView.updateWindowTitle() }
    @objc private func menuLighting() { renderer.zarchLighting.toggle(); metalView.updateWindowTitle() }
    @objc private func menuFullscreen() { window.toggleFullScreen(nil) }
}

/// Offscreen Metal 3D GPU verification render -> PNG file (used by CI/testing).
func runHeadlessMetalRender(outPath: String, titleOnly: Bool, demo: Bool, frames: Int, hdMode: Bool, paused: Bool = false, waveNum: Int = 1) throws {
    guard let device = MTLCreateSystemDefaultDevice() else {
        fatalError("No Metal GPU available.")
    }
    let assets = try VirusAssets()
    let audio = PaulaAudioEngine(assets: assets)
    audio.muted = true
    let w = 1280, h = 960
    let renderer = try MetalRenderer(device: device, assets: assets, pixelFormat: .bgra8Unorm)
    renderer.hdMode = hdMode

    let game = VirusGameEngine(assets: assets, audio: audio)
    if !titleOnly {
        game.startNewGame(demo: demo)
        if waveNum > 1 {
            game.wave = UInt16(waveNum - 1)
            game.terrain.generate(worldId: (waveNum - 1) % 3, prng: &game.prng)
            game.spawnWave(game.wave)
            game.resetLanderOnPad()
        }
        let trailStart = max(0, frames - 24)
        for f in 0..<frames {
            game.stepFrame(InputState())
            if f >= trailStart {
                renderer.recordTrailTick(game: game)
            }
        }
        if paused { game.paused = true }
    }

    let msaaDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
    msaaDesc.textureType = .type2DMultisample
    msaaDesc.sampleCount = renderer.sampleCount
    msaaDesc.usage = .renderTarget
    msaaDesc.storageMode = .private
    let msaaTex = device.makeTexture(descriptor: msaaDesc)!

    let resolveDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
    resolveDesc.usage = [.renderTarget, .shaderRead]
    resolveDesc.storageMode = .shared
    let resolveTex = device.makeTexture(descriptor: resolveDesc)!

    let depthDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: w, height: h, mipmapped: false)
    depthDesc.textureType = .type2DMultisample
    depthDesc.sampleCount = renderer.sampleCount
    depthDesc.usage = .renderTarget
    depthDesc.storageMode = .private
    let depthTex = device.makeTexture(descriptor: depthDesc)!

    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = msaaTex
    pass.colorAttachments[0].resolveTexture = resolveTex
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .multisampleResolve
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.012, green: 0.016, blue: 0.042, alpha: 1.0)
    pass.depthAttachment.texture = depthTex
    pass.depthAttachment.loadAction = .clear
    pass.depthAttachment.storeAction = .dontCare
    pass.depthAttachment.clearDepth = 1.0

    renderer.draw(game: game, alpha: 1.0, passDescriptor: pass, viewportSize: CGSize(width: w, height: h), drawable: nil)
    // Wait for GPU completion
    if let sync = renderer.commandQueue.makeCommandBuffer() {
        sync.commit()
        sync.waitUntilCompleted()
    }

    var bgra = [UInt8](repeating: 0, count: w * h * 4)
    resolveTex.getBytes(&bgra, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
    // Convert BGRA -> RGBA for NSBitmapImageRep PNG export
    for i in stride(from: 0, to: bgra.count, by: 4) {
        let b = bgra[i]
        bgra[i] = bgra[i + 2]
        bgra[i + 2] = b
        bgra[i + 3] = 255
    }
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: w * 4, bitsPerPixel: 32
    )!
    memcpy(rep.bitmapData!, bgra, bgra.count)
    let png = rep.representation(using: .png, properties: [:])!
    try png.write(to: URL(fileURLWithPath: outPath))
    print("Metal GPU rendered \(w)x\(h) 4xMSAA frame -> \(outPath) (score=\(game.score), enemies=\(game.enemies.count), particles=\(game.particles.count))")
}

@main
struct VirusMetalApp {
    static func main() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--headless-png"), idx + 1 < args.count {
            let outPath = args[idx + 1]
            let titleOnly = args.contains("--title")
            let demo = args.contains("--demo")
            let hdMode = !args.contains("--classic")
            let paused = args.contains("--paused")
            var frames = 2
            if let fIdx = args.firstIndex(of: "--frames"), fIdx + 1 < args.count, let f = Int(args[fIdx + 1]) {
                frames = f
            }
            var waveNum = 1
            if let wIdx = args.firstIndex(of: "--wave"), wIdx + 1 < args.count, let wv = Int(args[wIdx + 1]) {
                waveNum = wv
            }
            do {
                try runHeadlessMetalRender(outPath: outPath, titleOnly: titleOnly, demo: demo, frames: frames, hdMode: hdMode, paused: paused, waveNum: waveNum)
                return
            } catch {
                fatalError("Headless Metal render failed: \(error)")
            }
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = VirusAppDelegate(
            startDemo: args.contains("--demo"),
            startPlay: args.contains("--play")
        )
        app.delegate = delegate
        app.run()
    }
}

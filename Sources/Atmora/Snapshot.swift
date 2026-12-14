import AVFoundation
import SwiftUI
import simd
import AppKit
import Metal
import ImageIO
import UniformTypeIdentifiers

/// 1470×956 screen with one test window and the Dock, renders a frame with the same code as
/// the overlay, writes a PNG and exits. Nothing is shown on screen.
enum Snapshot {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), args.count > i + 3,
              let effect = WeatherEffect(rawValue: args[i + 1]), let seconds = Double(args[i + 2]) else { return }
        let out = URL(fileURLWithPath: args[i + 3])
        let s = Settings.shared
        let previous = s.effect
        s.effect = effect
        defer { s.effect = previous }
        guard let ctx = MetalContext.shared else { print("Metal isn't available on this Mac"); exit(1) }

        let size = CGSize(width: 1470, height: 956)
        let scene = SnowScene(size: size, topInset: 33)
        // --shake: a small window, shaken back and forth after the snow has built up.
        var window = args.contains("--shake") ? CGRect(x: 560, y: 380, width: 340, height: 220) : CGRect(x: 380, y: 330, width: 700, height: 420)
        let dock = CGRect(x: 69, y: 874, width: 1331, height: 82)
        let steps = Int(seconds * 60)
        for k in 0..<steps {
            scene.update(dt: 1.0 / 60, windows: [SeenWindow(number: 1, frame: window)], windowsTime: Double(k / 6) * 0.1,
                         dockRect: dock, mouse: nil, settings: s)
        }

        if args.contains("--shake") {
            func arg(_ name: String, _ d: Double) -> Double { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } ?? d }
            let amp = arg("--amp", 45), hz = arg("--hz", 3.5), shakeFor = arg("--for", 0.9), after = arg("--after", 0.25)
            var clock = Double(steps) / 60
            let x0 = window.minX
            print(String(format: "before: pile %.1f pt deep at most", scene.windowPileMax(1)))
            for k in 0..<Int((shakeFor + after) * 60) {
                clock += 1.0 / 60
                let t = Double(k) / 60
                if t < shakeFor { window.origin.x = x0 + CGFloat(amp * sin(2 * .pi * hz * t)) } else { window.origin.x = x0 }
                scene.update(dt: 1.0 / 60, windows: [SeenWindow(number: 1, frame: window)], windowsTime: clock, dockRect: dock, mouse: nil, settings: s)
            }
            print(String(format: "after: pile %.1f pt deep at most", scene.windowPileMax(1)))
        }

        // --grow: the window jumps to fill the screen (going full screen); times that frame.
        if args.contains("--grow") {
            var clock = Double(steps) / 60
            for (label, f) in [("grow", CGRect(x: 0, y: 33, width: size.width, height: size.height - 33)), ("next", CGRect(x: 0, y: 33, width: size.width, height: size.height - 33))] {
                clock += 1.0 / 60
                let t0 = CACurrentMediaTime()
                scene.update(dt: 1.0 / 60, windows: [SeenWindow(number: 1, frame: f)], windowsTime: clock, dockRect: dock, mouse: nil, settings: s)
                print(String(format: "%@ frame: %.1f ms", label, (CACurrentMediaTime() - t0) * 1000))
            }
            window = CGRect(x: 0, y: 33, width: size.width, height: size.height - 33)
        }

        // Optional: a slow sweep through the snow on the window top (checks pushing).
        if args.contains("--sweep") {
            for k in 0..<240 {
                let x = window.minX + 150 + CGFloat(k) * 0.5      // 30 pt/s
                scene.update(dt: 1.0 / 60, windows: [SeenWindow(number: 1, frame: window)], windowsTime: Double(steps / 6 + k / 6) * 0.1,
                             dockRect: dock, mouse: CGPoint(x: x, y: window.minY - 2), settings: s)
            }
        }
        // Optional: snow play — roll a ball along the window top, throw one at the window, and
        // build a snowman from three dropped balls.
        if args.contains("--play") {
            var clock = Double(steps) / 60
            func tick(_ m: CGPoint?, drag: Bool = true) {
                clock += 1.0 / 60
                scene.update(dt: 1.0 / 60, windows: [SeenWindow(number: 1, frame: window)], windowsTime: (clock * 10).rounded(.down) / 10,
                             dockRect: dock, mouse: m, settings: s)
                if drag, let m { scene.playDrag(m) }
            }
            let y0 = window.minY - 3
            // Roll from 480 to 780 at 100 pt/s.
            var p = CGPoint(x: window.minX + 100, y: y0)
            print("catches snow:", scene.playCatches(p, settings: s))
            scene.playPress(p, settings: s)
            for _ in 0..<180 { p.x += 100.0 / 60; tick(p) }
            scene.playRelease(settings: s)
            for _ in 0..<30 { tick(nil) }
            // A snowman: three balls dropped one on another, big to small.
            let sx = Double(window.minX) + 520
            for r in [24.0, 18.0, 13.0] {
                scene.playDrop(x: sx, y: Double(window.minY) - 110, radius: r)
                for _ in 0..<70 { tick(nil) }
            }
            // A throw: scoop from the right-hand drift, lift, flick left at the window.
            p = CGPoint(x: window.maxX - 60, y: y0)
            scene.playPress(p, settings: s)
            for _ in 0..<40 { p.x += 1; tick(p) }
            for _ in 0..<40 { p.y -= 4; tick(p) }                       // lift it out of the snow
            for _ in 0..<60 { p.x += (180 - p.x) * 0.1; p.y += (520 - p.y) * 0.1; tick(p) }   // carry it beside the window
            for _ in 0..<5 { p.x += 30; tick(p) }                       // flick right, 1800 pt/s
            scene.playRelease(settings: s)
            for _ in 0..<Int((Double(args.first { $0.hasPrefix("--after=") }?.dropFirst(8) ?? "0.3") ?? 0.3) * 60) { tick(nil) }
            print("balls:", scene.play.balls.count, "snowmen:", scene.play.snowmen.count, "splats:", scene.play.splats.count,
                  scene.play.balls.map { String(format: "r%.0f %@ (%.0f,%.0f)", $0.radius, "\($0.state)", $0.x, $0.y) })
        }
        // Optional: the slingshot, pulled back mid-shot; or the snowplough partway through its run.
        if args.contains("--trees") {
            var clock = Double(steps) / 60
            func tick() {
                clock += 1.0 / 60
                scene.update(dt: 1.0 / 60, windows: [SeenWindow(number: 1, frame: window)], windowsTime: (clock * 10).rounded(.down) / 10,
                             dockRect: dock, mouse: nil, settings: s)
            }
            for k in 0..<3 {
                scene.addTree(settings: s)
                var t = scene.play.trees[k]
                t.topper = [0, 1, 2][k]
                t.ornaments = [[0, 6], [0, 1, 7], [3, 4, 5, 6]][k]
                scene.play.updateTree(t)
            }
            for _ in 0..<60 { tick() }
            if args.contains("--behind") { scene.play.trees[1].behindDock = true; scene.play.trees[1].pileID = nil }
            if args.contains("--shake") {
                for _ in 0..<(240 * 60) { tick() }                 // snow builds on the branches
                print("snow on trees", scene.play.trees.map { String(format: "%.2f", $0.snow) })

                for _ in 0..<(120 * 60) { tick(); if scene.play.fox?.phase == .shaking && scene.play.fox!.phaseTime > 0.75 { break } }
                print("fox", scene.play.fox.map { "\($0.phase)" } ?? "-", "snow after", scene.play.trees.map { String(format: "%.2f", $0.snow) })
            }
            print("trees", scene.play.trees.map { String(format: "%.0f,%.0f", $0.x, $0.y) })
        }
        if args.contains("--santa") {
            var clock = Double(steps) / 60
            let after = Double(args.first { $0.hasPrefix("--after=") }?.dropFirst(8) ?? "3") ?? 3
            func tick() {
                clock += 1.0 / 60
                scene.update(dt: 1.0 / 60, windows: [], windowsTime: (clock * 10).rounded(.down) / 10,
                             dockRect: dock, mouse: nil, settings: s)
            }
            scene.toggleSlingshot(settings: s)
            for _ in 0..<90 { tick() }
            // Aim at the big bell: try pulls until the ball's path passes through it.
            if let sl = scene.play.slingshot, scene.play.bells != nil {
                let pouch = scene.play.pouchRest(sl)
                let target = SIMD2(Double(size.width) / 2, 32.0 + 54)
                var best = SIMD2(0.0, 0.0), bestD = 1e9
                for len in stride(from: 60.0, through: 120, by: 2) {
                    for a in stride(from: 0.0, to: Double.pi, by: 0.004) {
                        let pull = SIMD2(-cos(a), sin(a)) * len          // down and back
                        let sp = SnowPlay.launchSpeed(len)
                        var p = pouch + pull - SIMD2(0, 6), v = -pull / len * sp
                        for _ in 0..<120 {
                            v.x *= 0.9975031223974601; v.y = (v.y + 23.333333333333332) * 0.9975031223974601
                            p += v / 60
                            let d = simd_distance(p, target)
                            if d < bestD { bestD = d; best = pull }
                        }
                    }
                }
                print(String(format: "aim miss %.1f pt", bestD))
                scene.playPress(CGPoint(x: pouch.x, y: pouch.y), settings: s)
                for k in 1...20 {
                    let p = pouch + best * Double(k) / 20
                    scene.playDrag(CGPoint(x: p.x, y: p.y)); tick()
                }
                scene.playRelease(settings: s)
            }
            for _ in 0..<60 { tick() }
            print("after shot: bells hit", scene.play.bells?.won ?? false)
            if !(scene.play.bells?.won ?? false) { scene.sendSanta(settings: s) }
            for _ in 0..<Int(after * 60) { tick() }
            if args.contains("--open"), let g = scene.play.gift {
                scene.playPress(CGPoint(x: g.x, y: g.y - 10), settings: s); scene.playRelease(settings: s)
                for _ in 0..<60 { tick() }
            }
            print("bells", scene.play.bells != nil, "won", scene.play.bells?.won ?? false, "santa", scene.play.santa.map { String(format: "%.0f", $0.x) } ?? "-",
                  "gift", scene.play.gift.map { "\($0.state)" } ?? "-")
        }
        if args.contains("--debug") {
            DebugOptions.shared.showSurfaces = true; DebugOptions.shared.showGrabZones = true; DebugOptions.shared.santaHat = true
            scene.sendSnowmen(settings: s)
            var clock = Double(steps) / 60
            for _ in 0..<(8 * 60) { clock += 1.0 / 60
                scene.update(dt: 1.0 / 60, windows: [SeenWindow(number: 1, frame: window)], windowsTime: (clock * 10).rounded(.down) / 10, dockRect: dock, mouse: nil, settings: s) }
        }
        if args.contains("--cardvideo") {
            let url = out.deletingLastPathComponent().appendingPathComponent("card-test.mp4")
            let bg = MainActor.assumeIsolated { () -> CGImage? in
                let r = ImageRenderer(content: CardView(close: {}).card); r.scale = 2
                return r.nsImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
            let sem = DispatchSemaphore(value: 0)
            Task.detached {
                do { try await SnowCardVideo.make(background: bg!, to: url) } catch { print("video error", error) }
                let d = try? await AVURLAsset(url: url).load(.duration)
                print(String(format: "video %.1f s, %d bytes", d.map { CMTimeGetSeconds($0) } ?? -1,
                             (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0))
                sem.signal()
            }
            while sem.wait(timeout: .now() + 0.05) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        if args.contains("--views") {
            // The gift windows and the welcome page, rendered offscreen to check their layout.
            let dir = out.deletingLastPathComponent()
            @MainActor func save<V: View>(_ v: V, _ name: String) {
                let r = ImageRenderer(content: v); r.scale = 2
                if let img = r.nsImage, let t = img.tiffRepresentation, let rep = NSBitmapImageRep(data: t),
                   let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: dir.appendingPathComponent(name)); print("wrote", name)
                }
            }
            MainActor.assumeIsolated {
                save(LetterView(letter: SantaLetter.make(name: "Friend", snowmen: 2), close: {}), "view-letter.png")
                save(WishView(close: {}), "view-wish.png")
                save(CardView(close: {}), "view-card.png")
                save(OnboardingView(done: {}), "view-welcome.png")
            }
        }
        if args.contains("--fight") {
            var clock = Double(steps) / 60
            scene.sendSnowmen(settings: s)
            var started = -1.0, maxBalls = 0
            for k in 0..<(240 * 60) {
                clock += 1.0 / 60
                scene.update(dt: 1.0 / 60, windows: [], windowsTime: (clock * 10).rounded(.down) / 10, dockRect: dock, mouse: nil, settings: s)
                if scene.play.fightActive && started < 0 { started = Double(k) / 60 }
                maxBalls = max(maxBalls, scene.play.fightBallCount)
                if started >= 0 && Double(k) / 60 > started + 3 { break }
            }
            print(String(format: "fight started at %.0f s, up to %d balls in the air", started, maxBalls))
        }
        if args.contains("--foxlife") {
            var clock = Double(steps) / 60
            func tick(_ m: CGPoint? = nil) {
                clock += 1.0 / 60
                scene.update(dt: 1.0 / 60, windows: [SeenWindow(number: 1, frame: window)], windowsTime: (clock * 10).rounded(.down) / 10,
                             dockRect: dock, mouse: m, settings: s)
            }
            var time: [String: Double] = [:], changes = 0, last = ""
            for _ in 0..<(300 * 60) {
                tick()
                if let f = scene.play.fox { let k = "\(f.phase)"; time[k, default: 0] += 1.0 / 60; if k != last { changes += 1; last = k } }
            }
            print("states over 300 s:", time.sorted { $0.key < $1.key }.map { String(format: "%@ %.0fs", $0.key, $0.value) }.joined(separator: ", "), "changes", changes)
            // Dart the pointer at it.
            if let f = scene.play.fox {
                let x0 = f.x - 140
                for k in 0..<20 { tick(CGPoint(x: x0 + Double(k) * 7, y: f.y - 40)) }
                if let g = scene.play.fox { print("after a dart:", "\(g.phase)", "fleeing", g.fleeing, String(format: "goal %.0f from %.0f", g.goalX, f.x)) }
            }
        }
        if args.contains("--star") {
            var clock = Double(steps) / 60
            func tick() {
                clock += 1.0 / 60
                scene.update(dt: 1.0 / 60, windows: [SeenWindow(number: 1, frame: window)], windowsTime: (clock * 10).rounded(.down) / 10,
                             dockRect: dock, mouse: nil, settings: s)
            }
            scene.addTree(settings: s)
            for _ in 0..<30 { tick() }
            scene.sendFox(settings: s)
            let after = Double(args.first { $0.hasPrefix("--after=") }?.dropFirst(8) ?? "10") ?? 10
            for _ in 0..<Int(after * 60) { tick() }
            print("fox", scene.play.fox.map { "\($0.phase) star=\($0.carryingStar) x=\(Int($0.x))" } ?? "gone",
                  "tree star back at", scene.play.trees.first?.starBackAt.map { String(format: "%.0f", $0) } ?? "-")
        }
        if args.contains("--fox") {
            var clock = Double(steps) / 60
            let after = Double(args.first { $0.hasPrefix("--after=") }?.dropFirst(8) ?? "3") ?? 3
            func tick() {
                clock += 1.0 / 60
                scene.update(dt: 1.0 / 60, windows: [SeenWindow(number: 1, frame: window)], windowsTime: (clock * 10).rounded(.down) / 10,
                             dockRect: dock, mouse: nil, settings: s)
            }
            scene.sendSnowmen(settings: s)
            for _ in 0..<(10 * 60) { tick() }
            scene.sendFox(settings: s)
            for _ in 0..<Int(after * 60) { tick() }
            if args.contains("--pet"), let f = scene.play.fox {
                var p = CGPoint(x: f.x, y: f.y - 20)
                scene.playPress(p, settings: s)
                for k in 0..<90 { p.x = CGFloat(f.x + (k % 20 < 10 ? 4 : -4)); scene.playDrag(p); tick() }
            }
            if let f = scene.play.fox { print(String(format: "fox %@ x %.0f y %.0f", "\(f.phase)", f.x, f.y), "snowmen", scene.play.snowmen.count) }
            else { print("fox gone; snowmen", scene.play.snowmen.count) }
        }
        if args.contains("--snowmen") {
            var clock = Double(steps) / 60
            func tick() {
                clock += 1.0 / 60
                scene.update(dt: 1.0 / 60, windows: [SeenWindow(number: 1, frame: window)], windowsTime: (clock * 10).rounded(.down) / 10,
                             dockRect: dock, mouse: nil, settings: s)
            }
            scene.sendSnowmen(settings: s)
            for _ in 0..<(12 * 60) { tick() }
            // Idle long enough for one to build itself (checks every minute, 40% each).
            for _ in 0..<(16 * 60 * 60) { tick(); if scene.play.selfBuild != nil { break } }
            for _ in 0..<(12 * 60) { tick() }
            print("snowmen:", scene.play.snowmen.count, "building:", scene.play.selfBuild != nil)
            let saved = scene.savedSnowmen(settings: s)
            let again = SnowScene(size: size, topInset: 32)
            again.pendingSnowmen = saved
            for _ in 0..<120 {
                again.update(dt: 1.0 / 60, windows: [SeenWindow(number: 1, frame: window)], windowsTime: 0.1, dockRect: dock, mouse: nil, settings: s)
            }
            print("saved:", saved.count, "restored:", again.play.snowmen.count)
        }
        if args.contains("--sling") || args.contains("--plough") {
            var clock = Double(steps) / 60
            func tick(_ m: CGPoint?) {
                clock += 1.0 / 60
                scene.update(dt: 1.0 / 60, windows: [SeenWindow(number: 1, frame: window)], windowsTime: (clock * 10).rounded(.down) / 10,
                             dockRect: dock, mouse: m, settings: s)
                if let m { scene.playDrag(m) }
            }
            let after = Double(args.first { $0.hasPrefix("--after=") }?.dropFirst(8) ?? "1") ?? 1
            if args.contains("--sling") {
                scene.toggleSlingshot(settings: s)
                for _ in 0..<60 { tick(nil) }
                guard let sl = scene.play.slingshot else { print("no slingshot"); return }
                let pouch = scene.play.pouchRest(sl)
                var p = CGPoint(x: pouch.x, y: pouch.y)
                print("pouch catches:", scene.playCatches(p, settings: s), "at", p)
                scene.playPress(p, settings: s)
                for _ in 0..<30 { p.x -= 3; p.y += 2.4; tick(p) }     // pull down-left ~115 pt
                if args.contains("--shoot") {
                    scene.playRelease(settings: s)
                    for _ in 0..<Int(after * 60) { tick(nil) }
                    print("after shot: splats", scene.play.splats.count, scene.play.balls.map { String(format: "%@ (%.0f,%.0f)", "\($0.state)", $0.x, $0.y) })
                }
            } else {
                scene.sendPlough(settings: s)
                for _ in 0..<Int(after * 60) { tick(nil) }
                if let pl = scene.play.plough { print(String(format: "plough leg %d x %.0f y %.0f collected %.0f", pl.leg, pl.x, pl.y, pl.collected)) }
                else { print("plough done") }
            }
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: MetalContext.pixelFormat,
                                                            width: Int(size.width) * 2, height: Int(size.height) * 2, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let tex = ctx.device.makeTexture(descriptor: desc), let cb = ctx.queue.makeCommandBuffer() else { exit(1) }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.36, green: 0.52, blue: 0.70, alpha: 1)   // a sky
        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { exit(1) }
        // The test window and the Dock, as flat shapes.
        var u = SnowUniforms(viewSize: SIMD2(Float(size.width), Float(size.height)))
        func quad(_ r: CGRect, _ c: SIMD4<Float>) -> [PileVertex] {
            [PileVertex(color: c, position: SIMD2(Float(r.minX), Float(r.minY))), PileVertex(color: c, position: SIMD2(Float(r.maxX), Float(r.minY))),
             PileVertex(color: c, position: SIMD2(Float(r.minX), Float(r.maxY))), PileVertex(color: c, position: SIMD2(Float(r.maxX), Float(r.maxY)))]
        }
        for (r, c) in [(window, SIMD4<Float>(0.11, 0.11, 0.12, 1)), (dock, SIMD4<Float>(0.55, 0.62, 0.7, 1))] {
            if let b = ctx.buffer(quad(r, c)) {
                enc.setRenderPipelineState(ctx.pilePipeline)
                enc.setVertexBuffer(b, offset: 0, index: 0)
                enc.setVertexBytes(&u, length: MemoryLayout<SnowUniforms>.stride, index: 1)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }
        let n = SceneEncoder.encode(scene, into: enc, context: ctx, size: size, settings: s)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()

        // BGRA → PNG.
        let w = tex.width, h = tex.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&px, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let provider = CGDataProvider(data: Data(px) as CFData),
              let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider,
                                decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil) else { exit(1) }
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        print("snapshot \(effect.rawValue) \(seconds)s flakes=\(n) leaves=\(scene.leaves.items.count)+\(scene.leaves.resting.count) petals=\(scene.sakura.items.count)+\(scene.sakura.resting.count) fw=\(scene.fireworks.sparks.count) meteors=\(scene.starfall.meteors.count) sparks=\(scene.starfall.sparks.count) -> \(out.path)")
        s.effect = previous
        exit(0)
    }
}

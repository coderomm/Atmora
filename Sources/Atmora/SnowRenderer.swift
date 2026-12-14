import AppKit
import Metal
import MetalKit
import ImageIO

/// The Metal device, the shaders (compiled at launch from the embedded source) and the
/// pipelines, shared by every screen.
final class MetalContext {
    static let shared: MetalContext? = try? MetalContext()

    let device: MTLDevice
    let queue: MTLCommandQueue
    let snowPipeline: MTLRenderPipelineState
    let pilePipeline: MTLRenderPipelineState
    let fogPipeline: MTLRenderPipelineState
    let auroraPipeline: MTLRenderPipelineState
    let trailPipeline: MTLRenderPipelineState
    let glowPipeline: MTLRenderPipelineState
    let smokePipeline: MTLRenderPipelineState
    let flashPipeline: MTLRenderPipelineState
    let foliagePipeline: MTLRenderPipelineState
    let fireflyPipeline: MTLRenderPipelineState
    let ballPipeline: MTLRenderPipelineState
    let spritePipeline: MTLRenderPipelineState
    /// Writes see-through (no blending): clears a box so what is behind the overlay shows.
    let erasePipeline: MTLRenderPipelineState
    /// The lit snowball and its packed-snow grain (MetalContext.ballShadeTexture/ballSpeckleTexture).
    let ballShadeTexture: MTLTexture
    let ballSpeckleTexture: MTLTexture
    private var pictures: [String: MTLTexture] = [:]
    /// A picture from Resources (premultiplied), loaded once.
    func picture(_ name: String) -> MTLTexture? {
        if let t = pictures[name] { return t }
        if name == "heart" || name == "rein" || name.hasPrefix("confetti-"), let t = MetalContext.drawn(name, device: device) { pictures[name] = t; return t }
        guard let t = MetalContext.loadPremultiplied(name, device: device, queue: queue) else { return nil }
        pictures[name] = t
        return t
    }
    let foliageTexture: MTLTexture?
    let flakeTexture: MTLTexture
    let layerTextures: [MTLTexture]
    static let pixelFormat: MTLPixelFormat = .bgra8Unorm

    enum Failure: Error { case noMetal, shader(String) }

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw Failure.noMetal
        }
        self.device = device
        self.queue = queue
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: shaderSource, options: nil)
        } catch {
            NSLog("Couldn't build the drawing shaders: %@", "\(error)")
            throw Failure.shader("\(error)")
        }
        func pipeline(_ v: String, _ f: String) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: v)
            d.fragmentFunction = library.makeFunction(name: f)
            let c = d.colorAttachments[0]!
            c.pixelFormat = MetalContext.pixelFormat
            // Everything is premultiplied, and so is the transparent overlay.
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add
            c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one
            c.sourceAlphaBlendFactor = .one
            c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try device.makeRenderPipelineState(descriptor: d)
        }
        snowPipeline = try pipeline("snowVertex", "snowFragment")
        pilePipeline = try pipeline("pileVertex", "pileFragment")
        fogPipeline = try pipeline("auroraVertex", "fogFragment")
        auroraPipeline = try pipeline("auroraVertex", "auroraFragment")
        trailPipeline = try pipeline("trailVertex", "trailFragment")
        glowPipeline = try pipeline("glowVertex", "glowFragment")
        smokePipeline = try pipeline("glowVertex", "smokeFragment")
        flashPipeline = try pipeline("glowVertex", "flashFragment")
        foliagePipeline = try pipeline("foliageVertex", "foliageFragment")
        fireflyPipeline = try pipeline("glowVertex", "fireflyFragment")
        ballPipeline = try pipeline("ballVertex", "ballFragment")
        spritePipeline = try pipeline("spriteVertex", "spriteFragment")
        do {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "spriteVertex")
            d.fragmentFunction = library.makeFunction(name: "eraseFragment")
            d.colorAttachments[0].pixelFormat = MetalContext.pixelFormat
            erasePipeline = try device.makeRenderPipelineState(descriptor: d)
        }
        ballShadeTexture = try MetalContext.ballShade(device: device, queue: queue)
        ballSpeckleTexture = try MetalContext.ballSpeckle(device: device, queue: queue)
        foliageTexture = MetalContext.loadPremultiplied("foliage", device: device, queue: queue)
        // Radial gradients of white, alpha by radius, draws them with CoreGraphics:
        // far 32 px (soft dot), middle 32 px at 93% (crisp core), close 64 px (a bokeh disc).
        layerTextures = [
            try MetalContext.gradientTexture(size: 32, opacity: 1.0, stops: [(0, 1), (0.35, 0.55), (1, 0)], device: device, queue: queue),
            try MetalContext.gradientTexture(size: 32, opacity: 0.93, stops: [(0, 1), (0.36, 0.97), (0.55, 0.5), (1, 0)], device: device, queue: queue),
            try MetalContext.gradientTexture(size: 64, opacity: 1.0, stops: [(0, 0.3), (0.74, 0.38), (0.9, 0.52), (1, 0)], device: device, queue: queue),
        ]
        flakeTexture = layerTextures[1]
    }

    /// A soft round flake, premultiplied white, with mipmaps (small far flakes stay smooth).
    ///: a 256 px lit sphere. Light from up-left and in front, a slightly darker
    /// rim (0.08 d⁶), a faint bounce light underneath, a cool tint; 1 px soft edge.
    /// Small pictures drawn here: a heart (fox petting) and a strip of leather (reins).
    static func drawn(_ name: String, device: MTLDevice) -> MTLTexture? {
        let (w, h) = name == "heart" ? (64, 60) : (name.hasPrefix("confetti-") ? (8, 5) : (64, 4))
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if name == "heart" {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: 32, y: 4))
            p.addCurve(to: CGPoint(x: 2, y: 40), control1: CGPoint(x: 14, y: 18), control2: CGPoint(x: 2, y: 28))
            p.addCurve(to: CGPoint(x: 32, y: 44), control1: CGPoint(x: 2, y: 60), control2: CGPoint(x: 26, y: 62))
            p.addCurve(to: CGPoint(x: 62, y: 40), control1: CGPoint(x: 38, y: 62), control2: CGPoint(x: 62, y: 60))
            p.addCurve(to: CGPoint(x: 32, y: 4), control1: CGPoint(x: 62, y: 28), control2: CGPoint(x: 50, y: 18))
            cg.addPath(p); cg.setFillColor(CGColor(red: 0.93, green: 0.22, blue: 0.33, alpha: 1)); cg.fillPath()
        } else if name.hasPrefix("confetti-") {
            let c: [CGFloat] = ["r": [0.95, 0.25, 0.3], "g": [0.3, 0.8, 0.4], "b": [0.3, 0.55, 0.95], "y": [1, 0.8, 0.25], "w": [1, 1, 1]][String(name.last!)]!
            cg.setFillColor(CGColor(red: c[0], green: c[1], blue: c[2], alpha: 1)); cg.fill(CGRect(x: 0, y: 0, width: w, height: h))
        } else {
            cg.setFillColor(CGColor(red: 0.36, green: 0.2, blue: 0.1, alpha: 1)); cg.fill(CGRect(x: 0, y: 1, width: w, height: 2))
        }
        guard let data = cg.data else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: w * 4)
        return tex
    }

    static func ballShade(device: MTLDevice, queue: MTLCommandQueue) throws -> MTLTexture {
        let n = 256
        var px = [UInt8](repeating: 0, count: n * n * 4)
        for row in 0..<n {
            let y = (Double(row) + 0.5) / 256 * 2 - 1
            for col in 0..<n {
                let x = (Double(col) + 0.5) / 256 * 2 - 1
                let d = (x * x + y * y).squareRoot()
                let edge = min(1, (1 - d) * 128)
                guard edge > 0 else { continue }
                let z = d * d < 1 ? (1 - d * d).squareRoot() : 0
                let lam = max(0, y * -0.5513801778287941 + x * -0.45112923640537694 + z * 0.7017565899639197)
                let l = min(1, lam * 0.75 + 0.35)
                let rim = 1 - 0.08 * pow(d, 6)
                let bounce = max(y, 0) * pow(d, 4) * 0.1
                func q(_ v: Double) -> UInt8 { UInt8(max(0, min(255, v * 255))) }
                let i = (row * n + col) * 4
                // BGRA order for .bgra8Unorm is not used: the texture is rgba8.
                px[i] = q(edge * (bounce * 0.9 + rim * (l * 0.3 + 0.7)))
                px[i + 1] = q(edge * (bounce * 0.95 + rim * (l * 0.23 + 0.77)))
                px[i + 2] = q(edge * (bounce + rim * (l * 0.12 + 0.88)))
                px[i + 3] = q(edge)
            }
        }
        return try upload(px, size: n, device: device, queue: queue)
    }

    ///: 128 px tiling grain. Red: 420 small soft dots (radius 0.7–1.8, weight
    /// 0.4–1); green: 26 soft lumps (radius 6–16, weight 0.3–0.8); each (1 − d/r)², wrapped.
    static func ballSpeckle(device: MTLDevice, queue: MTLCommandQueue) throws -> MTLTexture {
        let n = 128
        var rng = SplitMix64(state: 0x51ec_c1e5)
        func field(count: Int, r: ClosedRange<Double>, w: ClosedRange<Double>) -> [Double] {
            var f = [Double](repeating: 0, count: n * n)
            for _ in 0..<count {
                let rad = r.lowerBound + (r.upperBound - r.lowerBound) * rng.unit()
                let cx = Int(rng.unit() * Double(n)), cy = Int(rng.unit() * Double(n))
                let weight = w.lowerBound + (w.upperBound - w.lowerBound) * rng.unit()
                let reach = Int(rad) + 1
                for dy in -reach...reach {
                    for dx in -reach...reach {
                        let k = max(0, 1 - Double(dx * dx + dy * dy).squareRoot() / rad)
                        guard k > 0 else { continue }
                        let ix = ((cx + dx) % n + n) % n, iy = ((cy + dy) % n + n) % n
                        f[iy * n + ix] += weight * k * k
                    }
                }
            }
            return f
        }
        let grain = field(count: 420, r: 0.7...1.8, w: 0.4...1.0)
        let lumps = field(count: 26, r: 6...16, w: 0.3...0.8)
        var px = [UInt8](repeating: 255, count: n * n * 4)
        for i in 0..<(n * n) {
            px[i * 4] = UInt8(min(255, grain[i] * 255))
            px[i * 4 + 1] = UInt8(min(255, lumps[i] * 255))
        }
        return try upload(px, size: n, device: device, queue: queue)
    }

    private static func upload(_ px: [UInt8], size n: Int, device: MTLDevice, queue: MTLCommandQueue) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: n, height: n, mipmapped: false)
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { throw Failure.noMetal }
        tex.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: px, bytesPerRow: n * 4)
        return tex
    }

    private static func gradientTexture(size n: Int, opacity: Double, stops: [(Double, Double)],
                                        device: MTLDevice, queue: MTLCommandQueue) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: n, height: n, mipmapped: true)
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { throw Failure.noMetal }
        func alpha(_ r: Double) -> Double {
            if r >= 1 { return 0 }
            for k in 1..<stops.count where r <= stops[k].0 {
                let (r0, a0) = stops[k - 1], (r1, a1) = stops[k]
                return a0 + (a1 - a0) * (r - r0) / max(r1 - r0, 1e-6)
            }
            return 0
        }
        var px = [UInt8](repeating: 0, count: n * n * 4)
        for y in 0..<n {
            for x in 0..<n {
                let dx = (Double(x) + 0.5) / Double(n) * 2 - 1, dy = (Double(y) + 0.5) / Double(n) * 2 - 1
                let v = UInt8(max(0, min(1, alpha((dx * dx + dy * dy).squareRoot()) * opacity)) * 255)
                let i = (y * n + x) * 4
                px[i] = v; px[i + 1] = v; px[i + 2] = v; px[i + 3] = v      // premultiplied white
            }
        }
        tex.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: px, bytesPerRow: n * 4)
        if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex); blit.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        }
        return tex
    }

    private static func makeFlakeTexture(device: MTLDevice, queue: MTLCommandQueue) throws -> MTLTexture {
        let n = 64
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: n, height: n, mipmapped: true)
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { throw Failure.noMetal }
        var px = [UInt8](repeating: 0, count: n * n * 4)
        for y in 0..<n {
            for x in 0..<n {
                let dx = (Double(x) + 0.5) / Double(n) * 2 - 1
                let dy = (Double(y) + 0.5) / Double(n) * 2 - 1
                let d = (dx * dx + dy * dy).squareRoot()
                // A bright core with a soft edge.
                var a = d < 0.45 ? 1.0 : max(0, 1 - (d - 0.45) / 0.55)
                a = a * a * (3 - 2 * a)
                let v = UInt8(a * 255)
                let i = (y * n + x) * 4
                px[i] = v; px[i + 1] = v; px[i + 2] = v; px[i + 3] = v
            }
        }
        tex.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: px, bytesPerRow: n * 4)
        if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex)
            blit.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
        }
        return tex
    }

    /// A picture from Resources, premultiplied (as the shaders expect), with mipmaps.
    static func loadPremultiplied(_ name: String, device: MTLDevice, queue: MTLCommandQueue) -> MTLTexture? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: true)
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: px, bytesPerRow: w * 4)
        if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex); blit.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        }
        return tex
    }

    func buffer<T>(_ items: [T]) -> MTLBuffer? {
        guard !items.isEmpty else { return nil }
        return items.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
    }
}

/// Draws one screen's snow: piles, then the flakes in front of them.
final class SnowView: MTKView, MTKViewDelegate {
    let scene: SnowScene
    weak var screen: NSScreen?
    private var lastTime = CACurrentMediaTime()
    // Frame log (FrameLog): pacing and cost, written every 5 s.
    private var logStart = CACurrentMediaTime()
    private var frames = 0, late = 0, lastFlakeCount = 0
    private var gapMax = 0.0, workSum = 0.0, workMax = 0.0

    init(frame: CGRect, screen: NSScreen, context: MetalContext) {
        self.screen = screen
        scene = SnowScene(size: frame.size, topInset: 0)   // the weather covers the menu bar too
        scene.menuBarHeight = screen.topInset
        super.init(frame: frame, device: context.device)
        colorPixelFormat = MetalContext.pixelFormat
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        layer?.isOpaque = false
        framebufferOnly = true
        preferredFramesPerSecond = 60
        delegate = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // Snow play: the panel takes clicks only while the pointer is over snow or a ball.
    private var catching = false
    override func hitTest(_ point: NSPoint) -> NSView? { catching || scene.play.isHolding ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private func scenePoint(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: p.x, y: bounds.height - p.y)
    }
    override func mouseDown(with e: NSEvent) { scene.playPress(scenePoint(e), settings: Settings.shared) }
    override func mouseDragged(with e: NSEvent) { scene.playDrag(scenePoint(e)) }
    override func mouseUp(with e: NSEvent) { scene.playDrag(scenePoint(e)); scene.playRelease(settings: Settings.shared) }
    override func rightMouseDown(with e: NSEvent) { scene.playCancel() }

    /// Logs any stage of a frame that takes more than 30 ms.
    private func stage(_ name: String, _ t0: inout CFTimeInterval) {
        let t = CACurrentMediaTime()
        if t - t0 > 0.03 { FrameLog.write(String(format: "slow stage %@ %.1fms", name, (t - t0) * 1000)) }
        t0 = t
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let ctx = MetalContext.shared, let screen else { return }
        let now = CACurrentMediaTime()
        let dt = now - lastTime
        lastTime = now
        defer {
            let work = CACurrentMediaTime() - now
            frames += 1; workSum += work; workMax = max(workMax, work); gapMax = max(gapMax, dt)
            let budget = 1.0 / Double(max(1, preferredFramesPerSecond))
            if dt > budget * 1.5 { late += 1 }
            if DebugOptions.shared.showStats && Int(now) != Int(now - dt) {
                StatsPanel.shared.update(String(format: "fps %.0f  work %.1f ms\nflakes %d  balls %d\nsnowmen %d  fox %@",
                                                1 / max(dt, 0.001), work * 1000, lastFlakeCount, scene.play.balls.count,
                                                scene.play.snowmen.count, scene.play.fox.map { "\($0.phase)" } ?? "-"))
            } else if !DebugOptions.shared.showStats { StatsPanel.shared.update("") }
            if now - logStart > 5 {
                FrameLog.write(String(format: "fps=%.1f target=%d late=%d maxGap=%.1fms avgWork=%.2fms maxWork=%.2fms flakes=%d",
                      Double(frames) / (now - logStart), preferredFramesPerSecond, late, gapMax * 1000,
                      workSum / Double(frames) * 1000, workMax * 1000, lastFlakeCount))
                logStart = now; frames = 0; late = 0; gapMax = 0; workSum = 0; workMax = 0
            }
        }
        let s = Settings.shared
        let tracker = WindowTracker.shared
        var t0 = CACurrentMediaTime()
        tracker.pollIfNeeded(now: now)
        stage("poll", &t0)
        // Going full screen: hide now, before asking for a drawable. While macOS animates into
        // full screen, a drawable can take a few hundred milliseconds to arrive, and waiting
        // for one would leave the last frame (trees, snow) frozen over the app until then.
        if s.hideOverFullScreen && tracker.isFullScreen(on: screen) {
            DispatchQueue.main.async { OverlayController.shared.refresh() }
            return
        }
        scene.resize(to: bounds.size, topInset: 0)   // the weather covers the menu bar too
        scene.menuBarHeight = screen.topInset

        // The pointer, in this screen's local coordinates (top-left, y down).
        let m = NSEvent.mouseLocation
        let mouse: CGPoint? = screen.frame.contains(m)
            ? CGPoint(x: m.x - screen.frame.minX, y: screen.frame.maxY - m.y) : nil

        scene.update(dt: dt, windows: tracker.windows(on: screen), windowsTime: tracker.pollTime, dockRect: tracker.dockRect(on: screen),
                     mouse: mouse, settings: s)
        // Over snow or a ball (or holding one): take the clicks; elsewhere they go to the apps.
        let wantClicks = scene.play.isHolding || (mouse.map { scene.playCatches($0, settings: s) } ?? false)
        if wantClicks != catching || window?.ignoresMouseEvents == wantClicks {
            catching = wantClicks
            window?.ignoresMouseEvents = !wantClicks
        }
        if scene.play.isHolding, let m = mouse { scene.playDrag(m) }

        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let cb = ctx.queue.makeCommandBuffer(),
              let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        stage("update", &t0)
        lastFlakeCount = SceneEncoder.encode(scene, into: enc, context: ctx, size: bounds.size, settings: s)
        stage("flakes", &t0)
        enc.endEncoding()
        cb.present(drawable)
        cb.commit()
    }
}


/// Draws one screen's weather (piles, leaves, rain, flakes) into an encoder; shared by the live
/// overlay and the offscreen snapshot. Returns the number of flakes drawn.
enum SceneEncoder {
    @discardableResult
    static func encode(_ scene: SnowScene, into enc: MTLRenderCommandEncoder, context ctx: MetalContext,
                       size: CGSize, settings s: Settings) -> Int {
        var uniforms = SnowUniforms(viewSize: SIMD2(Float(size.width), Float(size.height)))
        let piles = scene.pileVertices()
        if let buf = ctx.buffer(piles) {
            enc.setRenderPipelineState(ctx.pilePipeline)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: piles.count)
        }
        // Trees standing behind the Dock, then the Dock cleared in front of them.
        func drawSprites(_ sprites: [(String, SpriteInstance)]) {
            guard !sprites.isEmpty else { return }
            enc.setRenderPipelineState(ctx.spritePipeline)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            var k = 0
            while k < sprites.count {
                var j = k
                while j + 1 < sprites.count && sprites[j + 1].0 == sprites[k].0 { j += 1 }
                if let tex = ctx.picture(sprites[k].0), let buf = ctx.buffer(sprites[k...j].map(\.1)) {
                    enc.setVertexBuffer(buf, offset: 0, index: 0)
                    enc.setFragmentTexture(tex, index: 0)
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: j - k + 1)
                }
                k = j + 1
            }
        }
        drawSprites(scene.behindDockSprites())
        let erase = scene.dockErasures().filter { !$0.isEmpty }.map { r in
            SpriteInstance(col0: SIMD2(Float(r.width), 0), col1: SIMD2(0, Float(r.height)), origin: SIMD2(Float(r.minX), Float(r.minY)),
                           size: SIMD2(1, 1), tint: SIMD4(0, 0, 0, 0))
        }
        if let buf = ctx.buffer(erase) {
            enc.setRenderPipelineState(ctx.erasePipeline)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: erase.count)
        }
        // Snow play: loose snowballs and window splats, then snowmen and their things.
        let balls = scene.ballInstances()
        if let buf = ctx.buffer(balls) {
            enc.setRenderPipelineState(ctx.ballPipeline)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            enc.setFragmentTexture(ctx.ballShadeTexture, index: 0)
            enc.setFragmentTexture(ctx.ballSpeckleTexture, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: balls.count)
        }
        let sprites = scene.playSprites()
        if !sprites.isEmpty {
            enc.setRenderPipelineState(ctx.spritePipeline)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            // In order, batching runs of the same picture.
            var k = 0
            while k < sprites.count {
                var j = k
                while j + 1 < sprites.count && sprites[j + 1].0 == sprites[k].0 { j += 1 }
                if let tex = ctx.picture(sprites[k].0), let buf = ctx.buffer(sprites[k...j].map(\.1)) {
                    enc.setVertexBuffer(buf, offset: 0, index: 0)
                    enc.setFragmentTexture(tex, index: 0)
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: j - k + 1)
                }
                k = j + 1
            }
        }
        // Snow on the trees' branches, over the trees.
        let treeSnow = scene.treeSnow()
        if let buf = ctx.buffer(treeSnow) {
            enc.setRenderPipelineState(ctx.ballPipeline)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            enc.setFragmentTexture(ctx.ballShadeTexture, index: 0)
            enc.setFragmentTexture(ctx.ballSpeckleTexture, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: treeSnow.count)
        }
        // Leaves and petals, falling and resting.
        let foliage = scene.foliageInstances(settings: s)
        if let buf = ctx.buffer(foliage), let tex = ctx.foliageTexture {
            enc.setRenderPipelineState(ctx.foliagePipeline)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 96, instanceCount: foliage.count)
        }
        let flakes = scene.flakeInstances(settings: s)
        // Rain: streaks, impact marks and the bolt; splash droplets; the lightning flash.
        let trails = scene.rainTrails(settings: s)
        if let buf = ctx.buffer(trails) {
            enc.setRenderPipelineState(ctx.trailPipeline)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: trails.count)
        }
        // Fireworks: trails, then the glowing stars and bursts.
        let fwTrails = scene.fireworkTrails(settings: s)
        if let buf = ctx.buffer(fwTrails) {
            enc.setRenderPipelineState(ctx.trailPipeline)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: fwTrails.count)
        }
        let fwGlows = scene.fireworkGlows(settings: s)
        if let buf = ctx.buffer(fwGlows) {
            enc.setRenderPipelineState(ctx.glowPipeline)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: fwGlows.count)
        }
        let meteorTrails = scene.starfallTrails(settings: s)
        if let buf = ctx.buffer(meteorTrails) {
            enc.setRenderPipelineState(ctx.trailPipeline)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: meteorTrails.count)
        }
        let meteorGlows = scene.starfallGlows(settings: s)
        if let buf = ctx.buffer(meteorGlows) {
            enc.setRenderPipelineState(ctx.glowPipeline)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: meteorGlows.count)
        }
        let flies = scene.fireflyInstances(settings: s)
        if let buf = ctx.buffer(flies) {
            enc.setRenderPipelineState(ctx.fireflyPipeline)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: flies.count)
        }
        let drops = scene.rainDroplets(settings: s)
        if let buf = ctx.buffer(drops) {
            enc.setRenderPipelineState(ctx.glowPipeline)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: drops.count)
        }
        let flash = scene.rainFlash()
        if flash.count == 2, let buf = ctx.buffer(flash) {
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            enc.setRenderPipelineState(ctx.flashPipeline)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1, baseInstance: 0)
            enc.setRenderPipelineState(ctx.glowPipeline)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1, baseInstance: 1)
        }
        for (k, group) in flakes.enumerated() {
            guard let buf = ctx.buffer(group) else { continue }
            enc.setRenderPipelineState(ctx.snowPipeline)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            enc.setFragmentTexture(ctx.layerTextures[min(k, 2) == 2 && k == 3 ? 1 : min(k, 2)], index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: group.count)
        }
        // Debug outlines and tint, over everything.
        let dbg = scene.debugSprites()
        if !dbg.isEmpty {
            enc.setRenderPipelineState(ctx.spritePipeline)
            enc.setVertexBytes(&uniforms, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            for (name, sp) in dbg {
                guard let tex = ctx.picture(name), let buf = ctx.buffer([sp]) else { continue }
                enc.setVertexBuffer(buf, offset: 0, index: 0); enc.setFragmentTexture(tex, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1)
            }
        }
        return flakes.reduce(0) { $0 + $1.count }
    }
}

/// The blizzard's fog, behind the app windows (never over what you read), drawn at half
/// resolution. It reads the wind from the screen's snow scene.
final class BackdropView: MTKView, MTKViewDelegate {
    weak var snow: SnowView?

    init(frame: CGRect, context: MetalContext) {
        super.init(frame: frame, device: context.device)
        colorPixelFormat = MetalContext.pixelFormat
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        layer?.isOpaque = false
        framebufferOnly = true
        preferredFramesPerSecond = 30
        autoResizeDrawable = false
        drawableSize = CGSize(width: frame.width, height: frame.height)   // half of a 2x screen
        delegate = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let ctx = MetalContext.shared, let scene = snow?.scene,
              let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let cb = ctx.queue.makeCommandBuffer(),
              let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        // The aurora first, the blizzard's fog over it (both behind the app windows).
        if scene.aurora.isVisible {
            var a = scene.auroraUniforms()
            enc.setRenderPipelineState(ctx.auroraPipeline)
            enc.setFragmentBytes(&a, length: MemoryLayout<AuroraUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        // Starfall's twinkling stars over the wallpaper.
        if var sky = scene.starSkyUniforms() {
            enc.setRenderPipelineState(ctx.auroraPipeline)
            enc.setFragmentBytes(&sky, length: MemoryLayout<AuroraUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        // Rain's mist, low along the bottom.
        let mist = scene.rainMist() + scene.fireworkSmoke()
        if let buf = ctx.buffer(mist) {
            var su = SnowUniforms(viewSize: SIMD2(Float(bounds.width), Float(bounds.height)))
            enc.setRenderPipelineState(ctx.smokePipeline)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBytes(&su, length: MemoryLayout<SnowUniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: mist.count)
        }
        var u = scene.fogUniforms(settings: Settings.shared)
        if u.level > 0 {
            enc.setRenderPipelineState(ctx.fogPipeline)
            enc.setFragmentBytes(&u, length: MemoryLayout<FogUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        enc.endEncoding()
        cb.present(drawable)
        cb.commit()
    }
}

enum FrameLog {
    static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Atmora")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("frames.log")
    }()
    static func write(_ line: String) {
        let text = "\(Date()) \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(text.data(using: .utf8)!); try? h.close() }
        else { try? text.write(to: url, atomically: true, encoding: .utf8) }
    }
}

import Foundation
import AppKit
import CoreGraphics
import simd

//, SnowEffect.spawn, particle init, particle step
//, Pile hit test, SnowEffect.land, deposit,
// settle, pile update, end spill, wind wisps,

// MARK: - GPU layouts (must match the shader structs)

struct SnowInstance { var position: SIMD2<Float>; var size: Float; var alpha: Float; var streak: SIMD2<Float> }
struct PileVertex { var color: SIMD4<Float>; var position: SIMD2<Float> }
struct SnowUniforms { var viewSize: SIMD2<Float> }
struct FogUniforms {
    var viewSize: SIMD2<Float>; var time: Float; var drift: Float
    var level: Float; var surge: Float; var topInset: Float; var unused: Float = 0
}

// MARK: - Random numbers (SplitMix64, )

struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// 0 ..< 1, 53 bits.
    mutating func unit() -> Double { Double(next() >> 11) / 9_007_199_254_740_992.0 }
    mutating func range(_ lo: Double, _ span: Double) -> Double { lo + unit() * span }
}

// MARK: - Effect context (EffectContext)

struct EffectContext {
    var time: Double, wind: Double, width: Double, height: Double, topInset: Double
    var amount: Double, spawnScale: Double, maxPileHeight: Double, speed: Double
    var heavySnow: Bool, blizzard: Bool, surge: Double, eddies: Double
}

// MARK: - Particles

enum Depth: Int { case far = 0, middle = 1, close = 2 }

struct Particle {
    var x = 0.0, y = 0.0, prevY = 0.0, vx = 0.0, vy = 0.0
    var radius = 1.0, alpha = 1.0, fallSpeed = 30.0
    var swingAmp = 0.0, swingFreq = 0.0
    var swingCos = 1.0, swingSin = 0.0, swingStepCos = 1.0, swingStepSin = 0.0
    var glint = 0.0
    var lands = false, thrown = false, fromSky = true
    var fade = 0.0
    /// Snow shaken off a window falls past that window instead of landing back on it.
    var skipWindow = 0
}

// MARK: - Piles

/// Snow lying along one surface: 4-pt columns between `originX` and `originX + innerWidth`.
/// Window tops follow the window's rounded corners.
final class Pile {
    static let column = 4.0
    var windowID: Int              // −1 ground, −2 Dock
    var originX: Double, innerWidth: Double, edgeY: Double
    var windowMinX: Double, windowMaxX: Double, cornerRadius: Double
    var heightLimit: Double?
    /// Snow thins out over this distance at both ends (the Dock's rounded ends, the screen's
    /// bottom corners) instead of standing up as a wall.
    var taper = 0.0
    var spanTaper = false
    var growth = 1.0
    var dropsOffEnds: Bool, settlesHere = true
    var heights: [Double]
    /// Visible stretches of the top (x ranges), where snow lands and shows.
    var spans: [ClosedRange<Double>] = []
    var glints: [(column: Int, age: Double, life: Double)] = []
    var settled: [(offset: Double, radius: Double, age: Double, life: Double)] = []
    var lastSeen = 0.0

    init(windowID: Int, minX: Double, maxX: Double, edgeY: Double, inset: Double, radius: Double,
         heightLimit: Double?, dropsOffEnds: Bool) {
        self.windowID = windowID
        windowMinX = minX; windowMaxX = maxX
        originX = minX + inset
        innerWidth = max(0, maxX - minX - 2 * inset)
        self.edgeY = edgeY
        cornerRadius = radius
        self.heightLimit = heightLimit
        self.dropsOffEnds = dropsOffEnds
        heights = Array(repeating: 0, count: max(1, Int(innerWidth / Pile.column)))
    }

    func columnX(_ i: Int) -> Double { originX + (Double(i) + 0.5) * Pile.column }
    func column(at x: Double) -> Int? {
        let i = Int(((x - originX) * 0.25).rounded(.down))
        return heights.indices.contains(i) ? i : nil
    }

    /// The surface under the snow at x: lower near a rounded corner.
    func surfaceY(at x: Double) -> Double {
        let d = max(0, min(x - windowMinX, windowMaxX - x))
        guard d < cornerRadius else { return edgeY }
        let r = cornerRadius
        return edgeY + (r - (r * r - (r - d) * (r - d)).squareRoot())
    }

    func isVisible(_ x: Double) -> Bool { spans.contains { $0.contains(x) } }

    /// Adds snow at a column: 60% there, 20% to each neighbour, never above `limit`.
    /// The cap at a column: full in the middle, easing to nothing within `taper` of either end.
    func taperFactor(_ i: Int) -> Double {
        guard taper > 0 else { return 1 }
        var d = min(Double(i) + 0.5, Double(heights.count) - Double(i) - 0.5) * Pile.column
        // Also thin out towards where the visible stretch ends (beside the Dock, under a window).
        if spanTaper, spans.count > 0 {
            let x = columnX(i)
            if let sp = spans.first(where: { $0.contains(x) }) { d = min(d, x - sp.lowerBound, sp.upperBound - x) }
        }
        let t = max(0, min(1, d / taper))
        return t * t * (3 - 2 * t)
    }

    func deposit(_ amount: Double, limit: Double, at i: Int) {
        guard heights.indices.contains(i), limit > 0 else { return }
        func add(_ j: Int, _ share: Double) {
            guard heights.indices.contains(j) else { return }
            let cap = limit * taperFactor(j)
            heights[j] = max(min(heights[j], cap), min(cap, heights[j] + amount * share))
        }
        add(i, 0.6); add(i - 1, 0.2); add(i + 1, 0.2)
    }

    /// One sweep of slumping: neighbours more than `step` apart share the excess.
    func settle(step: Double) {
        guard heights.count > 1 else { return }
        defer {
            // Slumping never builds the ends back up into walls.
            if taper > 0, let lim = heightLimit {
                for j in heights.indices { heights[j] = min(heights[j], lim * taperFactor(j)) }
            }
        }
        for j in 1..<heights.count {
            let d = heights[j - 1] - heights[j]
            if d > step {
                let m = (d - step) * 0.5; heights[j - 1] -= m; heights[j] += m
            } else if d < -step {
                let m = (-d - step) * 0.5; heights[j - 1] += m; heights[j] -= m
            }
        }
    }

    func melt(by dh: Double) { for i in heights.indices { heights[i] = max(0, heights[i] - dh) } }
}

// MARK: - Simulation

/// One screen's weather (Simulation). Coordinates: points, origin top-left, y down.
final class SnowScene {
    private(set) var size: CGSize
    var topInset: CGFloat
    /// The menu bar's height. The weather starts above it (topInset is 0), but windows whose
    /// top is just under the menu bar get no snow cap, which would poke up into the menu bar.
    var menuBarHeight: CGFloat = 0
    private var rng = SplitMix64(state: UInt64.random(in: 0...UInt64.max))
    private var layers: [[Particle]] = [[], [], []]
    private let caps = [1400, 2600, 120]
    private var spawnCarry = [0.0, 0.0, 0.0]
    private(set) var time = 0.0
    private var accumulator = 0.0
    /// Time since the last fixed step: flakes are drawn this far ahead (SnowRenderer.flakeLead).
    private var lead = 0.0
    private(set) var wind = 0.0
    private(set) var surge: Float = 0
    private var fogLevel = 0.0
    private(set) var aurora = Aurora()
    private(set) var rain = Rain()
    private(set) var fireworks = Fireworks()
    private(set) var fireflies = Fireflies()
    private(set) var starfall = Starfall()
    func callMeteor(at p: CGPoint) {
        starfall.call(toX: Double(p.x), y: Double(p.y), width: Double(size.width), height: Double(size.height), topInset: Double(topInset))
    }
    func starfallTrails(settings s: Settings) -> [TrailInstance] { starfall.trails { x, y in self.rainVisibility(x, y, 1, s) } }
    func starfallGlows(settings s: Settings) -> [GlowInstance] { starfall.glows { x, y in self.rainVisibility(x, y, 1, s) } }
    /// The starfall's twinkling stars: the aurora shader's night sky, with no curtains.
    func starSkyUniforms() -> AuroraUniforms? {
        guard starfall.starLevel > 0 else { return nil }
        var u = Aurora().uniforms(width: Double(size.width), height: Double(size.height), topInset: Double(topInset))
        u.strength = 0
        u.sky = Float(starfall.starLevel)
        u.time = Float(time.truncatingRemainder(dividingBy: 86_400))
        return u
    }
    func fireflyInstances(settings s: Settings) -> [GlowInstance] {
        fireflies.instances { x, y, d in self.rainVisibility(x, y, d, s) }
    }
    private var newYearShown = false

    private func stepFireworks(_ c: EffectContext, settings s: Settings) {
        fireworks.isOn = s.enabled && s.effect == .fireworks
        fireworks.autoShow = s.fireworksShow
        fireworks.amount = s.fireworksAmount
        fireworks.rateScale = c.spawnScale
        fireworks.reduceFlashing = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if fireworks.isOn && s.newYearShow {
            let d = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: Date())
            let midnight = d.month == 1 && d.day == 1 && d.hour == 0 && d.minute == 0
            if midnight && !newYearShown { fireworks.startNewYearShow(); newYearShown = true }
            if !midnight { newYearShown = false }
        }
        guard fireworks.isActive else { return }
        fireworks.step(dt: Self.dt, wind: wind, width: c.width, height: c.height, topInset: c.topInset) { x, y in
            !self.windows.contains { $0.frame.insetBy(dx: -40, dy: -40).contains(CGPoint(x: x, y: y)) }
        }
    }

    /// "Set off a firework" (menu, or a click on the empty desktop).
    func launchFirework(at point: CGPoint?) {
        let x = point.map { Double($0.x) } ?? Double(size.width) * (0.25 + 0.5 * Double.random(in: 0...1))
        let y = point.map { Double($0.y) } ?? Double(size.height) * (0.18 + 0.15 * Double.random(in: 0...1))
        fireworks.launch(atX: x, y: y, height: Double(size.height))
    }
    func fireworkGlows(settings s: Settings) -> [GlowInstance] {
        fireworks.glows(lead: lead) { x, y in self.rainVisibility(x, y, 1, s) }
    }
    func fireworkTrails(settings s: Settings) -> [TrailInstance] {
        fireworks.trails { x, y in self.rainVisibility(x, y, 1, s) }
    }
    func fireworkSmoke() -> [GlowInstance] { fireworks.smokeInstances() }

    private(set) var leaves = Foliage(kind: .leaves)
    private(set) var sakura = Foliage(kind: .sakura)

    private func stepFoliage(_ c: EffectContext, settings s: Settings) {
        leaves.isFalling = s.enabled && s.effect == .leaves
        sakura.isFalling = s.enabled && s.effect == .sakura
        leaves.amount = s.leavesAmount; sakura.amount = s.sakuraAmount
        leaves.rateScale = c.spawnScale; sakura.rateScale = c.spawnScale
        let ptr = pointer.map { (x: Double($0.x), y: Double($0.y), vx: Double(pointerV.dx), vy: Double(pointerV.dy)) }
        let land: (Double, Double, Double) -> (y: Double, windowID: Int)? = { x, y, prevY in
            var p = Particle(); p.x = x; p.y = y; p.prevY = prevY
            guard let (pile, col) = self.hitTest(p, ctx: c) else { return nil }
            return (pile.surfaceY(at: pile.columnX(col)) - pile.heights[col], pile.windowID)
        }
        let covered: (Double, Double) -> Bool = { x, y in self.windows.contains { $0.frame.contains(CGPoint(x: x, y: y)) } }
        if leaves.isActive {
            leaves.step(dt: Self.dt, wind: wind, width: c.width, height: c.height, topInset: c.topInset, pointer: ptr, land: land, covered: covered)
        }
        if sakura.isActive {
            sakura.step(dt: Self.dt, wind: wind, width: c.width, height: c.height, topInset: c.topInset, pointer: ptr, land: land, covered: covered)
        }
    }

    // MARK: Snow play

    let play = SnowPlay()
    private var lastSettings: Settings?

    private func playWorld(_ c: EffectContext, settings s: Settings) -> PlayWorld {
        PlayWorld(piles: allPiles, windows: windows.map(\.frame), width: c.width, height: c.height, topInset: c.topInset,
                  pileLimit: maxPileHeight(s),
                  snowing: s.enabled && (s.effect == .snow || s.effect == .blizzard || (s.effect == .aurora && s.auroraSnow)),
                  time: time,
                  spray: { [unowned self] x, y, vx, vy, n in
                      for _ in 0..<max(1, n) {
                          var p = self.makeParticle(x: x + self.rng.range(-6, 12), y: y, depth: 1, ctx: c)
                          p.vx = vx + self.rng.range(-90, 180); p.vy = vy - self.rng.range(20, 160)
                          p.radius = self.rng.range(1.2, 1.6)
                          p.thrown = true; p.fromSky = false; p.lands = true
                          self.append(p, depth: 1)
                      }
                  })
    }

    private var handledFill = 0, handledClear = 0, handledLightning = 0, handledNewYear = 0
    /// The Debug menu's one-off requests (DebugOptions: fill/clear piles, lightning, New Year).
    private func debugRequests(_ c: EffectContext) {
        let d = DebugOptions.shared
        if d.fillPilesRequests != handledFill {
            handledFill = d.fillPilesRequests
            for p in allPiles { let lim = p.heightLimit ?? c.maxPileHeight
                for i in p.heights.indices where p.isVisible(p.columnX(i)) { p.heights[i] = lim * p.taperFactor(i) } }
        }
        if d.clearPilesRequests != handledClear {
            handledClear = d.clearPilesRequests
            for p in allPiles { for i in p.heights.indices { p.heights[i] = 0 }; p.settled.removeAll() }
        }
        if d.lightningRequests != handledLightning { handledLightning = d.lightningRequests; rain.nextBolt = 0 }
        if d.newYearShowRequests != handledNewYear { handledNewYear = d.newYearShowRequests; fireworks.startNewYearShow() }
    }

    /// Debug outlines: surfaces (green) and grab zones (orange), as thin line sprites.
    func debugSprites() -> [(String, SpriteInstance)] {
        let d = DebugOptions.shared
        guard d.showSurfaces || d.showGrabZones || d.tintOverlay else { return [] }
        var out: [(String, SpriteInstance)] = []
        func line(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD4<Float>) {
            let v = b - a, len = max(simd_length(v), 0.5), u = v / len, n = SIMD2(-u.y, u.x)
            let col0 = u * (len / 64), col1 = n * (1.5 / 4)
            out.append(("rein", SpriteInstance(col0: SIMD2<Float>(col0), col1: SIMD2<Float>(col1), origin: SIMD2<Float>(a - n * 0.75),
                                               size: SIMD2(64, 4), tint: c)))
        }
        if d.tintOverlay {
            out.append(("confetti-r", SpriteInstance(col0: SIMD2(Float(size.width) / 8, 0), col1: SIMD2(0, Float(size.height) / 5),
                                                     origin: .zero, size: SIMD2(8, 5), tint: SIMD4(1, 1, 1, 0.08))))
        }
        if d.showSurfaces {
            for p in allPiles { for sp in p.spans {
                let y = p.surfaceY(at: (sp.lowerBound + sp.upperBound) / 2)
                line(SIMD2(sp.lowerBound, y), SIMD2(sp.upperBound, y), SIMD4(0.2, 1, 0.3, 0.9))
            } }
        }
        if d.showGrabZones {
            let orange = SIMD4<Float>(1, 0.6, 0.1, 0.9)
            for p in allPiles {
                for i in p.heights.indices where p.heights[i] >= 3 && p.isVisible(p.columnX(i)) {
                    let x = p.columnX(i), top = p.surfaceY(at: x) - p.heights[i] - 4
                    line(SIMD2(x - 2, top), SIMD2(x + 2, top), orange)
                }
            }
            for b in play.balls {
                let r = b.radius + 4
                line(SIMD2(b.x - r, b.y - r), SIMD2(b.x + r, b.y - r), orange); line(SIMD2(b.x - r, b.y + r), SIMD2(b.x + r, b.y + r), orange)
                line(SIMD2(b.x - r, b.y - r), SIMD2(b.x - r, b.y + r), orange); line(SIMD2(b.x + r, b.y - r), SIMD2(b.x + r, b.y + r), orange)
            }
        }
        return out
    }

    private func stepPlay(_ c: EffectContext, settings s: Settings) {
        debugRequests(c)
        play.visitorDelay = 300
        lastSettings = s
        play.selfBuildEnabled = s.selfBuildSnowmen && s.playWithSnow
        play.foxStays = s.foxStays && s.playWithSnow && s.enabled
        play.fairyLightsOn = s.fairyLights && s.enabled
        play.foxVisits = s.playWithSnow && s.enabled
        if let list = pendingTrees, time > 1 {
            pendingTrees = nil
            for var t in list.prefix(3) { t.held = false; t.falling = true; t.vy = 0; t.pileID = nil; play.trees.append(t) }
        }
        if let list = pendingSnowmen, time > 1 {
            pendingSnowmen = nil
            play.restore(list, world: playWorld(c, settings: s))
        }
        // Idle clock runs even with nothing on screen (a snowman may build itself).
        guard !play.isEmpty || !play.snowmen.isEmpty || play.isHolding || (play.selfBuildEnabled && s.enabled) else { return }
        play.setWidth(c.width)
        play.hitSnowmen()
        play.step(dt: Self.dt, world: playWorld(c, settings: s))
    }

    /// Whether the overlay should take a click at this point (snow to scoop or a ball to pick up).
    func playCatches(_ p: CGPoint, settings s: Settings) -> Bool {
        guard s.enabled, s.playWithSnow else { return false }
        return play.catches(p, world: playWorld(context(s), settings: s))
    }
    func playPress(_ p: CGPoint, settings s: Settings) { play.press(p, world: playWorld(context(s), settings: s)) }
    func playDrag(_ p: CGPoint) { play.drag(p) }
    func playRelease(settings s: Settings) { play.release(world: playWorld(context(s), settings: s)) }
    func playDrop(x: Double, y: Double, radius: Double) { play.drop(x: x, y: y, radius: radius) }
    func ballInstances() -> [BallInstance] {
        var out = play.ballInstances(lead: lead)
        if let s = lastSettings { out += play.aimDots(world: playWorld(context(s), settings: s)) }
        return out
    }
    func toggleSlingshot(settings s: Settings) { play.toggleSlingshot(world: playWorld(context(s), settings: s)) }
    func sendPlough(settings s: Settings) { play.sendPlough(world: playWorld(context(s), settings: s)) }
    func playCancel() { play.cancel() }
    @discardableResult
    func addTree(settings s: Settings) -> Bool { play.addTree(world: playWorld(context(s), settings: s)) }
    var pendingTrees: [ChristmasTree]?
    func sendSanta(settings s: Settings, withGift: Bool = true) { play.sendSanta(world: playWorld(context(s), settings: s), withGift: withGift) }
    var hasDeepSnow: Bool { allPiles.contains { $0.heights.contains { $0 >= 6 } } }
    func sendFox(settings s: Settings) { play.sendFox(world: playWorld(context(s), settings: s)) }
    func sendSnowmen(settings s: Settings) { play.sendSnowmen(world: playWorld(context(s), settings: s)) }
    /// Snowmen to put back once the surfaces are known (the first second after launch).
    var pendingSnowmen: [SavedSnowman]?
    func savedSnowmen(settings s: Settings) -> [SavedSnowman] { play.saved(world: playWorld(context(s), settings: s)) }
    func behindDockSprites() -> [(String, SpriteInstance)] { play.behindDockSprites(art: .shared) }
    func dockErasures() -> [CGRect] { lastSettings.map { play.dockErasures(world: playWorld(context($0), settings: $0)) } ?? [] }
    func treeSnow() -> [BallInstance] { play.treeSnow() }
    func playSprites() -> [(String, SpriteInstance)] { play.sprites(art: .shared, time: time + lead) }

    func foliageInstances(settings s: Settings) -> [FoliageInstance] {
        let vis: (Double, Double, Int) -> Float = { x, y, d in self.rainVisibility(x, y, d, s) }
        return leaves.instances(lead: lead, visible: vis) + sakura.instances(lead: lead, visible: vis)
    }

    private func stepRain(_ c: EffectContext, settings s: Settings) {
        rain.isRaining = s.enabled && s.effect == .rain
        rain.amount = s.rainAmount
        rain.rateScale = c.spawnScale
        rain.lightning = s.lightning
        rain.reduceFlashing = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard rain.isActive else { return }
        rain.step(dt: Self.dt, wind: wind, width: c.width, height: c.height, topInset: c.topInset) { d in
            var p = Particle(); p.x = d.x; p.y = d.y; p.prevY = d.prevY
            guard let (pile, col) = self.hitTest(p, ctx: c) else { return nil }
            return pile.surfaceY(at: pile.columnX(col)) - pile.heights[col]
        }
        // Rain melts the snow.
        if rain.isRaining {
            for pile in allPiles {
                pile.melt(by: Self.dt * 1.2)
                pile.glints.removeAll(); pile.settled.removeAll()
            }
        }
    }

    private func rainVisibility(_ x: Double, _ y: Double, _ depth: Int, _ s: Settings) -> Float {
        // WindowMask for everything but snowflakes: hidden over windows
        // unless snow over windows is "all of it".
        if s.overWindows == .all { return 1 }
        let pt = CGPoint(x: x, y: y)
        return windows.contains(where: { $0.frame.contains(pt) }) ? 0 : 1
    }
    func rainTrails(settings s: Settings) -> [TrailInstance] {
        rain.trails(lead: lead) { x, y, d in self.rainVisibility(x, y, d, s) }
    }
    func rainDroplets(settings s: Settings) -> [GlowInstance] {
        rain.droplets { _, _ in 1 }      // splashes sit on window edges: always shown
    }
    func rainFlash() -> [GlowInstance] {
        rain.flash(width: Double(size.width), height: Double(size.height), topInset: Double(topInset))
    }
    func rainMist() -> [GlowInstance] { rain.mistInstances() }
    func auroraSurge() { aurora.surgeNow() }
    func auroraUniforms() -> AuroraUniforms {
        aurora.uniforms(width: Double(size.width), height: Double(size.height), topInset: Double(topInset))
    }
    private var fogDrift = 0.0
    private var ground: Pile
    private var dock: Pile?
    private var windowPiles: [Int: (pile: Pile, frame: CGRect)] = [:]
    private var windows: [SeenWindow] = []
    private var dockRect: CGRect?
    private var pointer: CGPoint?
    private var pointerV = CGVector.zero
    private let landingShare = 0.5   // SnowEffect.init
    static let windowLimit = 30.0
    static let cornerInset = 8.0, cornerRadius = 18.0
    static let flingSpeed = 1100.0
    static let dt = 1.0 / 60.0

    init(size: CGSize, topInset: CGFloat) {
        self.size = size
        self.topInset = topInset
        ground = Pile(windowID: -1, minX: 0, maxX: size.width, edgeY: size.height, inset: 0, radius: 0,
                      heightLimit: nil, dropsOffEnds: false)
        ground.taper = 90            // slopes down into the bottom corners
        ground.spanTaper = true
    }

    func resize(to newSize: CGSize, topInset: CGFloat) {
        guard newSize != size else { return }
        size = newSize
        self.topInset = topInset
        ground = Pile(windowID: -1, minX: 0, maxX: size.width, edgeY: size.height, inset: 0, radius: 0,
                      heightLimit: nil, dropsOffEnds: false)
        ground.taper = 90            // slopes down into the bottom corners
        ground.spanTaper = true
        windowPiles.removeAll()
        layers = [[], [], []]
    }

    // MARK: Frame

    /// When the window snapshot in use was read, and the gap since the one before it.
    private var snapshotTime: Double = 0
    private var snapshotGap: Double = 0.1

    func update(dt: Double, windows: [SeenWindow], windowsTime: Double = 0, dockRect: CGRect?, mouse: CGPoint?, settings s: Settings) {
        if windowsTime > snapshotTime {
            snapshotGap = snapshotTime > 0 ? max(0.012, windowsTime - snapshotTime) : 0.1
            snapshotTime = windowsTime
        }
        // Pointer velocity : half the new speed plus half the old,
        // ignoring frames longer than 0.1 s and jumps over 250 pt.
        var swept: (from: CGPoint, to: CGPoint)?
        if let m = mouse, let p = pointer, dt > 0.0005, dt <= 0.1, max(abs(m.x - p.x), abs(m.y - p.y)) <= 250 {
            pointerV = CGVector(dx: (m.x - p.x) * 0.5 / dt + pointerV.dx * 0.5, dy: (m.y - p.y) * 0.5 / dt + pointerV.dy * 0.5)
            swept = (p, m)
        } else if mouse == nil { pointerV = .zero }
        pointer = mouse
        self.windows = windows
        syncSurfaces(windows: windows, dockRect: dockRect, settings: s)
        if let sw = swept, s.piles { sweepSnow(from: sw.from, to: sw.to, dt: dt, settings: s) }
        play.hover(mouse, velocity: pointerV)
        // A fixed 1/60 s step, ; catch up at most 4 steps.
        accumulator = min(accumulator + dt, 4 * Self.dt)
        while accumulator >= Self.dt {
            step(s)
            accumulator -= Self.dt
        }
        lead = accumulator
    }

    private func context(_ s: Settings) -> EffectContext {
        let blizzard = s.effect == .blizzard
        let scale = min(2.5, max(0.5, Double(size.width) / 1470))
        let speed = s.speed
        return EffectContext(time: time, wind: wind, width: Double(size.width), height: Double(size.height),
                             topInset: Double(topInset), amount: s.amount,
                             spawnScale: scale, maxPileHeight: maxPileHeight(s),
                             speed: speed * (blizzard ? 1.4 : 1), heavySnow: s.bigFlakes || blizzard,
                             blizzard: blizzard, surge: Double(surge), eddies: 1)
    }

    private func maxPileHeight(_ s: Settings) -> Double {
        // "A bigger screen holds up to 1.5×."
        s.depth * min(1.5, max(1, Double(size.width) / 1470))
    }

    private func step(_ s: Settings) {
        time += Self.dt
        let blizzard = s.effect == .blizzard
        // Wind (Simulation.step): the slider sets the base; three slow waves make the gusts.
        if blizzard {
            // Blizzard gusts: a slow surge and a fast flutter.
            let dir = s.wind >= -0.05 ? 1.0 : -1.0
            let slow = min(1, max(0, (0.6 * sin(time * 0.19) + 0.4 * sin(time * 0.47 + 1.3)) * 0.5 + 0.5))
            let fast = 0.6 * sin(time * 1.3) + 0.4 * sin(time * 2.9 + 0.7)
            wind = dir * (140 + 150 * slow + 30 * fast)
            surge = Float(slow)
        } else {
            let base = s.wind * 90
            let waves = 0.55 * sin(time * 0.13) + 0.3 * sin(time * 0.31 + 1.3) + 0.15 * sin(time * 0.71 + 2.1)
            wind = base + waves * (abs(base) * 0.3 + 22) * (s.bigFlakes ? 1.3 : 1)
            surge = 0
        }
        let fogTarget = blizzard && s.enabled ? 1.0 : 0.0
        fogLevel += (fogTarget - fogLevel) * (1.0 / 150.0)
        if abs(fogLevel - fogTarget) < 0.002 { fogLevel = fogTarget }
        if fogLevel > 0 { fogDrift = (fogDrift + wind * (Double(surge) * 0.5 + 0.3) * Self.dt).truncatingRemainder(dividingBy: 100_000) }

        // Aurora, behind the windows; with it, snow only if "a gentle snowfall" is on.
        aurora.isOn = s.enabled && s.effect == .aurora
        aurora.brightness = s.auroraBrightness
        aurora.nightSky = s.auroraNightSky
        aurora.step(Self.dt)
        var ctx = context(s)
        if s.effect == .aurora { ctx.amount = 0.3 }   // gentle snowfall: a fixed 0.3
        let snowing = s.effect == .snow || s.effect == .blizzard || (s.effect == .aurora && s.auroraSnow)
        if s.enabled && snowing { spawn(ctx) }
        stepFoliage(ctx, settings: s)
        stepFireworks(ctx, settings: s)
        starfall.isOn = s.enabled && s.effect == .starfall
        starfall.amount = s.starfallAmount
        starfall.rateScale = ctx.spawnScale
        starfall.showStars = s.starfallStars
        if starfall.isActive {
            starfall.step(dt: Self.dt, width: ctx.width, height: ctx.height, topInset: ctx.topInset) { x, y in
                self.windows.contains { $0.frame.contains(CGPoint(x: x, y: y)) }
            }
        }
        fireflies.isOn = s.enabled && s.effect == .fireflies
        fireflies.amount = s.firefliesAmount
        fireflies.rateScale = ctx.spawnScale
        if fireflies.isActive {
            fireflies.step(dt: Self.dt, wind: wind, width: ctx.width, height: ctx.height, topInset: ctx.topInset,
                           pointer: pointer.map { SIMD2(Double($0.x), Double($0.y)) })
        }
        stepRain(ctx, settings: s)
        stepPlay(ctx, settings: s)
        for d in 0..<3 {
            stepLayer(d, ctx: ctx)
            var i = 0
            while i < layers[d].count {
                let p = layers[d][i]
                // Gone: off the bottom or far off the sides, or faded out.
                if p.y > ctx.height + 60 || p.x < -320 || p.x > ctx.width + 340 || (p.fade > 0 && p.alpha <= 0) {
                    layers[d].swapAt(i, layers[d].count - 1); layers[d].removeLast(); continue
                }
                if s.piles, d == Depth.middle.rawValue, p.lands, p.vy > 0, let (pile, col) = hitTest(p, ctx: ctx), p.skipWindow == 0 || pile.windowID != p.skipWindow {
                    if !(pile.windowID != -1 && s.keepWindowsClear) {
                        land(p, on: pile, column: col, ctx: ctx)
                    } else {
                        // Kept clear: the flake rests a moment and melts.
                        addSettled(to: pile, x: p.x, radius: p.radius, life: rng.range(0.6, 0.8))
                    }
                    layers[d].swapAt(i, layers[d].count - 1); layers[d].removeLast(); continue
                }
                i += 1
            }
        }
        updatePiles(ctx, settings: s)
    }

    // MARK: Spawning (SnowEffect.spawn)

    private static let rate = [34.0, 78.0, 2.2]
    private static let heavyRate = [2.5, 2.5, 2.0]
    private static let blizzardRate = [3.2, 3.2, 2.5]
    private static let spawnAbove = [4.0, 6.0, 30.0]

    private func spawn(_ c: EffectContext) {
        for d in 0..<3 {
            let k = c.blizzard ? Self.blizzardRate[d] * (c.surge * 0.9 + 0.5) : (c.heavySnow ? Self.heavyRate[d] : 1)
            spawnCarry[d] += Self.dt * k * c.amount * c.spawnScale * Self.rate[d]
            let n = Int(spawnCarry[d])
            spawnCarry[d] -= Double(n)
            for _ in 0..<n where layers[d].count < caps[d] {
                var x = rng.unit() * (c.width + 160) - 80
                var y = c.topInset - Self.spawnAbove[d]
                if c.blizzard && rng.unit() < 0.5 {
                    // In a blizzard half the snow blows in from the upwind side.
                    x = c.wind < 0 ? c.width + 30 : -30
                    y = c.topInset + rng.unit() * (c.height * 0.92 - c.topInset)
                }
                layers[d].append(makeParticle(x: x, y: y, depth: d, ctx: c))
            }
        }
    }

    /// Particle init: size, fall speed, sway and alpha by depth.
    private func makeParticle(x: Double, y: Double, depth: Int, ctx c: EffectContext) -> Particle {
        var p = Particle()
        p.x = x; p.y = y; p.prevY = y
        let phase = rng.unit() * 2 * .pi
        switch depth {
        case 0: // far: small, slow, faint
            p.alpha = rng.range(0.35, 0.25)
            p.fallSpeed = rng.range(24, 16)
            p.radius = rng.range(0.5, 0.6)
            p.swingAmp = rng.range(3, 5)
            p.swingFreq = 0.15 + rng.unit() * 0.2
        case 1: // middle: the snow that lands
            p.radius = rng.range(1.1, 1.5) * (c.heavySnow ? 1.2 : 1)
            p.fallSpeed = rng.range(-6, 12) + p.radius * 16 + 38
            p.swingFreq = rng.range(0.2, 0.35)
            p.alpha = rng.range(0.82, 0.18)
            p.swingAmp = rng.range(6, 16)
            p.lands = rng.unit() < (c.heavySnow ? 0.6 : landingShare)
        default: // close: big, fast, faint and out of focus
            p.alpha = rng.range(0.14, 0.14)
            p.fallSpeed = rng.range(120, 60)
            p.radius = rng.range(6, 7)
            p.swingAmp = rng.range(10, 20)
            p.swingFreq = 0.15 + rng.unit() * 0.15
        }
        p.vy = p.fallSpeed
        p.swingCos = cos(phase); p.swingSin = sin(phase)
        let w = 2 * .pi * p.swingFreq * Self.dt
        p.swingStepCos = cos(w); p.swingStepSin = sin(w)
        return p
    }

    // MARK: Motion

    private static let depthWind = [0.55, 1.0, 1.5]

    private func stepLayer(_ d: Int, ctx c: EffectContext) {
        let dt = Self.dt
        let dw = Self.depthWind[d]
        let ease = min(dt * 2.5, 1), settle = min(dt * 5, 1)
        let dragSlow = exp(-1.1 * dt), dragFast = exp(-4 * dt)
        let mouse = pointer.map { (Double($0.x), Double($0.y)) }
        for i in layers[d].indices {
            var p = layers[d][i]
            if p.fade > 0 { p.alpha -= dt * p.fade }
            if !p.thrown {
                // A slowly drifting eddy field pushes flakes sideways.
                let e = cos(p.y * 0.006 - c.time * 0.3)
                let s = sin(p.x * 0.0047 + c.time * 0.45 + e * 1.7)
                // The sway turns at its own frequency (a rotating phasor, renormalised).
                var sc = p.swingCos * p.swingStepCos - p.swingSin * p.swingStepSin
                var ss = p.swingSin * p.swingStepCos + p.swingCos * p.swingStepSin
                let n = 1.5 - 0.5 * (sc * sc + ss * ss); sc *= n; ss *= n
                p.swingCos = sc; p.swingSin = ss
                var tvx = sc * p.swingAmp + dw * (c.wind + s * 14)
                var tvy = c.speed * p.fallSpeed * (sc * ss * 0.4 + 1)
                if c.blizzard {
                    let a = sin(p.x * 0.0043 + c.time * 0.9)
                    let b = cos(p.x * 0.0029 + p.y * 0.0051 - c.time * 0.7)
                    let g = a * 2.2 + b * 1.8
                    let mag = c.eddies * dw * (abs(c.wind) * 0.18 + 45) * (c.surge * 0.5 + 0.7)
                    tvx += cos(g) * mag; tvy += sin(g) * mag
                }
                if d == 1 && p.fade == 0 {
                    if p.glint > 0 { p.glint = max(0, p.glint - dt) } else if rng.unit() < 0.0015 { p.glint = 0.25 }
                }
                // The pointer's wake (WeatherView feeds pointer velocity to the simulation).
                if let (mx, my) = mouse {
                    let dx = p.x - mx, dy = p.y - my
                    let d2 = dx * dx + dy * dy
                    if d2 < 8100 {
                        let k = (1 - d2.squareRoot() / 90) * 0.15
                        p.vx += (Double(pointerV.dx) - p.vx) * k
                        p.vy += (Double(pointerV.dy) - p.vy) * k * 0.5
                    }
                }
                p.vx += ease * (tvx - p.vx)
                p.vy += ease * (tvy - p.vy)
                p.prevY = p.y
                p.x += dt * p.vx
                p.y += dt * p.vy
            } else {
                // Thrown or flung snow: gravity, drag, then it falls like snow again.
                p.vy += dt * (p.fade > 0 ? 90 : 620)
                var drag = dragSlow
                if p.fade > 0 { drag = dragFast; if p.vy < 0 { p.vy *= dragFast } }
                let terminal = c.speed * p.fallSpeed
                if terminal < p.vy {
                    p.vy += settle * (terminal - p.vy)
                    if abs(p.vy - terminal) < 8 { p.thrown = false }
                }
                p.prevY = p.y
                p.x += dt * p.vx * drag
                p.vx *= drag
                p.y += dt * p.vy
            }
            layers[d][i] = p
        }
    }

    // MARK: Landing

    /// Every pile, rebuilt only when surfaces change (not per flake).
    private var allPiles: [Pile] = []
    private func refreshPileList() {
        var out = [ground]
        if let dock { out.append(dock) }
        out += windowPiles.values.map(\.pile)
        allPiles = out
    }

    /// The highest visible snow surface the flake has just reached.
    private func hitTest(_ p: Particle, ctx c: EffectContext) -> (Pile, Int)? {
        let reach = max(c.maxPileHeight, Self.windowLimit) * 1.5 + 2
        var best: (Pile, Int)?
        var bestTop = Double.infinity
        for pile in allPiles {
            guard p.x >= pile.windowMinX, p.x < pile.windowMaxX, p.y >= pile.edgeY - reach,
                  p.prevY <= pile.edgeY + Self.cornerRadius + 1,
                  let col = pile.column(at: p.x), pile.isVisible(p.x) else { continue }
            let top = pile.surfaceY(at: pile.columnX(col)) - pile.heights[col]
            if top + 1 >= p.prevY && top <= p.y && top < bestTop {
                best = (pile, col); bestTop = top
            }
        }
        return best
    }

    private func land(_ p: Particle, on pile: Pile, column: Int, ctx c: EffectContext) {
        var amount = p.radius * 0.8
        if p.thrown { amount *= 1.5 }
        if p.fromSky { amount *= pile.growth }
        let limit = min(pile.heightLimit ?? c.maxPileHeight, pile.edgeY - c.topInset)
        pile.deposit(amount, limit: limit, at: column)
        addSettled(to: pile, x: p.x, radius: p.radius, life: rng.range(1.4, 1.8))
    }

    private func addSettled(to pile: Pile, x: Double, radius: Double, life: Double) {
        let item = (offset: x - pile.originX, radius: radius, age: 0.0, life: life)
        if pile.settled.count < 48 { pile.settled.append(item); return }
        // Full: replace the one furthest through its life.
        var k = 0
        for (i, s) in pile.settled.enumerated() where s.age / s.life >= pile.settled[k].age / pile.settled[k].life { k = i }
        pile.settled[k] = item
    }

    // MARK: Piles over time

    private func updatePiles(_ c: EffectContext, settings s: Settings) {
        for pile in allPiles {
            if pile.settlesHere { pile.settle(step: 1.6) }
            if pile.dropsOffEnds && !pile.heights.isEmpty {
                spillEnd(pile, column: 0, direction: -1)
                spillEnd(pile, column: pile.heights.count - 1, direction: 1)
            }
            windWisps(pile, ctx: c)
            // Glints: a sparkle now and then where the snow is deep enough.
            pile.glints = pile.glints.compactMap { g in
                let a = g.age + Self.dt
                return a < g.life ? (g.column, a, g.life) : nil
            }
            if pile.glints.count < 12, rng.unit() < 0.08, !pile.heights.isEmpty {
                let col = Int(rng.unit() * Double(pile.heights.count))
                if pile.heights[col] > 2, pile.isVisible(pile.columnX(col)) {
                    pile.glints.append((col, 0, rng.range(0.3, 0.1)))
                }
            }
            pile.settled = pile.settled.compactMap { f in
                let a = f.age + Self.dt
                return a < f.life ? (f.offset, f.radius, a, f.life) : nil
            }
            if pile.windowID != -1 && s.keepWindowsClear { pile.melt(by: Self.dt * 2) }
            if !s.piles { pile.melt(by: Self.dt * 3) }
        }
    }

    /// Snow at a window's end now and then tumbles off it.
    private func spillEnd(_ pile: Pile, column i: Int, direction: Double) {
        let h = pile.heights[i]
        let x = direction > 0 ? pile.originX + pile.innerWidth + 2 : pile.originX - 2
        if h > 3 && rng.unit() < 0.035 {
            var p = makeParticle(x: x, y: pile.surfaceY(at: x) - h, depth: 1, ctx: context(Settings.shared))
            p.vx = direction * rng.range(4, 10); p.vy = 0; p.thrown = true; p.fromSky = false; p.lands = true
            append(p, depth: 1)
            pile.heights[i] = max(0, h - p.radius * 0.8)
        }
        if pile.heights[i] > 6 && rng.unit() < 0.006 {
            var p = makeParticle(x: x + direction, y: pile.surfaceY(at: x) - pile.heights[i], depth: 1, ctx: context(Settings.shared))
            p.vx = direction * rng.range(6, 14); p.vy = 0; p.thrown = true; p.fromSky = false; p.lands = true
            append(p, depth: 1)
            pile.heights[i] = max(0, pile.heights[i] - p.radius * 1.6)
        }
    }

    /// Strong wind lifts wisps off the peaks of the snow.
    private func windWisps(_ pile: Pile, ctx c: EffectContext) {
        let over = abs(c.wind) - 70
        guard over > 0, !pile.heights.isEmpty, rng.unit() < Self.dt * min(over / 6, 8) else { return }
        let i = Int(rng.unit() * Double(pile.heights.count))
        let h = pile.heights[i]
        guard h > 3, pile.isVisible(pile.columnX(i)) else { return }
        if i > 0 && h < pile.heights[i - 1] { return }
        if i < pile.heights.count - 1 && h < pile.heights[i + 1] { return }
        let x = pile.columnX(i)
        let n = Int(rng.range(2, 3))
        for _ in 0..<n {
            var p = makeParticle(x: x + rng.range(-2, 4), y: pile.surfaceY(at: x) - h - rng.unit() * 2, depth: 0, ctx: c)
            p.vx = c.wind * rng.range(0.9, 0.5)
            p.vy = rng.range(-25, 35)
            p.alpha = rng.range(0.4, 0.5)
            p.fade = rng.range(0.3, 0.25)
            append(p, depth: 0)
        }
        pile.heights[i] = max(0, h - 0.12)
    }

    private func append(_ p: Particle, depth: Int) {
        if layers[depth].count < caps[depth] { layers[depth].append(p) }
    }

    // MARK: Pointer and snow ("Run the pointer through a drift to push the snow along.")

    private static let pushMaxSpeed = 50.0     // Simulation +0xf8: slower than this pushes
    private static let pushMinSpeed = 15.0     // Simulation.pushMinSpeed (Simulation.init: 15)
    private static let sweepReach = 12.0       // Simulation +0x100

    private func sweepSnow(from a: CGPoint, to b: CGPoint, dt: Double, settings s: Settings) {
        let speed = (Double(pointerV.dx * pointerV.dx + pointerV.dy * pointerV.dy)).squareRoot()
        let x = Double(b.x), y = Double(b.y)
        if speed <= Self.pushMaxSpeed {
            // A slow, mostly sideways sweep pushes the snow along.
            guard speed >= Self.pushMinSpeed, abs(pointerV.dx) >= abs(pointerV.dy) else { return }
            push(x: x, y: y, dt: dt, dir: pointerV.dx > 0 ? 1 : -1, settings: s)
        } else {
            // A fast sweep scoops the snow it passes through into the air (approximate).
            let lo = Double(min(a.x, b.x)) - Self.sweepReach, hi = Double(max(a.x, b.x)) + Self.sweepReach
            let yLo = Double(min(a.y, b.y)), yHi = Double(max(a.y, b.y))
            for pile in allPiles where pile.windowMaxX > lo && pile.windowMinX < hi {
                let limit = pile.heightLimit ?? maxPileHeight(s)
                guard pile.edgeY - limit * 1.5 - 1 <= yHi, yLo <= pile.edgeY + Self.cornerRadius + 1 else { continue }
                let c0 = max(0, Int((lo - pile.originX) * 0.25)), c1 = min(pile.heights.count - 1, Int((hi - pile.originX) * 0.25))
                guard c0 <= c1 else { continue }
                for c in c0...c1 where pile.isVisible(pile.columnX(c)) {
                    let surface = pile.surfaceY(at: pile.columnX(c))
                    let above = pile.heights[c] - max(0, surface - yHi)
                    guard above > 0.3 else { continue }
                    let take = above * 0.35
                    pile.heights[c] -= take
                    if rng.unit() < min(1, take * 0.6) {
                        var p = makeParticle(x: pile.columnX(c), y: surface - pile.heights[c] - 1, depth: 1, ctx: context(s))
                        p.vx = Double(pointerV.dx) * rng.range(0.3, 0.1) + rng.range(-30, 60)
                        p.vy = -rng.range(60, 60) - abs(Double(pointerV.dy)) * 0.2
                        p.thrown = true; p.fromSky = false; p.lands = true
                        append(p, depth: 1)
                    }
                }
            }
        }
    }

    /// Pushes the snow above the pointer into the next columns along.
    private func push(x: Double, y: Double, dt: Double, dir: Int, settings s: Settings) {
        let keep = exp2(-60 * dt)
        for pile in allPiles where x >= pile.originX && x < pile.originX + pile.innerWidth && pile.isVisible(x) {
            guard let c = pile.column(at: x) else { continue }
            let surface = pile.surfaceY(at: pile.columnX(c))
            let h = pile.heights[c]
            // The pointer must be inside this snow (between its top and the surface).
            guard h > 0, surface - h < y, y <= surface + 1 else { continue }
            let limit = min((pile.heightLimit ?? maxPileHeight(s)) * 1.5, pile.edgeY - Double(topInset))
            for k in [c, c + dir] where pile.heights.indices.contains(k) {
                let sk = pile.surfaceY(at: pile.columnX(k))
                var moving = pile.heights[k] - max(0, sk - y)
                guard moving > 0.01 else { continue }
                moving *= 1 - keep
                pile.heights[k] -= moving
                var j = k + 2 * dir
                while moving > 0, pile.heights.indices.contains(j), pile.isVisible(pile.columnX(j)) {
                    let room = max(0, limit - pile.heights[j])
                    let add = min(moving, room)
                    pile.heights[j] += add
                    moving -= add
                    j += dir
                }
                guard moving > 0 else { continue }
                if pile.windowID == -1 {
                    pile.heights[k] += moving          // the bottom of the screen keeps it
                } else {
                    // Pushed off the end: it falls.
                    let endX = dir > 0 ? pile.originX + pile.innerWidth + 2 : pile.originX - 2
                    var p = makeParticle(x: endX, y: pile.surfaceY(at: endX) - 2, depth: 1, ctx: context(s))
                    p.vx = Double(dir) * 30; p.vy = 0; p.radius = min(2.6, 1.1 + moving)
                    p.thrown = true; p.fromSky = false; p.lands = true
                    append(p, depth: 1)
                }
            }
        }
    }

    /// A share of a pile's snow is thrown back up.
    private func shake(_ pile: Pile, fraction: Double, fling: CGVector) {
        var i = 0
        while i < pile.heights.count {
            let pair = pile.heights[i] + (i + 1 < pile.heights.count ? pile.heights[i + 1] : 0)
            let amount = fraction * pair
            if amount >= 0.4 || fraction >= 1 {
                let n = min(3, Int(amount / 3) + 1)
                for _ in 0..<n {
                    let x = Double(i) * 4 + pile.originX + rng.unit() * 8
                    var p = makeParticle(x: x, y: pile.surfaceY(at: x) - rng.unit() * pile.heights[i] - 1, depth: 1, ctx: context(Settings.shared))
                    // A puff, not a sheet: the window's speed carries the snow only partly and
                    // each bit gets its own direction, so it scatters and drifts down.
                    let carry = max(-240, min(240, Double(fling.dx)))
                    p.vx = rng.range(-55, 110) + carry * rng.range(0.15, 0.45)
                    p.vy = Double(fling.dy) * rng.range(0.2, 0.3) - rng.range(10, 80)
                    p.radius = rng.range(1.2, 1.6); p.alpha = rng.range(0.75, 0.25)
                    if pile.windowID > 0 { p.skipWindow = pile.windowID }
                    p.thrown = true; p.fromSky = false; p.lands = true
                    append(p, depth: 1)
                }
                pile.heights[i] *= 1 - fraction
                if i + 1 < pile.heights.count { pile.heights[i + 1] *= 1 - fraction }
            }
            i += 2
        }
        // What's left after a hard shake is a few scattered crumbs, never a thin even band.
        if fraction >= 0.4 {
            for j in pile.heights.indices where pile.heights[j] < 0.9 { pile.heights[j] = 0 }
            pile.settled.removeAll()
        }
    }

    // MARK: Surfaces

    /// Which way each window last moved (−1, 0, 1) and when, to tell a shake from a drag.
    private var windowMotion: [Int: (dir: Int, time: Double)] = [:]

    private func syncSurfaces(windows: [SeenWindow], dockRect rect: CGRect?, settings s: Settings) {
        dockRect = rect
        // The Dock: its own pile along its top.
        if let r = rect {
            if let d = dock, abs(d.windowMinX - Double(r.minX)) < 1, abs(d.windowMaxX - Double(r.maxX)) < 4, abs(d.edgeY - Double(r.minY) - 1.5) < 1 {
            } else {
                // The Dock's ends are rounded (about 16 pt): the snow follows them down and thins out.
                dock = Pile(windowID: -2, minX: Double(r.minX), maxX: Double(r.maxX), edgeY: Double(r.minY) + 1.5,
                            inset: 10, radius: 24, heightLimit: Self.windowLimit, dropsOffEnds: true)
                dock?.taper = 44
            }
            dock?.spans = [Double(r.minX)...Double(r.maxX)]
        } else { dock = nil }

        var seen = Set<Int>()
        for w in windows {
            guard w.frame.minY > max(topInset, menuBarHeight) + 4, w.frame.minY < size.height - 20 else { continue }
            seen.insert(w.number)
            let f = w.frame
            if let wp = windowPiles[w.number] {
                let old = wp.frame
                if old != f {
                    let moved = hypot(f.minX - old.minX, f.minY - old.minY)
                    if old.size == f.size && moved / snapshotGap < Self.flingSpeed {
                        // Carried along with the window.
                        let dx = Double(f.minX - old.minX), dy = Double(f.minY - old.minY)
                        wp.pile.originX += dx; wp.pile.windowMinX += dx; wp.pile.windowMaxX += dx; wp.pile.edgeY += dy
                        leaves.carry(windowID: w.number, dx: dx, dy: dy); sakura.carry(windowID: w.number, dx: dx, dy: dy)
                        // A shake: the window turns back sharply. Each sharp turn throws off most
                        // of the snow (a few shakes clear it); a steady drag keeps it.
                        let speed = abs(dx) / snapshotGap
                        let dir = speed > 160 ? (dx > 0 ? 1 : -1) : 0
                        if dir != 0 {
                            let last = windowMotion[w.number]
                            if let last, last.dir == -dir, time - last.time < 0.4 {
                                shake(wp.pile, fraction: min(0.85, 0.45 + speed / 2000), fling: CGVector(dx: dx * 4, dy: -40))
                                leaves.release(windowID: w.number, fling: dx * 4); sakura.release(windowID: w.number, fling: dx * 4)
                            }
                            windowMotion[w.number] = (dir, time)
                        }
                    } else if moved < 2 {
                        // Resized: the snow beyond the new ends slides off.
                        let p = makeWindowPile(w)
                        let keep = min(p.heights.count, wp.pile.heights.count)
                        if keep < wp.pile.heights.count {
                            let spill = Pile(windowID: 0, minX: 0, maxX: 0, edgeY: wp.pile.edgeY, inset: 0, radius: 0, heightLimit: nil, dropsOffEnds: true)
                            spill.originX = wp.pile.columnX(keep) - 2; spill.windowMinX = spill.originX; spill.windowMaxX = wp.pile.windowMaxX
                            spill.heights = Array(wp.pile.heights[keep...])
                            shake(spill, fraction: 1, fling: .zero)
                        }
                        for i in 0..<keep { p.heights[i] = wp.pile.heights[i] }
                        windowPiles[w.number] = (p, f); continue
                    } else {
                        // Dragged fast: the snow flies off.
                        shake(wp.pile, fraction: 1, fling: CGVector(dx: (f.minX - old.minX) * 8, dy: -60))
                        leaves.release(windowID: w.number, fling: Double(f.minX - old.minX) * 8)
                        sakura.release(windowID: w.number, fling: Double(f.minX - old.minX) * 8)
                        windowPiles[w.number] = (makeWindowPile(w), f); continue
                    }
                    windowPiles[w.number] = (wp.pile, f)
                }
            } else {
                windowPiles[w.number] = (makeWindowPile(w), f)
            }
        }
        for (num, wp) in windowPiles where !seen.contains(num) {
            shake(wp.pile, fraction: 1, fling: .zero)
            leaves.release(windowID: num, fling: 0); sakura.release(windowID: num, fling: 0)
            windowPiles[num] = nil; windowMotion[num] = nil
        }

        // Visible spans: a window top shows where no window in front covers it; the bottom of
        // the screen shows where no window reaches down and the Dock is not.
        for (idx, w) in windows.enumerated() {
            guard let wp = windowPiles[w.number] else { continue }
            wp.pile.spans = visibleSpans(minX: Double(w.frame.minX), maxX: Double(w.frame.maxX),
                                         y: Double(w.frame.minY) - 2, front: Array(windows.prefix(idx)))
        }
        var groundSpans = visibleSpans(minX: 0, maxX: Double(size.width), y: Double(size.height) - 2, front: windows)
        if let r = dockRect { groundSpans = subtract(groundSpans, Double(r.minX) - 4...Double(r.maxX) + 4) }
        ground.spans = groundSpans
        refreshPileList()
    }

    /// For tests: the deepest snow on a window's top.
    func windowPileMax(_ number: Int) -> Double { windowPiles[number]?.pile.heights.max() ?? 0 }

    private func makeWindowPile(_ w: SeenWindow) -> Pile {
        Pile(windowID: w.number, minX: Double(w.frame.minX), maxX: Double(w.frame.maxX), edgeY: Double(w.frame.minY),
             inset: Self.cornerInset, radius: Self.cornerRadius, heightLimit: Self.windowLimit, dropsOffEnds: true)
    }

    private func visibleSpans(minX: Double, maxX: Double, y: Double, front: [SeenWindow]) -> [ClosedRange<Double>] {
        var spans = [minX...maxX]
        for f in front where Double(f.frame.minY) <= y && Double(f.frame.maxY) >= y {
            spans = subtract(spans, Double(f.frame.minX)...Double(f.frame.maxX))
        }
        return spans
    }

    private func subtract(_ spans: [ClosedRange<Double>], _ cut: ClosedRange<Double>) -> [ClosedRange<Double>] {
        spans.flatMap { s -> [ClosedRange<Double>] in
            guard s.overlaps(cut) else { return [s] }
            var out: [ClosedRange<Double>] = []
            if s.lowerBound < cut.lowerBound { out.append(s.lowerBound...cut.lowerBound) }
            if cut.upperBound < s.upperBound { out.append(cut.upperBound...s.upperBound) }
            return out
        }
    }

    // MARK: Drawing data

    /// Sprite size per radius and streak factor, by depth.
    private static let spriteScale = [4.0, 3.4, 2.0]
    private static let streakScale = [0.55, 1.0, 1.4]

    /// Flakes grouped by the picture they use: far, middle, close, then glints and resting
    /// flakes (middle picture). Each depth has its own picture, layerTextures.
    func flakeInstances(settings s: Settings) -> [[SnowInstance]] {
        var groups = [[SnowInstance]](repeating: [], count: 4)
        let blizzard = s.effect == .blizzard
        for d in 0..<3 {
            for p in layers[d] {
                var a = p.alpha
                var sizeK = 1.0
                if s.overWindows != .all && !p.thrown {
                    let pt = CGPoint(x: p.x, y: p.y)
                    if windows.contains(where: { $0.frame.contains(pt) }) {
                        // WindowMask: with "a few faint flakes", a fixed 8% of flakes
                        // (by a hash of their sway) still show, at half alpha and 80% size.
                        let h = (abs(p.swingFreq) * 10007.3).truncatingRemainder(dividingBy: 1)
                        if s.overWindows == .few && h < 0.08 { a *= 0.5; sizeK = 0.8 } else { a = 0 }
                    }
                }
                guard a > 0.01 else { continue }
                let size = p.radius * Self.spriteScale[d] * sizeK
                var streak = SIMD2<Float>.zero
                if blizzard && p.fromSky {
                    // Each flake its own brightness; fast ones become motion streaks.
                    let f = (p.swingFreq * 137.3).truncatingRemainder(dividingBy: 1)
                    a *= f * 0.55 + 0.45
                    let speed = (p.vx * p.vx + p.vy * p.vy).squareRoot()
                    if speed > 90 {
                        let k = Self.streakScale[d]
                        let len = min(k * 36, k * (speed - 90) / 11)
                        streak = SIMD2(Float(p.vx * len / speed), Float(p.vy * len / speed))
                    }
                }
                let pos = SIMD2(Float(p.x + lead * p.vx), Float(p.y + lead * p.vy))
                groups[d].append(SnowInstance(position: pos, size: Float(size), alpha: Float(a), streak: streak))
                if p.glint > 0 {
                    groups[3].append(SnowInstance(position: pos, size: 9,
                                            alpha: Float(sin(p.glint * .pi * 4) * a), streak: .zero))
                }
            }
        }
        // Flakes resting on the snow, and glints.
        for pile in allPiles {
            for f in pile.settled {
                let x = pile.originX + f.offset
                guard let col = pile.column(at: x), pile.isVisible(x) else { continue }
                let top = pile.surfaceY(at: x) - pile.heights[col]
                let a = 1 - f.age / f.life
                groups[1].append(SnowInstance(position: SIMD2(Float(x), Float(top - f.radius * 0.4)),
                                        size: Float(f.radius * Self.spriteScale[1]), alpha: Float(a * 0.9), streak: .zero))
            }
            for g in pile.glints where pile.heights.indices.contains(g.column) {
                let x = pile.columnX(g.column)
                let top = pile.surfaceY(at: x) - pile.heights[g.column]
                let a = sin(.pi * g.age / g.life)
                groups[3].append(SnowInstance(position: SIMD2(Float(x), Float(top + 1)), size: Float(3 + a * 3), alpha: Float(a), streak: .zero))
            }
        }
        return groups
    }

    func pileVertices() -> [PileVertex] {
        var out: [PileVertex] = []
        for pile in allPiles { append(pile, to: &out) }
        return out
    }

    // Pile colours.
    private static let snowTop = SIMD4<Float>(1, 1, 1, 1)
    private static let snowDeep = SIMD4<Float>(0.8392, 0.8824, 0.9412, 1)
    private static let shadow = SIMD4<Float>(0.098, 0.1765, 0.3333, 1)

    /// Stable per-column grain, −1…1, so the surface is not perfectly smooth.
    private static func grain(_ i: Int, _ id: Int) -> Double {
        var z = UInt64(bitPattern: Int64(i &* 73_856_093 ^ id &* 19_349_663))
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double(UInt16(truncatingIfNeeded: z ^ (z >> 31))) / 32767.5 - 1
    }

    /// Each visible run becomes three strips, joined by degenerate triangles: a soft blue
    /// shadow under the edge, the body (white on top, bluer at the foot of deep snow) and a
    /// feathered top edge.
    private func append(_ pile: Pile, to out: inout [PileVertex]) {
        let h = pile.heights
        guard !h.isEmpty else { return }
        var cols: [(x: Float, base: Float, h: Double)] = []
        func emit(_ strip: [PileVertex]) {
            guard strip.count >= 4 else { return }
            if let last = out.last { out.append(last); out.append(strip[0]) }
            out += strip
        }
        func flush() {
            // : a visible stretch is drawn whole (a thin dusting stays one
            // continuous layer), and skipped only if none of it reaches 0.25 pt.
            guard cols.count >= 2, cols.contains(where: { $0.h >= 0.25 }) else { cols.removeAll(); return }
            var shadowStrip: [PileVertex] = [], body: [PileVertex] = [], edge: [PileVertex] = []
            for c in cols {
                let top = c.base - Float(c.h)
                let sa = Float(min(c.h / 2.5, 1) * 0.32)
                shadowStrip.append(PileVertex(color: Self.shadow * sa, position: SIMD2(c.x, c.base)))
                shadowStrip.append(PileVertex(color: .zero, position: SIMD2(c.x, c.base + 3.5)))
                let deep = Float(min(c.h / 9, 1))
                // Thin snow is a soft, half-see-through dusting, not a crisp white line.
                let thin = Float(min(c.h / 1.6, 1))
                body.append(PileVertex(color: Self.snowTop * thin, position: SIMD2(c.x, top)))
                body.append(PileVertex(color: (Self.snowTop + (Self.snowDeep - Self.snowTop) * deep) * thin, position: SIMD2(c.x, c.base + 0.5)))
                edge.append(PileVertex(color: .zero, position: SIMD2(c.x, top - 1.1)))
                edge.append(PileVertex(color: Self.snowTop * thin, position: SIMD2(c.x, top)))
            }
            emit(shadowStrip); emit(body); emit(edge)
            cols.removeAll()
        }
        for i in h.indices {
            let x = pile.columnX(i)
            // Smoothed 0.25 / 0.5 / 0.25, then a little grain.
            var hs = h[max(0, i - 1)] * 0.25 + h[i] * 0.5 + h[min(h.count - 1, i + 1)] * 0.25
            hs += Self.grain(i, pile.windowID) * 0.7 * min(hs / 4, 1)
            hs = max(0, hs)
            if !pile.isVisible(x) { flush(); continue }
            cols.append((Float(x), Float(pile.surfaceY(at: x)), hs))
        }
        flush()
    }

    func fogUniforms(settings s: Settings) -> FogUniforms {
        FogUniforms(viewSize: SIMD2(Float(size.width), Float(size.height)), time: Float(time), drift: Float(fogDrift),
                    level: Float(fogLevel), surge: surge, topInset: Float(topInset))
    }
}


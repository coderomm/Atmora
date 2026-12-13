import Foundation
import simd

/// every 1.1–2.8 s, a six-shell finale every 24–34 s, the New Year show with a 14-shell finale),
/// launch physics, burst placement away from
/// windows, shell weights and the colours. The burst patterns per shell type are
/// from the burst function: counts, speeds, lifetimes, damping and gravity.
/// "Rockets climb, open into stars and fade to glowing embers."
struct Fireworks {
    enum Shell: Int, CaseIterable { case peony, chrysanthemum, willow, palm, ring, crossette, crackle, strobe, pistil }
    static let weights: [Double] = [20, 16, 12, 8, 10, 10, 10, 7, 7]
    // Named colours.
    static let gold = SIMD3<Float>(1.0, 0.71, 0.278), white = SIMD3<Float>(0.933, 0.957, 1.0)
    static let red = SIMD3<Float>(1.0, 0.231, 0.184), green = SIMD3<Float>(0.302, 1.0, 0.447)
    static let blue = SIMD3<Float>(0.31, 0.49, 1.0), purple = SIMD3<Float>(0.706, 0.361, 1.0)
    static let orange = SIMD3<Float>(1.0, 0.549, 0.157)
    static let palettes: [[SIMD3<Float>]] = [[red], [green], [blue], [purple], [gold], [orange], [white],
                                             [red, white], [green, gold], [blue, white], [purple, gold], [red, gold]]

    enum Kind { case shell, star, spark, glitter, pop }
    struct Spark {
        var kind: Kind
        var x, y, vx, vy: Double
        var age = 0.0, life: Double
        var damp: Double            // speed kept per second
        var gravity: Double
        var color: SIMD3<Float>
        var size: Float
        var glitter = false, strobe = false
        var split = 0.0             // splits into four at this age (crossette)
        var crack = false           // crackles into pops when it burns out
        var trail: [SIMD2<Double>] = []
        var trailMax = 0
        var shell: Shell = .peony
        var palette = 0
        var seed = 0.0
    }
    struct Flash { var x, y: Double; var color: SIMD3<Float>; var age = 0.0; var life = 0.32; var radius: Double }
    struct Smoke { var x, y, vx, vy, radius: Double; var age = 0.0; var life: Double; var strength: Double }

    var sparks: [Spark] = []
    var flashes: [Flash] = []
    var smoke: [Smoke] = []
    var autoShow = true
    var amount = 0.6
    var rateScale = 1.0
    var reduceFlashing = false
    var isOn = false
    private var nextShell = 1.0
    private var finaleIn = 30.0
    private var showRemaining = 0.0
    private var queue: [(at: Double, x: Double, y: Double)] = []
    private var time = 0.0
    private var rng = SplitMix64(state: UInt64.random(in: 0...UInt64.max))

    var isActive: Bool { isOn || !sparks.isEmpty || !flashes.isEmpty || !smoke.isEmpty || !queue.isEmpty }

    /// "A one-minute show at midnight on New Year's Day".
    mutating func startNewYearShow() { showRemaining = 60 }

    /// "A firework opens where you click".
    mutating func launch(atX x: Double, y: Double, height: Double) { launchShell(toX: x, y: y, height: height) }

    mutating func step(dt: Double, wind: Double, width: Double, height: Double, topInset: Double,
                       clear: (Double, Double) -> Bool) {
        time += dt
        // Scheduling.
        if isOn && (autoShow || showRemaining > 0) {
            if showRemaining > 0 {
                let before = showRemaining
                showRemaining = max(0, showRemaining - dt)
                nextShell -= dt * 3
                if before > 6 && showRemaining <= 6 { schedule(14, gap: 0.18, width: width, height: height, topInset: topInset) }
            } else {
                nextShell -= dt * (amount + 0.5) * amount * rateScale
            }
            if nextShell <= 0 {
                let (x, y) = place(width: width, height: height, topInset: topInset, clear: clear)
                launchShell(toX: x, y: y, height: height)
                nextShell = rng.unit() * 1.7 + 1.1
            }
            finaleIn -= dt * amount
            if finaleIn <= 0 {
                schedule(6, gap: 0.22, width: width, height: height, topInset: topInset)
                finaleIn = rng.unit() * 10 + 24
            }
        }
        var k = 0
        while k < queue.count {
            if queue[k].at <= time {
                launchShell(toX: queue[k].x, y: queue[k].y, height: height)
                queue.remove(at: k)
            } else { k += 1 }
        }
        // Sparks.
        var born: [Spark] = []
        var i = 0
        while i < sparks.count {
            var p = sparks[i]
            p.age += dt
            let keep = pow(p.damp, dt)
            p.vx = p.vx * keep + wind * 0.25 * dt
            p.vy = p.vy * keep + p.gravity * dt
            p.x += p.vx * dt
            p.y += p.vy * dt
            if p.trailMax > 0 {
                p.trail.append(SIMD2(p.x, p.y))
                if p.trail.count > p.trailMax { p.trail.removeFirst(p.trail.count - p.trailMax) }
            }
            var dead = p.age >= p.life
            if p.kind == .shell && p.vy >= -20 {          // reached the top: burst
                burst(p)
                dead = true
            } else if p.split > 0 && p.age >= p.split {
                for a in 0..<4 {
                    let ang = Double(a) * .pi / 2 + p.seed
                    born.append(Spark(kind: .star, x: p.x, y: p.y, vx: cos(ang) * 90 + p.vx * 0.3, vy: sin(ang) * 90 + p.vy * 0.3,
                                      life: 0.7 + rng.unit() * 0.3, damp: 0.4, gravity: 50, color: p.color, size: 4.5,
                                      trailMax: 5))
                }
                dead = true
            } else if dead && p.crack {
                for _ in 0..<Int(rng.unit() * 3) + 3 {
                    let a = rng.unit() * 2 * .pi, s = rng.unit() * 40 + 20
                    born.append(Spark(kind: .pop, x: p.x, y: p.y, vx: cos(a) * s, vy: sin(a) * s, life: 0.12 + rng.unit() * 0.1,
                                      damp: 0.2, gravity: 0, color: Self.white, size: 7))
                }
            }
            if dead || p.y > height + 40 { sparks.swapAt(i, sparks.count - 1); sparks.removeLast(); continue }
            sparks[i] = p
            i += 1
        }
        sparks += born
        flashes = flashes.compactMap { var f = $0; f.age += dt; return f.age < f.life ? f : nil }
        smoke = smoke.compactMap { var s = $0
            s.age += dt; s.x += (s.vx + wind * 0.3) * dt; s.y += s.vy * dt
            return s.age < s.life ? s : nil
        }
    }

    private mutating func schedule(_ n: Int, gap: Double, width: Double, height: Double, topInset: Double) {
        let m = min(width * 0.14, 200)
        let y0 = max(height * 0.12, topInset + 30), y1 = max(height * 0.35, y0 + 1)
        for i in 0..<n where queue.count < 32 {
            queue.append((time + Double(i) * gap, m + (width - 2 * m) * rng.unit(), y0 + (y1 - y0) * rng.unit()))
        }
    }

    /// A burst point over the desktop, avoiding windows (16 tries), .
    private mutating func place(width: Double, height: Double, topInset: Double, clear: (Double, Double) -> Bool) -> (Double, Double) {
        let m = min(width * 0.12, 160)
        let y0 = max(height * 0.14, topInset + 40), y1 = max(height * 0.4, y0 + 1)
        var x = m + (width - 2 * m) * rng.unit(), y = y0 + (y1 - y0) * rng.unit()
        for _ in 0..<16 where !clear(x, y) {
            x = m + (width - 2 * m) * rng.unit()
            y = topInset + 30 + (max(height * 0.6, topInset + 31) - topInset - 30) * rng.unit()
        }
        return (x, y)
    }

    private mutating func pickShell() -> Shell {
        var r = rng.unit() * Self.weights.reduce(0, +)
        for (k, w) in Self.weights.enumerated() { r -= w; if r < 0 { return Shell(rawValue: k)! } }
        return .peony
    }

    private mutating func launchShell(toX x: Double, y: Double, height: Double) {
        guard sparks.count < 5000 else { return }
        let rise = max(height - y, 120)
        let x0 = x + rng.unit() * 80 - 40
        let vy = -(rise * 720).squareRoot()
        let t = (rise * 720).squareRoot() / 360
        var s = Spark(kind: .shell, x: x0, y: height, vx: (x - x0) / t, vy: vy, life: 10, damp: 1, gravity: 360,
                      color: Self.gold, size: 3.5, trailMax: 10)
        s.shell = pickShell()
        s.palette = Int(rng.unit() * Double(Self.palettes.count)) % Self.palettes.count
        sparks.append(s)
    }

    private mutating func burst(_ shell: Spark) {
        // from burst. Damping is given
        let pal = Self.palettes[shell.palette]
        func colour(_ i: Int) -> SIMD3<Float> { pal[i % pal.count] }
        func perSecond(_ d: Double) -> Double { pow(d, 60) }
        let standard = (damp: perSecond(0.9720642913612205), gravity: 95.0)
        let willow = (damp: perSecond(0.9639974142710154), gravity: 62.0)
        let palm = (damp: perSecond(0.9810158459758329), gravity: 120.0)
        let x = shell.x, y = shell.y
        func count(_ lo: Int, _ hi: Int) -> Int { lo + Int(rng.unit() * Double(hi - lo + 1)) }
        // A direction uniform over a sphere, seen from the front.
        func sphere() -> (Double, Double) {
            let c = rng.unit() * 2 - 1, phi = rng.unit() * 2 * .pi
            let r = (1 - c * c).squareRoot()
            return (r * cos(phi), c)
        }
        func add(_ dx: Double, _ dy: Double, speed: Double, life: Double, physics: (damp: Double, gravity: Double),
                 color: SIMD3<Float>, size: Float = 5.5, trail: Int = 4, glitter: Bool = false, strobe: Bool = false,
                 split: Double = 0, crack: Bool = false) {
            sparks.append(Spark(kind: .star, x: x, y: y, vx: dx * speed, vy: dy * speed, life: life, damp: physics.damp,
                                gravity: physics.gravity, color: color, size: size, glitter: glitter, strobe: strobe,
                                split: split, crack: crack, trailMax: trail, seed: rng.unit() * 6.28))
        }
        func peony(inner: Bool) {
            let speed = rng.unit() * 70 + 300
            for i in 0..<count(90, 115) {
                let (dx, dy) = sphere()
                add(dx, dy, speed: speed * (rng.unit() * 0.12 + 0.93), life: rng.unit() * 0.5 + 1.5, physics: standard,
                    color: inner ? colour(0) : colour(i))
            }
        }
        switch shell.shell {
        case .peony:
            peony(inner: false)
        case .chrysanthemum:
            let speed = rng.unit() * 60 + 300
            for i in 0..<count(85, 105) {
                let (dx, dy) = sphere()
                add(dx, dy, speed: speed * (rng.unit() * 0.12 + 0.93), life: rng.unit() * 0.6 + 1.9, physics: standard,
                    color: colour(i), size: 5, trail: 11, glitter: true)
            }
        case .willow:
            let speed = rng.unit() * 60 + 300
            for _ in 0..<count(70, 85) {
                let (dx, dy) = sphere()
                add(dx, dy, speed: speed * (rng.unit() * 0.13 + 0.92), life: rng.unit() * 1.5 + 4.0, physics: willow,
                    color: Self.gold, size: 4.5, trail: 18)
            }
        case .palm:
            let speed = rng.unit() * 40 + 290
            let n = count(7, 9)
            for i in 0..<n {
                // Fronds spread over the upper half, each with a little jitter; thrown up a bit.
                let a = Double(i) / Double(n - 1) * .pi + .pi + (rng.unit() * 0.2 - 0.1)
                sparks.append(Spark(kind: .star, x: x, y: y, vx: cos(a) * speed, vy: sin(a) * speed - 40,
                                    life: rng.unit() * 0.5 + 2.4, damp: palm.damp, gravity: palm.gravity,
                                    color: i % 2 == 0 ? Self.gold : colour(0), size: 8.8, trailMax: 20))
            }
        case .ring:
            // A ring in a randomly tilted plane, 64 stars.
            let speed = rng.unit() * 50 + 320
            let nx = rng.unit() * 2 - 1, ny = rng.unit() * 2 - 1, nz = rng.unit() * 0.6 + 0.4
            let n = simd_normalize(SIMD3(nx, ny, nz))
            let u = simd_normalize(abs(n.x) < 0.9 ? cross(n, SIMD3(1, 0, 0)) : cross(n, SIMD3(0, 1, 0)))
            let v = cross(n, u)
            for i in 0..<64 {
                let t = Double(i) / 64 * 2 * .pi
                let d = cos(t) * u + sin(t) * v
                add(d.x, d.y, speed: speed, life: rng.unit() * 0.4 + 1.6, physics: standard, color: colour(i))
            }
        case .crossette:
            let speed = rng.unit() * 40 + 260
            for i in 0..<count(14, 18) {
                let (dx, dy) = sphere()
                add(dx, dy, speed: speed, life: 2, physics: standard, color: colour(i), size: 6, trail: 6,
                    split: 0.55 + rng.unit() * 0.15)
            }
        case .crackle:
            let speed = rng.unit() * 40 + 260
            for _ in 0..<count(60, 75) {
                let (dx, dy) = sphere()
                add(dx, dy, speed: speed, life: rng.unit() * 0.55 + 0.6, physics: standard, color: Self.gold, size: 5, crack: true)
            }
        case .strobe:
            let speed = rng.unit() * 50 + 280
            let c = rng.unit() < 0.5 ? Self.white : colour(0)
            for _ in 0..<count(70, 85) {
                let (dx, dy) = sphere()
                add(dx, dy, speed: speed, life: rng.unit() * 0.6 + 2.2, physics: standard, color: c, size: 5.5, trail: 0, strobe: true)
            }
        case .pistil:
            peony(inner: true)
            let speed = rng.unit() * 30 + 120
            for _ in 0..<count(40, 55) {
                let (dx, dy) = sphere()
                add(dx, dy, speed: speed, life: rng.unit() * 0.4 + 1.4, physics: standard,
                    color: pal.count > 1 ? pal[1] : Self.gold, size: 5.5)
            }
        }
        // The flash (lasts 0.32 s, 200–280 pt across) and slow smoke.
        flashes.append(Flash(x: x, y: y, color: colour(0), life: 0.32, radius: (rng.unit() * 80 + 200) / 2))
        for _ in 0..<6 where smoke.count < 140 {
            smoke.append(Smoke(x: x + rng.unit() * 100 - 50, y: y + rng.unit() * 100 - 50, vx: rng.unit() * 12 - 6,
                               vy: -(rng.unit() * 20 + 30) * 0.2, radius: (rng.unit() * 50 + 100) / 2,
                               life: rng.unit() * 3 + 7, strength: rng.unit() * 0.02 + 0.025))
        }
    }

    // MARK: Drawing

    func glows(lead: Double, visible: (Double, Double) -> Float) -> [GlowInstance] {
        var out: [GlowInstance] = []
        out.reserveCapacity(sparks.count + flashes.count)
        for f in flashes {
            var a = Float(1 - f.age / f.life) * 0.55
            if reduceFlashing { a *= 0.3 }
            out.append(GlowInstance(center: SIMD2(Float(f.x), Float(f.y)), size: Float(f.radius * 2), white: 0, color: SIMD4(f.color * a, a)))
        }
        for p in sparks {
            let x = p.x + p.vx * lead, y = p.y + p.vy * lead
            let m = visible(x, y)
            guard m > 0.01 else { continue }
            let t = p.age / p.life
            var a = Float(t < 0.7 ? 1 : max(0, 1 - (t - 0.7) / 0.3)) * m
            if p.glitter && t > 0.5 { a *= Float(0.55 + 0.45 * sin(p.age * 40 + p.seed * 10)) }
            if p.strobe && t > 0.35 { a *= sin(p.age * 28 + p.seed * 7) > 0.2 ? 1 : 0.05 }
            // Burning down: the stars cool from white-hot through their colour to embers.
            let ember = Float(max(0, (t - 0.6) / 0.4))
            let c = p.color * (1 - ember * 0.45) + SIMD3<Float>(1, 0.45, 0.15) * ember * 0.45
            let size = p.kind == .pop ? p.size * Float(1 - t) + 2 : p.size * (1 - ember * 0.4)
            out.append(GlowInstance(center: SIMD2(Float(x), Float(y)), size: size * 3.4, white: p.kind == .shell ? 0.6 : 1,
                                    color: SIMD4(c * a, a)))
        }
        return out
    }

    func trails(visible: (Double, Double) -> Float) -> [TrailInstance] {
        var out: [TrailInstance] = []
        for p in sparks where p.trail.count > 1 {
            let t = Float(p.age / p.life)
            let base = Float(max(0, 1 - Double(t))) * (p.kind == .shell ? 0.6 : 0.5)
            for k in 1..<p.trail.count {
                let a0 = p.trail[k - 1], a1 = p.trail[k]
                let m = visible(a1.x, a1.y)
                guard m > 0.01 else { continue }
                let f = Float(k) / Float(p.trail.count) * base * m
                let c = (p.kind == .shell ? Self.gold : p.color) * f
                out.append(TrailInstance(p0: SIMD2(Float(a0.x), Float(a0.y)), p1: SIMD2(Float(a1.x), Float(a1.y)),
                                         color: SIMD4(c, f), width: p.kind == .shell ? 1.6 : 1.4 * Float(k) / Float(p.trail.count) + 0.4))
            }
        }
        return out
    }

    func smokeInstances() -> [GlowInstance] {
        smoke.map { s in
            let t = s.age / s.life
            let a = Float(s.strength * (t < 0.15 ? t / 0.15 : 1 - (t - 0.15) / 0.85))
            let c = SIMD3<Float>(0.62, 0.62, 0.66) * a
            return GlowInstance(center: SIMD2(Float(s.x), Float(s.y)), size: Float(s.radius * 2 * (1 + t * 0.8)), white: 0, color: SIMD4(c, a))
        }
    }
}

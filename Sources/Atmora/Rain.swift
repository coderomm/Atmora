import AppKit
import Foundation
import simd

/// `GlowInstance` (32 bytes) and `TrailInstance` (48 bytes) in the shader.
struct GlowInstance { var center: SIMD2<Float>; var size: Float; var white: Float; var color: SIMD4<Float> }
struct TrailInstance {
    var p0: SIMD2<Float>; var p1: SIMD2<Float>; var color: SIMD4<Float>
    var width: Float; var pad0: Float = 0; var pad1: Float = 0; var pad2: Float = 0
}

/// Rain : drops at three depths, splashes on window tops and the Dock, mist
/// along the bottom and lightning. Ported from Rain.step, spawn,
/// splash, mist, bolt; drawing from RainDrawing
/// with its colours, widths, alphas and streak lengths.
/// "Streaks down and splashes on window tops and the Dock."
struct Rain {
    struct Drop { var x, y, prevY, vx, vy: Double; var depth: Int; var endY, key: Double }
    struct Droplet { var x, y, vx, vy, age, life: Double }
    struct Impact { var x, y, age: Double }
    struct Mist { var x, y, radius, vx, alpha: Double }
    struct Bolt { var points: [SIMD2<Double>]; var ranges: [Range<Int>]; var x: Double; var age: Double }

    static let rate = [230.0, 240.0, 22.0]                                   // drops per second
    static let speed: [ClosedRange<Double>] = [560...700, 820...1000, 1150...1350]
    static let depthWind = [0.55, 1.0, 1.5]
    // Drawing (RainDrawing): streak length in seconds of travel, width, alpha, colour.
    static let streak = [1.0 / 42, 1.0 / 42, 1.0 / 28]
    static let width: [Float] = [0.8, 1.1, 2.4]
    static let alpha: [Float] = [0.22, 0.42, 0.16]
    static let colour: [SIMD3<Float>] = [SIMD3(0.784, 0.839, 0.91), SIMD3(0.808, 0.863, 0.933), SIMD3(0.839, 0.894, 0.961)]
    static let splashColour = SIMD3<Float>(0.839, 0.894, 0.961)
    static let mistColour = SIMD3<Float>(0.824, 0.863, 0.91)
    static let flashColour = SIMD3<Float>(0.788, 0.839, 1.0)
    static let cloudGlow = SIMD3<Float>(0.722, 0.784, 1.0)
    static let boltHalo = SIMD3<Float>(0.624, 0.714, 1.0)
    static let boltCore = SIMD3<Float>(0.949, 0.961, 1.0)

    var drops: [Drop] = []
    var droplets: [Droplet] = []
    var impacts: [Impact] = []
    var mist: [Mist] = []
    var bolt: Bolt?
    var isRaining = false
    var amount = 0.7
    var rateScale = 1.0
    var lightning = true
    var reduceFlashing = false
    private var carry = [0.0, 0.0, 0.0]
    var nextBolt = 6.0
    private var rng = SplitMix64(state: UInt64.random(in: 0...UInt64.max))

    var isActive: Bool { isRaining || !drops.isEmpty || !droplets.isEmpty || bolt != nil || mist.contains { $0.alpha > 0.002 } }

    /// One fixed step. `land` reports the snow/window surface a middle-depth drop reached.
    mutating func step(dt: Double, wind: Double, width: Double, height: Double, topInset: Double,
                       land: (Drop) -> Double?) {
        if isRaining { spawn(dt: dt, width: width, height: height, topInset: topInset) }
        var i = 0
        while i < drops.count {
            var d = drops[i]
            d.vx = wind * 2.4 * Self.depthWind[d.depth]
            d.prevY = d.y
            d.x += dt * d.vx
            d.y += dt * d.vy
            var keep = d.y <= d.endY && d.x >= -260 && d.x <= width + 260
            if keep && d.depth == 1, let top = land(d) {
                splash(x: d.x, y: top, vx: d.vx)
                keep = false
            }
            if keep { drops[i] = d; i += 1 } else { drops.swapAt(i, drops.count - 1); drops.removeLast() }
        }
        // Splash droplets: thrown up, pulled down hard.
        droplets = droplets.compactMap { var p = $0
            p.age += dt; p.vy += dt * 1500; p.x += dt * p.vx; p.y += dt * p.vy
            return p.age < p.life ? p : nil
        }
        impacts = impacts.compactMap { var p = $0; p.age += dt; return p.age < 0.12 ? p : nil }
        stepMist(dt: dt, wind: wind, width: width, height: height)
        if var b = bolt {
            b.age += dt
            bolt = b.age > 0.8 ? nil : b
        }
        if isRaining && lightning {
            nextBolt -= dt
            if nextBolt <= 0 {
                makeBolt(width: width, height: height, topInset: topInset)
                nextBolt = rng.unit() * 10 + 8
            }
        }
    }

    private mutating func spawn(dt: Double, width: Double, height: Double, topInset: Double) {
        for depth in 0..<3 {
            carry[depth] += dt * Self.rate[depth] * amount * rateScale
            while carry[depth] >= 1 {
                carry[depth] -= 1
                guard drops.count < 2000 else { continue }
                // Far drops stop part way down (they are further away); the rest run off the bottom.
                let endY = depth == 0 ? height * 0.45 + (height - height * 0.45) * rng.unit() : height + 60
                let y = (topInset + 40) * rng.unit() - 40
                let s = Self.speed[depth]
                drops.append(Drop(x: (width + 440) * rng.unit() - 220, y: y, prevY: y, vx: 0,
                                  vy: s.lowerBound + (s.upperBound - s.lowerBound) * rng.unit(),
                                  depth: depth, endY: endY, key: rng.unit()))
            }
        }
    }

    private mutating func splash(x: Double, y: Double, vx: Double) {
        let n = Int(rng.unit() * 4) + 3
        for _ in 0..<n where droplets.count < 3000 {
            droplets.append(Droplet(x: x, y: y - 1, vx: vx * 0.1 + rng.unit() * 220 - 110,
                                    vy: -(rng.unit() * 150 + 110), age: 0, life: rng.unit() * 0.16 + 0.18))
        }
        if impacts.count < 400 { impacts.append(Impact(x: x, y: y, age: 0)) }
    }

    private mutating func stepMist(dt: Double, wind: Double, width: Double, height: Double) {
        if mist.isEmpty {
            guard isRaining else { return }
            for i in 0..<7 {
                mist.append(Mist(x: width * ((rng.unit() * 0.6 + 0.2 + Double(i)) / 7), y: height - (rng.unit() * 50 + 10),
                                 radius: rng.unit() * 100 + 120, vx: rng.unit() * 12 - 6, alpha: 0))
            }
        }
        let target = isRaining ? min(amount / 0.7, 1) * 0.1 : 0
        let k = min(dt / 3, 1)
        for i in mist.indices {
            mist[i].alpha += k * (target - mist[i].alpha)
            if !isRaining && mist[i].alpha < 0.002 { mist[i].alpha = 0 }
            mist[i].x += dt * (wind * 0.1 + mist[i].vx)
            let r = mist[i].radius
            if mist[i].x < -r { mist[i].x += width + 2 * r }
            if mist[i].x > width + r { mist[i].x -= width + 2 * r }
            mist[i].y = height - 30
        }
    }

    /// A jagged bolt from the top with a few forks (midpoint displacement).
    private mutating func makeBolt(width: Double, height: Double, topInset: Double) {
        let lo = min(width * 0.5, 180), hi = max(width - 180, width * 0.5)
        let x0 = lo + (hi - lo) * rng.unit()
        var points: [SIMD2<Double>] = []
        var ranges: [Range<Int>] = []
        func path(from a: SIMD2<Double>, to b: SIMD2<Double>, rough: Double, depth: Int) {
            var pts = [a, b]
            var r = rough
            for _ in 0..<depth {
                var next: [SIMD2<Double>] = [pts[0]]
                for j in 1..<pts.count {
                    let m = (pts[j - 1] + pts[j]) / 2
                    // : the midpoint moves by rough·(u − ½) across and
                    // ½·rough·(u − ½) along, and the roughness halves each level.
                    let ox = r * (rng.unit() - 0.5), oy = 0.5 * r * (rng.unit() - 0.5)
                    next.append(SIMD2(m.x + ox, m.y + oy))
                    next.append(pts[j])
                }
                pts = next
                r *= 0.5
            }
            let start = points.count
            points += pts
            ranges.append(start..<points.count)
        }
        let top = SIMD2(x0, topInset)
        let end = SIMD2(x0 + rng.unit() * 320 - 160, topInset + (height - topInset) * (0.45 + 0.25 * rng.unit()))
        path(from: top, to: end, rough: 150, depth: 7)
        let main = ranges[0]
        let forks = Int(rng.unit() * 3) + 2
        for _ in 0..<forks {
            let n = main.count
            let i = main.lowerBound + Int(Double(n) * 0.15) + Int(rng.unit() * Double(Int(Double(n) * 0.55)))
            let a = points[min(i, main.upperBound - 1)]
            let dx = (rng.unit() * 110 + 60) * (rng.unit() < 0.5 ? -1 : 1)
            path(from: a, to: SIMD2(a.x + dx, a.y + abs(dx) * (0.8 + 0.6 * rng.unit())), rough: 60, depth: 5)
        }
        bolt = Bolt(points: points, ranges: ranges, x: x0, age: 0)
    }

    /// Bolt brightness: four return strokes, each flashing to its peak and
    /// dying away as e^(-22 t); the brightest stroke at any moment wins. Reduce Motion: ×0.3.
    static let strokes: [(start: Double, peak: Double)] = [(0, 1), (0.09, 0.85), (0.21, 0.65), (0.36, 0.45)]
    static func brightness(age: Double) -> Double {
        var v = 0.0
        for s in strokes where age >= s.start { v = max(v, exp((age - s.start) * -22) * s.peak) }
        return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? v * 0.3 : v
    }

    // MARK: Drawing

    func trails(lead: Double, visible: (Double, Double, Int) -> Float) -> [TrailInstance] {
        var out: [TrailInstance] = []
        out.reserveCapacity(drops.count + 400)
        for d in drops {
            let x = d.x + lead * d.vx, y = d.y + lead * d.vy
            let m = visible(x, y, d.depth)
            guard m > 0.003 else { continue }
            let len = Self.streak[d.depth]
            let a = Self.alpha[d.depth] * m
            let c = Self.colour[d.depth] * a
            out.append(TrailInstance(p0: SIMD2(Float(x - d.vx * len), Float(y - d.vy * len)), p1: SIMD2(Float(x), Float(y)),
                                     color: SIMD4(c, a), width: Self.width[d.depth]))
        }
        // Impact rings: a flat mark that widens and fades in 0.12 s.
        for p in impacts {
            let t = Float(p.age / 0.12)
            let w = t * 9 + 3, a = (1 - t) * 0.6
            out.append(TrailInstance(p0: SIMD2(Float(p.x) - w / 2, Float(p.y)), p1: SIMD2(Float(p.x) + w / 2, Float(p.y)),
                                     color: SIMD4(Self.splashColour * a, a), width: 1.2))
        }
        if let b = bolt {
            let br = Float(Self.brightness(age: b.age))
            if br > 0.2 {
                for (k, r) in b.ranges.enumerated() {
                    let w: Float = k == 0 ? 2.4 : 1.1
                    for i in r.dropFirst() {
                        let p0 = SIMD2<Float>(Float(b.points[i - 1].x), Float(b.points[i - 1].y))
                        let p1 = SIMD2<Float>(Float(b.points[i].x), Float(b.points[i].y))
                        // Like everything else, the bolt stays behind windows (RainDrawing masks it).
                        let m = visible(Double(p0.x + p1.x) / 2, Double(p0.y + p1.y) / 2, 1)
                        guard m > 0.003 else { continue }
                        let ha = br * 0.35 * m, ca = br * m
                        out.append(TrailInstance(p0: p0, p1: p1, color: SIMD4(Self.boltHalo * ha, ha), width: w * 4))
                        out.append(TrailInstance(p0: p0, p1: p1, color: SIMD4(Self.boltCore * ca, ca), width: w))
                    }
                }
            }
        }
        return out
    }

    func droplets(visible: (Double, Double) -> Float) -> [GlowInstance] {
        droplets.compactMap { p in
            let m = visible(p.x, p.y)
            let a = Float(1 - p.age / p.life) * 0.8 * m
            guard a > 0.003 else { return nil }
            return GlowInstance(center: SIMD2(Float(p.x), Float(p.y)), size: 3.2, white: 0, color: SIMD4(Self.splashColour * a, a))
        }
    }

    func mistInstances() -> [GlowInstance] {
        mist.compactMap { m in
            guard m.alpha > 0.002 else { return nil }
            let a = Float(m.alpha)
            return GlowInstance(center: SIMD2(Float(m.x), Float(m.y)), size: Float(m.radius * 2), white: 0, color: SIMD4(Self.mistColour * a, a))
        }
    }

    /// The screen flash and the glow in the clouds where the bolt starts.
    func flash(width: Double, height: Double, topInset: Double) -> [GlowInstance] {
        guard let b = bolt else { return [] }
        var f = 0.22 * exp(-6 * b.age)
        if reduceFlashing { f *= 0.3 }
        guard f > 0.003 else { return [] }
        let fa = Float(f)
        let ga = Float(min(Self.brightness(age: b.age) * 0.7, 1))
        return [
            GlowInstance(center: SIMD2(Float(width / 2), Float(height / 2)), size: Float(max(width, height) * 2.2), white: 0,
                         color: SIMD4(Self.flashColour * fa, fa)),
            GlowInstance(center: SIMD2(Float(b.x), Float(topInset + 60)), size: 560, white: 0,
                         color: SIMD4(Self.cloudGlow * ga, ga)),
        ]
    }
}

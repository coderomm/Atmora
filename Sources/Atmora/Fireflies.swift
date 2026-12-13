import Foundation
import simd

/// Fireflies : "Drift low over the screen, flashing now and then. Keep the
/// pointer still for a moment: the fireflies gather round it, then slowly start flashing
/// together." Fields (x, y, vx, vy, depth, doubleFlash, basePeriod, period,
/// clock, seed, circleRadius, circleAngle, glow; stillTime, sharedClock, gathering); the
/// `fireflyFragment` (a pale centre, a yellow-green core and a soft halo).
struct Fireflies {
    // from Fireflies.step, spawn, count and
    // the flash shape.
    struct Fly {
        var x, y, vx, vy: Double
        var depth: Double            // 0.5…1.05 far, 1.15…1.5 close
        var doubleFlash: Bool
        var basePeriod, period, clock, seed: Double
        var circleRadius, circleAngle: Double
        var glow = 0.0
    }
    var flies: [Fly] = []
    var isOn = false
    var amount = 0.7
    var rateScale = 1.0
    private var time = 0.0
    private var stillTime = 0.0
    private var gathering = false
    private var gatherPoint = SIMD2<Double>(0, 0)
    private var sharedClock = 0.0
    private var lastPointer: SIMD2<Double>?
    private var rng = SplitMix64(state: UInt64.random(in: 0...UInt64.max))

    var isActive: Bool { isOn || !flies.isEmpty }

    private mutating func make(width: Double, height: Double) -> Fly {
        let double = rng.unit() < 0.3
        let base = rng.unit() * (double ? 1.5 : 2.5) + (double ? 6.0 : 4.5)
        let near = rng.unit() >= 0.18
        let depth = rng.unit() * (near ? 0.55 : 0.35) + (near ? 0.5 : 1.15)
        return Fly(x: width * rng.unit(), y: height * (rng.unit() * 0.5 + 0.38), vx: 0, vy: 0, depth: depth,
                   doubleFlash: double, basePeriod: base, period: base, clock: (base - 0.8) * rng.unit() + 0.8,
                   seed: rng.unit() * 500, circleRadius: rng.unit() * 60 + 30, circleAngle: rng.unit() * 2 * .pi)
    }

    /// The flash over one period: a single slow pulse, or two quick ones 1.7 s apart.
    static func flash(_ t: Double, double: Bool) -> Double {
        func pulse(_ t: Double, rise: Double, hold: Double, fall: Double) -> Double {
            guard t >= 0, t < rise + hold + fall else { return 0 }
            if t < rise { let v = t / rise; return v * v }
            if t < rise + hold { return 1 }
            let v = 1 - (t - rise - hold) / fall
            return v * v
        }
        if !double { return pulse(t, rise: 0.12, hold: 0.45, fall: 0.35) }
        return max(pulse(t, rise: 0.07, hold: 0.12, fall: 0.2), pulse(t - 1.7, rise: 0.07, hold: 0.12, fall: 0.2))
    }

    mutating func step(dt: Double, wind: Double, width: Double, height: Double, topInset: Double, pointer: SIMD2<Double>?) {
        time += dt
        let target = isOn ? min(60, Int((amount * 48 + 12) * min(1, max(0.5, rateScale)))) : 0
        while flies.count < target { flies.append(make(width: width, height: height)) }
        // Extra ones leave while dark.
        if flies.count > target, let k = flies.firstIndex(where: { $0.glow < 0.01 }) { flies.remove(at: k) }

        // A pointer at rest (under 30 pt/s) for 0.75 s draws them in, for up to 45 s.
        var speed = Double.infinity
        if let p = pointer, let last = lastPointer, dt > 0 { speed = simd_length(p - last) / dt }
        lastPointer = pointer
        if pointer != nil && speed < 30 { stillTime += dt } else { stillTime = 0 }
        gathering = pointer != nil && stillTime >= 0.75 && stillTime < 45.75
        if gathering, let p = pointer { gatherPoint = p }
        if gathering { sharedClock = (sharedClock + dt).truncatingRemainder(dividingBy: 5.6) }
        let damp = exp(-1.6 * dt)

        for i in flies.indices {
            var f = flies[i]
            if gathering {
                // Flashing together: the period eases to 5.6 s and the clock is pulled into step.
                f.period += dt * (5.6 - f.period) * 0.5
                let d = sharedClock - f.clock
                f.clock += dt * (d - f.period * (d / f.period).rounded(.towardZero)) * 0.35
            } else {
                f.period += dt * (f.basePeriod - f.period) * 0.03
            }
            f.clock = (f.clock + dt).truncatingRemainder(dividingBy: f.period)
            if f.clock < 0 { f.clock += f.period }
            f.glow = Self.flash(f.clock, double: f.doubleFlash)
            // Where it heads: a slow wander low on the screen, or round the resting pointer.
            let tx: Double, ty: Double
            if !gathering {
                let a = f.seed + time * 0.04, b = f.seed + 50 + time * 0.05
                tx = width * (0.5 + 0.25 * sin(a * 2.1) + 0.15 * sin(a * 3.7 + 1.3) + 0.1 * sin(a * 5.3 + 2.9))
                ty = height * ((0.5 + 0.25 * sin(b * 2.1) + 0.15 * sin(b * 3.7 + 1.3) + 0.1 * sin(b * 5.3 + 2.9)) * 0.5 + 0.38)
            } else {
                f.circleAngle += dt * 0.6
                tx = gatherPoint.x + f.circleRadius * cos(f.circleAngle)
                ty = gatherPoint.y + f.circleRadius * sin(f.circleAngle * 1.3) * 0.6
            }
            let k = gathering ? 1.4 : 0.25
            var vy = f.vy + dt * (k * (ty - f.y) + rng.unit() * 80 - 40)
            if !f.doubleFlash && f.glow > 0.05 { vy -= dt * f.glow * 90 }      // rises as it flashes
            var vx = damp * (f.vx + dt * (k * (tx - f.x) + rng.unit() * 80 - 40))
            vy *= damp
            let cap = gathering ? 90.0 : 42.0, v = (vx * vx + vy * vy).squareRoot()
            if v > cap { vx *= cap / v; vy *= cap / v }
            f.vx = vx; f.vy = vy
            f.y = max(topInset + 10, min(height - 4, f.y + dt * vy))
            f.x = max(-20, min(width + 20, f.x + dt * vx))
            flies[i] = f
        }
    }

    func instances(visible: (Double, Double, Int) -> Float) -> [GlowInstance] {
        flies.compactMap { f in
            let close = f.depth > 1.1
            let m = visible(f.x, f.y, close ? 2 : 1)
            let a = Float(0.1 + 0.9 * f.glow) * m
            guard a > 0.01 else { return nil }
            let size = Float(f.depth) * (close ? 30 : 14)
            return GlowInstance(center: SIMD2(Float(f.x), Float(f.y)), size: size, white: close ? 1 : 0, color: SIMD4(1, 1, 1, a))
        }
    }
}

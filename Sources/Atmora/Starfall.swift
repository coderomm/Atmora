import Foundation
import simd

/// Starfall : "Shooting stars cross the sky and burst on your windows."
/// Fields (meteors with magnitude, isFireball, tint, bornOverWindow, trains;
/// sparks; flashes; nextShower; showStars). Launch and timing are (,
///); the burst sparks are designed. The twinkling stars
/// are the aurora shader's night sky.
struct Starfall {
    struct Meteor {
        var x, y, vx, vy: Double
        var age = 0.0, life: Double
        var magnitude: Double
        var isFireball: Bool
        var tint: SIMD3<Float>
        var train: [SIMD2<Double>] = []
        var bornOverWindow = false
    }
    struct Spark {
        var x, y, vx, vy: Double; var age = 0.0, life: Double; var color: SIMD3<Float>; var size: Float
        var gravity = 330.0, drag = 1.4
    }
    struct Flash { var x, y: Double; var age = 0.0; var life = 0.3; var color: SIMD3<Float>; var radius = 110.0 }

    var meteors: [Meteor] = []
    var sparks: [Spark] = []
    var flashes: [Flash] = []
    var isOn = false
    var amount = 0.7
    var rateScale = 1.0
    var densityScale = 1.0
    var showStars = true
    private(set) var starLevel = 0.0
    private var nextShower = 25.0
    private var queue: [Double] = []         // shower meteors still to come (times)
    private var time = 0.0
    private var rng = SplitMix64(state: UInt64.random(in: 0...UInt64.max))

    var isActive: Bool { isOn || !meteors.isEmpty || !sparks.isEmpty || starLevel > 0 }

    /// "Click for a shooting star": one streaks through towards the point.
    ///: the meteor starts up to 520 pt back along its path (from the radiant above
    /// the top right corner) and runs 60 pt past the point.
    mutating func call(toX x: Double, y: Double, width: Double, height: Double, topInset: Double) {
        let d = SIMD2(x - 1.18 * width, y + 0.4 * height)
        let len = simd_length(d)
        let back = len < 1 ? 0.8 : min(len * 0.8, 520)
        let u = d / max(len, 1)
        launch(x: x - u.x * back, y: y - u.y * back, path: back + 60, width: width, height: height)
    }

    ///: a random point in the sky (x 15–105% of the width, y from the top inset to
    /// 42% down), retried to avoid starting over a window.
    private mutating func launchRandom(width: Double, height: Double, topInset: Double, windowAt: (Double, Double) -> Bool) {
        let yMax = max(height * 0.42, topInset + 1)
        var x = 0.0, y = 0.0
        for _ in 0..<8 {
            x = width * 0.15 + rng.unit() * width * 0.9
            y = topInset + rng.unit() * (yMax - topInset)
            if !windowAt(x, y) { break }
        }
        launch(x: x, y: y, path: 0, width: width, height: height)
    }

    /// Meteor launch : ordinary meteors at 1500–2600 pt/s
    /// living max(path / speed, 0.25–0.7 s); 10% fireballs at 800–1100 pt/s, magnitude 2,
    /// at least 1.3–1.9 s; heading down and left, towards (x − 1.18·width, y + 0.4·height).
    private mutating func launch(x: Double, y: Double, path: Double, width: Double, height: Double) {
        guard meteors.count < 24 else { return }
        let fireball = rng.unit() < 0.1
        var dir = SIMD2(x - 1.18 * width, y + 0.4 * height)
        dir /= max(simd_length(dir), 1)
        let speed: Double, life: Double, magnitude: Double
        if fireball {
            speed = rng.unit() * 300 + 800
            life = max(path / speed, rng.unit() * 0.6 + 1.3)
            magnitude = 2
        } else {
            speed = rng.unit() * 1100 + 1500
            life = max(path / speed, rng.unit() * 0.45 + 0.25)
            magnitude = rng.unit() * 0.6 + 0.6
        }
        let tints: [SIMD3<Float>] = [SIMD3(0.85, 0.92, 1), SIMD3(0.75, 0.95, 0.9), SIMD3(1, 0.93, 0.8)]
        meteors.append(Meteor(x: x, y: y, vx: dir.x * speed, vy: dir.y * speed, life: life,
                              magnitude: magnitude, isFireball: fireball,
                              tint: fireball ? SIMD3(1, 0.72, 0.38) : tints[Int(rng.unit() * 3) % 3]))
    }

    mutating func step(dt: Double, width: Double, height: Double, topInset: Double, windowAt: (Double, Double) -> Bool) {
        time += dt
        starLevel = isOn && showStars ? min(1, starLevel + dt / 3) : max(0, starLevel - dt / 2)
        if isOn {
            // A sporadic meteor: chance dt × amount × 0.45 per step (about one every 3 s at 0.7).
            if rng.unit() < dt * amount * 0.45 * rateScale * densityScale {
                launchRandom(width: width, height: height, topInset: topInset, windowAt: windowAt)
            }
            // Showers of 3–6 meteors 0.25–0.7 s apart, every 18–32 s (sooner when amount is high).
            nextShower -= dt * rateScale * max(amount / 0.7, 0.2)
            if nextShower <= 0 {
                var t = time
                for _ in 0..<Int(rng.unit() * 3 + 3) where queue.count < 16 {
                    queue.append(t); t += rng.unit() * 0.45 + 0.25
                }
                nextShower = rng.unit() * 14 + 18
            }
        }
        while let k = queue.firstIndex(where: { $0 <= time }) {
            queue.remove(at: k)
            if isOn { launchRandom(width: width, height: height, topInset: topInset, windowAt: windowAt) }
        }
        var i = 0
        while i < meteors.count {
            var m = meteors[i]
            m.age += dt
            m.x += m.vx * dt; m.y += m.vy * dt
            m.train.append(SIMD2(m.x, m.y))
            let keep = m.isFireball ? 26 : 10
            if m.train.count > keep { m.train.removeFirst(m.train.count - keep) }
            //: an ordinary meteor bursts on the first window it reaches (not one it was
            // born over) or at the bottom of the screen; a fireball flies on, shedding sparks,
            // and ends in a big flash.
            if m.age <= dt { m.bornOverWindow = windowAt(m.x, m.y) }
            let over = windowAt(m.x, m.y)
            if !over { m.bornOverWindow = false }
            var burst = false
            if !m.isFireball && ((over && !m.bornOverWindow) || m.y >= height - 2) { burst = true }
            if m.isFireball && rng.unit() < dt * 0.55 * 60 && sparks.count < 900 {
                sparks.append(Spark(x: m.x, y: m.y, vx: m.vx * 0.55 + rng.range(-70, 140), vy: m.vy * 0.55 + rng.range(-70, 140),
                                    life: rng.unit() * 0.3 + 0.25, color: m.tint, size: Float(rng.unit() * 0.5 + 0.6),
                                    gravity: 300, drag: 3))
            }
            let gone = m.age >= m.life || m.x < -300 || m.y > height + 300
            if burst {
                //: a flash of magnitude × 110 and 22–33 sparks all round.
                if flashes.count < 16 { flashes.append(Flash(x: m.x, y: m.y, color: m.tint, radius: m.magnitude * 110)) }
                for _ in 0..<Int(rng.unit() * 11 + 22) where sparks.count < 900 {
                    let a = rng.unit() * 2 * .pi, sp = rng.unit() * 210 + 50
                    sparks.append(Spark(x: m.x, y: m.y, vx: sp * cos(a) + m.vx * 0.06, vy: sp * sin(a) - 60 + m.vy * 0.02,
                                        life: rng.unit() * 0.6 + 0.5, color: m.tint, size: Float(rng.unit() * 0.6 + 1)))
                }
            } else if gone && m.isFireball && flashes.count < 16 {
                flashes.append(Flash(x: m.x, y: m.y, color: m.tint, radius: 150))
            }
            if burst || gone { meteors.swapAt(i, meteors.count - 1); meteors.removeLast(); continue }
            meteors[i] = m
            i += 1
        }
        sparks = sparks.compactMap { var p = $0
            p.age += dt; p.vy += p.gravity * dt
            let k = exp(-p.drag * dt); p.vx *= k; p.vy *= k
            p.x += p.vx * dt; p.y += p.vy * dt
            return p.age < p.life ? p : nil
        }
        flashes = flashes.compactMap { var f = $0; f.age += dt; return f.age < f.life ? f : nil }
    }

    func trails(visible: (Double, Double) -> Float) -> [TrailInstance] {
        var out: [TrailInstance] = []
        for m in meteors where m.train.count > 1 {
            let fade = Float(min(1, (m.life - m.age) / 0.3, m.age / 0.08))
            for k in 1..<m.train.count {
                let a = m.train[k - 1], b = m.train[k]
                let v = visible(b.x, b.y)
                guard v > 0.01 else { continue }
                let f = pow(Float(k) / Float(m.train.count), 1.6) * fade * v * Float(min(1, m.magnitude))
                let w = Float(m.magnitude) * (0.6 + 2.0 * Float(k) / Float(m.train.count))
                out.append(TrailInstance(p0: SIMD2(Float(a.x), Float(a.y)), p1: SIMD2(Float(b.x), Float(b.y)),
                                         color: SIMD4(m.tint * f, f), width: w))
            }
        }
        return out
    }

    func glows(visible: (Double, Double) -> Float) -> [GlowInstance] {
        var out: [GlowInstance] = []
        for m in meteors {
            let v = visible(m.x, m.y)
            guard v > 0.01 else { continue }
            let a = Float(min(1, (m.life - m.age) / 0.3, m.age / 0.08)) * v
            out.append(GlowInstance(center: SIMD2(Float(m.x), Float(m.y)), size: Float(m.magnitude * 16), white: 1, color: SIMD4(m.tint * a, a)))
        }
        for f in flashes {
            let a = Float(1 - f.age / f.life) * 0.7
            out.append(GlowInstance(center: SIMD2(Float(f.x), Float(f.y)), size: Float(f.radius * 0.64), white: 1, color: SIMD4(f.color * a, a)))
        }
        for p in sparks {
            let a = Float(1 - p.age / p.life)
            out.append(GlowInstance(center: SIMD2(Float(p.x), Float(p.y)), size: p.size * 4, white: 1, color: SIMD4(p.color * a, a)))
        }
        return out
    }
}

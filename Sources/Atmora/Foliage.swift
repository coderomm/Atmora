import Foundation
import simd

/// `FoliageInstance` in the shader (96 bytes).
struct FoliageInstance {
    var center: SIMD2<Float>
    var axisX: SIMD2<Float>
    var axisY: SIMD2<Float>
    var axisN: SIMD2<Float>
    var cell: SIMD4<Float>
    var light: SIMD4<Float>
    var view: SIMD4<Float>
    var look: SIMD4<Float>
}

///. Dimensionless:
/// u along the chord, v across it, spin w, orientation (c, s).
struct FallingPlate {
    var u = 0.0, v = -0.5, c = 1.0, s = 0.0, w = 0.0
    var mass: Double, massAlong: Double, massAcross: Double, inertia: Double

    init(mass: Double, aspect: Double) {
        self.mass = mass
        massAlong = mass + 0.015625
        massAcross = mass + 1.0
        inertia = mass * aspect * 1.015625 * 0.25 + 0.121124267578125
    }

    mutating func step(_ dt: Double) {
        let v2 = max(u * u + v * v, 1e-12), speed = max(v2.squareRoot(), 1e-6)
        let drag = speed * (1.4 - (u * u - v * v) / v2) / .pi
        let circulation = (w * 2 * .pi - 1.2 * u * v / speed) / .pi
        let du = (massAcross * v * w - circulation * v - mass * s - drag * u) / massAlong
        let dv = (-massAlong * u * w + circulation * u - mass * c - drag * v) / massAcross
        let dw = (-0.984375 * u * v - w * (abs(w) * 0.2 + 0.2)) / inertia
        u += du * dt; v += dv * dt; w += dw * dt
        let a = w * dt, ca = cos(a), sa = sin(a)
        (c, s) = (c * ca - s * sa, s * ca + c * sa)
        let n = max((c * c + s * s).squareRoot(), 1e-9); c /= n; s /= n
        if !(u.isFinite && v.isFinite && w.isFinite) || abs(w) > 40 || abs(u) + abs(v) > 40 {
            u = 0; v = -0.5; w = 0; c = 1; s = 0
        }
    }

    /// Velocity in the fall plane (horizontal, vertical-up), dimensionless.
    var planeVelocity: (Double, Double) { (u * c - v * s, u * s + v * c) }
}

/// Autumn leaves and cherry blossom (Leaves / `Sakura`).
/// : leaf constructor and petal constructor
/// (sizes and cruise speeds by depth, plate masses, terminal speeds, heading, spin, spiral),
/// flight (plate in scaled time, soft speed cap, heading projection, spiral),
/// Leaves.step (air toward wind and eddies, gusts decaying, pointer push, landing),
/// spawners / (rates by depth, bands beyond the sides, upwind entry),
/// gusts, blossom showers, and resting (slide, life).
struct Foliage {
    enum Kind { case leaves, sakura }
    enum Fall { case flutter, tumble, spiral }
    struct Picture { let cell: SIMD4<Float>; let aspect: Double }

    struct Item {
        var x, y, vx, vy: Double
        var plate: FallingPlate
        var fall: Fall
        var unit, timeScale, cruise: Double
        var air = 0.0, gust = 0.0
        var yaw, yawRate, radius, spiralFall: Double
        var bank = 0.5, heading = 0.0, elevation = 0.8
        var size: Double
        var picture: Int
        var mirrored: Bool
        var cup, curl, tone: Double
        var depth: Int
        var petal: Bool
        var kicked = false
    }
    /// A leaf or petal at rest:
    /// over 0.4 s it eases from its falling pitch to lying flat (face up or down) and its view
    /// tilt to 0.42–0.62; it rocks at 19 rad/s for 1.2 s and slides to a stop at 110 pt/s².
    struct Resting {
        var x, y: Double
        var windowID: Int
        var item: Item
        var life: Double
        var yaw: Double
        var slide: Double
        var settle = 0.0, age = 0.0
        var pitchFrom = 0.0, pitchTo = 0.0
        var elevFrom = 0.8, elevTo = 0.5
        var wobble = 0.0
    }

    // Tables by depth (far, middle, close).
    static let leafSize = [8.0...12.0, 15.0...26.0, 30.0...40.0]
    static let leafCruise = [45.0...66.0, 82.0...124.0, 130.0...170.0]
    static let leafRate = [5.2, 6.7, 0.31]
    static let petalSize = [4.0...6.5, 10.0...15.0, 20.0...28.0]
    static let petalCruise = [24.0...41.0, 43.0...69.0, 78.0...106.0]
    static let petalRate = [11.4, 20.5, 0.78]
    static let depthWind = [0.55, 1.0, 1.5]

    var kind: Kind
    var isFalling = false
    var amount = 0.7
    var rateScale = 1.0
    private(set) var items: [Item] = []
    private(set) var resting: [Resting] = []
    private var carry = [0.0, 0.0, 0.0]
    private var nextEvent = 30.0          // leaves: next gust; sakura: next shower
    private var gustLeft = 0.0
    private var showerLeft = 0.0, showerSide = 1.0, showerCarry = 0.0
    private var rng = SplitMix64(state: UInt64.random(in: 0...UInt64.max))
    private var time = 0.0
    var pictures: [Picture] = []
    var leafSpecies: [[Int]] = []
    var petalPictures: [Int] = []
    var blossomPictures: [Int] = []

    init(kind: Kind) {
        self.kind = kind
        let atlas = FoliageAtlas.shared
        pictures = atlas.pictures; leafSpecies = atlas.leafSpecies
        petalPictures = atlas.petals; blossomPictures = atlas.blossoms
    }

    var isActive: Bool { isFalling || !items.isEmpty || !resting.isEmpty }

    private mutating func r(_ range: ClosedRange<Double>) -> Double { range.lowerBound + (range.upperBound - range.lowerBound) * rng.unit() }
    private mutating func sign() -> Double { rng.unit() < 0.5 ? -1 : 1 }

    /// Fall style by species (oak and beech spiral 20%, birch 15%, others 8%; tumbling next).
    private mutating func fallStyle(species: Int) -> Fall {
        let u = rng.unit()
        let spiral: Double = (species == 1 || species == 5) ? 0.2 : (species == 2 ? 0.15 : 0.08)
        let tumble: Double = (species == 1 || species == 2 || species == 5) ? 0.3 : (species == 4 ? 0.2 : 0.14)
        if u < spiral { return .spiral }
        if u < spiral + tumble { return .tumble }
        return .flutter
    }

    private mutating func make(x: Double, y: Double, depth: Int) -> Item {
        let petal = kind == .sakura
        var picture = 0, fall = Fall.flutter
        var size: Double, cruise: Double, plate: FallingPlate, term: Double
        var yaw: Double, yawRate: Double, radius = 0.0, cup: Double, curl: Double
        if petal {
            let blossom = !blossomPictures.isEmpty && rng.unit() < 1.0 / 30
            let list = blossom ? blossomPictures : petalPictures
            picture = list[Int(rng.unit() * Double(list.count)) % list.count]
            size = r(Self.petalSize[depth]); cruise = r(Self.petalCruise[depth])
            if blossom { size *= 2.2; cruise *= 0.8 }
            let mass = r(1.6...2.2)
            plate = FallingPlate(mass: mass, aspect: r(1.0...2.6))
            plate.u = r(-0.8...0.8)
            term = 0.62
            yaw = r(-1.2...1.2)
            yawRate = rng.unit() < 0.3 ? r(-0.8...0.8) : r(-0.15...0.15)
            cup = blossom ? r(0.25...0.4) : r(0.2...0.45)
            curl = r(0.04...0.16)
        } else {
            let species = Int(rng.unit() * Double(leafSpecies.count)) % max(1, leafSpecies.count)
            let list = leafSpecies[species]
            picture = list[Int(rng.unit() * Double(list.count)) % list.count]
            fall = fallStyle(species: species)
            size = r(Self.leafSize[depth]); cruise = r(Self.leafCruise[depth])
            let tumbling = fall == .tumble
            let mass = tumbling ? r(2.0...2.3) : r(1.75...2.25)
            let aspect = tumbling ? r(4.6...6.5) : (rng.unit() >= 0.35 ? r(2.0...3.0) : r(1.0...1.6))
            plate = FallingPlate(mass: mass, aspect: aspect)
            plate.u = r(-0.8...0.8); plate.v = r(-0.3...0.3)
            term = fall == .tumble ? 0.53 : 0.75
            switch fall {
            case .flutter: yaw = r(-1.1...1.1); yawRate = r(-0.12...0.12)
            case .tumble: yaw = sign() * r(1.25...1.42); yawRate = r(-0.02...0.02); plate.w = sign() * r(1.25...1.42)
            case .spiral: yaw = r(-.pi ... .pi); yawRate = sign() * r(2.2...3.6); radius = size * r(0.6...1.3)
            }
            cup = r(0.35...0.6); curl = r(0.1...0.3)
        }
        let th = r(-.pi ... .pi)
        plate.c = cos(th); plate.s = sin(th)
        let unit = size * 0.5
        var item = Item(x: x, y: y, vx: 0, vy: cruise * 0.6, plate: plate, fall: fall, unit: unit,
                        timeScale: unit * term / cruise, cruise: cruise,
                        yaw: yaw, yawRate: yawRate, radius: radius, spiralFall: cruise * 0.65 * r(0.9...1.1),
                        bank: r(0.35...0.65), heading: r(-.pi ... .pi), elevation: r(0.55...1.05),
                        size: size, picture: picture, mirrored: rng.unit() < 0.5, cup: cup, curl: curl,
                        tone: rng.unit(), depth: depth, petal: petal)
        // Already in motion when it comes into view: 15–50 time units run ahead in 0.1 steps.
        for _ in 0..<Int(r(150...500)) { item.plate.step(0.1) }
        item.air = 0
        return item
    }

    /// The plate's own velocity on screen.
    private func flight(_ p: inout Item, dt: Double) -> (Double, Double) {
        p.yaw += p.yawRate * dt
        if p.yaw > .pi { p.yaw -= 2 * .pi } else if p.yaw < -.pi { p.yaw += 2 * .pi }
        if p.fall == .spiral { return (-p.radius * p.yawRate * sin(p.yaw), p.spiralFall) }
        // Integrate the plate over dt in its own time, in steps of at most 0.05.
        let total = dt / p.timeScale
        let n = max(1, Int((total / 0.05).rounded(.up)))
        var dx = 0.0, dy = 0.0
        for _ in 0..<n {
            p.plate.step(total / Double(n))
            let (X, Y) = p.plate.planeVelocity
            dx += X * total / Double(n); dy += Y * total / Double(n)
        }
        var vx = dx * p.unit / dt, vy = -dy * p.unit / dt
        // A soft cap above 1.3 × cruise.
        let speed = (vx * vx + vy * vy).squareRoot(), cap = p.cruise * 1.3
        if p.cruise > 0 && speed > cap {
            let k = (speed - cap) / (p.cruise * 0.6)
            let f = (cap + p.cruise * 0.6 * k / (k + 1)) / speed
            vx *= f; vy *= f
        }
        return (vx * cos(p.yaw), vy)
    }

    // MARK: Step

    mutating func step(dt: Double, wind: Double, width: Double, height: Double, topInset: Double,
                       pointer: (x: Double, y: Double, vx: Double, vy: Double)?,
                       land: (_ x: Double, _ y: Double, _ prevY: Double) -> (y: Double, windowID: Int)?,
                       covered: (_ x: Double, _ y: Double) -> Bool) {
        time += dt
        let airK = kind == .sakura ? 1.7 : 1.4
        if isFalling { spawn(dt: dt, wind: wind, width: width, height: height, topInset: topInset) }
        events(dt: dt, wind: wind, width: width, height: height, topInset: topInset)
        let relax = 1 - exp(-0.6 * dt), gustKeep = exp(-1.5 * dt)
        var i = 0
        while i < items.count {
            var p = items[i]
            // Air follows the wind and the same eddies as the snow.
            let e = cos(p.y * 0.006 - time * 0.3)
            let s = sin(p.x * 0.0047 + time * 0.45 + e * 1.7)
            p.air += relax * (Self.depthWind[p.depth] * (wind * airK + s * 14) - p.air)
            p.gust *= gustKeep
            let (fx, fy) = flight(&p, dt: dt)
            if p.kicked {
                p.vy += 260 * dt
                if p.vy > fy { p.vy += (fy - p.vy) * min(1, dt * 3) }
                if abs(p.vy - fy) < 25 { p.kicked = false }
            } else {
                p.vy = fy
            }
            var vx = fx + p.air + p.gust
            // The pointer sweeps past: a push to the side it moves away from, within 55 pt.
            if let ptr = pointer {
                let dx = p.x - ptr.x, dy = p.y - ptr.y, d2 = dx * dx + dy * dy
                if d2 < 3025 {
                    let d = max(1, d2.squareRoot())
                    let side: Double = (ptr.vx * dy - ptr.vy * dx) < 0 ? -1 : 1
                    let push = (ptr.vx * ptr.vx + ptr.vy * ptr.vy).squareRoot() * side * 0.05 * (1 - d / 55)
                    vx += dx / d * push
                    p.vy += dy / d * push
                }
            }
            p.vx = vx
            let prevY = p.y
            p.x += vx * dt
            p.y += p.vy * dt
            if p.depth == 1, p.vy > 0, let hit = land(p.x, p.y, prevY) {
                let life = p.petal ? r(26...34) : r(44...56)
                if resting.count >= 160 { resting.removeFirst() }
                //: rest from the angles it fell with.
                let (a, pitch) = Self.flightAngles(p)
                let w = r(0.15...0.35)
                resting.append(Resting(x: p.x, y: hit.y, windowID: hit.windowID, item: p, life: life, yaw: a,
                                       slide: min(vx * 0.3, 40), pitchFrom: pitch,
                                       pitchTo: (pitch / .pi).rounded() * .pi,
                                       elevFrom: p.elevation, elevTo: r(0.42...0.62),
                                       wobble: rng.unit() < 0.5 ? -w : w))
                items.swapAt(i, items.count - 1); items.removeLast(); continue
            }
            let gone = p.y > height + 60 || (p.x < -360 && vx <= 0) || (p.x > width + 360 && vx >= 0)
            if gone { items.swapAt(i, items.count - 1); items.removeLast(); continue }
            items[i] = p
            i += 1
        }
        // Resting ones slide to a stop, fade in time, and a fast pointer kicks them back up.
        var j = 0
        while j < resting.count {
            resting[j].life -= dt
            resting[j].age += dt
            resting[j].settle = min(1, resting[j].settle + dt / 0.4)
            let sl = resting[j].slide
            if sl != 0 {
                resting[j].x += sl * dt
                resting[j].slide = abs(sl) > dt * 110 ? sl - (sl > 0 ? 1 : -1) * dt * 110 : 0
            }
            if let ptr = pointer, abs(ptr.vx) + abs(ptr.vy) > 250 {
                let dx = resting[j].x - ptr.x, dy = resting[j].y - ptr.y
                if dx * dx + dy * dy < 1600 { kick(j, vx: ptr.vx * 0.6, vy: -abs(ptr.vy) * 0.3 - 140); continue }
            }
            if resting[j].life <= 0 { resting.remove(at: j); continue }
            j += 1
        }
    }

    /// Gusts (leaves) and blossom showers (sakura).
    private mutating func events(dt: Double, wind: Double, width: Double, height: Double, topInset: Double) {
        guard isFalling else { return }
        nextEvent -= dt
        if kind == .leaves {
            if gustLeft > 0 { gustLeft -= dt }
            if nextEvent <= 0 {
                let dir: Double = wind < -15 ? -1 : (wind > 15 ? 1 : sign())
                gustLeft = 1.2
                for k in items.indices { items[k].gust = dir * r(90...170) }
                nextEvent = r(20...40)
            }
        } else {
            if showerLeft <= 0 && nextEvent <= 0 {
                showerLeft = r(4...7)
                showerSide = abs(wind) > 20 ? (wind <= 0 ? 1 : -1) : sign()
                nextEvent = r(25...45)
            }
            if showerLeft > 0 {
                showerLeft -= dt
                showerCarry += dt * rateScale * 40 * amount
                while showerCarry >= 1 {
                    showerCarry -= 1
                    guard items.count < 1500 else { continue }
                    let u = rng.unit()
                    let depth = u < 0.25 ? 0 : (rng.unit() < 0.06 ? 2 : 1)
                    let x = showerSide >= 0 ? width + 10 + rng.unit() * 70 : rng.unit() * 70 - 80
                    var p = make(x: x, y: topInset + rng.unit() * height * 0.45, depth: depth)
                    let v = -showerSide * r(140...240)
                    p.gust = v * Self.depthWind[depth]
                    p.vx = p.gust
                    items.append(p)
                }
            }
        }
    }

    private mutating func spawn(dt: Double, wind: Double, width: Double, height: Double, topInset: Double) {
        let petal = kind == .sakura
        let margin = petal ? 260.0 : 220.0
        let airK = petal ? 1.7 : 1.4
        for depth in 0..<3 {
            let cruise = petal ? Self.petalCruise[depth] : Self.leafCruise[depth]
            let fallSpeed = max(1, (cruise.lowerBound + cruise.upperBound) * 0.5 * (petal ? 0.67 : 0.65))
            let startY = topInset - (depth == 2 ? (petal ? 30 : 40) : (petal ? 10 : 20))
            let drop = height - startY
            let air = wind * airK * Self.depthWind[depth]
            // Wind carries them in from beyond the upwind side: widen the band that way.
            let reach = min(width * 3, drop * abs(air) / fallSpeed)
            let lo = air > 0 ? -margin - reach : -margin
            let hi = air < 0 ? width + margin + reach : width + margin
            let rate = (petal ? Self.petalRate[depth] : Self.leafRate[depth]) * amount * rateScale
            carry[depth] += dt * rate * (hi - lo) / (width + 2 * margin)
            while carry[depth] >= 1 {
                carry[depth] -= 1
                guard items.count < (petal ? 1500 : 700) else { continue }
                var x = lo + (hi - lo) * rng.unit()
                var y = startY
                // Beyond a side: enter lower down, where the wind would have brought it.
                if x < -margin { y += drop * (-margin - x) / max(reach, 1); x = -margin }
                else if x > width + margin { y += drop * (x - width - margin) / max(reach, 1); x = width + margin }
                var p = make(x: x, y: y, depth: depth)
                p.air = air
                items.append(p)
            }
        }
    }

    private mutating func kick(_ j: Int, vx: Double, vy: Double) {
        var p = resting[j].item
        p.x = resting[j].x; p.y = resting[j].y - 4
        p.vx = vx; p.vy = vy; p.gust = vx; p.kicked = true
        p.plate.w = sign() * 3
        resting.remove(at: j)
        items.append(p)
    }

    /// A window was flung or closed: what rested on it flies off.
    mutating func release(windowID: Int, fling: Double) {
        var j = 0
        while j < resting.count {
            if resting[j].windowID == windowID { kick(j, vx: fling * 0.5 + rng.unit() * 80 - 40, vy: -rng.unit() * 120 - 60) } else { j += 1 }
        }
    }

    /// A window moved slowly: what rests on it moves too.
    mutating func carry(windowID: Int, dx: Double, dy: Double) {
        for j in resting.indices where resting[j].windowID == windowID { resting[j].x += dx; resting[j].y += dy }
    }

    // MARK: Drawing

    func instances(lead: Double, visible: (Double, Double, Int) -> Float) -> [FoliageInstance] {
        var out: [FoliageInstance] = []
        out.reserveCapacity(items.count + resting.count * 2)
        for r in resting {
            let a = Float(min(1, r.life / 2))
            let s = r.settle * r.settle * (3 - 2 * r.settle)
            let fade = max(0, 1 - r.age / 1.2)
            let pitch = r.pitchFrom + s * (r.pitchTo - r.pitchFrom) + sin(r.age * 19) * fade * fade * r.wobble
            let elev = r.elevFrom + s * (r.elevTo - r.elevFrom)
            out += pose(r.item, x: r.x, y: r.y, turn: r.yaw, pitch: pitch, tilt: r.item.heading, elevation: elev,
                        alpha: a, resting: true)
        }
        for p in items {
            let x = p.x + lead * p.vx, y = p.y + lead * p.vy
            let m = visible(x, y, p.depth)
            guard m > 0.01 else { continue }
            let (turn, pitch) = Self.flightAngles(p)
            let alpha = Float([0.75, 1.0, 0.9][p.depth]) * m
            out += pose(p, x: x, y: y, turn: turn, pitch: pitch, tilt: p.heading, elevation: p.elevation,
                        alpha: alpha, resting: false)
        }
        return out
    }

    /// Turn and pitch of a falling leaf: its yaw and the plate's angle, or for a
    /// spiralling one its yaw a quarter turn on (by the direction it circles) and its bank.
    static func flightAngles(_ p: Item) -> (Double, Double) {
        if p.fall == .spiral { return (p.yaw + (p.yawRate < 0 ? -.pi / 2 : .pi / 2), p.bank) }
        return (p.yaw, atan2(p.plate.s, p.plate.c))
    }

    /// light (Foliage, once-initialised), from above left and towards the viewer.
    static let light = SIMD3<Double>(-0.3522082237986393, 0.7547319081399414, 0.5534700659692904)

    /// FoliagePose: the leaf's tip at `pitch` in its own plane and `tilt` out of
    /// it, turned by `turn` about the vertical, across = tip × normal; then the whole leaf seen
    /// tilted by `elevation` (rotated about the screen's horizontal axis).
    private func pose(_ p: Item, x: Double, y: Double, turn a: Double, pitch b: Double, tilt c: Double, elevation e: Double,
                      alpha: Float, resting: Bool) -> [FoliageInstance] {
        guard pictures.indices.contains(p.picture) else { return [] }
        let pic = pictures[p.picture]
        let (sa, ca, sb, cb, sc, cc, se, ce) = (sin(a), cos(a), sin(b), cos(b), sin(c), cos(c), sin(e), cos(e))
        func turnY(_ v: SIMD3<Double>) -> SIMD3<Double> { SIMD3(ca * v.x - sa * v.z, v.y, sa * v.x + ca * v.z) }
        func tiltX(_ v: SIMD3<Double>) -> SIMD3<Double> { SIMD3(v.x, ce * v.y - se * v.z, se * v.y + ce * v.z) }
        let tip0 = turnY(SIMD3(cb * cc, sb * cc, sc))
        let normal0 = turnY(SIMD3(-sb, cb, 0))
        let across0 = cross(tip0, normal0) / max(simd_length(cross(tip0, normal0)), 1e-9)
        let tip = tiltX(tip0), normal = tiltX(normal0), across = tiltX(across0)
        let half = p.size / 2
        func screen(_ v: SIMD3<Double>, _ k: Double) -> SIMD2<Float> { SIMD2(Float(v.x * k), Float(-v.y * k)) }
        let light = Self.light
        func local(_ v: SIMD3<Double>) -> SIMD3<Float> { SIMD3(Float(dot(v, across)), Float(dot(v, tip)), Float(dot(v, normal))) }
        let view = SIMD3<Double>(0, 0, 1)
        let blur: Float = [0.55, 0, 0.75][p.depth]
        var flags: Float = p.petal ? 1 : 0
        if p.mirrored { flags += 4 }
        let l = local(light), vw = local(view)
        let inst = FoliageInstance(
            center: SIMD2(Float(x), Float(y)),
            axisX: screen(across, half * pic.aspect), axisY: screen(tip, half), axisN: screen(normal, half * 0.35),
            cell: pic.cell, light: SIMD4(l, alpha), view: SIMD4(vw, blur),
            look: SIMD4(Float(p.cup), Float(p.curl), Float(p.tone), flags))
        var out = [inst]
        if resting {
            // A soft shadow under a resting leaf.
            var sh = inst
            sh.center += SIMD2(1.5, 2)
            sh.look.w = flags + 2
            out.insert(sh, at: 0)
        }
        return out
    }
}

/// The painted leaves and petals (Resources/foliage.png + foliage.json).
final class FoliageAtlas {
    static let shared = FoliageAtlas()
    private(set) var pictures: [Foliage.Picture] = []
    private(set) var leafSpecies: [[Int]] = []
    private(set) var petals: [Int] = []
    private(set) var blossoms: [Int] = []

    private init() {
        guard let url = Bundle.main.url(forResource: "foliage", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let w = json["width"] as? Double, let h = json["height"] as? Double,
              let items = json["items"] as? [String: [Double]] else {
            NSLog("Atmora: the leaf and petal artwork wasn't found")
            return
        }
        // Species in order: maple, oak, birch, ginkgo, japaneseMaple, beech, sweetgum.
        let species = ["maple", "oak", "birch", "ginkgo", "japanese-maple", "beech", "sweetgum"]
        leafSpecies = Array(repeating: [], count: species.count)
        for name in items.keys.sorted() {
            let r = items[name]!
            let index = pictures.count
            // Inset by half a pixel so neighbours never bleed in.
            pictures.append(Foliage.Picture(cell: SIMD4(Float((r[0] + 0.5) / w), Float((r[1] + 0.5) / h),
                                                        Float((r[2] - 1) / w), Float((r[3] - 1) / h)),
                                            aspect: r[2] / r[3]))
            if name.hasPrefix("petal-") { petals.append(index) }
            else if name.hasPrefix("blossom-") { blossoms.append(index) }
            else if name.hasPrefix("leaf-") {
                let rest = String(name.dropFirst(5))
                if let k = species.firstIndex(where: { rest.hasPrefix($0 + "-") && rest.dropFirst($0.count + 1).allSatisfy(\.isNumber) }) {
                    leafSpecies[k].append(index)
                }
            }
        }
        leafSpecies = leafSpecies.filter { !$0.isEmpty }
    }
}

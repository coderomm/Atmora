import Foundation
import CoreGraphics
import simd

/// One snowball or contact shadow for the `ballVertex`/`ballFragment` (32 bytes).
struct BallInstance {
    var center: SIMD2<Float>
    var halfSize: SIMD2<Float>
    var spin: Float
    var kind: Float          // 0 ball, 1 shadow
    var alpha: Float
    var pad: Float = 0
}

/// One picture for the `spriteVertex`/`spriteFragment` (48 bytes): an affine map from
/// the picture's pixels to points.
struct SpriteInstance {
    var col0: SIMD2<Float>
    var col1: SIMD2<Float>
    var origin: SIMD2<Float>
    var size: SIMD2<Float>
    var tint: SIMD4<Float>
}

/// What snow play needs from the scene each step.
struct PlayWorld {
    var piles: [Pile]
    var windows: [CGRect]            // front to back
    var width: Double, height: Double
    var topInset = 0.0
    var pileLimit: Double
    var snowing: Bool
    var time: Double
    /// Throws loose snow: (x, y, vx, vy, count).
    var spray: (Double, Double, Double, Double, Int) -> Void
}

/// Snow play ("Press on the snow and drag. The snowball grows as it rolls. Let go while moving and
/// it flies, then splats on a window. Three snowballs, largest at the bottom, make a snowman.")
/// Simulation's ball code:
///  - grab zones (snow ≥ 3 pt deep, from 4 pt above its top down to the surface)
///    and (within radius + 4 of a ball);
///  - rolling (scoops up to 0.5 pt a frame from each column under ±0.8 r; stops
///    growing at radius 42);
///  - release (≥ 400 pt/s throws, capped at 2400; slower drops with 0.3 × speed;
///    a held snowman flung at ≥ 900 pt/s is knocked apart);
///  - flight (gravity 1400 pt/s², drag e^(−0.15 t); rolling friction e^(−1.6 t);
///    a stacked ball centres at e^(−6 t); melting 30 pt/s; slow melt 0.5 pt/s; gone below 2);
///  - landing (sinks min(0.15 r, 2.5); keeps 40% of its sideways speed; rests below
///    120 pt/s, else bounces back at 15%; faster than 622 pt/s it splats into the pile as π r²
///    of snow over 1.8 r; on a ball: stays if within 0.75 R and no more than 1 pt bigger,
///    else glances off at ±80 pt/s);
///  - snowmen (three stacked; at most five, the oldest melts; faces the middle of the
///    screen; 40% beanie, 30% top hat, 30% none) and knocks (hat or carrot off for
///    10 s, flying at 0.35 × the ball's speed, −160 pt/s up, spinning 260°/s).
final class SnowPlay {
    enum State { case held, rolling, flying, resting, melting }

    struct Ball {
        var id: Int
        var x: Double, y: Double, vx = 0.0, vy = 0.0
        var radius: Double
        var spin = 0.0
        var state: State
        var thrown = false
        var byHand = true
        var pileID: Int? = nil           // resting on this surface (window number, −1 ground, −2 Dock)
        var offset = 0.0                 // from the surface's left edge, or from the ball below
        var onBall: Int? = nil
        var bornOver: CGRect? = nil      // the window it was thrown from in front of
        var variant = 0
        var scripted = false             // moved by a self-build run or an arrival, not by physics
    }

    struct Snowman {
        var id: Int
        var bottom, middle, top: Int
        var facing: Double
        var born: Double
        var hat: Int                     // 0 none, 1 beanie, 2 top hat
        var surprisedFor = 0.0, dizzyFor = 0.0, hatOffFor = 0.0, carrotOffFor = 0.0
        var held = false
    }

    struct Prop { var picture: String; var x, y, vx, vy, angle, spin: Double; var width: Double; var flip: Bool; var age = 0.0 }
    struct Splat { var window: CGRect; var x, y, radius: Double; var slide = 6.0; var age = 0.0; var seed: UInt64 }

    private(set) var balls: [Ball] = []
    private(set) var snowmen: [Snowman] = []
    private(set) var props: [Prop] = []
    private(set) var splats: [Splat] = []
    fileprivate var nextID = 1
    private var heldID: Int?
    private var heldSnowman: Int?
    private var heldOffset = CGVector.zero
    private var history: [(t: Double, p: CGPoint)] = []
    fileprivate var lastPointer: CGPoint?
    private var clock = 0.0
    fileprivate var rng = SplitMix64(state: 0x5eed_ba11)

    static let maxRadius = 42.0
    static let splatSpeed = 622.1511070471546

    var isHolding: Bool { treePress != nil || foxPetHeld || heldID != nil || heldSnowman != nil || slingshot?.pulling == true || slingshot?.carried == true }
    var isEmpty: Bool { confetti.isEmpty && fallingBells.isEmpty && hearts.isEmpty && !fairyLightsOn && trees.isEmpty && fox == nil && bells == nil && santa == nil && gift == nil && sparkles.isEmpty && balls.isEmpty && props.isEmpty && splats.isEmpty && slingshot == nil && plough == nil && sprays.isEmpty }

    // MARK: Slingshot and snowplough (state)

    /// The slingshot : pops up out of the snow, sinks back, can be carried.
    struct Slingshot {
        var x = 0.0, y = 0.0                // the foot of the stem
        var phase = 0, phaseTime = 0.0      // 0 rising, 1 up, 2 sinking
        var pileID: Int? = nil, offset = 0.0
        var carried = false, falling = false, vy = 0.0
        var grab = CGVector.zero
        var loadedBall: Int? = nil
        var pulling = false
        var pull = CGVector.zero
        var wobbleDir = 0.0, wobbleAmount = 0.0, wobbleTime = 1.0
    }
    private(set) var slingshot: Slingshot?
    var slingshotOut: Bool { slingshot != nil && slingshot!.phase != 2 }

    /// The snowplough : leg 0 the bottom of the screen, 1 the Dock, 2 the bottom again.
    struct Plough {
        var leg = 0
        var x: Double, y: Double, dir: Double
        var collected = 0.0, age = 0.0, vy = 0.0
        var airborne = false
        var speed = 140.0
    }
    private(set) var plough: Plough?
    var ploughDriving: Bool { plough != nil }

    // Snowmen that build themselves, arrivals, saving.
    fileprivate(set) var lastPlay = 0.0
    var selfBuildEnabled = true
    struct SelfBuildRun {
        var pileID: Int
        var stage = 0                      // which ball: bottom, middle, top
        var hopping = false
        var ballIDs: [Int] = []
        var spotX: Double, side: Double
        var fromX = 0.0, toX = 0.0, t = 0.0, duration = 1.0
        var startRadius = 6.0, targetRadius = 6.0
        var hopFrom = SIMD2<Double>(0, 0), hopTo = SIMD2<Double>(0, 0)
        var radii: [Double]
    }
    fileprivate(set) var selfBuild: SelfBuildRun?
    fileprivate var nextSelfBuildCheck = 0.0
    struct Arrival { var snowman: Int; var pileID: Int; var targetX: Double; var hop = 0.0 }
    fileprivate var arrivals: [Arrival] = []
    var fox: Fox?
    var bells: JingleBells?
    var onGiftOpened: ((Int) -> Void)?
    var fairyLightsOn = false
    var trees: [ChristmasTree] = []
    fileprivate var treeShaken: [Int: Double] = [:]
    fileprivate var treeGrab = CGVector.zero
    fileprivate var treePress: (id: Int, at: CGPoint)?
    var onTreeClicked: ((ChristmasTree) -> Void)?
    var santa: SantaFlight?
    var gift: SantaGift?
    var bellsEnabled = true
    fileprivate var santaDue: Double?
    fileprivate var nextGiftKind = 0
    fileprivate var santaBringsGift = true
    fileprivate var sparkles: [Spray] = []
    /// The bells' win (BellVictory/FallingBell): confetti, then the bells fall and bounce.
    fileprivate var confetti: [Spray] = []
    fileprivate var fallingBells: [Spray] = []
    fileprivate var lastWorldAnchor: SIMD2<Double>?
    fileprivate var lastWorld: PlayWorld?
    var foxStays = false, foxVisits = true
    var visitorDelay = 300.0
    fileprivate var nextFoxCheck = 0.0
    fileprivate var foxPetHeld = false
    fileprivate var hearts: [Spray] = []
    fileprivate var hoverVelocity = SIMD2<Double>(0, 0)
    /// FightBall: small snowballs lobbed between the fox and a snowman.
    fileprivate var fightBalls: [(x: Double, y: Double, vx: Double, vy: Double, fromFox: Bool, age: Double)] = []
    fileprivate var nextFightCheck = 0.0
    /// SnowballFight: two snowmen trading throws.
    fileprivate var fight: (a: Int, b: Int, timeLeft: Double, nextThrow: Double, aThrows: Bool)?
    fileprivate var nextSnowmanFight = 30.0
    var fightActive: Bool { fight != nil }
    var fightBallCount: Int { fightBalls.count }
    fileprivate var heartTimer = 0.0, lastPetX = 0.0
    fileprivate var touched: [Int: Double] = [:]

    struct Spray { var picture: String; var x, y, vx, vy, angle, spin, width, life: Double; var age = 0.0; var gravity = 300.0; var grow = 0.0; var alpha = 1.0 }
    private(set) var sprays: [Spray] = []
    private var nextSpray = 0.0, nextPuff = 0.0

    // MARK: Pointer

    /// Whether a press here would pick something up (the overlay then takes the click).
    func catches(_ p: CGPoint, world w: PlayWorld) -> Bool {
        isHolding || giftCatches(p) || treeAt(p) != nil || foxCatches(p) || slingshotPart(at: p) != nil || ball(at: p) != nil || snowUnder(p, world: w) != nil
    }

    private func ball(at p: CGPoint) -> Int? {
        var best: Int?
        for (i, b) in balls.enumerated() where b.state != .melting {
            let dx = Double(p.x) - b.x, dy = Double(p.y) - b.y
            if dx * dx + dy * dy <= (b.radius + 4) * (b.radius + 4) {
                if best == nil || b.radius < balls[best!].radius { best = i }   // the smaller one in front
            }
        }
        return best
    }

    /// A pile column at least 3 pt deep, the point between 4 pt above its top and its surface.
    private func snowUnder(_ p: CGPoint, world w: PlayWorld) -> (Pile, Int)? {
        let x = Double(p.x), y = Double(p.y)
        for pile in w.piles {
            guard let c = pile.column(at: x), pile.isVisible(x), pile.heights[c] >= 3 else { continue }
            let surface = pile.surfaceY(at: x)
            if surface - pile.heights[c] - 4 <= y && y <= surface - 1 { return (pile, c) }
        }
        return nil
    }

    func press(_ p: CGPoint, world w: PlayWorld) {
        lastPlay = clock
        history = [(clock, p)]
        lastPointer = p
        if !giftCatches(p) && !foxCatches(p) && slingshotPart(at: p) == nil && ball(at: p) == nil, let i = treeAt(p) {
            treePress = (trees[i].id, p)
            treeGrab = CGVector(dx: trees[i].x - Double(p.x), dy: trees[i].y - Double(p.y))
            return
        }
        if giftCatches(p), var g = gift {
            g.state = .opening; g.stateTime = 0
            gift = g
            return
        }
        if foxCatches(p), var f = fox {
            // "Click the fox to pet it."
            foxPetHeld = true
            f.phase = .petted; f.phaseTime = 0
            fox = f
            return
        }
        if let i = ball(at: p), let m = snowmen.first(where: { [$0.bottom, $0.middle, $0.top].contains(balls[i].id) }) {
            touched[m.id] = clock
        }
        if let part = slingshotPart(at: p), var sl = slingshot {
            if part == .pouch {
                // "Press its pouch for a snowball, pull back and let go."
                let pouch = pouchRest(sl)
                balls.append(Ball(id: nextID, x: pouch.x, y: pouch.y - 6, radius: 9, state: .held, byHand: false,
                                  variant: Int(rng.unit() * 4) % 4))
                sl.loadedBall = nextID; nextID += 1
                sl.pulling = true
                sl.pull = .zero
                sl.grab = CGVector(dx: pouch.x - Double(p.x), dy: pouch.y - Double(p.y))
            } else {
                // "Drag it onto a window or the Dock."
                sl.carried = true; sl.falling = false; sl.pileID = nil
                sl.grab = CGVector(dx: sl.x - Double(p.x), dy: sl.y - Double(p.y))
            }
            slingshot = sl
            return
        }
        if let i = ball(at: p) {
            if let k = snowmen.firstIndex(where: { [$0.bottom, $0.middle, $0.top].contains(balls[i].id) }) {
                // Pick up the whole snowman by its bottom ball.
                heldSnowman = snowmen[k].id
                snowmen[k].held = true
                let b = index(snowmen[k].bottom).map { balls[$0] }
                heldOffset = CGVector(dx: (b?.x ?? 0) - Double(p.x), dy: (b?.y ?? 0) - Double(p.y))
                if let bi = index(snowmen[k].bottom) { balls[bi].state = .held; balls[bi].pileID = nil }
                return
            }
            // A ball with others on top stays put; take the top one instead.
            var j = i
            while let above = balls.firstIndex(where: { $0.onBall == balls[j].id }) { j = above }
            balls[j].state = .held
            balls[j].onBall = nil; balls[j].pileID = nil
            heldID = balls[j].id
            heldOffset = CGVector(dx: balls[j].x - Double(p.x), dy: balls[j].y - Double(p.y))
            return
        }
        if let (pile, c) = snowUnder(p, world: w) {
            // Scoop a small ball from the drift and start rolling it.
            let r = 6.0
            var area = 0.0
            for k in max(0, c - 1)...min(pile.heights.count - 1, c + 1) {
                let take = min(pile.heights[k], 3)
                pile.heights[k] -= take
                area += take * Pile.column
            }
            let radius = max(r, (area / .pi).squareRoot())
            let x = Double(p.x)
            let top = pile.surfaceY(at: x) - pile.heights[c]
            balls.append(Ball(id: nextID, x: x, y: top - radius + 1, radius: radius, state: .rolling,
                              pileID: pile.windowID, variant: Int(rng.unit() * 4) % 4))
            heldID = nextID
            heldOffset = .zero
            nextID += 1
        }
    }

    func drag(_ p: CGPoint) {
        lastPointer = p
        if let tp = treePress, let i = trees.firstIndex(where: { $0.id == tp.id }), !trees[i].held,
           hypot(p.x - tp.at.x, p.y - tp.at.y) > 4 {
            trees[i].held = true; trees[i].pileID = nil        // "drag it to move it"
        }
        history.append((clock, p))
        if history.count > 12 { history.removeFirst(history.count - 12) }
    }

    fileprivate func pointerVelocity() -> SIMD2<Double> { hoverVelocity }
    /// Where the pointer is and how fast it moves, every frame (not only while pressed).
    func hover(_ p: CGPoint?, velocity v: CGVector) {
        hoverVelocity = SIMD2(Double(v.dx), Double(v.dy))
        if !isHolding, let p { lastPointer = p }
    }

    /// The pointer's speed over the last tenth of a second (pointerHistory).
    private func flick() -> CGVector {
        guard let last = history.last else { return .zero }
        let early = history.first { last.t - $0.t <= 0.1 } ?? last
        let dt = max(last.t - early.t, 1.0 / 120)
        guard last.t - early.t > 0.005 else { return .zero }
        return CGVector(dx: (last.p.x - early.p.x) / dt, dy: (last.p.y - early.p.y) / dt)
    }

    /// Right-click: a pull is cancelled.
    func cancel() {
        guard var sl = slingshot, sl.pulling else { return }
        if let id = sl.loadedBall, let i = index(id) { balls.remove(at: i) }
        sl.loadedBall = nil; sl.pulling = false; sl.pull = .zero
        slingshot = sl
    }

    func release(world w: PlayWorld) {
        if let tp = treePress, let i = trees.firstIndex(where: { $0.id == tp.id }) {
            treePress = nil
            if trees[i].held {
                trees[i].held = false; trees[i].falling = true; trees[i].vy = 0
                // "Lower down to stand behind the Dock": dropped below the Dock's top, over the Dock.
                trees[i].behindDock = false
                if let dock = w.piles.first(where: { $0.windowID == -2 }), trees[i].x > dock.windowMinX, trees[i].x < dock.windowMaxX,
                   trees[i].y > dock.edgeY + 12 {
                    trees[i].behindDock = true; trees[i].falling = false; trees[i].pileID = nil; trees[i].y = w.height
                }
            } else {
                onTreeClicked?(trees[i])                 // a click: decorate it
            }
            return
        }
        treePress = nil
        if foxPetHeld { foxPetHeld = false; return }
        if var sl = slingshot, sl.pulling || sl.carried {
            if sl.pulling {
                sl.pulling = false
                let len = Double((sl.pull.dx * sl.pull.dx + sl.pull.dy * sl.pull.dy).squareRoot())
                let speed = Self.launchSpeed(len)
                if speed > 0, let id = sl.loadedBall, let i = index(id) {
                    //: off it goes, opposite to the pull; the frame wobbles.
                    balls[i].state = .flying
                    balls[i].vx = -Double(sl.pull.dx) / len * speed
                    balls[i].vy = -Double(sl.pull.dy) / len * speed
                    balls[i].thrown = true
                    balls[i].bornOver = w.windows.first { $0.contains(CGPoint(x: balls[i].x, y: balls[i].y)) }
                    sl.wobbleDir = sl.pull.dx < 0 ? -1 : 1
                    sl.wobbleAmount = max(-6, min(6, len / 120 * 6))
                    sl.wobbleTime = 0
                } else if let id = sl.loadedBall, let i = index(id) {
                    balls.remove(at: i)                   // a short pull cancels
                }
                sl.loadedBall = nil
                sl.pull = .zero
            } else {
                sl.carried = false; sl.falling = true; sl.vy = 0
            }
            slingshot = sl
            return
        }
        let v = flick()
        let speed = (v.dx * v.dx + v.dy * v.dy).squareRoot()
        if let sid = heldSnowman, let k = snowmen.firstIndex(where: { $0.id == sid }) {
            heldSnowman = nil
            snowmen[k].held = false
            if speed >= 900 {
                knockApart(k, vx: Double(v.dx) * 0.6, vy: Double(v.dy) * 0.6)
            } else if let bi = index(snowmen[k].bottom) {
                balls[bi].state = .flying
                balls[bi].vx = Double(v.dx) * 0.3; balls[bi].vy = Double(v.dy) * 0.3
                snowmen[k].dizzyFor = 1.6
            }
            return
        }
        guard let id = heldID, let i = index(id) else { heldID = nil; return }
        heldID = nil
        balls[i].state = .flying
        balls[i].pileID = nil
        if speed >= 400 {
            let k = min(2400 / speed, 1)
            balls[i].vx = Double(v.dx) * k; balls[i].vy = Double(v.dy) * k
            balls[i].thrown = true
            balls[i].bornOver = w.windows.first { $0.contains(CGPoint(x: balls[i].x, y: balls[i].y)) }
        } else {
            balls[i].vx = Double(v.dx) * 0.3; balls[i].vy = Double(v.dy) * 0.3
        }
    }

    fileprivate func knockApart(_ k: Int, vx: Double, vy: Double) {
        let s = snowmen[k]
        for (n, id) in [s.top, s.middle, s.bottom].enumerated() {
            guard let i = index(id) else { continue }
            let side = [1.0, 0.0, -1.0][n]
            balls[i].state = .flying
            balls[i].onBall = nil; balls[i].pileID = nil
            balls[i].vx = vx + side * 70 - 40
            balls[i].vy = vy - 120 - side * 60
        }
        snowmen.remove(at: k)
    }

    fileprivate func index(_ id: Int) -> Int? { balls.firstIndex { $0.id == id } }

    // MARK: Step

    func step(dt: Double, world w: PlayWorld) {
        clock += dt
        if isHolding || slingshot != nil || plough != nil { lastPlay = clock }
        stepSelfBuild(dt: dt, world: w)
        stepArrivals(dt: dt, world: w)
        stepSlingshot(dt: dt, world: w)
        stepFox(dt: dt, world: w)
        stepTrees(dt: dt, world: w)
        lastWorldAnchor = bellsAnchor(w)
        lastWorld = w
        stepBells(dt: dt, world: w)
        stepSanta(dt: dt, world: w)
        stepPlough(dt: dt, world: w)
        let air = exp(-0.15 * dt), roll = exp(-1.6 * dt), centre = exp(-6 * dt)
        var removed = Set<Int>()

        // A held snowman follows the pointer by its bottom ball.
        if let sid = heldSnowman, let k = snowmen.firstIndex(where: { $0.id == sid }), let p = lastPointer,
           let bi = index(snowmen[k].bottom) {
            balls[bi].x = Double(p.x) + Double(heldOffset.dx); balls[bi].y = Double(p.y) + Double(heldOffset.dy)
            snowmen[k].surprisedFor = 0.3
        }

        for i in balls.indices {
            var b = balls[i]
            // Melting: fast when told to, slowly when snow play melts (no snow falling).
            if b.state == .melting {
                b.radius -= 30 * dt
            } else if !w.snowing && b.state != .held && !inSnowman(b.id) {
                b.radius -= 0.5 * dt
            }
            if b.radius < 2 { removed.insert(b.id); balls[i] = b; continue }
            if b.scripted { balls[i] = b; continue }

            switch b.state {
            case .held:
                if heldID == b.id, let p = lastPointer {
                    let nx = Double(p.x) + Double(heldOffset.dx), ny = Double(p.y) + Double(heldOffset.dy)
                    // Lowered onto the snow: it rolls again.
                    if let (pile, top) = surfaceBelow(nx, ny + b.radius, world: w, within: 6) {
                        b.state = .rolling; b.pileID = pile.windowID; b.y = top - b.radius + 1
                    } else {
                        b.spin += (nx - b.x) / max(b.radius, 1) * 0.3
                        b.x = nx; b.y = ny
                    }
                }
            case .rolling:
                guard heldID == b.id, let p = lastPointer else { b.state = .flying; break }
                let target = Double(p.x) + Double(heldOffset.dx)
                let dx = max(-40, min(40, target - b.x))
                guard let pile = pileNamed(b.pileID, w), pile.column(at: b.x + dx) != nil, pile.isVisible(b.x + dx) else {
                    // Rolled off the end of its surface.
                    b.state = .held; b.pileID = nil
                    heldOffset = CGVector(dx: b.x - Double(p.x), dy: b.y - Double(p.y))
                    break
                }
                b.x += dx
                b.spin += dx / max(b.radius, 1)
                // Scoop from the columns under it: up to 0.5 pt a frame each, as fast as it rolls.
                if b.radius < Self.maxRadius && abs(dx) > 0 {
                    let k = min(dt * 60, 6) * 0.5 * min(1, abs(dx) * 0.5)
                    var area = 0.0
                    var x = b.x - b.radius * 0.8
                    while x <= b.x + b.radius * 0.8 {
                        if let c = pile.column(at: x), pile.isVisible(x) {
                            let take = min(pile.heights[c], k)
                            pile.heights[c] -= take
                            area += take * Pile.column
                        }
                        x += Pile.column
                    }
                    b.radius = min(Self.maxRadius, (b.radius * b.radius + area / .pi).squareRoot())
                }
                let top = pile.surfaceY(at: b.x) - (pile.column(at: b.x).map { pile.heights[$0] } ?? 0)
                b.y = top - b.radius + min(b.radius * 0.15, 2.5)
                // Lifted well above the snow: now it's in the hand.
                if Double(p.y) < b.y - b.radius - 30 {
                    b.state = .held; b.pileID = nil
                    heldOffset = .zero
                }
            case .flying:
                b.vx *= air
                b.vy = (b.vy + 1400 * dt) * air
                let prevY = b.y
                b.x += b.vx * dt; b.y += b.vy * dt
                b.spin += b.vx * dt / max(b.radius, 1)
                if b.x < -200 || b.x > w.width + 200 || b.y > w.height + 200 { removed.insert(b.id); break }
                // A thrown ball splats on a window it reaches (not the one it was thrown in front of).
                if b.thrown, let win = w.windows.first(where: { $0.contains(CGPoint(x: b.x, y: b.y)) }), win != b.bornOver {
                    splat(b, on: win, world: w)
                    removed.insert(b.id); break
                }
                if b.thrown, let over = b.bornOver, !over.contains(CGPoint(x: b.x, y: b.y)) { b.bornOver = nil }
                // On another ball?
                if b.vy > 0, landOnBall(&b, removed: &removed) { break }
                // On snow or a surface.
                if b.vy > 0, let (pile, top) = surfaceBelow(b.x, b.y + b.radius, world: w, from: prevY + b.radius) {
                    let sink = min(b.radius * 0.15, 2.5)
                    if b.vy > Self.splatSpeed && !inSnowman(b.id) {
                        splatInto(pile, b, world: w)
                        removed.insert(b.id); break
                    }
                    b.y = top - b.radius + sink
                    b.vx *= 0.4
                    if b.vy <= 120 {
                        b.vy = 0; b.state = .resting; b.thrown = false
                        b.pileID = pile.windowID; b.offset = b.x - pile.windowMinX
                    } else {
                        b.vy *= -0.15
                    }
                }
            case .resting:
                if let base = b.onBall {
                    guard let bi = index(base), !removed.contains(base) else { b.state = .flying; b.onBall = nil; break }
                    let under = balls[bi]
                    b.offset *= centre
                    b.x = under.x + b.offset
                    let reach = under.radius + b.radius
                    b.y = under.y - (reach * reach - b.offset * b.offset).squareRoot() + min(under.radius, b.radius) * 0.18
                    b.spin = under.spin * 0.2 + b.spin * 0.8
                } else if let pile = pileNamed(b.pileID, w) {
                    b.vx *= roll
                    b.offset += b.vx * dt
                    b.spin += b.vx * dt / max(b.radius, 1)
                    let x = pile.windowMinX + b.offset
                    if let c = pile.column(at: x), pile.isVisible(x) {
                        b.x = x
                        b.y = pile.surfaceY(at: x) - pile.heights[c] - b.radius + min(b.radius * 0.15, 2.5)
                    } else {
                        b.state = .flying; b.pileID = nil      // off the end
                    }
                } else {
                    b.state = .flying; b.pileID = nil          // its window went away
                }
            case .melting:
                break
            }
            balls[i] = b
        }

        // Snowmen: lost a ball? Gone. Faces and knocked-off things come back in time.
        snowmen.removeAll { s in [s.bottom, s.middle, s.top].contains { removed.contains($0) || index($0) == nil } }
        for k in snowmen.indices {
            snowmen[k].surprisedFor = max(0, snowmen[k].surprisedFor - dt)
            snowmen[k].dizzyFor = max(0, snowmen[k].dizzyFor - dt)
            snowmen[k].hatOffFor = max(0, snowmen[k].hatOffFor - dt)
            snowmen[k].carrotOffFor = max(0, snowmen[k].carrotOffFor - dt)
        }
        balls.removeAll { removed.contains($0.id) }
        if let id = heldID, index(id) == nil { heldID = nil }

        props = props.compactMap { var p = $0
            p.age += dt; p.vy += 1400 * dt * 0.6; p.x += p.vx * dt; p.y += p.vy * dt; p.angle += p.spin * dt
            return p.age < 1.6 && p.y < w.height + 100 ? p : nil
        }
        splats = splats.compactMap { var s = $0
            s.age += dt
            s.y += s.slide * dt; s.slide *= exp(-0.4 * dt)
            return s.age < 9 && w.windows.contains(s.window) ? s : nil
        }
    }

    fileprivate func inSnowman(_ id: Int) -> Bool { snowmen.contains { [$0.bottom, $0.middle, $0.top].contains(id) } }

    private func pileNamed(_ id: Int?, _ w: PlayWorld) -> Pile? {
        guard let id else { return nil }
        return w.piles.first { $0.windowID == id }
    }

    /// The highest snow top under x that a ball bottom at `y` has reached (coming from `from`).
    private func surfaceBelow(_ x: Double, _ y: Double, world w: PlayWorld, from: Double? = nil, within: Double = 0)
        -> (Pile, Double)? {
        var best: (Pile, Double)?
        for pile in w.piles {
            guard let c = pile.column(at: x), pile.isVisible(x) else { continue }
            let top = pile.surfaceY(at: x) - pile.heights[c]
            let reached = y >= top - within && (from.map { $0 <= top + 3 } ?? (y <= top + 8))
            if reached, best == nil || top < best!.1 { best = (pile, top) }
        }
        return best
    }

    /// A falling ball meeting a resting one: stacks, or glances off.
    private func landOnBall(_ b: inout Ball, removed: inout Set<Int>) -> Bool {
        for o in balls where o.id != b.id && !removed.contains(o.id) && (o.state == .resting) {
            let dx = b.x - o.x
            let reach = o.radius + b.radius
            guard abs(dx) < reach else { continue }
            let contactY = o.y - (reach * reach - dx * dx).squareRoot()
            guard b.y >= contactY, b.y - b.vy / 60 <= contactY + 1 else { continue }
            // Something already sits on it, or it is a snowman's top: glance off.
            let occupied = balls.contains { $0.onBall == o.id } || snowmen.contains { $0.top == o.id }
            if abs(dx) < o.radius * 0.75 && b.radius <= o.radius + 1 && !occupied {
                b.y = contactY
                b.vx = 0; b.vy = 0
                b.state = .resting; b.thrown = false
                b.onBall = o.id; b.offset = dx; b.pileID = nil
                // Three high: a snowman.
                if let base = o.onBall, let bi = index(base), balls[bi].onBall == nil {
                    makeSnowman(bottom: base, middle: o.id, top: b.id, x: o.x)
                }
            } else {
                b.vx += dx <= 0 ? -80 : 80
                b.vy *= -0.15
                b.y = contactY
            }
            return true
        }
        return false
    }

    private var width = 1470.0
    @discardableResult
    fileprivate func makeSnowman(bottom: Int, middle: Int, top: Int, x: Double, hat fixedHat: Int? = nil,
                                 facing fixedFacing: Double? = nil) -> Int {
        if snowmen.count > 4, let oldest = snowmen.indices.min(by: { snowmen[$0].born < snowmen[$1].born }) {
            for id in [snowmen[oldest].bottom, snowmen[oldest].middle, snowmen[oldest].top] {
                if let i = index(id) { balls[i].state = .melting }
            }
            snowmen.remove(at: oldest)
        }
        let u = rng.unit()
        let hat = fixedHat ?? (u < 0.4 ? 1 : (u >= 0.7 ? 0 : 2))
        snowmen.append(Snowman(id: nextID, bottom: bottom, middle: middle, top: top,
                               facing: fixedFacing ?? (x < width * 0.5 ? 1 : -1), born: clock, hat: hat))
        nextID += 1
        return nextID - 1
    }

    /// Too fast into a drift: it bursts into π r² of snow over 1.8 r, and throws some up.
    private func splatInto(_ pile: Pile, _ b: Ball, world w: PlayWorld) {
        let spread = b.radius * 1.8
        let perColumn = Double.pi * b.radius * b.radius / (2 * spread)
        var x = b.x - spread
        while x <= b.x + spread {
            if let c = pile.column(at: x) {
                let k = 1 - abs(x - b.x) / spread
                pile.heights[c] = min(w.pileLimit * 1.5, pile.heights[c] + perColumn * k * 2 * 0.5)
            }
            x += Pile.column
        }
        w.spray(b.x, b.y + b.radius * 0.5, b.vx * 0.2, -abs(b.vy) * 0.25, Int(b.radius))
    }

    /// Thrown onto a window: a patch of snow sticks to the glass and slides slowly down.
    private func splat(_ b: Ball, on win: CGRect, world w: PlayWorld) {
        if splats.count > 12 { splats.removeFirst() }
        splats.append(Splat(window: win, x: b.x, y: b.y, radius: b.radius * 1.25, seed: rng.next()))
        w.spray(b.x, b.y, -b.vx * 0.15, -120, Int(b.radius * 0.8))
        // A snowman hit instead? (Handled before windows: see hitSnowmen.)
    }

    /// A thrown ball hitting a snowman's head knocks the hat or the carrot off.
    func hitSnowmen() {
        for i in balls.indices where balls[i].thrown && balls[i].state == .flying {
            let b = balls[i]
            for k in snowmen.indices where !snowmen[k].held {
                guard let ti = index(snowmen[k].top) else { continue }
                let t = balls[ti]
                let hatX = t.x, hatY = t.y - t.radius * 1.05
                let dHat = hypot(b.x - hatX, b.y - hatY)
                let carrotX = t.x + snowmen[k].facing * t.radius * 0.75, carrotY = t.y - t.radius * 0.1
                let dCarrot = hypot(b.x - carrotX, b.y - carrotY)
                let spin = (b.vx < 0 ? -1.0 : 1.0) * 260 * .pi / 180
                if snowmen[k].hat > 0 && snowmen[k].hatOffFor <= 0 && dHat < t.radius * 0.55 + b.radius {
                    snowmen[k].hatOffFor = 10
                    props.append(Prop(picture: snowmen[k].hat == 2 ? "hat-top" : "hat-beanie", x: hatX, y: hatY,
                                      vx: b.vx * 0.35, vy: b.vy * 0.2 - 160, angle: 0, spin: spin,
                                      width: t.radius * (snowmen[k].hat == 2 ? 1.5 : 1.62), flip: snowmen[k].facing < 0))
                } else if snowmen[k].carrotOffFor <= 0 && dCarrot < t.radius * 0.28 + b.radius {
                    snowmen[k].carrotOffFor = 10
                    props.append(Prop(picture: "carrot", x: carrotX, y: carrotY, vx: b.vx * 0.35, vy: b.vy * 0.2 - 160,
                                      angle: 0, spin: spin, width: t.radius * 0.95, flip: snowmen[k].facing < 0))
                } else if hypot(b.x - t.x, b.y - t.y) < t.radius + b.radius {
                    snowmen[k].dizzyFor = 1.5
                } else { continue }
                snowmen[k].dizzyFor = max(snowmen[k].dizzyFor, 1.5)
                balls[i].vx *= -0.2; balls[i].vy = -80; balls[i].thrown = false
                break
            }
        }
    }

    func setWidth(_ w: Double) { width = w }

    /// For tests: a ball dropped from a point.
    func drop(x: Double, y: Double, radius: Double) {
        balls.append(Ball(id: nextID, x: x, y: y, radius: radius, state: .flying, byHand: false,
                          variant: Int(rng.unit() * 4) % 4))
        nextID += 1
    }

    // MARK: Drawing

    /// Loose balls (not part of a snowman), with contact shadows, and window splats.
    func ballInstances(lead: Double) -> [BallInstance] {
        var out: [BallInstance] = []
        let inMen = Set(snowmen.flatMap { [$0.bottom, $0.middle, $0.top] })
        for b in balls where !inMen.contains(b.id) {
            let x = b.x + (b.state == .flying ? lead * b.vx : 0)
            let y = b.y + (b.state == .flying ? lead * b.vy : 0)
            let a: Float = b.state == .melting ? Float(max(0, min(1, b.radius / 6))) : 1
            if b.state == .resting && b.onBall == nil {
                out.append(BallInstance(center: SIMD2(Float(x), Float(y + b.radius * 0.88)),
                                        halfSize: SIMD2(Float(b.radius * 1.05), Float(b.radius * 0.22)),
                                        spin: 0, kind: 1, alpha: a))
            }
            out.append(BallInstance(center: SIMD2(Float(x), Float(y)), halfSize: SIMD2(repeating: Float(b.radius)),
                                    spin: Float(b.spin), kind: 0, alpha: a))
        }
        for b in fightBalls {
            out.append(BallInstance(center: SIMD2(Float(b.x), Float(b.y)), halfSize: SIMD2(repeating: 4), spin: Float(b.age * 8), kind: 0, alpha: 1))
        }
        for p in sparkles {
            let a = Float(1 - p.age / p.life)
            out.append(BallInstance(center: SIMD2(Float(p.x), Float(p.y)), halfSize: SIMD2(repeating: Float(p.width)),
                                    spin: 0, kind: 0, alpha: a))
        }
        for s in splats {
            var g = SplitMix64(state: s.seed)
            let a = Float(min(1, (9 - s.age) / 2))
            let flat = Float(max(0.55, 1 - s.age * 0.05))
            out.append(BallInstance(center: SIMD2(Float(s.x), Float(s.y)), halfSize: SIMD2(Float(s.radius), Float(s.radius) * flat),
                                    spin: 0, kind: 0, alpha: a * 0.95))
            for _ in 0..<7 {
                let ang = g.unit() * 2 * .pi, d = s.radius * (0.8 + g.unit() * 0.6), r = s.radius * (0.18 + g.unit() * 0.25)
                out.append(BallInstance(center: SIMD2(Float(s.x + cos(ang) * d), Float(s.y + sin(ang) * d * 0.8)),
                                        halfSize: SIMD2(repeating: Float(r)), spin: 0, kind: 0, alpha: a * 0.9))
            }
        }
        return out
    }

    /// Trees standing behind the Dock, drawn first (the Dock is then cleared in front of them).
    func behindDockSprites(art: SnowmanArtInfo) -> [(String, SpriteInstance)] {
        var out: [(String, SpriteInstance)] = []
        treeSprites(behindDock: true) { name, x, y, width, angle, flip, anchor, alpha in
            guard let info = art.pictures[name] else { return }
            let k = width / info.contentWidth, c = cos(angle), s = sin(angle)
            let col0 = SIMD2(c * k, s * k), col1 = SIMD2(-s * k, c * k)
            let origin = SIMD2(x, y) - col0 * anchor.x * info.width - col1 * anchor.y * info.height
            out.append((name, SpriteInstance(col0: SIMD2<Float>(col0), col1: SIMD2<Float>(col1), origin: SIMD2<Float>(origin),
                                              size: SIMD2(Float(info.width), Float(info.height)), tint: SIMD4(1, 1, 1, alpha))))
        }
        return out
    }

    /// Snowmen and flying props, as pictures: (picture name, sprite) in drawing order.
    func sprites(art: SnowmanArtInfo, time: Double) -> [(String, SpriteInstance)] {
        var out: [(String, SpriteInstance)] = []
        func add(_ name: String, x: Double, y: Double, width: Double, angle: Double = 0, flip: Bool = false,
                 anchor: SIMD2<Double> = SIMD2(0.5, 0.5), alpha: Float = 1) {
            guard let info = art.pictures[name] else { return }
            let scale = width / info.contentWidth
            let w = info.width * scale, h = info.height * scale
            let c = cos(angle), s = sin(angle)
            let fx = flip ? -1.0 : 1.0
            // Picture px → points: scale, flip, rotate, then place `anchor` at (x, y).
            let col0 = SIMD2(c * scale * fx, s * scale * fx)
            let col1 = SIMD2(-s * scale, c * scale)
            let ax = (flip ? 1 - anchor.x : anchor.x) * info.width, ay = anchor.y * info.height
            _ = (w, h)
            let origin = SIMD2(x, y) - col0 * ax - col1 * ay
            out.append((name, SpriteInstance(col0: SIMD2<Float>(col0), col1: SIMD2<Float>(col1), origin: SIMD2<Float>(origin),
                                              size: SIMD2(Float(info.width), Float(info.height)),
                                              tint: SIMD4(1, 1, 1, alpha))))
        }
        for m in snowmen {
            guard let bi = index(m.bottom), let mi = index(m.middle), let ti = index(m.top) else { continue }
            let b = balls[bi], mid = balls[mi], t = balls[ti]
            let a: Float = [b, mid, t].contains { $0.state == .melting } ? 0.6 : 1
            let f = m.facing, flip = f < 0
            // Arms behind the middle ball.
            add("arm-left", x: mid.x - mid.radius * 0.72, y: mid.y - mid.radius * 0.1, width: mid.radius * 1.05,
                anchor: SIMD2(0.92, 0.62), alpha: a)
            add("arm-right", x: mid.x + mid.radius * 0.72, y: mid.y - mid.radius * 0.1, width: mid.radius * 1.15,
                anchor: SIMD2(0.08, 0.62), alpha: a)
            for (ball, name) in [(b, "ball-\(b.variant + 1)"), (mid, "ball-\(mid.variant + 1)"), (t, "ball-\(t.variant + 1)")] {
                add(name, x: ball.x, y: ball.y, width: ball.radius * 2, angle: ball.spin * 0.05, alpha: a)
            }
            // Buttons down the middle ball.
            for k in -1...1 {
                add("button", x: mid.x + f * mid.radius * 0.07, y: mid.y + mid.radius * Double(k) * 0.34,
                    width: mid.radius * 0.19, alpha: a)
            }
            // Scarf where the head meets the body, its tail swinging.
            let neck = mid.y - mid.radius * 0.98
            add("scarf-tail", x: t.x - f * t.radius * 0.4, y: neck + t.radius * 0.2, width: t.radius * 0.72,
                angle: sin(time * 2.6) * 3 * .pi / 180, flip: flip, anchor: SIMD2(0.5, 0.1), alpha: a)
            add("scarf-wrap", x: t.x, y: neck, width: t.radius * 1.9, flip: flip, alpha: a)
            // Face and carrot.
            let face = m.dizzyFor > 0 ? "face-dizzy" : (m.held ? "face-scared" : (m.surprisedFor > 0 ? "face-surprised" : "face-happy"))
            add(face, x: t.x + f * t.radius * 0.14, y: t.y - t.radius * 0.14, width: t.radius * 0.95, flip: flip, alpha: a)
            if m.carrotOffFor <= 0 {
                add("carrot", x: t.x + f * t.radius * 0.3, y: t.y - t.radius * 0.1, width: t.radius * 0.95, flip: flip,
                    anchor: SIMD2(0.12, 0.5), alpha: a)
            }
            if DebugOptions.shared.santaHat && m.hatOffFor <= 0 {
                add("hat-santa", x: t.x, y: t.y - t.radius * 0.62, width: t.radius * 1.8, flip: flip, anchor: SIMD2(0.5, 0.85), alpha: a)
            } else if m.hat > 0 && m.hatOffFor <= 0 {
                let top = m.hat == 2
                add(top ? "hat-top" : "hat-beanie", x: t.x, y: t.y - t.radius * (top ? 0.68 : 0.6),
                    width: t.radius * (top ? 1.5 : 1.62), flip: flip, anchor: SIMD2(0.5, 0.85), alpha: a)
            }
        }
        treeSprites(behindDock: false, time: time) { name, x, y, width, angle, flip, anchor, alpha in
            add(name, x: x, y: y, width: width, angle: angle, flip: flip, anchor: anchor, alpha: alpha)
        }
        if let w = lastWorld {
            fairyLightSprites(world: w, time: time) { name, x, y, width, angle, flip, anchor, alpha, tint in
                let before = out.count
                add(name, x: x, y: y, width: width, angle: angle, flip: flip, anchor: anchor, alpha: alpha)
                if out.count > before { out[out.count - 1].1.tint = SIMD4(tint, alpha) }
            }
        }
        foxSprites { name, sprite in out.append((name, sprite)) }
        for p in fallingBells {
            add(p.picture, x: p.x, y: p.y, width: p.width, angle: p.angle, anchor: SIMD2(0.5, 0.5), alpha: Float(min(1, (p.life - p.age) / 0.8)))
        }
        for p in confetti {
            add(p.picture, x: p.x, y: p.y, width: p.width, angle: p.angle, alpha: Float(min(1, (p.life - p.age) / 0.6)))
        }
        for hpt in hearts {
            add("heart", x: hpt.x, y: hpt.y, width: hpt.width, angle: hpt.angle, alpha: Float(min(1, (hpt.life - hpt.age) / 0.5)))
        }
        santaSprites({ name, x, y, width, angle, flip, anchor, alpha in
            add(name, x: x, y: y, width: width, angle: angle, flip: flip, anchor: anchor, alpha: alpha)
        }, art: art)
        for p in props {
            add(p.picture, x: p.x, y: p.y, width: p.width, angle: p.angle, flip: p.flip,
                alpha: Float(min(1, (1.6 - p.age) / 0.4)))
        }

        // The snowplough: pictures at 0.1 pt a pixel, facing left as
        // painted and mirrored when it drives right; wheels of radius 10.2 roll with it; the
        // blade at 0.77 in front; the beacon flashes every half second; near the middle of the
        // screen the driver waves.
        if let pl = plough {
            let d = pl.dir, flip = d > 0
            let cx = pl.x - d * 46                           // the body's middle; the blade front is x + 27·dir
            func at(_ px: Double, _ py: Double) -> (Double, Double) {   // body picture px → points
                (cx + d * (417 - px) * 0.1, pl.y - (497 - py) * 0.1)
            }
            for wx in [180.0, 650.0] {
                let (x, y) = at(wx, 395)
                add("wheel", x: x, y: y, width: 20.4, angle: -d * pl.x / 10.2)
            }
            let (bx, by) = at(417, 247)
            add("body", x: bx, y: by, width: 83.4, flip: flip)
            add("blade", x: cx + d * 54.3, y: pl.y - 14.9, width: 485 * 0.077, flip: flip)
            let (kx, ky) = at(385, 35)
            add(pl.age.truncatingRemainder(dividingBy: 0.5) < 0.25 ? "beacon-on" : "beacon-off",
                x: kx, y: ky, width: 140 * 0.068, flip: flip, anchor: SIMD2(0.5, 0.95))
            if abs(pl.x - width * 0.5) < 110 {
                let (ax, ay) = at(470, 215)
                add(Int(pl.age / 0.22) % 2 == 0 ? "arm-up" : "arm-down", x: ax, y: ay, width: 135 * 0.075, flip: flip,
                    anchor: SIMD2(0.5, 0.9))
            }
        }
        for sp in sprays {
            let t = sp.age / sp.life
            add(sp.picture, x: sp.x, y: sp.y, width: sp.width * (1 + sp.grow * t), angle: sp.angle,
                alpha: Float(max(0, (1 - t) * sp.alpha)))
        }

        // The slingshot (SlingshotDrawing): frame, back band, pouch, front band.
        if let sl = slingshot {
            let r = Self.rise(sl)
            let wob = Self.wobble(sl)
            func addScaled(_ name: String, x: Double, y: Double, width: Double, yScale: Double, anchor: SIMD2<Double>) {
                guard let info = art.pictures[name] else { return }
                let k = width / info.contentWidth
                let col0 = SIMD2(k, 0.0), col1 = SIMD2(wob * 0.004 * yScale * k * 0, k * yScale)
                let origin = SIMD2(x, y) - col0 * anchor.x * info.width - col1 * anchor.y * info.height
                out.append((name, SpriteInstance(col0: SIMD2<Float>(col0), col1: SIMD2<Float>(col1), origin: SIMD2<Float>(origin),
                                                  size: SIMD2(Float(info.width), Float(info.height)), tint: SIMD4(1, 1, 1, 1))))
            }
            func band(_ a: SIMD2<Double>, _ b: SIMD2<Double>) {
                guard let info = art.pictures["slingshot-band"] else { return }
                let v = b - a, len = max(simd_length(v), 0.1)
                let u = v / len, n = SIMD2(-u.y, u.x)
                let thick = 4.5
                let col0 = u * (len / info.width), col1 = n * (thick / info.height)
                let origin = a - col1 * info.height * 0.5
                out.append(("slingshot-band", SpriteInstance(col0: SIMD2<Float>(col0), col1: SIMD2<Float>(col1), origin: SIMD2<Float>(origin),
                                                              size: SIMD2(Float(info.width), Float(info.height)), tint: SIMD4(1, 1, 1, 1))))
            }
            addScaled("slingshot-frame", x: sl.x + wob * 0.3, y: sl.y, width: 291 * 0.29, yScale: r, anchor: SIMD2(145.0 / 291, 470.0 / 480))
            if r > 0.6 {
                let (left, right) = Self.prongs(sl)
                let pouch = pouchPoint(sl)
                band(left, pouch + SIMD2(-12, 0))
                let pulled = sl.pulling && (sl.pull.dx * sl.pull.dx + sl.pull.dy * sl.pull.dy) > 9
                let ang = pulled ? atan2(Double(sl.pull.dy), Double(sl.pull.dx)) - .pi / 2 : 0
                add(pulled ? "slingshot-pouch-pulled" : "slingshot-pouch", x: pouch.x, y: pouch.y + 2,
                    width: pulled ? 34 : 30, angle: ang, anchor: SIMD2(0.5, 0.35))
                band(right, pouch + SIMD2(12, 0))
            }
        }
        return out
    }

    /// The slingshot's aiming dots: the shot's path in 1/60 s steps with the
    /// ball's gravity and drag, a dot every 28 pt, up to 72 steps or off the screen.
    func aimDots(world w: PlayWorld) -> [BallInstance] {
        guard let sl = slingshot, sl.pulling else { return [] }
        let len = Double((sl.pull.dx * sl.pull.dx + sl.pull.dy * sl.pull.dy).squareRoot())
        let speed = Self.launchSpeed(len)
        guard speed > 0 else { return [] }
        var p = pouchPoint(sl)
        var vx = -Double(sl.pull.dx) / len * speed, vy = -Double(sl.pull.dy) / len * speed
        var run = 0.0
        var out: [BallInstance] = []
        for _ in 1..<72 {
            vx *= 0.9975031223974601
            vy = (vy + 23.333333333333332) * 0.9975031223974601
            p.x += vx / 60; p.y += vy / 60
            if p.x < 0 || p.x > w.width || p.y > w.height { break }
            run += (vx * vx + vy * vy).squareRoot() / 60
            if run >= 28 {
                out.append(BallInstance(center: SIMD2(Float(p.x), Float(p.y)), halfSize: SIMD2(repeating: 2.6),
                                        spin: 0, kind: 0, alpha: 0.85))
                run = 0
            }
        }
        return out
    }
}

// MARK: - Slingshot and snowplough

extension SnowPlay {
    ///: 15 pt or more of pull launches at up to 2400 pt/s (full at 120 pt).
    static func launchSpeed(_ pull: Double) -> Double { pull < 15 ? 0 : min(pull, 120) / 120 * 2400 }

    ///: rising over 0.45 s with an overshoot to 1.08, sinking over 0.35 s.
    static func rise(_ s: Slingshot) -> Double {
        switch s.phase {
        case 0:
            let t = min(s.phaseTime / 0.45, 1)
            return t >= 0.7 ? (t - 0.7) * -0.08 / 0.3 + 1.08 : t / 0.7 * 1.08
        case 1: return 1
        default: return max(0, 1 - s.phaseTime / 0.35)
        }
    }

    ///: after a shot the frame shivers, 0.13 s a swing, dying as e^(−t/0.1).
    static func wobble(_ s: Slingshot) -> Double {
        guard s.wobbleTime < 0.4 else { return 0 }
        return s.wobbleDir * s.wobbleAmount * exp(-s.wobbleTime / 0.1) * cos(s.wobbleTime * 2 * .pi / 0.13)
    }

    /// The pouch at rest: 3 pt right of and 121 pt above the foot (scaled while rising).
    func pouchRest(_ s: Slingshot) -> SIMD2<Double> {
        let r = Self.rise(s)
        return SIMD2(s.x + 3 * r + Self.wobble(s), s.y - 121 * r)
    }
    func pouchPoint(_ s: Slingshot) -> SIMD2<Double> {
        pouchRest(s) + SIMD2(Double(s.pull.dx), Double(s.pull.dy))
    }
    static func prongs(_ s: Slingshot) -> (SIMD2<Double>, SIMD2<Double>) {
        let r = rise(s), w = wobble(s)
        return (SIMD2(s.x - 30 + w, s.y - 127 * r), SIMD2(s.x + 34 + w, s.y - 127 * r))
    }

    enum SlingPart { case pouch, frame }
    ///: the pouch within 24 pt; the stem within 16 pt, a prong within 12 pt.
    func slingshotPart(at p: CGPoint) -> SlingPart? {
        guard let s = slingshot, s.phase == 1, !s.carried else { return nil }
        let q = SIMD2(Double(p.x), Double(p.y))
        if simd_distance(q, pouchRest(s)) < 24 { return .pouch }
        func seg(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
            let ab = b - a, t = max(0, min(1, simd_dot(q - a, ab) / max(simd_dot(ab, ab), 1e-9)))
            return simd_distance(q, a + ab * t)
        }
        let fork = SIMD2(s.x + 2, s.y - 96)
        if seg(SIMD2(s.x + 2, s.y - 28), fork) < 16 { return .frame }
        let (l, r) = Self.prongs(s)
        if seg(fork, r) < 12 || seg(fork, l) < 12 { return .frame }
        return nil
    }

    /// The highest snow top within ±8.4 pt of x, and its surface.
    private func standing(at x: Double, world w: PlayWorld, below y: Double = -.infinity) -> (Pile, Double)? {
        var best: (Pile, Double)?
        for pile in w.piles {
            var dx = -8.4
            while dx <= 8.4 {
                let xx = x + dx
                if let c = pile.column(at: xx), pile.isVisible(xx) {
                    let top = pile.surfaceY(at: xx) - pile.heights[c]
                    if top >= y - 1, best == nil || top < best!.1 { best = (pile, top) }
                }
                dx += 2
            }
        }
        return best
    }

    /// "A slingshot pops up from the snow" / "Puts the slingshot away under the snow".
    func toggleSlingshot(world w: PlayWorld) {
        if var s = slingshot, s.phase != 2 {
            cancel()
            s = slingshot ?? s
            s.phase = 2; s.phaseTime = 0; s.carried = false; s.pulling = false
            slingshot = s
            return
        }
        let x = max(43, min(w.width - 43, w.width * 0.2))
        var s = Slingshot()
        s.x = x
        if let (pile, top) = standing(at: x, world: w) {
            s.y = top + 7
            s.pileID = pile.windowID; s.offset = x - pile.windowMinX
        } else {
            s.y = w.height + 7
        }
        slingshot = s
    }

    fileprivate func stepSlingshot(dt: Double, world w: PlayWorld) {
        guard var s = slingshot else { return }
        s.phaseTime += dt
        s.wobbleTime += dt
        if s.phase == 0 && s.phaseTime >= 0.45 { s.phase = 1; s.phaseTime = 0 }
        if s.phase == 2 && s.phaseTime >= 0.35 { slingshot = nil; return }
        if s.carried, let p = lastPointer {
            s.x = Double(p.x) + Double(s.grab.dx); s.y = Double(p.y) + Double(s.grab.dy)
        } else if s.falling {
            s.vy += 1400 * dt
            let prev = s.y
            s.y += s.vy * dt
            if let (pile, top) = standing(at: s.x, world: w, below: prev - 7), s.y - 7 >= top {
                s.y = top + 7; s.falling = false; s.vy = 0
                s.pileID = pile.windowID; s.offset = s.x - pile.windowMinX
            } else if s.y > w.height + 7 {
                s.y = w.height + 7; s.falling = false
            }
        } else if let id = s.pileID {
            if let pile = w.piles.first(where: { $0.windowID == id }) {
                let x = pile.windowMinX + s.offset
                if let c = pile.column(at: x) {
                    s.x = x
                    s.y = pile.surfaceY(at: x) - pile.heights[c] + 7
                } else { s.falling = true; s.pileID = nil }
            } else { s.falling = true; s.pileID = nil }      // its window went away
        }
        if s.pulling, let p = lastPointer {
            // The pouch follows the pointer, at most 120 pt from rest.
            let rest = pouchRest(s)
            var v = SIMD2(Double(p.x) + Double(s.grab.dx), Double(p.y) + Double(s.grab.dy)) - rest
            let len = simd_length(v)
            if len > 120 { v *= 120 / len }
            s.pull = CGVector(dx: v.x, dy: v.y)
            if let id = s.loadedBall, let i = index(id) {
                let at = rest + v
                balls[i].x = at.x; balls[i].y = at.y - 6
                balls[i].state = .held
            }
        }
        slingshot = s
    }

    // MARK: Snowplough

    /// "The snowplough clears the Dock and the bottom of your screen": it
    /// comes in 46 pt beyond the right edge, driving left at 140 pt/s.
    func sendPlough(world w: PlayWorld) {
        guard plough == nil else { return }
        plough = Plough(x: w.width + 46, y: w.height, dir: -1)
        nextSpray = 0; nextPuff = 0
    }

    fileprivate func stepPlough(dt: Double, world w: PlayWorld) {
        // Spray and exhaust puffs.
        sprays = sprays.compactMap { var p = $0
            p.age += dt; p.vy += p.gravity * dt; p.x += p.vx * dt; p.y += p.vy * dt; p.angle += p.spin * dt
            return p.age < p.life ? p : nil
        }
        guard var pl = plough else { return }
        pl.age += dt
        let ground = w.piles.first { $0.windowID == -1 }
        let dock = w.piles.first { $0.windowID == -2 }
        let oldFront = pl.x + pl.dir * 27
        pl.x += pl.dir * pl.speed * dt
        let front = pl.x + pl.dir * 27

        if pl.airborne {
            pl.vy += 1400 * dt
            pl.y += pl.vy * dt
            if pl.vy > 0, let d = dock, pl.leg == 0, pl.x > d.windowMinX, pl.x < d.windowMaxX, pl.y >= d.edgeY {
                pl.y = d.edgeY; pl.airborne = false; pl.vy = 0; pl.leg = 1
            } else if pl.y >= w.height {
                pl.y = w.height; pl.airborne = false; pl.vy = 0
                if pl.leg == 1 { pl.leg = 2 }
            }
        } else {
            // Clear everything the blade passes, carrying it along.
            let pile = pl.leg == 1 ? dock : ground
            var cleared = 0.0
            if let pile {
                let lo = min(oldFront, front), hi = max(oldFront, front)
                var x = lo
                while x <= hi + Pile.column {
                    if let c = pile.column(at: x), pile.heights[c] > 0 {
                        cleared += pile.heights[c] * Pile.column
                        pile.heights[c] = 0
                    }
                    x += Pile.column
                }
                // Snowballs lying in its way are pushed along in front.
                let mound = min((pl.collected).squareRoot() * 1.2, 48)
                let reach = front + pl.dir * mound * 0.7
                for i in balls.indices where balls[i].state == .resting && balls[i].onBall == nil && balls[i].pileID == pile.windowID
                    && !inSnowman(balls[i].id) {
                    let bx = balls[i].x
                    if pl.dir * (bx - pl.x) > 0 && pl.dir * (reach - (bx - pl.dir * balls[i].radius)) > 0 {
                        let nx = reach + pl.dir * balls[i].radius * 0.9
                        balls[i].offset = nx - pile.windowMinX
                        balls[i].vx = pl.dir * pl.speed
                    }
                }
            }
            pl.collected += cleared
            // The mound in front throws snow.
            let mound = pl.collected.squareRoot() * 1.2
            if mound >= 4 && rng.unit() < dt * 20 {
                let m = min(mound, 48)
                w.spray(front + pl.dir * m * 0.5, pl.y - m, pl.dir * pl.speed * 1.5, -40, 1)
            }
            if cleared > 0 || mound > 6 {
                nextSpray -= dt
                if nextSpray <= 0 {
                    nextSpray = 0.12
                    let u = rng.unit(), v = rng.unit()
                    sprays.append(Spray(picture: rng.unit() < 0.3 ? "spray-big" : "spray", x: front + pl.dir * 4, y: pl.y - 22,
                                        vx: pl.dir * (60 + 80 * v) + pl.dir * pl.speed * 0.5, vy: -110 - 60 * u,
                                        angle: (u - 0.5) * 120 * .pi / 180, spin: (v - 0.5) * 3, width: 10 + 6 * v, life: 0.55))
                }
            }
            // Up onto the Dock, and off its far end again.
            if pl.leg == 0, let d = dock, pl.dir < 0, front <= d.windowMaxX + 24, pl.x > d.windowMinX {
                pl.airborne = true
                pl.vy = -(2 * 1400 * (pl.y - d.edgeY + 18)).squareRoot()
            } else if pl.leg == 1, let d = dock, pl.x < d.windowMinX - 10 {
                pl.airborne = true; pl.vy = 0
            }
        }
        // Exhaust: a puff every 0.6 s.
        nextPuff -= dt
        if nextPuff <= 0 {
            nextPuff = 0.6
            sprays.append(Spray(picture: "puff-big", x: pl.x - pl.dir * 46 + pl.dir * (417 - 585) * 0.1, y: pl.y - 45,
                                vx: -pl.dir * 20, vy: -30, angle: 0, spin: 0.4, width: 9, life: 1.8, gravity: 0, grow: 1, alpha: 0.75))
        }
        // Off the edge it tips what it carried, then drives away (85 pt out).
        if front < 0 && pl.collected > 0 {
            var left = pl.collected * 0.25
            var n = 0
            while left > 0.05 && n < 40 {
                let piece = min(left, 8)
                w.spray(2, w.height - min(pl.collected.squareRoot() * 1.2, 48) * rng.unit(), -60 - piece * 10, -80, 1)
                left -= piece; n += 1
            }
            pl.collected = 0
        }
        if pl.x < -85 || pl.x > w.width + 85 + 46 + 10 && pl.dir > 0 {
            plough = nil
            return
        }
        plough = pl
    }
}

// MARK: - Snowmen that build themselves, arrivals, saving

/// A snowman kept between launches .
struct SavedSnowman: Codable {
    var place: String          // "ground", "dock" or "window"
    var x: Double
    var offset: Double
    var radii: [Double]
    var facing: Double
    var windowWidth: Double
    var hat: Int
}

extension SnowPlay {
    /// "Snowmen appear on their own: leave the snow alone and one appears in the drift"
    ///: after 600 s with no play (Simulation.selfBuildIdleSeconds),
    /// with fewer than five snowmen, a 0.4 chance (selfBuildChance) at each check. A small ball
    /// (radius 6) rolls 30–120 pt along the deepest drift towards the side with more room,
    /// scooping 0.3 pt a column as it goes, then two more roll up beside it and hop on top
    /// (an arc 30 pt high). Radii 1 : 0.72 : 0.5 snowmen.
    fileprivate func stepSelfBuild(dt: Double, world w: PlayWorld) {
        if selfBuild == nil {
            let k = DebugOptions.shared.timeScale
            guard selfBuildEnabled, w.snowing, snowmen.count < 5, clock - lastPlay >= 600 / k, clock >= nextSelfBuildCheck else { return }
            nextSelfBuildCheck = clock + 60 / k
            guard rng.unit() < 0.4, let run = planSelfBuild(world: w) else { return }
            selfBuild = run
            beginStage(world: w)
            return
        }
        guard var run = selfBuild, let pile = w.piles.first(where: { $0.windowID == run.pileID }),
              let id = run.ballIDs.last, let i = index(id), balls[i].scripted else { abandonSelfBuild(); return }
        run.t += dt
        let k = min(1, run.t / run.duration)
        if !run.hopping {
            let x = run.fromX + (run.toX - run.fromX) * k
            let r = run.startRadius + (run.targetRadius - run.startRadius) * k
            var cx = x - r * 0.6
            while cx <= x + r * 0.6 {
                if let c = pile.column(at: cx) { pile.heights[c] = max(0, pile.heights[c] - 0.3) }
                cx += Pile.column
            }
            balls[i].spin += (x - balls[i].x) / max(r, 1)
            balls[i].x = x; balls[i].radius = r
            let top = pile.column(at: x).map { pile.surfaceY(at: x) - pile.heights[$0] } ?? pile.edgeY
            balls[i].y = top - r + min(r * 0.15, 2.5)
            if k >= 1 {
                if run.stage == 0 {
                    // The bottom ball stays where it stopped.
                    balls[i].scripted = false; balls[i].state = .resting
                    balls[i].pileID = pile.windowID; balls[i].offset = x - pile.windowMinX
                    run.stage = 1; selfBuild = run
                    beginStage(world: w)
                    return
                }
                // Hop on top of the stack.
                guard let under = balls.first(where: { $0.id == run.ballIDs[run.stage - 1] }) else { abandonSelfBuild(); return }
                run.hopping = true; run.t = 0; run.duration = 0.5
                run.hopFrom = SIMD2(balls[i].x, balls[i].y)
                run.hopTo = SIMD2(under.x, under.y - (under.radius + balls[i].radius) + min(under.radius, balls[i].radius) * 0.18)
            }
        } else {
            let p = run.hopFrom + (run.hopTo - run.hopFrom) * k
            balls[i].x = p.x; balls[i].y = p.y - sin(.pi * k) * 30
            if k >= 1 {
                balls[i].scripted = false; balls[i].state = .resting
                balls[i].onBall = run.ballIDs[run.stage - 1]; balls[i].offset = 0
                if run.stage == 2 {
                    if let b = index(run.ballIDs[0]) {
                        makeSnowman(bottom: run.ballIDs[0], middle: run.ballIDs[1], top: run.ballIDs[2], x: balls[b].x)
                    }
                    selfBuild = nil
                    return
                }
                run.stage += 1; run.hopping = false
                selfBuild = run
                beginStage(world: w)
                return
            }
        }
        selfBuild = run
    }

    /// The deepest stretch of snow wide enough for a snowman ("a quiet drift").
    private func planSelfBuild(world w: PlayWorld) -> SelfBuildRun? {
        var best: (Pile, Double, Double)?
        for pile in w.piles where pile.heights.count > 40 {
            var c = 10
            while c < pile.heights.count - 10 {
                let x = pile.columnX(c)
                if pile.isVisible(x - 40) && pile.isVisible(x + 40) && x > 60 && x < w.width - 60 {
                    let avg = pile.heights[(c - 10)...(c + 10)].reduce(0, +) / 21
                    let clear = !balls.contains { abs($0.x - x) < 90 }
                    if clear && avg >= 3 && (best == nil || avg > best!.1) { best = (pile, avg, x) }
                }
                c += 5
            }
        }
        guard let (pile, depth, x) = best else { return nil }
        let room = (x - pile.windowMinX) - (pile.windowMaxX - x)
        let side: Double = room > 0 ? -1 : 1           // roll towards the side with more room
        let big = min(30, max(20, 18 + depth * 0.5))
        return SelfBuildRun(pileID: pile.windowID, spotX: x, side: side, radii: [big, big * 0.72, big * 0.5])
    }

    private func beginStage(world w: PlayWorld) {
        guard var run = selfBuild else { return }
        let r = run.radii[run.stage]
        if run.stage == 0 {
            let dist = max(30, min(120, 20 + rng.unit() * 100))
            run.fromX = run.spotX - run.side * dist; run.toX = run.spotX
        } else {
            let base = run.radii[0]
            run.fromX = run.spotX + run.side * (base + r + 70)
            run.toX = run.spotX + run.side * (base + r + 6)
        }
        run.duration = abs(run.toX - run.fromX) / 45
        run.t = 0; run.hopping = false
        run.startRadius = 6; run.targetRadius = r
        var b = Ball(id: nextID, x: run.fromX, y: 0, radius: 6, state: .resting, byHand: false,
                     variant: Int(rng.unit() * 4) % 4)
        b.scripted = true
        balls.append(b)
        run.ballIDs.append(nextID); nextID += 1
        selfBuild = run
    }

    private func abandonSelfBuild() {
        if let run = selfBuild {
            for id in run.ballIDs { if let i = index(id), balls[i].scripted { balls[i].scripted = false; balls[i].state = .flying } }
        }
        selfBuild = nil
    }

    /// "Three snowmen wander in from the side (five at most)": radii r, 0.72 r,
    /// 0.5 r, starting 12 pt beyond the edge and hopping in along the bottom.
    func sendSnowmen(world w: PlayWorld) {
        lastPlay = clock
        let room = max(0, 5 - snowmen.count - arrivals.count)
        guard room > 0 else { return }
        let fromLeft = rng.unit() < 0.5
        // Along the Dock if there is one, else the bottom of the screen.
        guard let pile = w.piles.first(where: { $0.windowID == -2 }) ?? w.piles.first(where: { $0.windowID == -1 }) else { return }
        for n in 0..<min(3, room) {
            let r = 18 + rng.unit() * 8
            let start = fromLeft ? -12 - r - Double(n) * 90 : w.width + 12 + r + Double(n) * 90
            let lo = max(pile.windowMinX + r + 10, 40), hi = min(pile.windowMaxX - r - 10, w.width - 40)
            guard hi > lo else { return }
            let target = fromLeft ? lo + (hi - lo) * (0.12 + 0.18 * Double(n)) : hi - (hi - lo) * (0.12 + 0.18 * Double(n))
            var ids: [Int] = []
            for (k, rr) in [r, r * 0.72, r * 0.5].enumerated() {
                var b = Ball(id: nextID, x: start, y: pile.edgeY - rr, radius: rr, state: .resting, byHand: false,
                             variant: Int(rng.unit() * 4) % 4)
                if k == 0 { b.scripted = true } else { b.onBall = ids[k - 1] }
                balls.append(b); ids.append(nextID); nextID += 1
            }
            let sid = makeSnowman(bottom: ids[0], middle: ids[1], top: ids[2], x: start, facing: fromLeft ? 1 : -1)
            arrivals.append(Arrival(snowman: sid, pileID: pile.windowID, targetX: target, hop: Double(n) * 0.3))
        }
    }

    fileprivate func stepArrivals(dt: Double, world w: PlayWorld) {
        arrivals = arrivals.compactMap { a in
            var a = a
            guard let m = snowmen.first(where: { $0.id == a.snowman }), let bi = index(m.bottom),
                  let pile = w.piles.first(where: { $0.windowID == a.pileID }) else { return nil }
            a.hop += dt
            var b = balls[bi]
            let dx = a.targetX - b.x
            let step = min(abs(dx), 90 * dt)
            b.x += dx < 0 ? -step : step
            let x = max(pile.windowMinX, min(pile.windowMaxX, b.x))
            let top = pile.column(at: x).map { pile.surfaceY(at: x) - pile.heights[$0] } ?? pile.edgeY
            b.y = top - b.radius + min(b.radius * 0.15, 2.5) - abs(sin(a.hop * 2 * .pi / 0.45)) * 10
            if abs(dx) < 0.5 {
                b.y = top - b.radius + min(b.radius * 0.15, 2.5)
                b.scripted = false; b.state = .resting; b.pileID = pile.windowID; b.offset = b.x - pile.windowMinX
                balls[bi] = b
                return nil
            }
            balls[bi] = b
            return a
        }
    }

    // MARK: Saving

    func saved(world w: PlayWorld) -> [SavedSnowman] {
        snowmen.compactMap { m in
            guard !m.held, let b = index(m.bottom), let mi = index(m.middle), let t = index(m.top),
                  balls[b].state == .resting, let pid = balls[b].pileID else { return nil }
            let place = pid == -1 ? "ground" : (pid == -2 ? "dock" : "window")
            let pile = w.piles.first { $0.windowID == pid }
            return SavedSnowman(place: place, x: balls[b].x, offset: balls[b].offset,
                                radii: [balls[b].radius, balls[mi].radius, balls[t].radius],
                                facing: m.facing, windowWidth: pile.map { $0.windowMaxX - $0.windowMinX } ?? 0, hat: m.hat)
        }
    }

    /// Puts saved snowmen back: on the same kind of surface, a window of the same
    /// width if there is one, else the bottom of the screen.
    func restore(_ list: [SavedSnowman], world w: PlayWorld) {
        for s in list.prefix(5) where s.radii.count == 3 && snowmen.count < 5 {
            var pile: Pile?
            switch s.place {
            case "dock": pile = w.piles.first { $0.windowID == -2 }
            case "window": pile = w.piles.first { $0.windowID >= 0 && abs(($0.windowMaxX - $0.windowMinX) - s.windowWidth) < 2 }
            default: pile = nil
            }
            var offset = s.offset
            if pile == nil { pile = w.piles.first { $0.windowID == -1 }; offset = s.x - (pile?.windowMinX ?? 0) }
            guard let p = pile else { continue }
            let x = p.windowMinX + offset
            guard p.column(at: x) != nil else { continue }
            var ids: [Int] = []
            for (k, r) in s.radii.enumerated() {
                var b = Ball(id: nextID, x: x, y: p.edgeY - r, radius: r, state: .resting, byHand: false,
                             variant: Int(rng.unit() * 4) % 4)
                if k == 0 { b.pileID = p.windowID; b.offset = offset } else { b.onBall = ids[k - 1] }
                balls.append(b); ids.append(nextID); nextID += 1
            }
            makeSnowman(bottom: ids[0], middle: ids[1], top: ids[2], x: x, hat: s.hat, facing: s.facing)
        }
    }
}

// MARK: - The fox

/// The fox's rig (Resources/fox-rig.json, RigDefinition): parts in rig pixels,
/// 18 to a point, standing on `ground`; whole-body poses for sitting, sleeping and the rest.
struct FoxRig {
    struct Part { let name, image: String; let size, anchor, at: SIMD2<Double>; let scale: Double; let z: Int; let shade: Double; let parent: String? }
    struct Pose { let name, image: String; let size, anchor: SIMD2<Double>; let scale: Double }
    let ground: SIMD2<Double>
    let perPoint: Double
    let parts: [Part]
    let poses: [String: Pose]
    static let shared: FoxRig? = {
        guard let url = Bundle.main.url(forResource: "fox-rig", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let g = j["ground"] as? [Double], let ppp = j["rigPixelsPerPoint"] as? Double,
              let ps = j["parts"] as? [[String: Any]], let po = j["poses"] as? [[String: Any]] else { return nil }
        func v(_ a: Any?) -> SIMD2<Double> { let d = a as? [Double] ?? [0, 0]; return SIMD2(d[0], d[1]) }
        let parts = ps.map { Part(name: $0["name"] as! String, image: $0["image"] as! String, size: v($0["size"]),
                                  anchor: v($0["anchor"]), at: v($0["at"]), scale: $0["scale"] as? Double ?? 1,
                                  z: $0["z"] as? Int ?? 0, shade: $0["shade"] as? Double ?? 1, parent: $0["parent"] as? String) }
        var poses: [String: Pose] = [:]
        for p in po {
            let name = p["name"] as! String
            poses[name] = Pose(name: name, image: p["image"] as! String, size: v(p["size"]), anchor: v(p["anchor"]),
                               scale: p["scale"] as? Double ?? 1)
        }
        return FoxRig(ground: v(g), perPoint: ppp, parts: parts, poses: poses)
    }()
}

/// The fox : "At home along the bottom of your screen: wanders, naps, shakes the
/// trees, watches your pointer"; "Turns up to topple a snowman left on its own"; "Click the fox to
/// pet it". States and pose choice ; walking gait and timings
/// designed.
struct Fox {
    enum Phase { case walkingIn, jumping, celebrating, walkingOut, wandering, sitting, napping, hitBySnow, sniffing, petted, shaking }
    var x: Double, y: Double, dir: Double
    var phase: Phase = .walkingIn
    var phaseTime = 0.0, duration = 0.0
    var goalX: Double
    var speed = 70.0
    var stride = 0.0                     // gait phase, radians
    var target: Int? = nil               // the snowman it came for
    var treeTarget: Int? = nil           // the tree it means to shake
    var starTree: Int? = nil             // the tree whose star it came for
    var carryingStar = false
    var fleeing = false
    var watchTime = 0.0
    var fightWith: Int? = nil            // SnowballFight: the snowman it is trading snowballs with
    var fightLeft = 0.0, nextThrow = 0.0, foxThrows = true
    var resident = false
    var jumpFrom = SIMD2<Double>(0, 0), jumpTo = SIMD2<Double>(0, 0)
}

extension SnowPlay {
    /// The bottom of the screen where the fox walks: the Dock's top where there is one, else the ground.
    fileprivate func foxGround(_ x: Double, world w: PlayWorld) -> Double {
        var best = w.height
        for pile in w.piles where pile.windowID < 0 {
            if let c = pile.column(at: x), pile.isVisible(x) { best = min(best, pile.surfaceY(at: x) - pile.heights[c] * 0.6) }
            else if pile.windowID == -2 && x >= pile.windowMinX && x <= pile.windowMaxX { best = min(best, pile.edgeY) }
        }
        return best
    }

    ///: a random point along the visible stretches of the bottom of the screen, each
    /// shortened by 31.25 pt at both ends (stretches under 62.5 pt don't count); none, nil.
    fileprivate func foxWanderGoal(world w: PlayWorld) -> Double? {
        guard let ground = w.piles.first(where: { $0.windowID == -1 }) else { return nil }
        let spans = ground.spans.filter { $0.upperBound - $0.lowerBound >= 62.5 }
        let total = spans.reduce(0) { $0 + ($1.upperBound - $1.lowerBound - 62.5 + 1) }
        guard total > 0 else { return nil }
        var u = rng.unit() * total
        for sp in spans {
            let len = sp.upperBound - sp.lowerBound - 62.5 + 1
            if u <= len { return max(31.25, min(w.width - 31.25, sp.lowerBound + 31.25 + min(u, len - 1))) }
            u -= len
        }
        return nil
    }

    fileprivate func loneliestSnowman(olderThan age: Double) -> Int? {
        snowmen.filter { !$0.held && clock - max($0.born, touched[$0.id] ?? 0) >= age }
            .min { max($0.born, touched[$0.id] ?? 0) < max($1.born, touched[$1.id] ?? 0) }?.id
    }

    /// "Call the fox": it comes for the lonely snowman if there is one, else just to visit.
    func sendFox(world w: PlayWorld) {
        guard fox == nil else { return }
        let target = loneliestSnowman(olderThan: 0)
        var goal = w.width * (0.25 + rng.unit() * 0.5)
        if let t = target, let m = snowmen.first(where: { $0.id == t }), let b = index(m.bottom) { goal = balls[b].x }
        let fromLeft = goal > w.width * 0.5 ? false : true
        let x = fromLeft ? -40.0 : w.width + 40
        var f = Fox(x: x, y: foxGround(max(0, min(w.width, x)), world: w), dir: fromLeft ? 1 : -1, goalX: goal)
        if let t = target, let m = snowmen.first(where: { $0.id == t }), let b = index(m.bottom) {
            f.goalX = balls[b].x - f.dir * (balls[b].radius + 34)
        }
        f.target = target
        // No lonely snowman: it goes for a tree's star instead.
        if target == nil, let t = trees.first(where: { $0.topper == 0 && $0.starBackAt == nil && !$0.held && !$0.behindDock }) {
            f.starTree = t.id
            f.goalX = t.x - f.dir * (t.width * 0.3 + 26)
        }
        f.resident = foxStays
        fox = f
    }

    fileprivate func foxCatches(_ p: CGPoint) -> Bool {
        guard let f = fox, f.phase != .jumping else { return false }
        return abs(Double(p.x) - f.x) < 30 && Double(p.y) < f.y + 2 && Double(p.y) > f.y - 42
    }

    fileprivate func stepFox(dt: Double, world w: PlayWorld) {
        // Visits: a snowman left alone for the visitor delay (Simulation.visitorDelaySeconds,
        // 300 s) brings the fox; with "the fox stays" it lives here.
        if fox == nil {
            if foxStays {
                sendFox(world: w)
            } else if foxVisits, clock >= nextFoxCheck {
                nextFoxCheck = clock + 30
                if loneliestSnowman(olderThan: visitorDelay / DebugOptions.shared.timeScale) != nil { sendFox(world: w) }
            }
        }
        hearts = hearts.compactMap { var p = $0
            p.age += dt; p.vy += p.gravity * dt; p.x += p.vx * dt; p.y += p.vy * dt
            return p.age < p.life ? p : nil
        }
        // Two snowmen fight now and then: a 35% chance at each check, if two finished
        // snowmen stand far enough apart; throws alternate, ~0.5 s apart, at most 8 in the air.
        if fight == nil && clock >= nextSnowmanFight && snowmen.count >= 2 && w.snowing {
            nextSnowmanFight = clock + 30
            if rng.unit() < 0.35 {
                let ready = snowmen.filter { m in !m.held && clock - m.born > 0.4 && !arrivals.contains { $0.snowman == m.id } }
                outer: for i in ready.indices { for j in ready.indices where j > i {
                    guard let a = index(ready[i].bottom), let b = index(ready[j].bottom) else { continue }
                    if abs(balls[a].x - balls[b].x) > balls[a].radius + balls[b].radius + 20 {
                        fight = (ready[i].id, ready[j].id, 6 + rng.unit() * 4, 0.4, rng.unit() < 0.5); break outer
                    }
                } }
            }
        }
        if var fg = fight {
            fg.timeLeft -= dt; fg.nextThrow -= dt
            let ma = snowmen.first { $0.id == fg.a }, mb = snowmen.first { $0.id == fg.b }
            if fg.timeLeft <= 0 || ma == nil || mb == nil { fight = nil } else {
                if fg.nextThrow <= 0, fightBalls.count < 8, let ta = index((fg.aThrows ? ma! : mb!).top), let tb = index((fg.aThrows ? mb! : ma!).top) {
                    let from = SIMD2(balls[ta].x + (balls[tb].x > balls[ta].x ? 1 : -1) * balls[ta].radius * 0.9, balls[ta].y - balls[ta].radius * 0.3)
                    let to = SIMD2(balls[tb].x, balls[tb].y)
                    fightBalls.append((from.x, from.y, (to.x - from.x) / 0.55, (to.y - from.y - 136.125) / 0.55, false, 0.25))
                    fg.aThrows.toggle()
                    fg.nextThrow = 0.5 + rng.unit() * 0.35
                }
                fight = fg
            }
        }
        // Fight balls fly on an arc and burst where they land.
        fightBalls = fightBalls.compactMap { b in
            var b = b
            b.age += dt; b.vy += 900 * dt; b.x += b.vx * dt; b.y += b.vy * dt
            if b.age >= 0.8 {
                w.spray(b.x, b.y, b.vx * 0.1, -80, 4)
                if b.fromFox, let f = fox, let mid = f.fightWith, let k = snowmen.firstIndex(where: { $0.id == mid }) {
                    snowmen[k].surprisedFor = 0.8
                } else if !b.fromFox, let k = snowmen.indices.min(by: { (index(snowmen[$0].top).map { hypot(balls[$0].x - b.x, balls[$0].y - b.y) } ?? 1e9) < (index(snowmen[$1].top).map { hypot(balls[$0].x - b.x, balls[$0].y - b.y) } ?? 1e9) }),
                          let ti = index(snowmen[k].top), hypot(balls[ti].x - b.x, balls[ti].y - b.y) < balls[ti].radius + 12 {
                    snowmen[k].surprisedFor = 0.8
                } else if !b.fromFox, var f = fox, f.phase == .sitting {
                    f.phaseTime = min(f.phaseTime, f.duration - 0.1); fox = f
                }
                return nil
            }
            return b
        }
        guard var f = fox else { return }
        f.phaseTime += dt
        func walk(_ speed: Double) {
            f.speed = speed
            f.x += f.dir * speed * dt
            f.stride += speed * dt / 26 * 2 * .pi
        }
        func settle() { f.y = foxGround(max(0, min(w.width, f.x)), world: w) }
        func next() {
            // What a fox does next: wander, sit, sniff or nap; a visitor soon goes home.
            f.phaseTime = 0
            f.carryingStar = false
            f.fleeing = false
            if !f.resident && (f.target == nil || snowmen.first(where: { $0.id == f.target }) == nil) && rng.unit() < 0.45 {
                f.phase = .walkingOut; f.dir = f.x >= w.width / 2 ? 1 : -1; return
            }
            let u = rng.unit()
            // "Shakes the trees": now and then it trots to a tree (not one shaken lately).
            //: a tree at least 40 pt from the edges, not shaken in the last 45 s.
            if !trees.isEmpty && rng.unit() < 0.3, let t = trees.filter({ !$0.held && !$0.falling && clock - (treeShaken[$0.id] ?? -999) > 45
                                                                          && $0.x > 40 && $0.x < w.width - 40 }).randomElement() {
                f.phase = .wandering
                f.treeTarget = t.id
                let side: Double = f.x < t.x ? -1 : 1
                f.goalX = max(30, min(w.width - 30, t.x + side * (t.width * 0.35 + 22)))
                f.dir = f.goalX > f.x ? 1 : -1
                return
            }
            //: sit 60% (4–10 s, glancing round every 1.5–4 s), nap 30% (10–25 s),
            // else wander at 45 pt/s.
            if u < 0.6 { f.phase = .sitting; f.duration = 4 + rng.unit() * 6 }
            else if u < 0.9 { f.phase = .napping; f.duration = 10 + rng.unit() * 15 }
            else if let goal = foxWanderGoal(world: w) {
                f.phase = .wandering
                f.goalX = goal
                f.dir = f.goalX > f.x ? 1 : -1
            } else if !f.resident {
                f.phase = .walkingOut; f.dir = f.x >= w.width / 2 ? 1 : -1
            } else { f.phase = .sitting; f.duration = 4 }
        }
        // Hit by a thrown snowball: startled, then it runs.
        for i in balls.indices where balls[i].thrown && balls[i].state == .flying && f.phase != .hitBySnow {
            if hypot(balls[i].x - f.x, balls[i].y - (f.y - 18)) < balls[i].radius + 20 {
                w.spray(balls[i].x, balls[i].y, -balls[i].vx * 0.1, -100, Int(balls[i].radius))
                balls[i].radius = 0
                f.phase = .hitBySnow; f.phaseTime = 0
                f.dir = balls[i].vx > 0 ? 1 : -1
            }
        }
        //: the pointer. Darting at it (within 90 pt, heading its way) sends it 150 pt
        // off at 190 pt/s; held still nearby (170 pt) it watches, turning to look, and after
        // 20 s sits down to watch (5 s at least).
        if [.wandering, .sitting, .napping].contains(f.phase), !(f.phase == .wandering && f.fleeing), let p = lastPointer {
            let dx = Double(p.x) - f.x, dy = Double(p.y) - (f.y - 42)
            let d = hypot(dx, dy)
            let v = pointerVelocity()
            let speed = hypot(v.x, v.y)
            if f.phase != .wandering || true, speed > 0, -(v.x * dx + v.y * dy) > speed * d * 0.6, d < 90 {
                let side: Double = dx <= 0 ? 1 : -1
                var to = f.x + side * 150
                if to < 31.25 || to > w.width - 31.25 { to = f.x - side * 150 }
                f.phase = .wandering; f.fleeing = true; f.phaseTime = 0
                f.goalX = max(31.25, min(w.width - 31.25, to)); f.dir = f.goalX > f.x ? 1 : -1
            } else if speed <= 40 && d < 170 {
                f.watchTime += dt
                if f.phase == .napping && d >= 80 { } else {
                    if abs(dx) > 6 && f.phase != .napping { f.dir = dx > 0 ? 1 : -1 }
                    if f.watchTime >= 20 && f.phase != .sitting {
                        f.phase = .sitting; f.phaseTime = 0; f.duration = 5
                    } else if f.phase == .sitting { f.duration = max(f.duration, f.phaseTime + 1.5) }
                }
            } else { f.watchTime = 0 }
        }
        switch f.phase {
        case .walkingIn, .wandering:
            let d = f.goalX - f.x
            f.dir = d >= 0 ? 1 : -1
            walk(f.phase == .walkingIn ? 90 : (f.fleeing ? 190 : 45))
            settle()
            if abs(d) < 3 {
                if f.target != nil, let m = snowmen.first(where: { $0.id == f.target }), let b = index(m.bottom) {
                    f.phase = .jumping; f.phaseTime = 0
                    f.jumpFrom = SIMD2(f.x, f.y)
                    f.jumpTo = SIMD2(balls[b].x - f.dir * balls[b].radius * 0.6, f.y)
                } else if let tid = f.starTree, let t = trees.first(where: { $0.id == tid }) {
                    // A leap at the tree: it shakes the star loose and runs off with it.
                    f.dir = t.x > f.x ? 1 : -1
                    f.phase = .shaking; f.phaseTime = 0; f.duration = 1.4
                    f.treeTarget = tid
                } else if let tid = f.treeTarget, let t = trees.first(where: { $0.id == tid }) {
                    f.dir = t.x > f.x ? 1 : -1
                    f.phase = .shaking; f.phaseTime = 0; f.duration = 1.4
                } else { next() }
            }
        case .jumping:
            let k = min(1, f.phaseTime / 0.5)
            let p = f.jumpFrom + (f.jumpTo - f.jumpFrom) * k
            f.x = p.x; f.y = p.y - sin(.pi * k) * 40
            if k >= 1 {
                if let t = f.target, let k = snowmen.firstIndex(where: { $0.id == t }) {
                    knockApart(k, vx: f.dir * 160, vy: -180)
                }
                f.target = nil
                f.phase = .celebrating; f.phaseTime = 0
                settle()
            }
        case .celebrating:
            if f.phaseTime > 1.5 { next() }
        case .shaking:
            settle()
            // A paw at the trunk at 0.6 s: the tree sways and its snow comes down.
            if f.phaseTime >= 0.6 && f.phaseTime - dt < 0.6, let tid = f.treeTarget, let i = trees.firstIndex(where: { $0.id == tid }) {
                shakeTree(i, strength: f.dir * 0.09, world: w)
            }
            if f.phaseTime >= 0.6 && f.phaseTime - dt < 0.6, let sid = f.starTree, let i = trees.firstIndex(where: { $0.id == sid }) {
                trees[i].starBackAt = clock + 120           // back on top in two minutes
                f.carryingStar = true
            }
            if f.phaseTime > f.duration {
                f.treeTarget = nil
                if f.carryingStar {
                    f.starTree = nil
                    f.phase = .walkingOut; f.phaseTime = 0; f.dir = f.x < w.width / 2 ? -1 : 1
                    if f.resident { f.phase = .wandering; f.goalX = f.dir < 0 ? 40 : w.width - 40 }
                } else { f.phase = .celebrating; f.phaseTime = 0.6 }
            }
        case .walkingOut:
            walk(f.fleeing ? 190 : 90); settle()
            if f.x < -60 || f.x > w.width + 60 { fox = nil; return }
        case .sitting, .sniffing, .napping:
            settle()
            // A snowball fight: a resident fox near a snowman trades throws with it for a while.
            if f.phase == .sitting && f.fightWith == nil && f.resident && clock >= nextFightCheck {
                nextFightCheck = clock + 60
                if rng.unit() < 0.25, let m = snowmen.first(where: { m in index(m.bottom).map { abs(balls[$0].x - f.x) < 220 && abs(balls[$0].x - f.x) > 60 } ?? false }) {
                    f.fightWith = m.id; f.fightLeft = 10; f.nextThrow = 0.6; f.duration = max(f.duration, 11)
                }
            }
            if let mid = f.fightWith {
                f.fightLeft -= dt; f.nextThrow -= dt
                if f.fightLeft <= 0 || snowmen.first(where: { $0.id == mid }) == nil {
                    f.fightWith = nil
                } else if f.nextThrow <= 0, let m = snowmen.first(where: { $0.id == mid }), let ti = index(m.top) {
                    let from = f.foxThrows ? SIMD2(f.x, f.y - 26) : SIMD2(balls[ti].x, balls[ti].y)
                    let to = f.foxThrows ? SIMD2(balls[ti].x, balls[ti].y) : SIMD2(f.x, f.y - 22)
                    let t = 0.8, g = 900.0
                    fightBalls.append((from.x, from.y, (to.x - from.x) / t, (to.y - from.y) / t - 0.5 * g * t, f.foxThrows, 0))
                    f.dir = balls[ti].x > f.x ? 1 : -1
                    f.foxThrows.toggle()
                    f.nextThrow = 0.9 + rng.unit() * 0.7
                }
            }
            if f.phaseTime > f.duration { next() }
            // A pointer close by catches its eye: it turns to look.
            if f.phase == .sitting, let p = lastPointer, abs(Double(p.x) - f.x) < 160 { f.dir = Double(p.x) > f.x ? 1 : -1 }
        case .hitBySnow:
            //: startled for 1.1 s, then it dashes 260 pt away at 190 pt/s (or
            // leaves, if that would take it off the screen).
            settle()
            if f.phaseTime >= 1.1 {
                let to = f.x + f.dir * 260
                f.fleeing = true
                if to > 40 && to < w.width - 40 {
                    f.phase = .wandering; f.goalX = to
                } else {
                    f.phase = .walkingOut
                }
                f.phaseTime = 0
            }
        case .petted:
            settle()
            // "Click to pet it. Hold and rub for more hearts": a heart every 0.4 s while held,
            // faster while the pointer rubs back and forth.
            let rubbing = lastPointer.map { abs(Double($0.x) - lastPetX) > 3 } ?? false
            lastPetX = lastPointer.map { Double($0.x) } ?? lastPetX
            heartTimer -= dt * (rubbing ? 2.5 : 1)
            if heartTimer <= 0 {
                heartTimer = 0.4
                hearts.append(Spray(picture: "heart", x: f.x + (rng.unit() - 0.5) * 20, y: f.y - 40, vx: (rng.unit() - 0.5) * 20, vy: -45,
                                    angle: (rng.unit() - 0.5) * 0.4, spin: 0, width: 9 + rng.unit() * 4, life: 1.3, gravity: -10))
            }
            if !foxPetHeld && f.phaseTime > 0.3 { f.phase = .celebrating; f.phaseTime = 0.4 }
        }
        fox = f
    }

    /// Its picture: a whole-body pose, or the rig trotting (FoxDrawing).
    fileprivate func foxSprites(_ add: (String, SpriteInstance) -> Void) {
        guard let f = fox, let rig = FoxRig.shared else { return }
        var pose: String?
        switch f.phase {
        case .jumping: pose = "pounce"
        case .celebrating: pose = "happy"
        case .sitting: pose = "sit"
        case .napping: pose = "sleep"
        case .sniffing: pose = "sniff"
        case .shaking: pose = f.phaseTime < 0.6 ? "crouch" : "pounce"
        case .petted: pose = "pet"
        case .hitBySnow: pose = f.phaseTime < 0.35 ? "startled" : "run"
        case .walkingIn, .walkingOut, .wandering: pose = f.carryingStar ? "star" : (f.speed > 90 ? "run" : nil)
        }
        let flip = f.dir > 0 ? -1.0 : 1.0            // painted facing left
        if let name = pose, let p = rig.poses[name] {
            let k = p.scale / rig.perPoint
            let col0 = SIMD2(k * flip, 0.0), col1 = SIMD2(0.0, k)
            let origin = SIMD2(f.x, f.y) - col0 * p.anchor.x - col1 * p.anchor.y
            add(p.image, SpriteInstance(col0: SIMD2<Float>(col0), col1: SIMD2<Float>(col1), origin: SIMD2<Float>(origin),
                                        size: SIMD2<Float>(p.size), tint: SIMD4(1, 1, 1, 1)))
            return
        }
        // The trot: diagonal legs together, the body bobbing, head nodding, tail swinging.
        let s = f.stride
        func leg(_ phase: Double, front: Bool) -> (Double, Double) {
            let upper = (front ? 0.5 : -0.42) * sin(s + phase)
            let lower = (front ? 0.45 : -0.5) * max(0, sin(s + phase + 1.3))
            return (upper, lower)
        }
        var angle: [String: Double] = [:]
        (angle["frontNearUpper"], angle["frontNearLower"]) = leg(0, front: true)
        (angle["backFarUpper"], angle["backFarLower"]) = leg(0, front: false)
        (angle["frontFarUpper"], angle["frontFarLower"]) = leg(.pi, front: true)
        (angle["backNearUpper"], angle["backNearLower"]) = leg(.pi, front: false)
        angle["body"] = 0.03 * sin(2 * s)
        angle["head"] = 0.07 * sin(2 * s + 0.6)
        angle["tail"] = 0.16 * sin(s * 0.5) + 0.05 * sin(2 * s)
        let bob = -abs(sin(s)) * 1.3 * rig.perPoint
        // World affine per part, in rig pixels.
        typealias Affine = (m: simd_double2x2, t: SIMD2<Double>)
        var world: [String: Affine] = [:]
        func transform(_ part: FoxRig.Part) -> Affine {
            if let a = world[part.name] { return a }
            let a = angle[part.name] ?? 0
            let r = simd_double2x2(SIMD2(cos(a), sin(a)), SIMD2(-sin(a), cos(a)))
            var local: Affine = (r, part.at - r * part.at)           // rotate about its pivot
            if part.name == "body" { local.t.y += bob }
            var out = local
            if let pn = part.parent, let parent = rig.parts.first(where: { $0.name == pn }) {
                let pa = transform(parent)
                out = (pa.m * local.m, pa.m * local.t + pa.t)
            }
            world[part.name] = out
            return out
        }
        for part in rig.parts.sorted(by: { $0.z < $1.z }) {
            let a = transform(part)
            // picture px p → rig: at + scale·(p − anchor) → world rig → points.
            let k = part.scale
            let m = a.m * simd_double2x2(SIMD2(k, 0), SIMD2(0, k))
            let t = a.m * (part.at - part.anchor * k) + a.t
            let toPt = simd_double2x2(SIMD2(flip / rig.perPoint, 0), SIMD2(0, 1 / rig.perPoint))
            let mm = toPt * m
            let origin = SIMD2(f.x, f.y) + toPt * (t - rig.ground)
            let sh = Float(part.shade)
            add(part.image, SpriteInstance(col0: SIMD2<Float>(mm.columns.0), col1: SIMD2<Float>(mm.columns.1),
                                           origin: SIMD2<Float>(origin), size: SIMD2<Float>(part.size), tint: SIMD4(sh, sh, sh, 1)))
        }
    }
}

// MARK: - Bells, Santa and his gift

/// "Jingle bells" : they drop in under the notch while the slingshot is
/// out, hang there swinging, and rise away. Hit one with a slingshot snowball and Santa comes.
struct JingleBells {
    enum Phase { case dropping, hanging, rising }
    var phase: Phase = .dropping
    var phaseTime = 0.0
    var swing = 0.0, swingV = 0.0          // radians, the whole bunch
    var ring = 0.0                          // seconds since the last ring
    var won = false
}

/// Santa's flight : across the screen at a cruising height, the team
/// galloping, Santa waving, a gift dropped over a target on the way.
struct SantaFlight {
    var x: Double, y: Double, dir: Double
    var time = 0.0
    var cruiseY: Double
    var giftTarget: Double
    var dropped = false
    var waveTime = 0.0
}

/// The gift : falls under a parachute, lands on the Dock or the bottom of the
/// screen, opens when clicked: a letter, a wish or a card (GiftKind).
struct SantaGift {
    enum State { case falling, landed, opening, open }
    var x: Double, y: Double, vy = 0.0
    var state: State = .falling
    var stateTime = 0.0
    var kind: Int                           // 0 letter, 1 wish, 2 card
}

/// The reindeer's harness points (santa-art.json), in the picture's points.
let harness: [String: (x: Double, y: Double)] = {
    var out: [String: (x: Double, y: Double)] = [:]
    if let url = Bundle.main.url(forResource: "santa-art", withExtension: "json"), let d = try? Data(contentsOf: url),
       let j = try? JSONSerialization.jsonObject(with: d) as? [String: [String: Double]] {
        for (k, v) in j { if let x = v["harnessX"], let y = v["harnessY"] { out[k] = (x, y) } }
    }
    return out
}()

extension SnowPlay {
    /// Bells hang 30 pt under the top inset at the middle of the screen.
    fileprivate func bellsAnchor(_ w: PlayWorld) -> SIMD2<Double> { SIMD2(w.width / 2, w.topInset) }

    fileprivate func bellsDrop(_ b: JingleBells) -> Double {
        switch b.phase {
        case .dropping: let k = min(1, b.phaseTime / 0.8); return 1 - pow(1 - k, 3) * cos(k * 6) * (1 - k)
        case .hanging: return 1
        case .rising: return max(0, 1 - b.phaseTime / 0.6)
        }
    }

    /// The big bell's centre (for hits), and the ones beside it.
    fileprivate func bellCentres(_ b: JingleBells, world w: PlayWorld) -> [SIMD2<Double>] {
        let a = bellsAnchor(w), d = bellsDrop(b)
        let hang = SIMD2(sin(b.swing), cos(b.swing))
        let top = a + SIMD2(0, -80 + 80 * d)
        return [top + hang * 54, top + hang * 46 + SIMD2(-22, 0), top + hang * 46 + SIMD2(22, 0)]
    }

    fileprivate func stepBells(dt: Double, world w: PlayWorld) {
        let want = bellsEnabled && slingshotOut && santa == nil
        if bells == nil {
            if want { bells = JingleBells() }
            return
        }
        var b = bells!
        b.phaseTime += dt
        b.ring += dt
        if b.phase == .dropping && b.phaseTime > 0.8 { b.phase = .hanging; b.phaseTime = 0 }
        if b.won && b.ring > 2.2 {
            // They come down: each bell falls, bounces and rests a while on the bottom.
            for (n, c) in bellCentres(b, world: w).enumerated() {
                fallingBells.append(Spray(picture: ["bell-big", "bell-small-1", "bell-small-2"][n], x: c.x, y: c.y,
                                          vx: (rng.unit() - 0.5) * 160, vy: -120, angle: 0, spin: (rng.unit() - 0.5) * 6,
                                          width: n == 0 ? 28 : 19, life: 7, gravity: 1400))
            }
            bells = nil
            return
        }
        if !want && b.phase != .rising { b.phase = .rising; b.phaseTime = 0 }
        if b.phase == .rising && b.phaseTime > 0.6 { bells = nil; return }
        // A pendulum: g/l with a little damping; the wind stirs it.
        b.swingV += (-b.swing * 9 - b.swingV * 0.8) * dt
        b.swing += b.swingV * dt
        // Hit by a slingshot ball: they ring, and Santa is on his way.
        if b.phase == .hanging {
            let centres = bellCentres(b, world: w)
            for i in balls.indices where balls[i].thrown && balls[i].state == .flying {
                guard let c = centres.first(where: { simd_distance($0, SIMD2(balls[i].x, balls[i].y)) < 20 + balls[i].radius }) else { continue }
                b.swingV += (balls[i].vx > 0 ? 1 : -1) * 6
                b.ring = 0
                w.spray(c.x, c.y, balls[i].vx * 0.1, -60, 10)
                balls[i].vx *= -0.2; balls[i].vy = 60; balls[i].thrown = false
                if !b.won {
                    b.won = true
                    let tints: [String] = ["confetti-r", "confetti-g", "confetti-b", "confetti-y", "confetti-w"]
                    confetti += (0..<90).map { _ in
                        let a = -.pi / 2 + (rng.unit() - 0.5) * 2.4, sp = 160 + rng.unit() * 340
                        return Spray(picture: tints[Int(rng.unit() * 5) % 5], x: c.x, y: c.y, vx: cos(a) * sp, vy: sin(a) * sp,
                                     angle: rng.unit() * 6, spin: (rng.unit() - 0.5) * 14, width: 4 + rng.unit() * 3,
                                     life: 2.4 + rng.unit() * 1.2, gravity: 260)
                    }
                    sparkles += (0..<40).map { _ in
                        let a = rng.unit() * 2 * .pi, sp = 60 + rng.unit() * 220
                        return Spray(picture: "", x: c.x, y: c.y, vx: cos(a) * sp, vy: sin(a) * sp - 60, angle: 0, spin: 0,
                                     width: 2 + rng.unit() * 2, life: 0.9 + rng.unit() * 0.6, gravity: 220)
                    }
                    santaDue = clock + 1.8
                }
            }
        }
        bells = b
    }

    /// "Santa flies by now": across the screen, high up; he drops a gift on the way.
    func sendSanta(world w: PlayWorld, withGift: Bool = true) {
        guard santa == nil else { return }
        santaBringsGift = withGift
        let fromLeft = rng.unit() < 0.5
        let cruise = w.topInset + 110 + rng.unit() * 60
        var target = w.width * (0.3 + rng.unit() * 0.4)
        if let sl = slingshot { target = max(80, min(w.width - 80, sl.x + (fromLeft ? 160 : -160))) }
        santa = SantaFlight(x: fromLeft ? -507.5 : w.width + 507.5, y: cruise, dir: fromLeft ? 1 : -1, cruiseY: cruise,
                            giftTarget: target)
    }

    fileprivate func stepSanta(dt: Double, world w: PlayWorld) {
        if santa == nil, let due = santaDue, clock >= due { santaDue = nil; sendSanta(world: w) }
        confetti = confetti.compactMap { var p = $0
            p.age += dt; p.vy += p.gravity * dt; p.vx *= exp(-2.2 * dt); p.vy = min(p.vy, 70)
            p.x += (p.vx + sin(p.age * 5 + p.angle) * 25) * dt; p.y += p.vy * dt; p.angle += p.spin * dt
            return p.age < p.life ? p : nil
        }
        fallingBells = fallingBells.compactMap { var p = $0
            p.age += dt
            let ground = groundTop(p.x, world: w) - p.width * 0.5
            p.vy += p.gravity * dt; p.x += p.vx * dt; p.y += p.vy * dt; p.angle += p.spin * dt
            if p.y >= ground {
                p.y = ground
                if p.vy > 120 { p.vy *= -0.45; p.vx *= 0.7; p.spin *= 0.6 } else { p.vy = 0; p.vx *= 0.9; p.spin *= 0.8 }
            }
            return p.age < p.life ? p : nil
        }
        sparkles = sparkles.compactMap { var p = $0
            p.age += dt; p.vy += p.gravity * dt; p.vx *= exp(-1.5 * dt); p.x += p.vx * dt; p.y += p.vy * dt
            return p.age < p.life ? p : nil
        }
        if var s = santa {
            s.time += dt
            //: 120 pt/s at the edges, easing to 60 in the middle; a bob of 8.7 pt
            // every 1.6 s; a sparkle trail every 0.05 s while on screen.
            let e = min(1, abs(s.x - w.width / 2) / (w.width * 0.35))
            s.x += s.dir * (e * e * 0.5 * (3 - 2 * e) + 0.5) * 120 * dt
            s.y = s.cruiseY + sin(s.time * 2 * .pi / 1.6) * 3 * 2.9
            if s.x > -40 && s.x < w.width + 40 && Int(s.time / 0.05) != Int((s.time - dt) / 0.05) {
                sparkles.append(Spray(picture: "", x: s.x - s.dir * 60, y: s.y + 10, vx: -s.dir * 20, vy: 10, angle: 0, spin: 0,
                                      width: 1.5 + rng.unit(), life: 0.8, gravity: 20))
            }
            // He waves while in the middle of the screen (0.3–0.7 of the width).
            s.waveTime = (s.x > w.width * 0.3 && s.x < w.width * 0.7) ? 1 : 0
            if !s.dropped && s.dir * (s.x - s.giftTarget) >= 0 {
                s.dropped = true
                if santaBringsGift {
                    gift = SantaGift(x: s.x, y: s.y + 20, kind: nextGiftKind)
                    nextGiftKind = (nextGiftKind + 1) % 3
                }
            }
            santa = (s.x < -517.5 || s.x > w.width + 517.5) ? nil : s
        }
        if var g = gift {
            g.stateTime += dt
            switch g.state {
            case .falling:
                g.vy = min(g.vy + 600 * dt, 55)          // the parachute holds it to a gentle 55 pt/s
                g.x += sin(g.stateTime * 1.7) * 12 * dt
                g.y += g.vy * dt
                let ground = groundTop(g.x, world: w)
                if g.y >= ground { g.y = ground; g.state = .landed; g.stateTime = 0 }
            case .landed:
                g.y = groundTop(g.x, world: w)
            case .opening:
                if g.stateTime > 0.45 {
                    g.state = .open; g.stateTime = 0
                    let kind = g.kind
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in self?.onGiftOpened?(kind) }
                }
            case .open:
                if g.stateTime > 4.5 { gift = nil; return }
            }
            gift = g
        }
    }

    fileprivate func groundTop(_ x: Double, world w: PlayWorld) -> Double {
        var best = w.height
        for pile in w.piles where pile.windowID < 0 {
            if let c = pile.column(at: x), pile.isVisible(x) { best = min(best, pile.surfaceY(at: x) - pile.heights[c]) }
            else if pile.windowID == -2 && x >= pile.windowMinX && x <= pile.windowMaxX { best = min(best, pile.edgeY) }
        }
        return best
    }

    fileprivate func giftCatches(_ p: CGPoint) -> Bool {
        guard let g = gift, g.state == .landed else { return false }
        return abs(Double(p.x) - g.x) < 16 && Double(p.y) > g.y - 30 && Double(p.y) < g.y + 2
    }

    fileprivate func santaSprites(_ add: (String, Double, Double, Double, Double, Bool, SIMD2<Double>, Float) -> Void, art: SnowmanArtInfo) {
        // add(name, x, y, width, angle, flip, anchor, alpha)
        if let b = bells, let anchorW = lastWorldAnchor {
            let d = bellsDrop(b)
            let top = anchorW + SIMD2(0, -80 + 80 * d)
            add("bells-ribbon", top.x, top.y + 14, 40, .pi / 2 + b.swing, false, SIMD2(0, 0.5), 1)
            let hang = SIMD2(sin(b.swing), cos(b.swing))
            let jingle = b.ring < 1 ? sin(b.ring * 40) * 0.3 * (1 - b.ring) : 0
            for (k, off) in [(1, -22.0), (2, 22.0)] {
                let c = top + hang * 46 + SIMD2(off, 0)
                add(k == 1 ? "bell-small-1" : "bell-small-2", c.x, c.y, 19, -b.swing + jingle, false, SIMD2(0.5, 0.3), 1)
            }
            let c = top + hang * 54
            add("bell-big", c.x, c.y, 28, -b.swing - jingle, false, SIMD2(0.5, 0.3), 1)
            add("bells-bow", top.x, top.y + 6, 44, -b.swing * 0.3, false, SIMD2(0.5, 0.5), 1)
        }
        if let s = santa {
            let flip = s.dir > 0                       // painted flying left
            let gallop = s.time * 2 * .pi / 0.55
            // The team ahead of the sleigh, each a little out of step.
            for k in 0..<4 {
                let name = "reindeer-\(k + 1)"
                let rx = s.x + s.dir * (130 + Double(3 - k) * 95)
                let ry = s.y - 8 + sin(gallop + Double(k) * 0.9) * 5
                add(name, rx, ry, (art.pictures[name]?.width ?? 60) * 1.45, sin(gallop + Double(k) * 0.9) * 0.06, flip, SIMD2(0.5, 0.5), 1)
            }
            // Reins: from Santa's hands to each reindeer's harness (santa-art.json harnessX/Y).
            for k in 0..<4 {
                let name = "reindeer-\(k + 1)"
                guard let info = art.pictures[name] else { continue }
                let hx = (harness[name]?.x ?? info.width / 2), hy = (harness[name]?.y ?? info.height / 2)
                let wpt = info.width * 1.45, hpt = info.height * 1.45
                let rx = s.x + s.dir * (130 + Double(3 - k) * 95)
                let ry = s.y - 8 + sin(gallop + Double(k) * 0.9) * 5
                let ax = rx + (flip ? -1 : 1) * (hx / info.width - 0.5) * wpt, ay = ry + (hy / info.height - 0.5) * hpt
                let bx = s.x + s.dir * 34, by = s.y - 10
                let len = hypot(ax - bx, ay - by), ang = atan2(ay - by, ax - bx)
                let pieces = max(1, Int(len / 24))
                for q in 0..<pieces {
                    let t0 = (Double(q) + 0.5) / Double(pieces)
                    let sag = sin(.pi * t0) * 6
                    add("rein", bx + (ax - bx) * t0, by + (ay - by) * t0 + sag, len / Double(pieces) + 1, ang, false, SIMD2(0.5, 0.5), 1)
                }
            }
            if !s.dropped { add("sleigh-gifts", s.x - s.dir * 30, s.y - 10, 43.4 * 1.3, 0, flip, SIMD2(0.5, 0.6), 1) }
            add("santa", s.x + s.dir * 8, s.y - 12, 33.8 * 1.45, 0, flip, SIMD2(0.5, 0.6), 1)
            add("sleigh", s.x, s.y + 12, 90 * 1.45, 0, flip, SIMD2(0.5, 0.5), 1)
            let arm = s.waveTime > 0 ? "santa-arm-wave-\([1, 2, 3, 2][Int(s.time / 0.16) % 4])" : "santa-arm-reins"
            add(arm, s.x + s.dir * 24, s.y - 16, (s.waveTime > 0 ? 20 : 25.4) * 1.45, 0, flip, SIMD2(0.2, 0.5), 1)
        }
        if let g = gift {
            switch g.state {
            case .falling:
                add("parachute-open", g.x, g.y - 22, 34, sin(g.stateTime * 1.7) * 0.12, false, SIMD2(0.5, 0.6), 1)
                add("gift", g.x, g.y, 18, 0, false, SIMD2(0.5, 1), 1)
            case .landed:
                add("gift", g.x, g.y + 1, 20, 0, false, SIMD2(0.5, 1), 1)
            case .opening:
                add("gift-opening", g.x, g.y + 1, 22, 0, false, SIMD2(0.5, 1), 1)
            case .open:
                add("gift-open", g.x, g.y + 1, 28, 0, false, SIMD2(0.5, 1), 1)
                let item = ["item-letter", "item-wish", "item-card"][g.kind]
                let k = min(1, g.stateTime / 0.8)
                let a = Float(min(1, (4.5 - g.stateTime) / 0.8))
                add(item, g.x, g.y - 20 - 50 * (1 - pow(1 - k, 2)), 46, sin(g.stateTime * 2) * 0.08, false, SIMD2(0.5, 0.5), a)
            }
        }
    }
}

// MARK: - Christmas trees

/// A Christmas tree : "Add a Christmas tree (up to three). Click a tree
/// where the ornaments sit is designed (a seeded scatter over the cone, garlands in rows).
struct ChristmasTree: Codable {
    static let kinds = ["tree-small", "tree-medium", "tree-large", "tree-bonsai"]
    static let kindNames = ["Small", "Medium", "Large", "Bonsai"]
    /// TreeArt layout tables: height, crown length (from the tip),
    /// widest half-width and where it is widest; indexed bonsai, small, medium, large.
    static let baseHeight = [180.0, 270.0, 400.0, 90.0]
    static let table: [(len: Double, maxW: Double, vW: Double)] = [(0.8286, 65.034549, 0.6975), (0.8423, 98.43539310000001, 0.7109),
                                                                    (0.8267, 143.99144, 0.7551), (0.6485, 35.197911000000005, 0.5594)]
    static let toppers = ["topper-star", "topper-snowflake", "topper-heart", "topper-bow", "topper-bell", "topper-spire"]
    static let topperNames = ["Star", "Snowflake", "Heart", "Bow", "Bell", "Spire"]
    static let ornamentNames = ["Baubles", "Bells", "Bows", "Candy canes", "Gingerbread", "Stars", "Lights", "Tinsel"]
    var id: Int
    var kind: Int
    var scale = 0.6
    var topper = 0                       // −1 none
    var ornaments: [Int] = [0, 6]
    var seed: UInt64
    var x: Double, y: Double
    var pileID: Int? = nil
    var offset = 0.0
    var held = false, falling = false, vy = 0.0
    var behindDock = false               // stands at the bottom of the screen, behind the Dock
    var starBackAt: Double? = nil        // the fox ran off with its star; it comes back later
    var snow = 0.0                       // 0…1, snow lying on its branches
    var swayTime = 9.0, swayStrength = 0.0
    var height: Double { Self.baseHeight[kind] * scale }
    var pictureSize: SIMD2<Double> { [SIMD2(433.0, 595), SIMD2(642, 875), SIMD2(1028, 1425), SIMD2(161, 202)][kind] }
    var width: Double { height * pictureSize.x / pictureSize.y }
}

extension SnowPlay {
    /// "Add a Christmas tree": on the bottom of the screen (or the Dock), at most three.
    func addTree(world w: PlayWorld) -> Bool {
        guard trees.count < 3 else { return false }
        let taken = trees.map(\.x)
        var x = w.width * 0.5
        for _ in 0..<20 {
            let c = w.width * (0.12 + rng.unit() * 0.76)
            if taken.allSatisfy({ abs($0 - c) > 120 }) { x = c; break }
        }
        var t = ChristmasTree(id: nextID, kind: trees.count % 3 == 0 ? 1 : (trees.count == 1 ? 0 : 2), seed: rng.next(),
                              x: x, y: -200)
        nextID += 1
        t.falling = true
        t.y = 0
        trees.append(t)
        settleTree(trees.count - 1, world: w, drop: false, bottomOnly: true)
        return true
    }

    /// Stands it on the highest surface under it (a window top, the Dock, the bottom).
    fileprivate func settleTree(_ i: Int, world w: PlayWorld, drop: Bool, bottomOnly: Bool = false) {
        var t = trees[i]
        var best: (Pile, Double)?
        for pile in w.piles where !bottomOnly || pile.windowID < 0 {
            guard let c = pile.column(at: t.x), pile.isVisible(t.x) else { continue }
            let top = pile.surfaceY(at: t.x) - pile.heights[c] * 0.5
            if drop && top < t.y - 4 { continue }          // only what is below it
            if best == nil || top < best!.1 { best = (pile, top) }
        }
        if let (pile, top) = best {
            t.y = top; t.pileID = pile.windowID; t.offset = t.x - pile.windowMinX
        } else {
            t.y = w.height; t.pileID = nil
        }
        t.falling = false
        trees[i] = t
    }

    fileprivate func treeAt(_ p: CGPoint) -> Int? {
        trees.lastIndex { t in
            let x = Double(p.x), y = Double(p.y)
            guard y <= t.y && y >= t.y - t.height else { return false }
            let v = (y - (t.y - t.height)) / t.height        // 0 at the tip
            return abs(x - t.x) <= max(t.width * 0.12, t.width * 0.5 * min(1, v * 1.1))
        }
    }

    /// Sway it; the snow on its branches falls.
    fileprivate func shakeTree(_ i: Int, strength: Double, world w: PlayWorld) {
        var t = trees[i]
        t.swayTime = 0; t.swayStrength = strength
        treeShaken[t.id] = clock
        if t.snow > 0.05 {
            let n = Int(t.snow * t.height * 0.4)
            for _ in 0..<n {
                let v = 0.2 + rng.unit() * 0.75
                let x = t.x + (rng.unit() * 2 - 1) * t.width * 0.45 * v
                w.spray(x, t.y - t.height * (1 - v * 0.82), strength * 300, 20, 1)
            }
            t.snow = 0
        }
        trees[i] = t
    }

    fileprivate func stepTrees(dt: Double, world w: PlayWorld) {
        for i in trees.indices {
            var t = trees[i]
            t.swayTime += dt
            if let back = t.starBackAt, clock >= back { t.starBackAt = nil }
            // Snow settles on the branches while it snows (full in about four minutes), and
            // slowly goes when it doesn't.
            t.snow = w.snowing ? min(1, t.snow + dt / 240) : max(0, t.snow - dt / 600)
            if t.held, let p = lastPointer {
                let nx = Double(p.x) + Double(treeGrab.dx)
                if abs(nx - t.x) > 2 && t.snow > 0.3 { trees[i] = t; shakeTree(i, strength: (nx - t.x) > 0 ? -0.05 : 0.05, world: w); t = trees[i] }
                t.x = nx; t.y = Double(p.y) + Double(treeGrab.dy)
            } else if t.behindDock {
                t.y = w.height
            } else if t.falling {
                t.vy += 1400 * dt; let prev = t.y; t.y += t.vy * dt
                trees[i] = t
                var landed = false
                for pile in w.piles {
                    guard let c = pile.column(at: t.x), pile.isVisible(t.x) else { continue }
                    let top = pile.surfaceY(at: t.x) - pile.heights[c] * 0.5
                    if prev <= top + 1 && t.y >= top { landed = true; break }
                }
                if landed || t.y >= w.height { settleTree(i, world: w, drop: false); continue }
            } else if let id = t.pileID {
                if let pile = w.piles.first(where: { $0.windowID == id }) {
                    t.x = pile.windowMinX + t.offset
                    if let c = pile.column(at: t.x) { t.y = pile.surfaceY(at: t.x) - pile.heights[c] * 0.5 }
                    else { t.falling = true; t.vy = 0; t.pileID = nil }
                } else { t.falling = true; t.vy = 0; t.pileID = nil }
            }
            trees[i] = t
        }
    }

    func updateTree(_ t: ChristmasTree) {
        if let i = trees.firstIndex(where: { $0.id == t.id }) {
            let keep = trees[i]
            var n = t
            n.x = keep.x; n.y = keep.y; n.pileID = keep.pileID; n.offset = keep.offset
            trees[i] = n
        }
    }
    func removeTree(_ id: Int) { trees.removeAll { $0.id == id } }

    /// Boxes to clear so the real Dock shows in front of the trees standing behind it.
    func dockErasures(world w: PlayWorld) -> [CGRect] {
        guard let dock = w.piles.first(where: { $0.windowID == -2 }) else { return [] }
        return trees.filter(\.behindDock).map { t in
            CGRect(x: t.x - t.width * 0.6, y: dock.edgeY, width: t.width * 1.2, height: w.height - dock.edgeY)
                .intersection(CGRect(x: dock.windowMinX, y: dock.edgeY, width: dock.windowMaxX - dock.windowMinX, height: w.height - dock.edgeY))
        }
    }

    /// Snow on the branches: soft white lumps along the tiers, more as it builds up.
    func treeSnow() -> [BallInstance] {
        var out: [BallInstance] = []
        for t in trees where t.snow > 0.02 && !t.behindDock || (t.behindDock && t.snow > 0.02) {
            var g = SplitMix64(state: t.seed ^ 0x5a0)
            let h = t.height, base = t.kind == 3 ? 0.62 : 0.82, halfW = t.width * (t.kind == 3 ? 0.45 : 0.47)
            let sway = t.swayStrength * sin(t.swayTime * 12) * exp(-t.swayTime * 3)
            let n = Int(Double(max(4, Int(h / 6))) * t.snow)
            for _ in 0..<n {
                let v = 0.1 + g.unit() * 0.88
                let u = (g.unit() * 2 - 1)
                var p = SIMD2(t.x + u * halfW * v, t.y - h + v * base * h)
                p = rotateAbout(p, SIMD2(t.x, t.y), sway)
                let r = (1.6 + g.unit() * 2.2) * (0.5 + t.snow * 0.5) * max(0.6, h / 140)
                out.append(BallInstance(center: SIMD2<Float>(p), halfSize: SIMD2(Float(r * 1.6), Float(r * 0.7)), spin: 0, kind: 0, alpha: 0.95))
            }
        }
        return out
    }

    fileprivate func rotateAbout(_ p: SIMD2<Double>, _ o: SIMD2<Double>, _ a: Double) -> SIMD2<Double> {
        let d = p - o
        return o + SIMD2(d.x * cos(a) - d.y * sin(a), d.x * sin(a) + d.y * cos(a))
    }

    fileprivate func treeSprites(behindDock: Bool, time: Double = 0, _ outer: (String, Double, Double, Double, Double, Bool, SIMD2<Double>, Float) -> Void) {
        withoutActuallyEscaping(outer) { outer in
        for t in trees where t.behindDock == behindDock {
            let h = t.height, w = t.width
            let sway = t.swayStrength * sin(t.swayTime * 12) * exp(-t.swayTime * 3)
            let origin = SIMD2(t.x, t.y)
            // Everything on the tree turns with it about the foot.
            let add: (String, Double, Double, Double, Double, Bool, SIMD2<Double>, Float) -> Void = { name, x, y, wd, a, f, an, al in
                let p = self.rotateAbout(SIMD2(x, y), origin, sway)
                outer(name, p.x, p.y, wd, a + sway, f, an, al)
            }
            add(ChristmasTree.kinds[t.kind], t.x, t.y, w, 0, false, SIMD2(0.5, 0.995), 1)
            // The layout, in the tree's own points (k scales the table).
            let k = h / ChristmasTree.baseHeight[t.kind]
            let H = ChristmasTree.baseHeight[t.kind]
            let (len, maxW, vW) = ChristmasTree.table[t.kind]
            func halfWidth(_ v: Double) -> Double {
                guard v > 0 else { return 0 }
                if v <= vW { return maxW * pow(v / vW, 0.9) }
                return maxW * (1 - 0.35 * min(1, (v - vW) / max(len - vW, 0.01)))
            }
            func at(_ x: Double, _ y: Double) -> (Double, Double) { (t.x + x * k, t.y + y * k) }
            let unit = H * 0.065
            // Tinsel: garland rows, 9 points each, sagging in the middle.
            if t.ornaments.contains(7) {
                let rows = max(1, Int(H / 150 * 3))
                for r in 0..<rows {
                    let v = len * ((Double(r) + 0.5) / Double(rows)) * 0.95 + 0.05
                    let wv = halfWidth(v) * 0.86
                    var prev: (Double, Double)?
                    for j in 0...8 {
                        let u = Double(j) / 8
                        let p = (2 * wv * u - wv, unit * sin(.pi * u) * 1.1 - H * (1 - v) - unit * (u - 0.5))
                        if let q = prev {
                            let (ax, ay) = at(q.0, q.1), (bx, by) = at(p.0, p.1)
                            add("ornament-tinsel", (ax + bx) / 2, (ay + by) / 2, hypot(bx - ax, by - ay) * 1.15,
                                atan2(by - ay, bx - ax), false, SIMD2(0.5, 0.5), 1)
                        }
                        prev = p
                    }
                }
            }
            // Lights: rows of bulbs on a drooping wire, colours in turn.
            if t.ornaments.contains(6) {
                let n = Int(H / 150 * 4) < 3 ? 2 : Int(H / 150 * 4)
                let spacing = max(6, unit * 1.3)
                for r in 0..<n {
                    let v = len * ((Double(r) + 0.75) / (Double(n) + 0.4))
                    let wv = halfWidth(v) * 0.8
                    let count = max(3, Int(2 * wv / spacing))
                    for j in 0...count {
                        let u = Double(j) / Double(count)
                        let y = unit * (u - 0.5) * 0.8 + unit * sin(.pi * u) * 0.9 - H * (1 - v)
                        let lim = halfWidth(min(len, y / H + 1)) * 0.92
                        let x = max(-lim, min(lim, 2 * wv * u - wv))
                        let (px, py) = at(x, y)
                        let on = sin(time * (1.1 + Double((r + j) % 5) * 0.23) + Double(j)) > -0.6
                        add(on ? "ornament-bulb-on" : "ornament-bulb-off", px, py, unit * 0.32 * k, 0, false,
                            SIMD2(0.5, 0.15), 1)
                    }
                }
            }
            // Hanging ornaments: a seeded scatter over 0.2–0.97 of the crown and 78% of its
            // width, kept apart by 1.05 units; baubles H/150 × 12, other kinds H/150 × 4.
            var g = SplitMix64(state: t.seed)
            var placed: [SIMD2<Double>] = []
            let pics: [Int: [String]] = [0: ["ornament-bauble-red", "ornament-bauble-gold", "ornament-bauble-silver"],
                                         1: ["ornament-bell"], 2: ["ornament-bow"], 3: ["ornament-candy-cane"],
                                         4: ["ornament-gingerbread"], 5: ["ornament-star"]]
            for kind in t.ornaments.sorted() where kind < 6 {
                let names = pics[kind]!
                let count = kind == 0 ? max(3, Int(H / 150 * 12)) : max(1, Int(H / 150 * 4))
                for n in 0..<count {
                    for _ in 0..<40 {
                        let v = len * (g.unit() * 0.77 + 0.2)
                        let wv = halfWidth(v) * 0.78
                        let p = SIMD2(2 * wv * g.unit() - wv, (1 - v) * -H)
                        if placed.allSatisfy({ simd_distance($0, p) >= unit * 1.05 }) {
                            placed.append(p)
                            let (px, py) = at(p.x, p.y)
                            add(names[n % names.count], px, py, unit * (kind == 0 ? 0.95 : 1.1) * k, 0, false, SIMD2(0.5, 0.2), 1)
                            break
                        }
                    }
                }
            }
            let topY = t.y - h
            if t.topper >= 0 && !(t.topper == 0 && t.starBackAt != nil) {
                let name = ChristmasTree.toppers[t.topper]
                add(name, t.x, topY + h * 0.05, h * (name == "topper-spire" ? 0.1 : 0.16), 0, false, SIMD2(0.5, 0.95), 1)
            }
        }
        }
    }
}

// MARK: - Fairy lights

extension SnowPlay {
    /// Fairy lights (FairyLightsDrawing; Simulation.lightEdges): a wire along each window's visible
    /// top edge, sagging between hooks about 70 pt apart, with bulbs every 22 pt in turn red,
    /// gold, green and blue, each twinkling at its own pace. Spacing and colours designed.
    fileprivate func fairyLightSprites(world w: PlayWorld, time: Double,
                                       _ add: (String, Double, Double, Double, Double, Bool, SIMD2<Double>, Float, SIMD3<Float>) -> Void) {
        guard fairyLightsOn else { return }
        let colours: [SIMD3<Float>] = [SIMD3(1, 0.35, 0.3), SIMD3(1, 0.85, 0.4), SIMD3(0.45, 1, 0.5), SIMD3(0.45, 0.65, 1)]
        for pile in w.piles where pile.windowID >= 0 {
            for span in pile.spans where span.upperBound - span.lowerBound > 60 {
                let lo = max(span.lowerBound, pile.windowMinX + 10), hi = min(span.upperBound, pile.windowMaxX - 10)
                guard hi - lo > 40 else { continue }
                let hooks = max(1, Int(((hi - lo) / 70).rounded()))
                let gap = (hi - lo) / Double(hooks)
                func wireY(_ x: Double) -> Double {
                    let k = ((x - lo) / gap).truncatingRemainder(dividingBy: 1)
                    return pile.edgeY + 2 + 7 * 4 * k * (1 - k)
                }
                var x = lo
                while x < hi {
                    let x2 = min(hi, x + 6)
                    let a = SIMD2(x, wireY(x)), b = SIMD2(x2, wireY(x2))
                    let ang = atan2(b.y - a.y, b.x - a.x)
                    add("slingshot-band", (a.x + b.x) / 2, (a.y + b.y) / 2, simd_distance(a, b) + 0.5, ang, false,
                        SIMD2(0.5, 0.5), 1, SIMD3(0.12, 0.2, 0.1))
                    x = x2
                }
                var n = 0
                var bx = lo + 11
                while bx < hi - 5 {
                    let c = colours[n % colours.count]
                    let seed = Double((pile.windowID &* 31 &+ n) % 97)
                    let tw = 0.65 + 0.35 * sin(time * (1.3 + seed.truncatingRemainder(dividingBy: 7) * 0.21) + seed)
                    let off = sin(time * 0.37 + seed * 1.7) > 0.93
                    add(off ? "ornament-bulb-off" : "ornament-bulb-on", bx, wireY(bx), 5, sin(seed) * 0.25, false,
                        SIMD2(0.5, 0.1), 1, off ? SIMD3(1, 1, 1) : c * Float(tw) + SIMD3(repeating: Float(0.25 * tw)))
                    bx += 22; n += 1
                }
            }
        }
    }
}

/// Sizes of the snowman pictures (Resources/snowman-art.json).
struct SnowmanArtInfo {
    struct Picture { let width, height, contentWidth: Double }
    let pictures: [String: Picture]
    static let shared: SnowmanArtInfo = {
        var out: [String: Picture] = [:]
        for file in ["snowman-art", "plough-art", "santa-art"] {
            if let url = Bundle.main.url(forResource: file, withExtension: "json"),
               let data = try? Data(contentsOf: url),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Double]] {
                for (name, v) in json {
                    let w = v["width"] ?? 0, h = v["height"] ?? 0
                    out[name] = Picture(width: w, height: h, contentWidth: v["contentWidth"] ?? w)
                }
            }
        }
        // The slingshot's pictures (SlingshotArt), by their pixel sizes.
        for (name, w, h) in [("slingshot-frame", 291.0, 480.0), ("slingshot-pouch", 200.0, 134.0),
                             ("slingshot-pouch-pulled", 240.0, 73.0), ("slingshot-band", 256.0, 42.0),
                             ("bell-big", 141, 160), ("bell-small-1", 95, 110), ("bell-small-2", 93, 110),
                             ("bells-bow", 300, 198), ("bells-ribbon", 256, 39), ("parachute-open", 303, 400),
                             ("item-letter", 200, 126), ("item-wish", 240, 88), ("item-card", 200, 129),
                             ("tree-small", 433, 595), ("tree-medium", 642, 875), ("tree-large", 1028, 1425), ("tree-bonsai", 161, 202),
                             ("topper-bell", 165, 182), ("topper-bow", 194, 186), ("topper-heart", 173, 178),
                             ("topper-snowflake", 166, 209), ("topper-spire", 91, 261), ("topper-star", 187, 200),
                             ("ornament-bauble-gold", 97, 126), ("ornament-bauble-red", 97, 126), ("ornament-bauble-silver", 98, 126),
                             ("ornament-bell", 102, 117), ("ornament-bow", 120, 112), ("ornament-candy-cane", 71, 112),
                             ("ornament-gingerbread", 105, 125), ("ornament-light-string", 289, 70), ("ornament-star", 111, 109),
                             ("ornament-tinsel", 250, 66), ("ornament-bulb-on", 31, 72), ("ornament-bulb-off", 33, 77), ("heart", 64, 60), ("rein", 64, 4), ("confetti-r", 8, 5), ("confetti-g", 8, 5),
                             ("confetti-b", 8, 5), ("confetti-y", 8, 5), ("confetti-w", 8, 5)] {
            if out[name] == nil { out[name] = Picture(width: w, height: h, contentWidth: w) }
        }
        return SnowmanArtInfo(pictures: out)
    }()
}

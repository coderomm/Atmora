import Foundation
import simd

/// `AuroraUniforms` in the shader (128 bytes).
struct AuroraUniforms {
    var viewSize: SIMD2<Float>
    var designScale: Float
    var time: Float
    var rayClock: Float
    var strength: Float
    var sky: Float
    var topInset: Float
    var shape: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)   // y0, amplitude, frequency, speed
    var look: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)    // height, brightness, seed, unused
}

/// The northern lights (Aurora, ported from; curtains from the static
/// table at; uniforms as AuroraRenderer builds them).
/// "The northern lights ripple behind your windows. Every half minute or so the lights surge
/// brighter by themselves."
struct Aurora {
    struct Curtain { let y0, amplitude, frequency, speed, height, brightness, seed: Double }
    static let curtains = [
        Curtain(y0: 290, amplitude: 48, frequency: 0.0036, speed: 0.07, height: 250, brightness: 0.9, seed: 3),
        Curtain(y0: 235, amplitude: 34, frequency: 0.0051, speed: -0.05, height: 200, brightness: 0.5, seed: 11),
        Curtain(y0: 345, amplitude: 28, frequency: 0.0029, speed: 0.04, height: 160, brightness: 0.35, seed: 23),
    ]

    var isOn = false
    var brightness = 0.8
    var reduceMotion = false
    var nightSky = true
    private(set) var level = 0.0
    private(set) var surge = 0.0
    private(set) var time = 0.0
    private(set) var rayClock = 0.0
    private var nextSurge = 30.0
    private var rng = SplitMix64(state: UInt64.random(in: 0...UInt64.max))

    mutating func step(_ dt: Double) {
        // Fades in over 2.5 s, out at 0.5 a second.
        let target = isOn ? 1.0 : 0.0
        level = level < target ? min(target, level + dt / 2.5) : max(target, level - dt * 0.5)
        guard level > 0 else { return }
        time += dt
        // The rays shimmer faster during a surge; half as fast with Reduce Motion.
        rayClock += dt * (surge * 2 + 1) * (reduceMotion ? 0.5 : 1)
        surge = max(0, surge - dt / 6)
        if isOn && !reduceMotion {
            nextSurge -= dt
            if nextSurge <= 0 {
                surge = 1
                nextSurge = 25 + rng.unit() * 20
            }
        }
    }

    /// "Make the lights surge now" (the menu's aurora action).
    mutating func surgeNow() { surge = 1 }

    var isVisible: Bool { level > 0 }

    func uniforms(width: Double, height: Double, topInset: Double) -> AuroraUniforms {
        func shape(_ c: Curtain) -> SIMD4<Float> { SIMD4(Float(c.y0), Float(c.amplitude), Float(c.frequency), Float(c.speed)) }
        func look(_ c: Curtain) -> SIMD4<Float> { SIMD4(Float(c.height), Float(c.brightness), Float(c.seed), 0) }
        let c = Self.curtains
        return AuroraUniforms(
            viewSize: SIMD2(Float(width), Float(height)),
            designScale: Float(max(height, 1) / 956),
            time: Float(time.truncatingRemainder(dividingBy: 86_400)),
            rayClock: Float(rayClock.truncatingRemainder(dividingBy: 86_400)),
            strength: Float(level * brightness * (surge * 0.75 + 1)),
            sky: Float(nightSky ? level : 0),
            topInset: Float(topInset),
            shape: (shape(c[0]), shape(c[1]), shape(c[2])),
            look: (look(c[0]), look(c[1]), look(c[2])))
    }
}

import Foundation
import AppKit
import Combine

/// What falls or flies across the screen. Stage 1 implements snow and blizzard; the others
/// are listed so Settings matches effect picker.
enum WeatherEffect: String, CaseIterable, Identifiable {
    case snow, blizzard, rain, sakura, leaves, fireworks, fireflies, starfall, aurora
    var id: String { rawValue }
    var title: String {
        switch self {
        case .snow: return "Snow"
        case .blizzard: return "Blizzard"
        case .rain: return "Rain"
        case .sakura: return "Sakura"
        case .leaves: return "Leaves"
        case .fireworks: return "Fireworks"
        case .fireflies: return "Fireflies"
        case .starfall: return "Starfall"
        case .aurora: return "Aurora"
        }
    }
    var blurb: String {
        switch self {
        case .snow: return "Falls near and far, and settles on your windows and the Dock."
        case .blizzard: return "Thick snow driven sideways by strong gusts, with fog over the wallpaper (never over windows)"
        case .rain: return "Pours down and splashes on window tops and the Dock."
        case .sakura: return "Cherry blossom drifts down and settles on your windows."
        case .leaves: return "Autumn leaves twirl down and gather on the Dock."
        case .fireworks: return "Rockets climb, open into stars and fade to glowing embers."
        case .fireflies: return "Float low across the screen, glowing on and off."
        case .starfall: return "Shooting stars cross the sky and burst on your windows."
        case .aurora: return "The northern lights ripple behind your windows."
        }
    }
}

/// "Snow in front of windows: In front of what you read and type: none, a light sprinkle, or the full snowfall"
enum SnowOverWindows: String, CaseIterable, Identifiable {
    case none, few, all
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "None"
        case .few: return "A few faint flakes"
        case .all: return "All of it"
        }
    }
}

/// All user settings, kept in UserDefaults. Published so the overlay reacts at once.
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    @Published var enabled: Bool { didSet { d.set(enabled, forKey: "enabled") } }
    @Published var effect: WeatherEffect { didSet { d.set(effect.rawValue, forKey: "effect") } }
    /// How much snow, 0.1…1 (range; default 0.35).
    @Published var amount: Double { didSet { d.set(amount, forKey: "amount") } }
    /// Falling speed, 0.5…2 (default 1).
    @Published var speed: Double { didSet { d.set(speed, forKey: "speed") } }
    /// Pushes the snow sideways, −1 (left) … 1 (right).
    @Published var wind: Double { didSet { d.set(wind, forKey: "wind") } }
    /// Builds up on window tops, the Dock and the bottom of the screen.
    @Published var piles: Bool { didSet { d.set(piles, forKey: "piles") } }
    /// How deep it gets on the Dock and the bottom of the screen, 6…60 pt (default 60).
    @Published var depth: Double { didSet { d.set(depth, forKey: "pileHeight") } }
    /// Twice the snow, in larger flakes.
    @Published var bigFlakes: Bool { didSet { d.set(bigFlakes, forKey: "bigFlakes") } }
    @Published var overWindows: SnowOverWindows { didSet { d.set(overWindows.rawValue, forKey: "overWindows") } }
    /// Snow melts on window tops and the Dock instead of piling up.
    @Published var keepWindowsClear: Bool { didSet { d.set(keepWindowsClear, forKey: "keepWindowsClear") } }
    /// "Play with snow": roll snowballs, throw them, build snowmen. Off: clicks always go to your apps.
    @Published var playWithSnow: Bool { didSet { d.set(playWithSnow, forKey: "playWithSnow") } }
    /// "Snowmen appear on their own": leave the snow alone and one appears in the drift.
    /// "The fox stays": it lives along the bottom of your screen instead of visiting now and then.
    @Published var foxStays: Bool { didSet { d.set(foxStays, forKey: "foxStays") } }
    /// "What Santa should call you" (empty: "Dear friend"). Stays on this Mac.
    @Published var santaName: String { didSet { d.set(santaName, forKey: "santaName") } }
    /// "Save my wishes on this Mac" (off: a wish is gone once sent to Santa).
    @Published var keepWishes: Bool { didSet { d.set(keepWishes, forKey: "keepWishes") } }
    /// Santa flies by every few hours; a gift once a day. "All year round" or from 1 December.
    @Published var santaVisits: Bool { didSet { d.set(santaVisits, forKey: "santaVisits") } }
    @Published var santaAnyTime: Bool { didSet { d.set(santaAnyTime, forKey: "santaAnyTime") } }
    /// Fairy lights strung along the tops of your windows.
    @Published var fairyLights: Bool { didSet { d.set(fairyLights, forKey: "fairyLights") } }
    @Published var cardFooter: Bool { didSet { d.set(cardFooter, forKey: "cardFooter") } }
    @Published var hasOnboarded: Bool { didSet { d.set(hasOnboarded, forKey: "hasOnboarded") } }
    @Published var selfBuildSnowmen: Bool { didSet { d.set(selfBuildSnowmen, forKey: "selfBuildSnowmen") } }
    @Published var hideOverFullScreen: Bool { didSet { d.set(hideOverFullScreen, forKey: "hideOverFullScreen") } }
    /// Rain: "Light drizzle to heavy rain" (default 0.7).
    @Published var rainAmount: Double { didSet { d.set(rainAmount, forKey: "rainAmount") } }
    /// "An occasional far-off flash" (default on, off with Reduce Motion).
    @Published var lightning: Bool { didSet { d.set(lightning, forKey: "lightning") } }
    /// Sakura: "From a few petals to a flurry" (default 0.7). Leaves (default 0.7).
    @Published var sakuraAmount: Double { didSet { d.set(sakuraAmount, forKey: "sakuraAmount") } }
    @Published var leavesAmount: Double { didSet { d.set(leavesAmount, forKey: "leavesAmount") } }
    /// Fireworks: "How often the show starts" (default 0.6); "Fireworks go up on their own";
    /// "Click the desktop to set one off"; "A one-minute show at midnight on New Year's Day".
    @Published var fireworksAmount: Double { didSet { d.set(fireworksAmount, forKey: "fireworksAmount") } }
    @Published var fireworksShow: Bool { didSet { d.set(fireworksShow, forKey: "fireworksShow") } }
    @Published var clickToLaunch: Bool { didSet { d.set(clickToLaunch, forKey: "clickToLaunch") } }
    @Published var newYearShow: Bool { didSet { d.set(newYearShow, forKey: "newYearShow") } }
    /// Fireflies: "How many at a time" (default 0.7).
    @Published var firefliesAmount: Double { didSet { d.set(firefliesAmount, forKey: "firefliesAmount") } }
    /// Starfall: "How often they appear" (0.7); twinkling stars (on); "Click for a shooting star" (off).
    @Published var starfallAmount: Double { didSet { d.set(starfallAmount, forKey: "starfallAmount") } }
    @Published var starfallStars: Bool { didSet { d.set(starfallStars, forKey: "starfallStars") } }
    @Published var clickForMeteor: Bool { didSet { d.set(clickForMeteor, forKey: "clickForMeteor") } }
    /// Aurora: "Soft glow to bright, dancing light" (default 0.8).
    @Published var auroraBrightness: Double { didSet { d.set(auroraBrightness, forKey: "auroraBrightness") } }
    /// "Light snow falling in front of the lights".
    @Published var auroraSnow: Bool { didSet { d.set(auroraSnow, forKey: "auroraSnow") } }
    /// "Shades the top of your wallpaper so the lights stand out on any picture".
    @Published var auroraNightSky: Bool { didSet { d.set(auroraNightSky, forKey: "auroraNightSky") } }
    /// Display IDs the user switched off.
    @Published var disabledScreens: Set<UInt32> { didSet { d.set(Array(disabledScreens), forKey: "disabledScreens") } }

    private init() {
        // Values saved by early versions used other scales: start those afresh once.
        if !d.bool(forKey: "settingsV2") {
            for k in ["amount", "speed", "wind", "depth", "overWindows"] { d.removeObject(forKey: k) }
            d.set(true, forKey: "settingsV2")
        }
        // defaults.
        d.register(defaults: [
            "enabled": true, "effect": WeatherEffect.snow.rawValue, "amount": 0.35, "speed": 1.0,
            "wind": 0.12, "piles": true, "pileHeight": 60.0, "bigFlakes": false,
            "overWindows": SnowOverWindows.few.rawValue, "keepWindowsClear": false, "playWithSnow": true, "selfBuildSnowmen": true, "foxStays": false, "santaName": "", "keepWishes": false, "santaVisits": true, "santaAnyTime": false,
            "fairyLights": false, "hasOnboarded": false, "cardFooter": true,
            "hideOverFullScreen": true,
            "rainAmount": 0.7, "lightning": !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            "sakuraAmount": 0.7, "leavesAmount": 0.7,
            "fireworksAmount": 0.6, "fireworksShow": true, "clickToLaunch": false, "newYearShow": true,
            "firefliesAmount": 0.7,
            "starfallAmount": 0.7, "starfallStars": true, "clickForMeteor": false,
            "auroraBrightness": 0.8, "auroraSnow": true, "auroraNightSky": true,
        ])
        enabled = d.bool(forKey: "enabled")
        effect = WeatherEffect(rawValue: d.string(forKey: "effect") ?? "") ?? .snow
        amount = min(1, max(0.1, d.double(forKey: "amount")))
        speed = min(2, max(0.5, d.double(forKey: "speed")))
        wind = min(1, max(-1, d.double(forKey: "wind")))
        piles = d.bool(forKey: "piles")
        depth = min(60, max(6, d.double(forKey: "pileHeight")))
        bigFlakes = d.bool(forKey: "bigFlakes")
        overWindows = SnowOverWindows(rawValue: d.string(forKey: "overWindows") ?? "") ?? .none
        keepWindowsClear = d.bool(forKey: "keepWindowsClear")
        playWithSnow = d.bool(forKey: "playWithSnow")
        selfBuildSnowmen = d.bool(forKey: "selfBuildSnowmen")
        foxStays = d.bool(forKey: "foxStays")
        santaName = d.string(forKey: "santaName") ?? ""
        keepWishes = d.bool(forKey: "keepWishes")
        santaVisits = d.bool(forKey: "santaVisits")
        santaAnyTime = d.bool(forKey: "santaAnyTime")
        fairyLights = d.bool(forKey: "fairyLights")
        hasOnboarded = d.bool(forKey: "hasOnboarded")
        cardFooter = d.bool(forKey: "cardFooter")
        hideOverFullScreen = d.bool(forKey: "hideOverFullScreen")
        rainAmount = min(1, max(0.1, d.double(forKey: "rainAmount")))
        lightning = d.bool(forKey: "lightning")
        sakuraAmount = min(1, max(0.1, d.double(forKey: "sakuraAmount")))
        leavesAmount = min(1, max(0.1, d.double(forKey: "leavesAmount")))
        fireworksAmount = min(1, max(0.1, d.double(forKey: "fireworksAmount")))
        fireworksShow = d.bool(forKey: "fireworksShow")
        clickToLaunch = d.bool(forKey: "clickToLaunch")
        newYearShow = d.bool(forKey: "newYearShow")
        firefliesAmount = min(1, max(0.1, d.double(forKey: "firefliesAmount")))
        starfallAmount = min(1, max(0.1, d.double(forKey: "starfallAmount")))
        starfallStars = d.bool(forKey: "starfallStars")
        clickForMeteor = d.bool(forKey: "clickForMeteor")
        auroraBrightness = min(1, max(0.2, d.double(forKey: "auroraBrightness")))
        auroraSnow = d.bool(forKey: "auroraSnow")
        auroraNightSky = d.bool(forKey: "auroraNightSky")
        disabledScreens = Set((d.array(forKey: "disabledScreens") as? [UInt32]) ?? [])
    }

    func resetSnowPage() {
        amount = 0.35; speed = 1; wind = 0.12; piles = true; depth = 60; bigFlakes = false
    }
}

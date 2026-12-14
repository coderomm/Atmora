import AppKit
import Combine
import IOKit.ps

/// A borderless, click-through, see-through panel on every Space.
final class OverlayPanel: NSPanel {
    init(frame: CGRect, level: NSWindow.Level) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = level
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        // On every Space, not in Mission Control's window list, and not over full-screen apps.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Battery and Low Power Mode: the snow drops to 30 frames a second.
enum PowerMonitor {
    static var shouldSaveEnergy: Bool {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return true }
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return type == kIOPSBatteryPowerValue
    }
}

/// Puts a snow window (above the windows, click-through) and a backdrop window (just over
/// the wallpaper, for the fog) on every switched-on screen, and keeps them right as screens,
/// power, full screen and sleep change.
final class OverlayController {
    static let shared = OverlayController()

    private struct ScreenWindows {
        let id: CGDirectDisplayID
        let snow: OverlayPanel
        let snowView: SnowView
        let backdrop: OverlayPanel
        let backdropView: BackdropView
    }
    private var screens: [ScreenWindows] = []
    private var bag: Set<AnyCancellable> = []
    private var asleep = false
    private var timer: Timer?

    /// Above the Dock, below the menu bar and menus. Keep it below the menu bar: macOS shows
    /// windows at the menu bar's level and above on full-screen Spaces too. The menu bar is
    /// see-through, and the weather starts at the top edge, so it still shows behind it.
    private let snowLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
    /// Over the wallpaper, behind desktop icons and windows.
    private let backdropLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)

    func start() {
        guard MetalContext.shared != nil else {
            NSLog("Metal isn't available on this Mac")
            return
        }
        rebuild()
        watchDesktopClicks()
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.rebuild()
        }
        let ws = NSWorkspace.shared.notificationCenter
        for (name, sleeping) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.willSleepNotification, true),
                                 (NSWorkspace.screensDidWakeNotification, false), (NSWorkspace.didWakeNotification, false)] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.asleep = sleeping
                self?.refresh()
            }
        }
        // Switching Spaces or apps (in and out of full screen): check at once.
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                WindowTracker.shared.pollNow()
                self?.refresh()
            }
        }
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.screensaver.didstart"), object: nil, queue: .main) { [weak self] _ in
            self?.asleep = true; self?.refresh()
        }
        dnc.addObserver(forName: .init("com.apple.screensaver.didstop"), object: nil, queue: .main) { [weak self] _ in
            self?.asleep = false; self?.refresh()
        }
        let s = Settings.shared
        s.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            DispatchQueue.main.async { self?.settingsChanged() }
        }.store(in: &bag)
        // Full screen, power: checked four times a second (and at once on a Space or app switch).
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.refresh() }
        saveTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.saveSnowmen() }
        santaTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.santaSchedule() }
    }

    private var lastScreensKey: [UInt32] = []
    private var saveTimer: Timer?
    private var santaTimer: Timer?

    /// "Passes overhead every few hours, with one gift a day", from 1 December (to Twelfth Night) unless
    /// "any time of year".
    private func santaSchedule() {
        let s = Settings.shared, d = UserDefaults.standard
        guard s.enabled, s.playWithSnow, s.santaVisits else { return }
        let cal = Calendar.current, now = Date()
        let m = cal.component(.month, from: now), day = cal.component(.day, from: now)
        guard s.santaAnyTime || m == 12 || (m == 1 && day <= 6) else { return }
        let next = d.double(forKey: "nextSantaAt")
        if next == 0 { d.set(now.timeIntervalSince1970 + Double.random(in: 1800...5400), forKey: "nextSantaAt"); return }
        guard now.timeIntervalSince1970 >= next else { return }
        d.set(now.timeIntervalSince1970 + Double.random(in: 7200...14400) / DebugOptions.shared.timeScale, forKey: "nextSantaAt")
        let today = cal.startOfDay(for: now).timeIntervalSince1970
        let giftToday = d.double(forKey: "lastGiftDay") == today
        if !giftToday { d.set(today, forKey: "lastGiftDay") }
        FrameLog.write("santa schedule: flying by, gift=\(!giftToday)")
        mainScene?.sendSanta(settings: s, withGift: !giftToday)
    }
    func saveSnowmen() {
        for w in screens where w.snowView.scene.pendingSnowmen == nil {
            let list = w.snowView.scene.savedSnowmen(settings: Settings.shared)
            if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: "snowmen.\(w.id)") }
            if w.snowView.scene.pendingTrees == nil, let data = try? JSONEncoder().encode(w.snowView.scene.play.trees) {
                UserDefaults.standard.set(data, forKey: "trees.\(w.id)")
            }
        }
    }
    /// "Add a Christmas tree (up to three)."
    func addTree() {
        if mainScene?.addTree(settings: Settings.shared) == false {
            let a = NSAlert(); a.messageText = "Three trees already make a little forest. Click one to decorate it."; a.runModal()
        }
    }
    func sendSanta() { mainScene?.sendSanta(settings: Settings.shared) }
    /// What the tips look at (Facts): deep snow, a ball in hand, the fox in view.
    func tipFacts() -> (deepSnow: Bool, handBall: Bool, foxInView: Bool) {
        guard let scene = mainScene else { return (false, false, false) }
        return (scene.hasDeepSnow, !scene.play.balls.isEmpty, scene.play.fox != nil)
    }
    func sendFox() { mainScene?.sendFox(settings: Settings.shared) }
    func sendSnowmen() { mainScene?.sendSnowmen(settings: Settings.shared) }
    private func settingsChanged() {
        let key = activeScreens().map(\.displayID)
        if key != lastScreensKey { rebuild() } else { refresh() }
    }

    /// Switched-on screens; if every one is off, weather shows on all of them anyway.
    private func activeScreens() -> [NSScreen] {
        let off = Settings.shared.disabledScreens
        let on = NSScreen.screens.filter { !off.contains($0.displayID) }
        return on.isEmpty ? NSScreen.screens : on
    }

    func rebuild() {
        guard let ctx = MetalContext.shared else { return }
        for w in screens { w.snow.orderOut(nil); w.backdrop.orderOut(nil) }
        screens.removeAll()
        let active = activeScreens()
        lastScreensKey = active.map(\.displayID)
        for screen in active {
            let frame = screen.frame
            let local = CGRect(origin: .zero, size: frame.size)
            let snow = OverlayPanel(frame: frame, level: snowLevel)
            let snowView = SnowView(frame: local, screen: screen, context: ctx)
            if let data = UserDefaults.standard.data(forKey: "snowmen.\(screen.displayID)"),
               let list = try? JSONDecoder().decode([SavedSnowman].self, from: data) { snowView.scene.pendingSnowmen = list }
            if let data = UserDefaults.standard.data(forKey: "trees.\(screen.displayID)"),
               let list = try? JSONDecoder().decode([ChristmasTree].self, from: data) { snowView.scene.pendingTrees = list }
            let scene = snowView.scene
            scene.play.onGiftOpened = { [weak scene] kind in
                GiftWindows.shared.open(kind: kind, snowmen: scene?.play.snowmen.count ?? 0)
            }
            scene.play.onTreeClicked = { tree in
                let p = NSPoint(x: screen.frame.minX + tree.x + tree.width / 2, y: screen.frame.maxY - (tree.y - tree.height / 2))
                TreePanelController.shared.show(tree: tree, at: p,
                                                apply: { [weak scene] t in scene?.play.updateTree(t) },
                                                remove: { [weak scene] id in scene?.play.removeTree(id) })
            }
            snow.contentView = snowView
            let backdrop = OverlayPanel(frame: frame, level: backdropLevel)
            let backdropView = BackdropView(frame: local, context: ctx)
            backdropView.snow = snowView
            backdrop.contentView = backdropView
            screens.append(ScreenWindows(id: screen.displayID, snow: snow, snowView: snowView,
                                         backdrop: backdrop, backdropView: backdropView))
        }
        refresh()
    }

    /// Shows or pauses each screen's windows.
    /// "Set off a firework": on the screen with the pointer, or at a desktop click.
    func launchFirework(at global: NSPoint? = nil) {
        let p = global ?? NSEvent.mouseLocation
        for w in screens {
            guard let screen = NSScreen.screens.first(where: { $0.displayID == w.id }), screen.frame.contains(p) else { continue }
            let local = global.map { CGPoint(x: $0.x - screen.frame.minX, y: screen.frame.maxY - $0.y) }
            w.snowView.scene.launchFirework(at: local)
        }
    }

    /// "Click the desktop to set one off": a click that lands on no window.
    private var clickMonitor: Any?
    func watchDesktopClicks() {
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            let s = Settings.shared
            guard s.enabled, (s.effect == .fireworks && s.clickToLaunch) || (s.effect == .starfall && s.clickForMeteor) else { return }
            let p = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(p) }) else { return }
            let cg = CGPoint(x: p.x, y: (NSScreen.screens.first?.frame.height ?? 0) - p.y)
            if WindowTracker.shared.windows.contains(where: { $0.frame.contains(cg) }) { return }
            if p.y > screen.visibleFrame.maxY { return }      // the menu bar
            if s.effect == .starfall {
                for w in self?.screens ?? [] where w.id == screen.displayID {
                    w.snowView.scene.callMeteor(at: CGPoint(x: p.x - screen.frame.minX, y: screen.frame.maxY - p.y))
                }
            } else {
                self?.launchFirework(at: p)
            }
        }
    }

    /// "Make the lights surge now".
    /// The screen with the Dock (else the first): where the plough and slingshot appear.
    private var mainScene: SnowScene? {
        let withDock = screens.first { w in
            NSScreen.screens.first(where: { $0.displayID == w.id }).map { WindowTracker.shared.dockRect(on: $0) != nil } ?? false
        }
        return (withDock ?? screens.first)?.snowView.scene
    }
    var ploughDriving: Bool { screens.contains { $0.snowView.scene.play.ploughDriving } }
    var slingshotOut: Bool { screens.contains { $0.snowView.scene.play.slingshotOut } }
    func sendPlough() { mainScene?.sendPlough(settings: Settings.shared) }
    func toggleSlingshot() {
        if let w = screens.first(where: { $0.snowView.scene.play.slingshotOut }) {
            w.snowView.scene.toggleSlingshot(settings: Settings.shared)
        } else {
            mainScene?.toggleSlingshot(settings: Settings.shared)
        }
    }

    func auroraSurge() { for w in screens { w.snowView.scene.auroraSurge() } }

    /// Screens hidden for a full-screen app, and since when full screen has been gone there.
    /// Hiding is immediate; showing again waits until it has stayed gone for `showDelay`, so the
    /// in-between moments of a switch between full-screen apps never flash the weather.
    private var heldForFullScreen: Set<CGDirectDisplayID> = []
    private var clearSince: [CGDirectDisplayID: CFTimeInterval] = [:]
    private let showDelay: CFTimeInterval = 0.6

    func refresh() {
        let s = Settings.shared
        let now = CACurrentMediaTime()
        let saving = PowerMonitor.shouldSaveEnergy
        // Paused views don't poll, so full screen is checked here too.
        WindowTracker.shared.pollIfNeeded(now: CACurrentMediaTime())
        for w in screens {
            guard let screen = NSScreen.screens.first(where: { $0.displayID == w.id }) else { continue }
            var fullScreen = s.hideOverFullScreen && WindowTracker.shared.isFullScreen(on: screen)
            if fullScreen {
                heldForFullScreen.insert(w.id); clearSince[w.id] = nil
            } else if heldForFullScreen.contains(w.id) {
                let since = clearSince[w.id] ?? now
                clearSince[w.id] = since
                if now - since < showDelay {
                    fullScreen = true   // still settling: stay hidden
                    let wait = showDelay - (now - since) + 0.02
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.refresh() }
                } else {
                    heldForFullScreen.remove(w.id); clearSince[w.id] = nil
                }
            }
            // "Paste the key from your purchase email and the snow begins."
            let licensed = MainActor.assumeIsolated { LicenceManager.shared.licensed }
            let show = s.enabled && licensed && !asleep && !fullScreen
            if w.snowView.isPaused == show { FrameLog.write("screen \(w.id) show=\(show) enabled=\(s.enabled) asleep=\(asleep) fullScreen=\(fullScreen)") }
            w.snowView.isPaused = !show
            // The display's own rate (120 Hz on ProMotion); 30 on battery, .
            w.snowView.preferredFramesPerSecond = saving ? 30 : max(60, screen.maximumFramesPerSecond)
            // The backdrop window carries the blizzard's fog and the aurora (also while it fades out).
            let fog = show && (s.effect == .blizzard || s.effect == .aurora || s.effect == .rain || s.effect == .fireworks || s.effect == .starfall
                                || w.snowView.scene.aurora.isVisible || w.snowView.scene.rain.isActive)
            w.backdropView.isPaused = !fog
            if show {
                if !w.snow.isVisible {
                    // Back after full screen (or switched on): fade in rather than pop on.
                    w.snow.alphaValue = 0
                    w.snow.orderFrontRegardless()
                    NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.35; w.snow.animator().alphaValue = 1 }
                } else { w.snow.orderFrontRegardless() }
            } else { w.snow.orderOut(nil); w.snow.alphaValue = 1 }
            if fog { w.backdrop.orderFrontRegardless() } else { w.backdrop.orderOut(nil) }
        }
    }
}

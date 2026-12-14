import AppKit
import Darwin
import CoreGraphics

/// A window seen on screen: its number and frame only (never its title or contents; window
/// bounds need no Screen Recording permission). Frames are in a screen's local coordinates:
/// points, origin top-left, y down (the simulation's coordinates).
struct SeenWindow {
    let number: Int
    let frame: CGRect
    /// The app that owns it (to treat all of one app's windows together).
    var pid: Int32 = 0
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    /// This screen's frame in global Core Graphics coordinates (top-left of the main screen,
    /// y down), the space CGWindowList reports in.
    var cgFrame: CGRect {
        let mainHeight = NSScreen.screens.first?.frame.height ?? frame.height
        return CGRect(x: frame.minX, y: mainHeight - frame.maxY, width: frame.width, height: frame.height)
    }

    /// Menu bar height (points) at the top of this screen.
    var topInset: CGFloat { frame.maxY - visibleFrame.maxY }
}

/// Polls where windows are and where the Dock is, off the main thread, a few times a second;
/// drawing only reads the latest snapshot, so a slow window-server reply never drops a frame.
final class WindowTracker {
    static let shared = WindowTracker()
    private let lock = NSLock()
    private var _windows: [SeenWindow] = []
    private var _dock: [CGDirectDisplayID: CGRect] = [:]
    private var _pollTime: CFTimeInterval = 0
    /// When the current window snapshot was read.
    var pollTime: CFTimeInterval { lock.lock(); defer { lock.unlock() }; return _pollTime }
    private var lastPoll: CFTimeInterval = 0
    private var polling = false
    private var lastMove: CFTimeInterval = 0   // main thread
    private var lastDockRead: CFTimeInterval = 0
    private var dockSnapshot: [CGDirectDisplayID: CGRect] = [:]   // background queue only
    private let queue = DispatchQueue(label: "atmora.windows", qos: .userInitiated)
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    /// All normal (layer 0) windows of other apps, front to back, global CG coordinates.
    var windows: [SeenWindow] { lock.lock(); defer { lock.unlock() }; return _windows }

    /// Reads the windows right now, on the calling (main) thread: used when the Space or the
    /// active app changes, so full screen is seen at once rather than on the next poll.
    func pollNow() {
        let list = queue.sync { readWindows() }   // on the tracker's queue, like every read
        let t = CACurrentMediaTime()
        lock.lock(); _windows = list; _pollTime = t; lock.unlock()
    }

    func pollIfNeeded(now: CFTimeInterval) {
        // Every frame while a window is moving (its snow follows smoothly), ten times a second otherwise.
        let interval = now - lastMove < 1.5 ? 1.0 / 60 : 0.1
        guard now - lastPoll > interval, !polling else { return }
        lastPoll = now
        polling = true
        // Screen geometry is read here (main thread, cheap); the Dock and window-server calls,
        // which can block while the Dock is busy, run on the background queue.
        let screens = NSScreen.screens.map { (id: $0.displayID, frame: $0.cgFrame, inset: $0.visibleFrame.minY - $0.frame.minY) }
        let readDock = now - lastDockRead > 0.5
        if readDock { lastDockRead = now }
        queue.async { [weak self] in
            guard let self else { return }
            let list = self.readWindows()
            var docks = self.dockSnapshot
            if readDock { docks = DockGeometry.dockRects(screens: screens) }
            self.dockSnapshot = docks
            if !self.dockOnScreen { docks = [:] }
            let t = CACurrentMediaTime()
            self.lock.lock()
            let moved = list.map(\.frame) != self._windows.map(\.frame)
            self._windows = list; self._dock = docks; self._pollTime = t
            self.lock.unlock()
            DispatchQueue.main.async { self.polling = false; if moved { self.lastMove = now } }
        }
    }

    /// Whether a Dock-level window was on screen at the last poll (an app can hide the Dock).
    private var dockOnScreen = true   // background queue only
    private static let dockLevel = Int(CGWindowLevelForKey(.dockWindow))

    private func readWindows() -> [SeenWindow] {
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else { return [] }
        var out: [SeenWindow] = []
        dockOnScreen = list.contains { ($0[kCGWindowLayer as String] as? Int) == Self.dockLevel }
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int32) != ownPID,
                  let alpha = info[kCGWindowAlpha as String] as? Double, alpha > 0.05,
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let num = info[kCGWindowNumber as String] as? Int else { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            guard r.width > 60, r.height > 40 else { continue }
            out.append(SeenWindow(number: num, frame: r, pid: info[kCGWindowOwnerPID as String] as? Int32 ?? 0))
        }
        return out
    }

    /// The Dock's frame on `screen` (local coordinates), from the last poll.
    func dockRect(on screen: NSScreen) -> CGRect? { lock.lock(); defer { lock.unlock() }; return _dock[screen.displayID] }

    /// Windows on `screen`, front to back, in its local coordinates.
    func windows(on screen: NSScreen) -> [SeenWindow] {
        let s = screen.cgFrame
        return windows.compactMap { w in
            guard w.frame.intersects(s) else { return nil }
            return SeenWindow(number: w.number, frame: w.frame.offsetBy(dx: -s.minX, dy: -s.minY), pid: w.pid)
        }
    }

    /// Whether an app is full screen on `screen`: the windows of the front app together cover
    /// the display (below the menu bar or notch strip). In full screen an app is often several
    /// windows (Chrome: tab strip, toolbar and page are separate), so no single one covers it.
    func isFullScreen(on screen: NSScreen) -> Bool {
        let s = screen.cgFrame
        let onScreen = windows.filter { $0.frame.intersects(s) }
        guard let frontApp = onScreen.first?.pid else { return false }
        let mine = onScreen.filter { $0.pid == frontApp }.map { $0.frame.insetBy(dx: -2, dy: -2) }
        // On a Mac with a notch, a full-screen app starts below the notch strip (the menu bar
        // is hidden then, and topInset is 0), so allow for the strip as well.
        let band = max(screen.topInset, screen.safeAreaInsets.top)
        let area = CGRect(x: s.minX, y: s.minY + band, width: s.width, height: s.height - band)
        // Covered if every point of a fine grid over the area lies in one of the app's windows.
        let steps = 24
        for iy in 0...steps {
            for ix in 0...steps {
                let p = CGPoint(x: area.minX + 1 + (area.width - 2) * CGFloat(ix) / CGFloat(steps),
                                y: area.minY + 1 + (area.height - 2) * CGFloat(iy) / CGFloat(steps))
                if !mine.contains(where: { $0.contains(p) }) { return false }
            }
        }
        return true
    }
}

/// Where the Dock is (DockGeometry.swift): its real frame from the private
/// `CoreDockGetRect` (ApplicationServices, looked up with dlsym, does), used
/// only when the Dock is at the bottom and not hidden. No Accessibility permission needed.
enum DockGeometry {
    /// `void CoreDockGetRect(CGRect *out)`: fills the rect (left as CGRectNull when unknown).
    private typealias GetRect = @convention(c) (UnsafeMutablePointer<CGRect>) -> Void
    private static let coreDockGetRect: GetRect? = {
        guard let h = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let sym = dlsym(h, "CoreDockGetRect") else { return nil }
        return unsafeBitCast(sym, to: GetRect.self)
    }()
    private static let dockPrefs = UserDefaults(suiteName: "com.apple.dock")

    /// The Dock's frame on each screen that keeps room for it at the bottom, in that screen's
    /// local coordinates (top-left, y down). Safe off the main thread.
    static func dockRects(screens: [(id: CGDirectDisplayID, frame: CGRect, inset: CGFloat)]) -> [CGDirectDisplayID: CGRect] {
        guard let get = coreDockGetRect else { return [:] }
        if let o = dockPrefs?.string(forKey: "orientation"), o != "bottom" { return [:] }
        var r = CGRect.null
        get(&r)
        guard !r.isNull, r.width > 20, r.height > 20, r.width < 20000 else { return [:] }
        var out: [CGDirectDisplayID: CGRect] = [:]
        for s in screens where s.inset >= 20 && r.intersects(s.frame) {
            out[s.id] = r.offsetBy(dx: -s.frame.minX, dy: -s.frame.minY)
        }
        return out
    }
}

private extension CGFloat {
    func nonZero(or v: CGFloat) -> CGFloat { self > 0 ? self : v }
}

import AppKit
import SwiftUI

/// DebugOptions: a Debug submenu (shown while ⌥ is held when the menu opens),
/// for checking the overlay and speeding things up.
final class DebugOptions: ObservableObject {
    static let shared = DebugOptions()
    @Published var tintOverlay = false       // tints the snow window so you can see where it is
    @Published var showStats = false         // fps, flakes, balls in a small panel
    @Published var showSurfaces = false      // outlines every surface snow lands on
    @Published var showGrabZones = false     // where a press picks something up
    @Published var santaHat = false          // every snowman wears Santa's hat
    @Published var shortTimers = false      // fox, Santa, self-building snowmen come 20× sooner
    var fillPilesRequests = 0
    var clearPilesRequests = 0
    var lightningRequests = 0
    var newYearShowRequests = 0
    var timeScale: Double { shortTimers ? 20 : 1 }
}

/// The stats panel ("showStats").
final class StatsPanel {
    static let shared = StatsPanel()
    private var panel: NSPanel?
    private var label: NSTextField?
    func update(_ text: String) {
        guard DebugOptions.shared.showStats else { panel?.orderOut(nil); return }
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 20, y: 60, width: 230, height: 70), styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.level = .statusBar; p.isOpaque = false; p.backgroundColor = NSColor.black.withAlphaComponent(0.6)
            p.ignoresMouseEvents = true
            let l = NSTextField(labelWithString: "")
            l.font = .monospacedSystemFont(ofSize: 11, weight: .regular); l.textColor = .white
            l.frame = NSRect(x: 8, y: 6, width: 214, height: 58)
            p.contentView?.addSubview(l)
            panel = p; label = l
        }
        label?.stringValue = text
        panel?.orderFrontRegardless()
    }
}

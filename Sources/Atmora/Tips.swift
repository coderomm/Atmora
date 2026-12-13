import AppKit
import SwiftUI

/// First-run tips (FirstTipsController/TipBubble): a small bubble now and then, each tip once,
final class TipsController {
    static let shared = TipsController()
    enum Tip: String, CaseIterable { case snowball, snowman, fox, panel }
    private var panel: NSPanel?
    private var timer: Timer?
    private var startedAt = Date()
    private var lastTipAt = Date.distantPast
    private var hideTask: DispatchWorkItem?
    private var shown: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "tipsShown") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "tipsShown") }
    }

    static let text: [Tip: String] = [
        .snowball: "Press on the snow and roll it along to make it bigger. Flick to throw it!",
        .snowman: "Stack three snowballs, biggest at the bottom, and watch your snowman come to life.",
        .fox: "Click to pet it. Hold and rub for more hearts.",
        .panel: "Click me any time for snowmen, the fox, Santa and Settings.",
    ]

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.check() }
    }
    func showAgain() { shown = []; lastTipAt = .distantPast; startedAt = Date().addingTimeInterval(-600) }

    private func check() {
        let s = Settings.shared
        guard s.enabled, s.playWithSnow, s.hasOnboarded, panel == nil else { return }
        guard Date().timeIntervalSince(startedAt) > 40, Date().timeIntervalSince(lastTipAt) > 90 else { return }
        let facts = OverlayController.shared.tipFacts()
        let order: [(Tip, Bool)] = [(.panel, true), (.snowball, facts.deepSnow), (.snowman, facts.handBall), (.fox, facts.foxInView)]
        guard let tip = order.first(where: { !shown.contains($0.0.rawValue) && $0.1 })?.0 else { return }
        shown.insert(tip.rawValue)
        lastTipAt = Date()
        show(Self.text[tip]!)
    }

    func show(_ text: String) {
        let host = NSHostingView(rootView:
            Text(text).font(.system(size: 13)).multilineTextAlignment(.leading).frame(width: 240, alignment: .leading)
                .padding(12).background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.3))))
        let size = host.fittingSize
        // Under the menu bar icon.
        var origin = NSPoint(x: 200, y: 600)
        if let button = (NSApp.delegate as? AppDelegate)?.statusButtonFrame, let screen = NSScreen.main {
            origin = NSPoint(x: min(button.midX - size.width / 2, screen.frame.maxX - size.width - 8), y: button.minY - size.height - 6)
        }
        let p = NSPanel(contentRect: NSRect(origin: origin, size: size), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
        p.contentView = host
        p.orderFrontRegardless()
        panel = p
        let task = DispatchWorkItem { [weak self] in self?.panel?.orderOut(nil); self?.panel = nil }
        hideTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: task)
    }
}

/// wording). Only offered when it runs from somewhere else.
enum MoveToApplications {
    static var needed: Bool { !Bundle.main.bundlePath.hasPrefix("/Applications/") }

    static func run() {
        let src = URL(fileURLWithPath: Bundle.main.bundlePath)
        let dst = URL(fileURLWithPath: "/Applications").appendingPathComponent(src.lastPathComponent)
        let alert = NSAlert()
        alert.messageText = "Move Atmora to Applications?"
        alert.informativeText = "Right now it's running from your download. In Applications it keeps working on its own, starts with your Mac and stays up to date."
        alert.addButton(withTitle: "Move to Applications"); alert.addButton(withTitle: "Not now")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            if FileManager.default.fileExists(atPath: dst.path) {
                try FileManager.default.trashItem(at: dst, resultingItemURL: nil)
            }
            try FileManager.default.copyItem(at: src, to: dst)
        } catch {
            let a = NSAlert(); a.messageText = "Atmora couldn't copy itself into Applications."
            a.informativeText = "Drag Atmora onto the Applications folder, then open it from there."; a.runModal()
            return
        }
        // Reopen from Applications.
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1; /usr/bin/open \"\(dst.path)\""]
        try? task.run()
        NSApp.terminate(nil)
    }
}

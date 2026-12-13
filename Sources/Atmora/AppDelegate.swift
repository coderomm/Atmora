import AppKit
import SwiftUI
import Combine

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// A menu-bar app has no visible main menu, but text fields only get ⌘X/⌘C/⌘V/⌘A/⌘Z through
    /// the Edit menu's key equivalents, so install one (it's never shown).
    private func installEditMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private var bag: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ note: Notification) {
        installEditMenu()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let img = NSImage(systemSymbolName: "snowflake", accessibilityDescription: "Atmora")
            img?.isTemplate = true
            img?.size = NSSize(width: 18, height: 18)
            button.image = img
            button.toolTip = "Atmora"
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { OnboardingWindowController.shared.showIfNeeded() }
        TipsController.shared.start()
        MainActor.assumeIsolated { Updater.shared.start() }
        // The licence: checked at launch and once a day; locked, the unlock window opens.
        Task { @MainActor in
            await LicenceManager.shared.revalidate()
            if !LicenceManager.shared.licensed && Settings.shared.hasOnboarded { UnlockWindowController.shared.show() }
        }
        Timer.scheduledTimer(withTimeInterval: 86400, repeats: true) { _ in Task { @MainActor in await LicenceManager.shared.revalidate() } }

        HotKey.shared.action = { Settings.shared.enabled.toggle() }
        HotKey.shared.register()
        OverlayController.shared.start()
    }

    // Built fresh each time it opens, so it always shows the current state.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let s = Settings.shared

        let toggle = NSMenuItem(title: "Atmora", action: #selector(toggleEnabled), keyEquivalent: "")
        toggle.state = s.enabled ? .on : .off
        toggle.toolTip = "Switch Atmora on or off (\(HotKey.displayString))"
        menu.addItem(toggle)
        menu.addItem(.separator())

        let header = NSMenuItem(title: "Today's weather on your screen", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for e in WeatherEffect.allCases {
            let item = NSMenuItem(title: e.title, action: #selector(pickEffect(_:)), keyEquivalent: "")
            item.representedObject = e.rawValue
            item.state = s.effect == e ? .on : .off
            menu.addItem(item)
        }
        if s.effect == .aurora {
            menu.addItem(NSMenuItem(title: "Make the Lights Surge", action: #selector(auroraSurge), keyEquivalent: ""))
        }
        if s.effect == .fireworks {
            menu.addItem(NSMenuItem(title: "Launch a Firework", action: #selector(launchFirework), keyEquivalent: ""))
        }
        menu.addItem(.separator())
        if s.playWithSnow {
            let oc = OverlayController.shared
            let plough = NSMenuItem(title: oc.ploughDriving ? "The snowplough is coming" : "Send the Snowplough",
                                    action: oc.ploughDriving ? nil : #selector(sendPlough), keyEquivalent: "")
            plough.toolTip = "The snowplough clears the Dock and the bottom of your screen"
            menu.addItem(plough)
            menu.addItem(NSMenuItem(title: "Send Snowmen", action: #selector(sendSnowmen), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "Send the Fox", action: #selector(sendFox), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "Santa Flies By", action: #selector(sendSanta), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "Add a Christmas Tree", action: #selector(addTree), keyEquivalent: ""))
            let sling = NSMenuItem(title: oc.slingshotOut ? "Put the Slingshot Away" : "Slingshot",
                                   action: #selector(toggleSlingshot), keyEquivalent: "")
            sling.toolTip = oc.slingshotOut ? "Puts the slingshot away under the snow"
                : "A slingshot rises out of the snow. Press the pouch to load a snowball, pull back, let go. Drag it onto a window or the Dock to move it. Right-click, or a short pull, to cancel"
            menu.addItem(sling)
            menu.addItem(.separator())
        }

        let wp = NSMenuItem(title: "Wallpaper", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for w in WallpaperManager.shared.wallpapers {
            let item = NSMenuItem(title: w.title, action: #selector(pickWallpaper(_:)), keyEquivalent: "")
            item.representedObject = w.id
            sub.addItem(item)
        }
        sub.addItem(.separator())
        sub.addItem(NSMenuItem(title: "Put my own wallpaper back", action: #selector(restoreWallpaper), keyEquivalent: ""))
        sub.items.forEach { $0.target = self }
        wp.submenu = sub
        menu.addItem(wp)

        menu.addItem(.separator())
        if MoveToApplications.needed {
            menu.addItem(NSMenuItem(title: "Move to Applications\u{2026}", action: #selector(moveToApplications), keyEquivalent: ""))
        }
        menu.addItem(NSMenuItem(title: "Show Tips Again", action: #selector(showTipsAgain), keyEquivalent: ""))
        if !LicenceManager.shared.licensed {
            menu.addItem(NSMenuItem(title: "Unlock Atmora\u{2026}", action: #selector(showUnlock), keyEquivalent: ""))
        }
        menu.addItem(NSMenuItem(title: "Check for Updates\u{2026}", action: #selector(checkForUpdates), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Welcome\u{2026}", action: #selector(showWelcome), keyEquivalent: ""))
        if NSEvent.modifierFlags.contains(.option) {
            let dbg = NSMenuItem(title: "Debug", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            let d = DebugOptions.shared
            for (title, on, sel) in [("Tint the Snow Window", d.tintOverlay, #selector(dbgTint)), ("Show Stats", d.showStats, #selector(dbgStats)),
                                     ("Show Surfaces", d.showSurfaces, #selector(dbgSurfaces)), ("Show Grab Zones", d.showGrabZones, #selector(dbgGrab)),
                                     ("Santa Hats on Snowmen", d.santaHat, #selector(dbgHat)), ("Short Timers", d.shortTimers, #selector(dbgTimers))] {
                let it = NSMenuItem(title: title, action: sel, keyEquivalent: ""); it.state = on ? .on : .off; it.target = self; sub.addItem(it)
            }
            sub.addItem(.separator())
            for (title, sel) in [("Fill the Piles", #selector(dbgFill)), ("Clear the Piles", #selector(dbgClear)),
                                 ("Lightning Now", #selector(dbgLightning)), ("New Year Show Now", #selector(dbgNewYear))] {
                let it = NSMenuItem(title: title, action: sel, keyEquivalent: ""); it.target = self; sub.addItem(it)
            }
            dbg.submenu = sub
            menu.addItem(dbg)
            menu.addItem(.separator())
        }
        menu.addItem(NSMenuItem(title: "Settings\u{2026}", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "Quit Atmora", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
    }

    @objc private func auroraSurge() { OverlayController.shared.auroraSurge() }
    @objc private func launchFirework() { OverlayController.shared.launchFirework() }
    func applicationWillTerminate(_ notification: Notification) { OverlayController.shared.saveSnowmen() }
    @objc private func dbgTint() { DebugOptions.shared.tintOverlay.toggle() }
    @objc private func dbgStats() { DebugOptions.shared.showStats.toggle() }
    @objc private func dbgSurfaces() { DebugOptions.shared.showSurfaces.toggle() }
    @objc private func dbgGrab() { DebugOptions.shared.showGrabZones.toggle() }
    @objc private func dbgHat() { DebugOptions.shared.santaHat.toggle() }
    @objc private func dbgTimers() { DebugOptions.shared.shortTimers.toggle() }
    @objc private func dbgFill() { DebugOptions.shared.fillPilesRequests += 1 }
    @objc private func dbgClear() { DebugOptions.shared.clearPilesRequests += 1 }
    @objc private func dbgLightning() { DebugOptions.shared.lightningRequests += 1 }
    @objc private func dbgNewYear() { DebugOptions.shared.newYearShowRequests += 1 }
    @objc private func checkForUpdates() { MainActor.assumeIsolated { Updater.shared.checkForUpdates() } }
    @objc private func showUnlock() { MainActor.assumeIsolated { UnlockWindowController.shared.show() } }
    @objc private func moveToApplications() { MoveToApplications.run() }
    @objc private func showTipsAgain() { TipsController.shared.showAgain() }
    var statusButtonFrame: NSRect? { statusItem.button?.window?.frame }
    @objc private func showWelcome() { OnboardingWindowController.shared.showIfNeeded(force: true) }
    @objc private func addTree() { OverlayController.shared.addTree() }
    @objc private func sendSanta() { OverlayController.shared.sendSanta() }
    @objc private func sendFox() { OverlayController.shared.sendFox() }
    @objc private func sendSnowmen() { OverlayController.shared.sendSnowmen() }
    @objc private func sendPlough() { OverlayController.shared.sendPlough() }
    @objc private func toggleSlingshot() { OverlayController.shared.toggleSlingshot() }

    @objc private func toggleEnabled() { Settings.shared.enabled.toggle() }

    @objc private func pickEffect(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let e = WeatherEffect(rawValue: raw) else { return }
        Settings.shared.effect = e
        Settings.shared.enabled = true
    }

    @objc private func pickWallpaper(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let w = WallpaperManager.shared.wallpapers.first(where: { $0.id == id }) else { return }
        do { try WallpaperManager.shared.set(w) } catch { alert("The wallpaper didn't change. Please try again.") }
    }

    @objc private func restoreWallpaper() {
        do { try WallpaperManager.shared.restore() } catch { alert("Some displays kept their old wallpaper.") }
    }

    @objc func openSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "Atmora Settings"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func alert(_ text: String) {
        let a = NSAlert()
        a.messageText = text
        a.runModal()
    }
}

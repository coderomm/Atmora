import AppKit
import ServiceManagement
import Carbon.HIToolbox

/// display; the user's own wallpaper is kept so it can be put back.
final class WallpaperManager {
    static let shared = WallpaperManager()

    struct Wallpaper: Identifiable {
        let id: String          // e.g. "w4-cabin"
        let title: String
        let url: URL
        let thumbnail: URL?
    }

    private let keptKey = "keptWallpapers"     // [displayID: url]

    lazy var wallpapers: [Wallpaper] = {
        guard let dir = Bundle.main.resourceURL,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return files
            .filter { $0.lastPathComponent.range(of: #"^w\d+-[a-z-]+\.heic$"#, options: .regularExpression) != nil }
            .map { url -> Wallpaper in
                let id = url.deletingPathExtension().lastPathComponent
                let name = id.split(separator: "-").dropFirst().joined(separator: " ").capitalized
                let thumb = dir.appendingPathComponent("\(id)-thumb.jpg")
                return Wallpaper(id: id, title: name, url: url,
                                 thumbnail: FileManager.default.fileExists(atPath: thumb.path) ? thumb : nil)
            }
            .sorted { Int($0.id.dropFirst().prefix { $0.isNumber }) ?? 0 < Int($1.id.dropFirst().prefix { $0.isNumber }) ?? 0 }
    }()

    var isShowingOurs: Bool {
        NSScreen.screens.contains { isOurs(NSWorkspace.shared.desktopImageURL(for: $0)) }
    }

    private func isOurs(_ url: URL?) -> Bool {
        guard let url, let res = Bundle.main.resourceURL else { return false }
        return url.path.hasPrefix(res.path) || url.path.contains("/Atmora/Wallpapers/")
    }

    /// Sets it on every display. Wallpapers are copied to Application Support first, so they
    /// stay valid if the app moves.
    func set(_ w: Wallpaper) throws {
        var kept = UserDefaults.standard.dictionary(forKey: keptKey) as? [String: String] ?? [:]
        let dest = try stableCopy(of: w.url)
        for screen in NSScreen.screens {
            let key = String(screen.displayID)
            if let current = NSWorkspace.shared.desktopImageURL(for: screen), !isOurs(current), kept[key] == nil {
                kept[key] = current.path
            }
            let opts = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
            try NSWorkspace.shared.setDesktopImageURL(dest, for: screen, options: opts)
        }
        UserDefaults.standard.set(kept, forKey: keptKey)
    }

    /// Puts the user's own wallpaper back.
    func restore() throws {
        let kept = UserDefaults.standard.dictionary(forKey: keptKey) as? [String: String] ?? [:]
        for screen in NSScreen.screens {
            let path = kept[String(screen.displayID)] ?? "/System/Library/CoreServices/DefaultDesktop.heic"
            guard FileManager.default.fileExists(atPath: path) else { continue }
            let opts = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
            try NSWorkspace.shared.setDesktopImageURL(URL(fileURLWithPath: path), for: screen, options: opts)
        }
        UserDefaults.standard.removeObject(forKey: keptKey)
    }

    private func stableCopy(of url: URL) throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
            .appendingPathComponent("Atmora/Wallpapers", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let dest = support.appendingPathComponent(url.lastPathComponent)
        if !FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.copyItem(at: url, to: dest)
        }
        return dest
    }
}

enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }

    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Couldn't turn %@: %@", on ? "on" : "off", "\(error)")
        }
    }
}

/// A global hotkey to turn the snow on or off from any app: ⌃⌥⌘S (Carbon hotkeys need no
/// Accessibility permission).
final class HotKey {
    static let shared = HotKey()
    private var ref: EventHotKeyRef?
    var action: (() -> Void)?

    func register() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { HotKey.shared.action?() }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x534E_4F57), id: 1)   // "SNOW"
        RegisterEventHotKey(UInt32(kVK_ANSI_S), UInt32(controlKey | optionKey | cmdKey), id,
                            GetApplicationEventTarget(), 0, &ref)
    }

    static let displayString = "⌃⌥⌘S"
}

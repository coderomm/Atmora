import AppKit
import Sparkle

/// Updates with Sparkle (a daily check, installs quietly). Feed and signing key are in
/// Info.plist (SUFeedURL/SUPublicEDKey); until a real feed address replaces the placeholder,
/// the updater stays off.
@MainActor
final class Updater: NSObject {
    static let shared = Updater()
    private var controller: SPUStandardUpdaterController?

    var feedConfigured: Bool {
        let url = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        return !url.isEmpty && !url.contains("REPLACE")
    }
    /// Applications folder, and it will keep itself up to date quietly."
    var canUpdate: Bool { feedConfigured && Bundle.main.bundlePath.hasPrefix("/Applications/") }

    func start() {
        guard feedConfigured else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    }

    func checkForUpdates() {
        guard let c = controller else {
            let a = NSAlert()
            a.messageText = feedConfigured ? "Move Atmora into your Applications folder, and it will keep itself up to date quietly."
                                           : "Updates aren't set up in this build yet."
            a.runModal(); return
        }
        c.checkForUpdates(nil)
    }
}

import AppKit
import Security
import SwiftUI

/// Licensing through Dodo Payments' public licence endpoints; no secret key in the app. Pay once
/// for 1, 3 or 5 Macs, or Unlimited. A key is activated once per Mac (an "instance"), checked again
/// now and then, and deactivated to move it to another Mac. Free updates within the major version
/// bought: this version's products (Info.plist AtmoraPlans) are the only ones that unlock it.
enum DodoLicence {
    /// Test builds (DODO_TEST=1 ./build.sh) use Dodo's test mode: test servers, test checkout
    /// and the AtmoraPlansTest products. Everything else uses live mode and AtmoraPlans.
    #if DODO_TEST
    static let testMode = true
    static let api = URL(string: "https://test.dodopayments.com")!
    static let checkout = "https://test.checkout.dodopayments.com/buy/"
    #else
    static let testMode = false
    static let api = URL(string: "https://live.dodopayments.com")!
    static let checkout = "https://checkout.dodopayments.com/buy/"
    #endif

    struct Plan: Identifiable, Hashable {
        let name: String        // "1 Mac", "3 Macs", "5 Macs", "Unlimited"
        let product: String?    // pdt_…, nil until set
        let price: String       // shown on the button, e.g. "$9"
        var id: String { name }
    }

    /// Info.plist AtmoraPlans: [{name, product, price}], in order.
    static var plans: [Plan] {
        let raw = Bundle.main.object(forInfoDictionaryKey: testMode ? "AtmoraPlansTest" : "AtmoraPlans") as? [[String: String]] ?? []
        return raw.map { d in
            let pid = d["product"] ?? ""
            return Plan(name: d["name"] ?? "", product: pid.hasPrefix("pdt_") ? pid : nil, price: d["price"] ?? "")
        }
    }
    static var products: [String: Int] {
        var out: [String: Int] = [:]
        for (i, p) in plans.enumerated() { if let id = p.product { out[id] = i } }
        return out
    }
    static var configured: Bool { !products.isEmpty }

    /// A licence key, as Dodo issues them (a UUID), found anywhere in what was pasted.
    static func extractKey(_ text: String) -> String? {
        let p = #"(?<![0-9A-Fa-f])[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}(?![0-9A-Fa-f])"#
        guard let r = text.range(of: p, options: .regularExpression) else { return nil }
        return String(text[r])
    }
}

enum LicenceError: Error {
    case badFormat, notFound, inactive, limitReached, otherProduct, tooManyTries, offline, keychain, other(String)
    var message: String {
        switch self {
        case .badFormat: return "That doesn't look like a licence key. Copy the full key from your Atmora purchase email and paste it here."
        case .notFound: return "This key wasn't recognised. Make sure it's the one from your Atmora purchase email; if it is, email us and we'll put it right."
        case .inactive: return "This key has been switched off, perhaps after a refund. If that's wrong, email us and we'll sort it out."
        case .limitReached: return "All the Macs on this key's plan are in use. Free one up in Atmora \u{203A} Settings \u{203A} Licence on that Mac, or write to us."
        case .otherProduct: return "This key belongs to a different app. Paste the key from your Atmora purchase email."
        case .tooManyTries: return "Too many tries at once. Give it a minute, then try again."
        case .offline: return "Atmora couldn't check your licence. Make sure you're online and try again."
        case .keychain: return "Atmora couldn't save your key on this Mac. Try again, and if it keeps happening, email us."
        case .other(let s): return s
        }
    }
}

/// The key and this Mac's instance id. Release builds keep them in the Keychain. Test and
/// developer builds keep them in a file instead: their signature changes with every build, and
/// macOS would ask for the Keychain password after each one.
enum LicenceStore {
    static let service = "app.atmora.Atmora.licence"

    static func save(key: String, instance: String) -> Bool {
        guard let data = try? JSONEncoder().encode(["key": key, "instance": instance]) else { return false }
        #if DODO_TEST || DEV_UNLOCK
        guard let url = fileURL else { return false }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: url, options: .atomic)) != nil
        #else
        let q = query
        SecItemDelete(q as CFDictionary)
        var add = q; add[kSecValueData as String] = data
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        #endif
    }

    static func load() -> (key: String, instance: String)? {
        #if DODO_TEST || DEV_UNLOCK
        guard let url = fileURL, let d = try? Data(contentsOf: url) else { return nil }
        #else
        var q = query; q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        #endif
        guard let j = try? JSONDecoder().decode([String: String].self, from: d), let k = j["key"], let i = j["instance"] else { return nil }
        return (k, i)
    }

    static func clear() {
        #if DODO_TEST || DEV_UNLOCK
        if let url = fileURL { try? FileManager.default.removeItem(at: url) }
        #else
        SecItemDelete(query as CFDictionary)
        #endif
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "licence"]
    }

    #if DODO_TEST || DEV_UNLOCK
    private static var fileURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Atmora/test-licence.json")
    }
    #endif
}

@MainActor
final class LicenceManager: ObservableObject {
    static let shared = LicenceManager()
    @Published private(set) var licensed: Bool
    @Published private(set) var working = false
    @Published var lastError: String?
    /// Why it locked again ("revoked", "moved"), if it did.
    @Published private(set) var lockReason: String?

    /// Developer builds (built without RELEASE=1) are unlocked, for testing your own changes.
    #if DEV_UNLOCK
    static let developerBuild = true
    #else
    static let developerBuild = false
    #endif

    private init() {
        licensed = Self.developerBuild || (LicenceStore.load() != nil && !UserDefaults.standard.bool(forKey: "licence.locked"))
        lockReason = UserDefaults.standard.string(forKey: "licence.lockReason")
    }

    private func post(_ path: String, _ body: [String: Any]) async throws -> (Int, [String: Any]) {
        var req = URLRequest(url: DodoLicence.api.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 20
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return (code, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
        } catch { throw LicenceError.offline }
    }

    private func error(for code: Int, _ json: [String: Any]) -> LicenceError {
        let msg = (json["message"] as? String ?? json["code"] as? String ?? "").lowercased()
        if code == 429 { return .tooManyTries }
        if code == 404 || msg.contains("not found") { return .notFound }
        if msg.contains("limit") { return .limitReached }
        if msg.contains("disabled") || msg.contains("expired") || msg.contains("inactive") || msg.contains("revoked") { return .inactive }
        return .other("Atmora couldn't check this key just now (\(code)). Try again, or write to us.")
    }

    func activate(_ pasted: String) async {
        lastError = nil
        guard let key = DodoLicence.extractKey(pasted) else { lastError = LicenceError.badFormat.message; return }
        working = true; defer { working = false }
        do {
            let (code, json) = try await post("licenses/activate", ["license_key": key, "name": Host.current().localizedName ?? "Mac"])
            guard (200..<300).contains(code), let instance = json["id"] as? String else { throw error(for: code, json) }
            // Only this app's products: a key for any other product is refused, and the
            // activation it just made is released again.
            let pid = (json["product"] as? [String: Any])?["product_id"] as? String ?? json["product_id"] as? String
            if let pid, DodoLicence.products[pid] == nil {
                _ = try? await post("licenses/deactivate", ["license_key": key, "license_key_instance_id": instance])
                throw LicenceError.otherProduct
            }
            guard LicenceStore.save(key: key, instance: instance) else { throw LicenceError.keychain }
            UserDefaults.standard.set(false, forKey: "licence.locked")
            UserDefaults.standard.removeObject(forKey: "licence.lockReason")
            lockReason = nil
            licensed = true
        } catch let e as LicenceError { lastError = e.message } catch { lastError = LicenceError.offline.message }
    }

    /// Checked at launch and once a day; offline keeps the snow (only a clear "no" locks it).
    func revalidate() async {
        guard let (key, instance) = LicenceStore.load() else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "licence.lastTried")
        guard let (code, json) = try? await post("licenses/validate", ["license_key": key, "license_key_instance_id": instance]) else { return }
        if (200..<300).contains(code), (json["valid"] as? Bool) == false {
            lock("revoked")
        } else if code == 404 {
            lock("moved")
        }
    }

    private func lock(_ reason: String) {
        guard !Self.developerBuild else { return }
        UserDefaults.standard.set(true, forKey: "licence.locked")
        UserDefaults.standard.set(reason, forKey: "licence.lockReason")
        lockReason = reason
        licensed = false
    }

    /// "Atmora stops on this Mac and frees your key for another one."
    func deactivate() async {
        guard let (key, instance) = LicenceStore.load() else { return }
        working = true; defer { working = false }
        let r = try? await post("licenses/deactivate", ["license_key": key, "license_key_instance_id": instance])
        guard let (code, _) = r, (200..<300).contains(code) else {
            lastError = "Atmora couldn't connect, so nothing changed. Check you're online and try again."; return
        }
        LicenceStore.clear()
        UserDefaults.standard.removeObject(forKey: "licence.locked")
        licensed = false
    }

    func openCheckout(_ plan: DodoLicence.Plan) {
        guard let id = plan.product else { return }
        if let url = URL(string: DodoLicence.checkout + id + "?quantity=1") { NSWorkspace.shared.open(url) }
    }
}

/// The unlock window and the Settings › Licence section share this view.
struct LicenceView: View {
    @ObservedObject var lm = LicenceManager.shared
    @State private var key = ""
    @State private var plan: DodoLicence.Plan? = DodoLicence.plans.first
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if LicenceManager.developerBuild && LicenceStore.load() == nil {
                Text("Developer build: unlocked without a key. Build with RELEASE=1 for a build that needs one.").font(.headline)
            } else if lm.licensed {
                Text("Thank you for buying Atmora. Enjoy the sky.").font(.headline)
                Button("Deactivate on this Mac") { Task { await lm.deactivate() } }.disabled(lm.working)
                Text("Atmora stops on this Mac and frees your key for another one.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(lm.lockReason == "revoked" ? "The licence on this Mac has been switched off, perhaps after a refund. Paste a key to bring the weather back."
                     : lm.lockReason == "moved" ? "Your licence is now in use on another Mac. Paste a key to use Atmora here as well."
                     : "Paste the key from your purchase email and the weather begins. No key yet? Atmora is a one-off purchase.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    TextField("Licence key", text: $key).textFieldStyle(.roundedBorder)
                    Button(lm.working ? "Still checking, one moment." : "Unlock") { Task { await lm.activate(key) } }
                        .disabled(lm.working || key.isEmpty).keyboardShortcut(.defaultAction)
                }
                // Pay once: pick how many Macs, then buy (the key arrives by email).
                Picker("", selection: $plan) {
                    ForEach(DodoLicence.plans) { Text($0.name).tag(Optional($0)) }
                }.pickerStyle(.segmented)
                Button(plan.map { "Buy Atmora \u{00B7} \($0.price) USD" } ?? "Buy Atmora") { if let p = plan { lm.openCheckout(p) } }
                    .disabled(plan?.product == nil)
                if !DodoLicence.configured {
                    Text("The products aren't set yet (Info.plist AtmoraPlans).").font(.caption).foregroundStyle(.orange)
                }
                Text("Pay once, no subscription. Free updates within this major version. Move seats with Deactivate this Mac.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("Checkout opens in your browser, and your key comes by email.").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let e = lm.lastError { Text(e).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(20).frame(width: 440)
    }
}

final class UnlockWindowController {
    static let shared = UnlockWindowController()
    private var window: NSWindow?
    @MainActor func show() {
        if let w = window { w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let host = NSHostingView(rootView: LicenceView())
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled, .closable],
                         backing: .buffered, defer: false)
        w.title = "Unlock Atmora"; w.contentView = host; w.isReleasedWhenClosed = false; w.center()
        w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        window = w
    }
}

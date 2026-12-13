import AppKit
import SwiftUI
import CoreText

/// Santa's gifts open into these: a letter (SantaLetterController/LetterModel), a wish
/// (WishSlipController/WishModel) and a snow card (QuoteCardController). Wording is the
enum Kalam {
    static let registered: Bool = {
        for name in ["Kalam-Regular", "Kalam-Bold"] {
            if let url = Bundle.main.url(forResource: name, withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
        return true
    }()
    static func font(_ size: CGFloat, bold: Bool = false) -> Font {
        _ = registered
        return .custom(bold ? "Kalam-Bold" : "Kalam-Regular", size: size)
    }
}

struct SantaLetter {
    static let lines = [
        "The best gifts can't be wrapped: a kind word, a little time, a warm laugh.",
        "Snow falls without a sound and still changes everything. So can you.",
        "Make one person smile today. That is plenty of magic for a day.",
        "Every snowflake is different, and every one of them belongs to the snow.",
        "Slow down. The cocoa is warm and the day can wait a minute.",
        "A little light in the window helps more people find their way than you know.",
        "Small steps in deep snow still get you home.",
        "Say thank you to someone who won't expect it.",
        "The cold makes warm hands feel even warmer. Hold on to the people you love.",
        "Rest is not wasted time. Even reindeer sleep after a long night.",
        "Your best idea this year may still be under the snow. Give it time.",
        "Tell someone your good news today. Happiness grows when it has company.",
        "Look up tonight. The same stars shine over everyone you miss.",
        "Be gentle with yourself. You have carried a lot this year.",
        "Kindness is funny: the more you give away, the more you seem to have.",
        "Nobody builds a snowman alone for long. Someone always comes to help.",
        "The world is a little brighter because you're in it.",
        "Leave the last cookie for someone else. Then watch their face.",
        "Even the longest night ends with a sunrise.",
        "Write to an old friend. They are probably thinking of you too.",
        "Every step leaves a track in fresh snow. Make yours a kind one.",
        "Courage is just one brave minute, then another.",
        "Laugh at yourself first. It saves everyone time.",
        "You don't need a chimney to bring someone a gift. A call will do.",
        "Today is a good day to forgive someone, maybe even yourself.",
        "A warm heart melts more snow than any fire.",
        "Some days you are the snowplough, some days the snowflake. Both are needed.",
        "Listen more than you talk this week. People will remember.",
        "Unwrap today slowly. Something good may be hiding in the tissue paper.",
        "Thank you for being good this year. Yes, I noticed.",
    ]
    var greeting: String, body: [String], signOff: String, ps: String

    static func make(name: String, snowmen: Int) -> SantaLetter {
        var body = [lines.randomElement()!]
        if snowmen > 0 { body.append("I saw your snowmen from the sleigh. Fine work!") }
        body.append(["The snow is falling just for you today, and I wanted you to know someone noticed.",
                     "Thank you for being good this year. Yes, I noticed."].randomElement()!)
        let n = name.trimmingCharacters(in: .whitespaces)
        return SantaLetter(greeting: "Dear \(n.isEmpty ? "friend" : n),", body: body,
                           signOff: "Love,\nSanta", ps: "P.S. The elves say hello.")
    }
    var text: String { ([greeting, ""] + body + ["", signOff, "", ps]).joined(separator: "\n") }
}

struct LetterView: View {
    let letter: SantaLetter
    let close: () -> Void
    @State private var copied = false
    var body: some View {
        ZStack {
            if let img = NSImage(named: "letter-paper") ?? Bundle.main.image(forResource: "letter-paper") {
                Image(nsImage: img).resizable().scaledToFill()
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(letter.greeting).font(Kalam.font(24, bold: true))
                ForEach(letter.body, id: \.self) { Text($0).font(Kalam.font(19)).fixedSize(horizontal: false, vertical: true) }
                Text(letter.signOff).font(Kalam.font(21, bold: true)).padding(.top, 6)
                Text(letter.ps).font(Kalam.font(16)).foregroundStyle(.secondary)
                Spacer()
                HStack {
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(letter.text, forType: .string); copied = true
                    }
                    Spacer()
                    Button("Close") { close() }.keyboardShortcut(.defaultAction)
                }
            }
            .foregroundStyle(Color(red: 0.22, green: 0.16, blue: 0.12))
            .padding(.horizontal, 58).padding(.top, 92).padding(.bottom, 56)
        }
        .frame(width: 440, height: 620)
    }
}

enum WishCare {
    static let phrases = ["wish i were dead", "wish i was dead", "no reason to live", "don't want to live",
                          "dont want to live", "not want to live", "kill myself", "end my life"]
    static func needsCare(_ s: String) -> Bool { phrases.contains { s.lowercased().contains($0) } }
}

struct WishView: View {
    let close: () -> Void
    @State private var text = ""
    @State private var sent = false
    @State private var care = false
    var body: some View {
        VStack(spacing: 14) {
            if let star = Bundle.main.image(forResource: "wish-star") { Image(nsImage: star).resizable().frame(width: 64, height: 60) }
            if !sent {
                Text("Make a wish").font(Kalam.font(26, bold: true))
                TextField("Finish your wish", text: $text, axis: .vertical)
                    .lineLimit(3...5).textFieldStyle(.roundedBorder).font(Kalam.font(18))
                HStack {
                    Button("Not now") { close() }
                    Spacer()
                    Button("Send to Santa") {
                        care = WishCare.needsCare(text)
                        if Settings.shared.keepWishes && !text.isEmpty {
                            var kept = UserDefaults.standard.stringArray(forKey: "keptWishes") ?? []
                            kept.append(text); UserDefaults.standard.set(kept, forKey: "keptWishes")
                        }
                        withAnimation { sent = true }
                    }.keyboardShortcut(.defaultAction).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } else {
                Text("Your wish is with Santa").font(Kalam.font(24, bold: true))
                Text(care ? "Santa wants you to know you matter. If things feel heavy, please talk to someone today."
                          : "Your wish is safe with me. I'll keep it close.")
                    .font(Kalam.font(18)).multilineTextAlignment(.center)
                Button("Close") { close() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 380)
    }
}

struct CardView: View {
    let close: () -> Void
    @State private var design = 0
    @State private var message = "Wishing you a cozy, snowy Christmas!"
    @State private var from = Settings.shared.santaName
    @State private var to = ""
    @State private var kind = 0              // 0 picture, 1 video
    @State private var status = ""
    @State private var exporting = false
    @ObservedObject private var settings = Settings.shared
    static let designs = ["card-frost", "card-kraft", "card-night", "card-globe"]

    @MainActor var card: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(colors: [Color(red: 0.84, green: 0.9, blue: 0.97), Color(red: 0.62, green: 0.74, blue: 0.9)],
                           startPoint: .top, endPoint: .bottom)
            if let img = Bundle.main.image(forResource: Self.designs[design]) { Image(nsImage: img).resizable().scaledToFill() }
            VStack(spacing: 6) {
                Text(message).font(Kalam.font(22, bold: true)).foregroundStyle(.white).shadow(radius: 3)
                    .multilineTextAlignment(.center)
                if !from.isEmpty { Text("from \(from)").font(Kalam.font(15)).foregroundStyle(.white.opacity(0.9)).shadow(radius: 2) }
                if settings.cardFooter { Text("Atmora").font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.7)) }
            }.padding(18)
        }
        .frame(width: 270, height: 480).clipped()
    }

    var body: some View {
        VStack(spacing: 10) {
            Text("A snow card for a friend").font(Kalam.font(22, bold: true))
            card.clipShape(RoundedRectangle(cornerRadius: 12))
            Picker("", selection: $design) {
                ForEach(0..<Self.designs.count, id: \.self) { Text(["Frost", "Kraft", "Night sky", "Snow globe"][$0]).tag($0) }
            }.pickerStyle(.segmented)
            TextField("Message", text: $message).textFieldStyle(.roundedBorder)
            TextField("From", text: $from).textFieldStyle(.roundedBorder)
            TextField("To (email; several with commas)", text: $to).textFieldStyle(.roundedBorder)
            Text("For Email: one address, or several with commas. Not kept.").font(.caption2).foregroundStyle(.secondary)
            Picker("", selection: $kind) { Text("Picture").tag(0); Text("Video").tag(1) }.pickerStyle(.segmented)
            HStack {
                Button("Copy") { Task { await copy() } }
                Button("Save\u{2026}") { Task { await save() } }
                Button("Email") { Task { await email() } }
                Spacer()
                Button("Close") { close() }.keyboardShortcut(.defaultAction)
            }.disabled(exporting)
            if exporting { ProgressView().controlSize(.small) }
            if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(20).frame(width: 340)
    }

    @MainActor private func picture(scale: CGFloat = 2) -> NSImage? {
        let r = ImageRenderer(content: card); r.scale = scale
        return r.nsImage
    }
    @MainActor private func pngData() -> Data? {
        guard let img = picture(), let t = img.tiffRepresentation, let rep = NSBitmapImageRep(data: t) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    /// The card as a file in a temporary folder: a PNG, or a 6 s video with snow falling over it.
    @MainActor private func file() async -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SnowCard", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if kind == 0 {
            let url = dir.appendingPathComponent("Snow card.png")
            guard let d = pngData() else { return nil }
            try? d.write(to: url); return url
        }
        guard let img = picture(), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let url = dir.appendingPathComponent("Snow card.mp4")
        exporting = true; defer { exporting = false }
        do { try await SnowCardVideo.make(background: cg, to: url); return url } catch {
            status = "The video could not be made. Try again, or pick Picture."; return nil
        }
    }

    @MainActor private func copy() async {
        guard let url = await file() else { return }
        NSPasteboard.general.clearContents()
        if kind == 0, let img = picture() { NSPasteboard.general.writeObjects([img]) } else { NSPasteboard.general.writeObjects([url as NSURL]) }
        status = "Card copied: paste it anywhere."
    }

    @MainActor private func save() async {
        guard let url = await file() else { return }
        let p = NSSavePanel(); p.nameFieldStringValue = url.lastPathComponent
        p.allowedContentTypes = [kind == 0 ? .png : .mpeg4Movie]
        if p.runModal() == .OK, let dst = p.url {
            try? FileManager.default.removeItem(at: dst); try? FileManager.default.copyItem(at: url, to: dst); status = "Saved."
        }
    }

    /// Opens a new email with the card attached ("A snow card from …").
    @MainActor private func email() async {
        guard let url = await file() else { return }
        let recipients = to.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains("@") }
        let subject = from.isEmpty ? "A snow card for you" : "A snow card from \(from)"
        let body = "I made you a snow card. Hope it brings a little snow your way!"
        if let svc = NSSharingService(named: .composeEmail), svc.canPerform(withItems: [body, url]) {
            svc.recipients = recipients
            svc.subject = subject
            svc.perform(withItems: [body, url])
            status = ""
        } else {
            NSPasteboard.general.clearContents()
            if let img = picture() { NSPasteboard.general.writeObjects([img]) }
            status = "No mail app opened. The card is copied: paste it anywhere."
        }
    }
}

import AVFoundation

/// A short video of the card with snow falling over it (H.264, 540 × 960, 30 fps, 6 s).
enum SnowCardVideo {
    static func make(background: CGImage, to url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        let w = 540, h = 960, fps: Int32 = 30, frames = 180
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: w,
            kCVPixelBufferHeightKey as String: h])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? NSError(domain: "SnowCard", code: 1) }
        writer.startSession(atSourceTime: .zero)
        var rng = SplitMix64(state: 0x5c4d)
        struct Flake { var x, y, r, speed, sway, phase: Double }
        var flakes = (0..<140).map { _ in Flake(x: rng.unit() * Double(w), y: rng.unit() * Double(h), r: 1.5 + rng.unit() * 4,
                                                 speed: 40 + rng.unit() * 70, sway: 8 + rng.unit() * 18, phase: rng.unit() * 6.28) }
        for f in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            var pb: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess, let buf = pb else { continue }
            CVPixelBufferLockBaseAddress(buf, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buf), width: w, height: h, bitsPerComponent: 8,
                                   bytesPerRow: CVPixelBufferGetBytesPerRow(buf), space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) {
                // A soft winter sky under the card (its frame can be see-through), every frame.
                ctx.setFillColor(CGColor(red: 0.84, green: 0.9, blue: 0.97, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.draw(background, in: CGRect(x: 0, y: 0, width: w, height: h))
                let t = Double(f) / Double(fps)
                for i in flakes.indices {
                    flakes[i].y -= flakes[i].speed / Double(fps)          // CoreGraphics: y up, so snow falls by decreasing y
                    if flakes[i].y < -10 { flakes[i].y = Double(h) + 10; flakes[i].x = rng.unit() * Double(w) }
                    let fl = flakes[i]
                    let x = fl.x + sin(t * 1.3 + fl.phase) * fl.sway
                    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.55 + fl.r / 12))
                    ctx.fillEllipse(in: CGRect(x: x - fl.r, y: fl.y - fl.r, width: fl.r * 2, height: fl.r * 2))
                }
            }
            CVPixelBufferUnlockBaseAddress(buf, [])
            adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: fps))
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? NSError(domain: "SnowCard", code: 2) }
    }
}

final class GiftWindows {
    static let shared = GiftWindows()
    private var window: NSWindow?

    func open(kind: Int, snowmen: Int) {
        close()
        let closeAction: () -> Void = { [weak self] in self?.close() }
        let view: AnyView
        let title: String
        switch kind {
        case 0:
            let letter = SantaLetter.make(name: Settings.shared.santaName, snowmen: snowmen)
            view = AnyView(LetterView(letter: letter, close: closeAction)); title = "A note from Santa"
        case 1: view = AnyView(WishView(close: closeAction)); title = "Make a wish"
        default: view = AnyView(CardView(close: closeAction)); title = "A snow card"
        }
        let host = NSHostingView(rootView: view)
        let w = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                        styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        w.title = title
        w.contentView = host
        w.isReleasedWhenClosed = false
        w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = w
    }
    func close() { window?.orderOut(nil); window = nil }
}

/// Welcome (OnboardingView): a few pages the first time, then the menu bar.
struct OnboardingView: View {
    let done: () -> Void
    @State private var page = 0
    @ObservedObject var s = Settings.shared
    private let pages: [(String, String)] = [
        ("Welcome to Atmora", "Snow falls at three depths and piles up on your windows and the Dock."),
        ("Atmora lives in your menu bar, up by the clock.", "Click it for snowmen, the fox, Santa, the slingshot and Settings."),
        ("Play with the snow", "Roll snowballs, build snowmen and meet the fox. Santa visits from 1 December."),
        ("Private by design", "No permissions to give. Atmora sees where windows are, never what's in them."),
    ]
    var body: some View {
        VStack(spacing: 18) {
            if let icon = NSApp.applicationIconImage { Image(nsImage: icon).resizable().frame(width: 96, height: 96) }
            Text(pages[page].0).font(.title2.bold()).multilineTextAlignment(.center)
            Text(pages[page].1).font(.body).multilineTextAlignment(.center).foregroundStyle(.secondary)
            if page == 2 { Toggle("Play with snow", isOn: $s.playWithSnow).toggleStyle(.switch) }
            if page == pages.count - 1 {
                Text("You can change all of this later in Settings.").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                ForEach(0..<pages.count, id: \.self) { Circle().fill($0 == page ? Color.accentColor : .secondary.opacity(0.4)).frame(width: 7, height: 7) }
            }
            HStack {
                if page > 0 { Button("Back") { page -= 1 } }
                Spacer()
                Button(page == pages.count - 1 ? "Let it snow" : "Next") {
                    if page == pages.count - 1 { done() } else { page += 1 }
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(28).frame(width: 440, height: 380)
    }
}

final class OnboardingWindowController {
    static let shared = OnboardingWindowController()
    private var window: NSWindow?
    func showIfNeeded(force: Bool = false) {
        guard force || !Settings.shared.hasOnboarded else { return }
        let host = NSHostingView(rootView: OnboardingView { [weak self] in
            Settings.shared.hasOnboarded = true
            self?.window?.close(); self?.window = nil
        })
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 380), styleMask: [.titled, .closable],
                         backing: .buffered, defer: false)
        w.title = "Atmora"; w.contentView = host; w.isReleasedWhenClosed = false; w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = w
    }
}

import SwiftUI
import AppKit

struct SettingsView: View {
    @ObservedObject var s = Settings.shared

    var body: some View {
        TabView {
            WeatherPage(s: s).tabItem { Label("Weather", systemImage: "snowflake") }
            ScreensPage(s: s).tabItem { Label("Screens", systemImage: "display.2") }
            WallpaperPage().tabItem { Label("Wallpaper", systemImage: "photo") }
            GeneralPage(s: s).tabItem { Label("General", systemImage: "gearshape") }
        }
        .padding(20)
        .frame(width: 560, height: 560)
    }
}

private struct WeatherPage: View {
    @ObservedObject var s: Settings
    var body: some View {
        Form {
            Section {
                Toggle("Atmora", isOn: $s.enabled)
                Text("Switch everything off without quitting").font(.caption).foregroundStyle(.secondary)
            }
            Section("What falls or flies across your screen") {
                Picker("Effect", selection: $s.effect) {
                    ForEach(WeatherEffect.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(s.effect.blurb).font(.caption).foregroundStyle(.secondary)
            }
            Section("Snow") {
                LabeledSlider("How many flakes fall", value: $s.amount, range: 0.1...1)
                LabeledSlider("How fast the flakes fall", value: $s.speed, range: 0.5...2)
                LabeledSlider("Blows the snow sideways (\u{2190} \u{2192})", value: $s.wind, range: -1...1)
                Toggle("Bigger flakes and twice as many", isOn: $s.bigFlakes)
                Toggle("Settles on window tops, the Dock and the bottom of the screen", isOn: $s.piles)
                if s.piles {
                    LabeledSlider("How deep it gets (\(Int(s.depth)) pt)", value: $s.depth, range: 6...60)
                    Text("On the Dock and the bottom of the screen; window tops stop at 30 pt. A bigger screen holds up to 1.5\u{00D7} as much.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Resize a window and the snow slides off its ends; drag it fast and the snow flies.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if s.effect == .rain {
                Section("Rain") {
                    LabeledSlider("From drizzle to downpour", value: $s.rainAmount, range: 0.1...1)
                    Toggle("Lightning: a distant flash now and then", isOn: $s.lightning)
                    Text("Lightning starts off when Reduce Motion is on.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if s.effect == .sakura {
                Section("Sakura") {
                    LabeledSlider("A few, or a blizzard of blossom", value: $s.sakuraAmount, range: 0.1...1)
                    Text("Fling a window and its petals fly off.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if s.effect == .leaves {
                Section("Leaves") {
                    LabeledSlider("How many leaves fall", value: $s.leavesAmount, range: 0.1...1)
                    Text("Sweep the pointer through fallen leaves to kick them up.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if s.effect == .fireworks {
                Section("Fireworks") {
                    LabeledSlider("How often the show launches", value: $s.fireworksAmount, range: 0.1...1)
                    Toggle("Shells go up by themselves", isOn: $s.fireworksShow)
                    Text("With the show off, fireworks go up only when you launch them.").font(.caption).foregroundStyle(.secondary)
                    Toggle("Click the desktop to launch", isOn: $s.clickToLaunch)
                    Text("A shell bursts where you click").font(.caption).foregroundStyle(.secondary)
                    Toggle("New Year", isOn: $s.newYearShow)
                    Text("A 60-second show at midnight on 1 January").font(.caption).foregroundStyle(.secondary)
                }
            }
            if s.effect == .fireflies {
                Section("Fireflies") {
                    LabeledSlider("How many glow at once", value: $s.firefliesAmount, range: 0.1...1)
                    Text("Rest your pointer: keep it still for a moment and the fireflies gather round it, then slowly start flashing together.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if s.effect == .starfall {
                Section("Starfall") {
                    LabeledSlider("How often one falls", value: $s.starfallAmount, range: 0.1...1)
                    Toggle("Stars", isOn: $s.starfallStars)
                    Toggle("Click to call a meteor", isOn: $s.clickForMeteor)
                    Text("Click the empty desktop and one streaks through").font(.caption).foregroundStyle(.secondary)
                    Text("Over the desktop, never over your windows").font(.caption).foregroundStyle(.secondary)
                }
            }
            if s.effect == .aurora {
                Section("Aurora") {
                    LabeledSlider("From faint glow to vivid curtains", value: $s.auroraBrightness, range: 0.2...1)
                    Toggle("A gentle snowfall in front of the lights", isOn: $s.auroraSnow)
                    Toggle("Night sky", isOn: $s.auroraNightSky)
                    Text("Darkens the top of your wallpaper so the lights show on any picture")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Make the lights surge") { OverlayController.shared.auroraSurge() }
                    Text("Every half minute or so the lights surge brighter by themselves.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Licence") { LicenceView().padding(-20) }
            Section("Snow play") {
                Toggle("Play with snow", isOn: $s.playWithSnow)
                Text(s.playWithSnow ? "Roll a snowball by dragging on the snow; stack three, big to small."
                                    : "Off: every click goes straight to your apps")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Snowmen build themselves", isOn: $s.selfBuildSnowmen).disabled(!s.playWithSnow)
                Text("Leave the snow alone and one appears in the drift")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("The fox lives here", isOn: $s.foxStays).disabled(!s.playWithSnow)
                Text(s.foxStays ? "Lives along the bottom of your screen: wanders, naps, watches your pointer"
                                : "Visits now and then: it comes by to knock over a snowman left alone")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Santa and the bells") {
                Toggle("Santa visits", isOn: $s.santaVisits)
                Text("Flies by every few hours; a gift once a day").font(.caption).foregroundStyle(.secondary)
                Toggle("Any time of year", isOn: $s.santaAnyTime).disabled(!s.santaVisits)
                Text(s.santaAnyTime ? "Not just 1 December onwards" : "Santa comes 1 December").font(.caption).foregroundStyle(.secondary)
                TextField("Your name for Santa's letters", text: $s.santaName)
                Text("Santa's letters say \"Dear \(s.santaName.isEmpty ? "friend" : s.santaName)\". Stays on this Mac")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Keep a copy of my wishes on this Mac", isOn: $s.keepWishes)
                Text("Off: a wish is gone once sent to Santa. Never sent anywhere").font(.caption).foregroundStyle(.secondary)
                Toggle("Show Atmora on cards", isOn: $s.cardFooter)
                Toggle("Fairy lights", isOn: $s.fairyLights)
                Text("Strung along the tops of your windows").font(.caption).foregroundStyle(.secondary)
            }
            Section("Windows") {
                Picker("Snow over windows", selection: $s.overWindows) {
                    ForEach(SnowOverWindows.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Keep windows clear", isOn: $s.keepWindowsClear)
                Text("Snow melts on window tops and the Dock instead of piling up; the bottom of the screen still fills")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("Put this page's settings back to how they started") { s.resetSnowPage() }
        }
        .formStyle(.grouped)
    }
}

private struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    init(_ title: String, value: Binding<Double>, range: ClosedRange<Double> = 0...1) {
        self.title = title; self._value = value; self.range = range
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Slider(value: $value, in: range)
        }
    }
}

private struct ScreensPage: View {
    @ObservedObject var s: Settings
    var body: some View {
        Form {
            Section("Screens") {
                ForEach(NSScreen.screens, id: \.displayID) { screen in
                    Toggle(screen == NSScreen.screens.first ? "\(screen.localizedName) (main screen)" : screen.localizedName,
                           isOn: Binding(
                            get: { !s.disabledScreens.contains(screen.displayID) },
                            set: { on in
                                if on { s.disabledScreens.remove(screen.displayID) } else { s.disabledScreens.insert(screen.displayID) }
                            }))
                }
                Text("A switched-off screen stays clean: no weather and no work there. At least one screen stays on; to stop everything, use the on/off switch.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Hide over full-screen apps", isOn: $s.hideOverFullScreen)
                Text("Stays out of the way of videos, games and presentations").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct WallpaperPage: View {
    @State private var message: String?
    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 12)]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sets it on every display, for this desktop. macOS also shows it on your lock screen. Your own wallpaper is kept so you can put it back.")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(WallpaperManager.shared.wallpapers) { w in
                        Button {
                            do { try WallpaperManager.shared.set(w); message = nil } catch { message = "Couldn't set the wallpaper." }
                        } label: {
                            VStack {
                                if let t = w.thumbnail, let img = NSImage(contentsOf: t) {
                                    Image(nsImage: img).resizable().aspectRatio(16 / 10, contentMode: .fill)
                                        .frame(height: 90).clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                                Text(w.title).font(.caption)
                            }
                        }
                        .buttonStyle(.plain)
                        .help("Use this wallpaper")
                    }
                }
            }
            HStack {
                Button("Restore my wallpaper") {
                    do { try WallpaperManager.shared.restore(); message = nil } catch { message = "Couldn't set it on every display." }
                }
                if let message { Text(message).foregroundStyle(.red).font(.caption) }
            }
        }
    }
}

private struct GeneralPage: View {
    @ObservedObject var s: Settings
    @State private var login = LoginItem.isEnabled
    var body: some View {
        Form {
            Section {
                Toggle("Start Atmora when you log in", isOn: $login)
                    .onChange(of: login) { _, on in LoginItem.set(on); login = LoginItem.isEnabled }
                if LoginItem.needsApproval {
                    Button("Allow in System Settings") { SMAppServiceOpen.openLoginItems() }
                }
                LabeledContent("Turn Atmora on or off from any app", value: HotKey.displayString)
            }
            Section("Light on your battery") {
                Text("Slows to 30 frames a second on battery and in Low Power Mode, and pauses over full-screen apps, the screen saver and sleep")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Private by design") {
                Text("Never reads your screen, window titles or keystrokes. Atmora sees where windows are, never what's in them.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("The version on this Mac",
                               value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")
            }
        }
        .formStyle(.grouped)
    }
}

import ServiceManagement
enum SMAppServiceOpen {
    static func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }
}

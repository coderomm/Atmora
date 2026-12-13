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
                Text("Turn all the weather off without quitting").font(.caption).foregroundStyle(.secondary)
            }
            Section("Today's weather on your screen") {
                Picker("Effect", selection: $s.effect) {
                    ForEach(WeatherEffect.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(s.effect.blurb).font(.caption).foregroundStyle(.secondary)
            }
            Section("Snow") {
                LabeledSlider("How much snow", value: $s.amount, range: 0.1...1)
                LabeledSlider("Falling speed", value: $s.speed, range: 0.5...2)
                LabeledSlider("Pushes the snow sideways (\u{2190} \u{2192})", value: $s.wind, range: -1...1)
                Toggle("Twice the snow, in larger flakes", isOn: $s.bigFlakes)
                Toggle("Builds up on window tops, the Dock and the bottom of the screen", isOn: $s.piles)
                if s.piles {
                    LabeledSlider("How deep it gets (\(Int(s.depth)) pt)", value: $s.depth, range: 6...60)
                    Text("On the Dock and the bottom of the screen; window tops stop at 30 pt. A bigger screen holds up to 1.5\u{00D7} as much.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Make a window smaller and snow slips off the sides. Shake it and the snow flies off.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if s.effect == .rain {
                Section("Rain") {
                    LabeledSlider("Light drizzle to heavy rain", value: $s.rainAmount, range: 0.1...1)
                    Toggle("Lightning: a distant flash now and then", isOn: $s.lightning)
                    Text("With Reduce Motion on, lightning starts switched off.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if s.effect == .sakura {
                Section("Sakura") {
                    LabeledSlider("From a few petals to a flurry", value: $s.sakuraAmount, range: 0.1...1)
                    Text("Shake a window and its petals scatter.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if s.effect == .leaves {
                Section("Leaves") {
                    LabeledSlider("How many leaves fall", value: $s.leavesAmount, range: 0.1...1)
                    Text("Run the pointer through fallen leaves to scatter them.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if s.effect == .fireworks {
                Section("Fireworks") {
                    LabeledSlider("How often the show starts", value: $s.fireworksAmount, range: 0.1...1)
                    Toggle("Fireworks go up on their own", isOn: $s.fireworksShow)
                    Text("When the show is off, fireworks go up only when you set them off.").font(.caption).foregroundStyle(.secondary)
                    Toggle("Click the desktop to set one off", isOn: $s.clickToLaunch)
                    Text("A firework opens where you click").font(.caption).foregroundStyle(.secondary)
                    Toggle("New Year", isOn: $s.newYearShow)
                    Text("A one-minute show at midnight on New Year's Day").font(.caption).foregroundStyle(.secondary)
                }
            }
            if s.effect == .fireflies {
                Section("Fireflies") {
                    LabeledSlider("How many at a time", value: $s.firefliesAmount, range: 0.1...1)
                    Text("Hold the pointer still: keep it still for a moment and the fireflies gather round it, then slowly start flashing together.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if s.effect == .starfall {
                Section("Starfall") {
                    LabeledSlider("How often they appear", value: $s.starfallAmount, range: 0.1...1)
                    Toggle("Stars", isOn: $s.starfallStars)
                    Toggle("Click for a shooting star", isOn: $s.clickForMeteor)
                    Text("Click an empty part of the desktop and one flies past").font(.caption).foregroundStyle(.secondary)
                    Text("Only over the desktop, never over windows").font(.caption).foregroundStyle(.secondary)
                }
            }
            if s.effect == .aurora {
                Section("Aurora") {
                    LabeledSlider("Soft glow to bright, dancing light", value: $s.auroraBrightness, range: 0.2...1)
                    Toggle("Light snow falling in front of the lights", isOn: $s.auroraSnow)
                    Toggle("Night sky", isOn: $s.auroraNightSky)
                    Text("Shades the top of your wallpaper so the lights stand out on any picture")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Make the lights surge") { OverlayController.shared.auroraSurge() }
                    Text("About every thirty seconds the lights flare up on their own.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Licence") { LicenceView().padding(-20) }
            Section("Snow play") {
                Toggle("Play with snow", isOn: $s.playWithSnow)
                Text(s.playWithSnow ? "Drag on the snow to roll a snowball. Pile three, largest first."
                                    : "Off: clicks always go straight to your apps")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Snowmen appear on their own", isOn: $s.selfBuildSnowmen).disabled(!s.playWithSnow)
                Text("Leave the snow be, and one rises from the drift")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("The fox's home", isOn: $s.foxStays).disabled(!s.playWithSnow)
                Text(s.foxStays ? "At home along the bottom of your screen: wanders, naps, watches your pointer"
                                : "Drops by from time to time: it comes by to knock over a snowman left alone")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Santa's visits and the bells") {
                Toggle("Santa visits", isOn: $s.santaVisits)
                Text("Passes overhead every few hours, with one gift a day").font(.caption).foregroundStyle(.secondary)
                Toggle("All year round", isOn: $s.santaAnyTime).disabled(!s.santaVisits)
                Text(s.santaAnyTime ? "Every day, not only from 1 December onwards" : "Santa arrives on 1 December").font(.caption).foregroundStyle(.secondary)
                TextField("What Santa should call you", text: $s.santaName)
                Text("Santa's letters say \"Dear \(s.santaName.isEmpty ? "friend" : s.santaName)\". Stays on this Mac")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Save my wishes on this Mac", isOn: $s.keepWishes)
                Text("Off: a wish disappears once Santa has it. It never leaves your Mac").font(.caption).foregroundStyle(.secondary)
                Toggle("Add the Atmora name to cards", isOn: $s.cardFooter)
                Toggle("Fairy lights", isOn: $s.fairyLights)
                Text("Strung along the tops of your windows").font(.caption).foregroundStyle(.secondary)
            }
            Section("Windows") {
                Picker("Snow in front of windows", selection: $s.overWindows) {
                    ForEach(SnowOverWindows.allCases) { Text($0.title).tag($0) }
                }
                Toggle("No snow on windows", isOn: $s.keepWindowsClear)
                Text("Snow melts away on window tops and the Dock. It still piles up along the bottom of the screen")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("Reset this page to its defaults") { s.resetSnowPage() }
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
                Toggle("Pause for full-screen apps", isOn: $s.hideOverFullScreen)
                Text("Keeps clear of films, games and slides").font(.caption).foregroundStyle(.secondary)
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
            Text("Applies to every display on this desktop, and macOS uses it on the lock screen too. Your own wallpaper is saved, so you can switch back at any time.")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(WallpaperManager.shared.wallpapers) { w in
                        Button {
                            do { try WallpaperManager.shared.set(w); message = nil } catch { message = "The wallpaper didn't change. Please try again." }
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
                        .help("Set as wallpaper")
                    }
                }
            }
            HStack {
                Button("Put my own wallpaper back") {
                    do { try WallpaperManager.shared.restore(); message = nil } catch { message = "Some displays kept their old wallpaper." }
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
                Toggle("Open Atmora when you log in", isOn: $login)
                    .onChange(of: login) { _, on in LoginItem.set(on); login = LoginItem.isEnabled }
                if LoginItem.needsApproval {
                    Button("Allow in System Settings") { SMAppServiceOpen.openLoginItems() }
                }
                LabeledContent("Switch Atmora on or off from any app", value: HotKey.displayString)
            }
            Section("Easy on the battery") {
                Text("Drops to 30 frames a second on battery or in Low Power Mode. Pauses for full-screen apps, the screen saver and sleep")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Nothing leaves your Mac") {
                Text("Never reads your screen, window titles or keystrokes. Atmora sees where windows are, never what's in them.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Installed version",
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

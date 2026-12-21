import SwiftUI

/// Pigeon Clock Settings: the four screens as live buttons, each (but the clock) with its on / off switch.
struct PigeonClockSettingsView: View {
    @ObservedObject var live: PigeonLiveModel
    @ObservedObject var settings: PigeonSettingsModel
    let caps: [String]
    let device: KnownDevice

    private var reachable: Bool { Connectivity.shared.isReachable(device.id) }

    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let lock = live.lock { lockedBanner(lock) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 14)], spacing: 14) {
                        if caps.contains("pigeon_settings") {
                            ScreenButton(kind: .clock, live: live, settings: settings.data) {
                                ClockSettingsView(model: settings, live: live, canLock: caps.contains("screens"))
                            }
                        }
                        ScreenButton(kind: .nowPlaying, live: live, settings: settings.data) {
                            PickTitleView(live: live, settings: settings, deviceName: device.name)
                        }
                        if caps.contains("viz") {
                            ScreenButton(kind: .visualizer, live: live, settings: settings.data) {
                                VisualizerView(client: live.client, live: live)
                            }
                        }
                        if caps.contains("sports") {
                            ScreenButton(kind: .sports, live: live, settings: settings.data) {
                                SportsView(client: live.client)
                            }
                        }
                    }
                    .disabled(!reachable && live.screens == nil && settings.data == nil)
                    if !caps.contains("screens"), caps.contains("viz"), reachable {
                        Text("Update this Pigeon (System, Check for updates) to turn Now Playing and the visualizer off, or lock it to the clock.")
                            .font(Theme.ui(13)).foregroundStyle(Theme.secondaryText)
                    }
                    if let e = live.errorText, reachable {
                        Text(e).font(Theme.ui(13)).foregroundStyle(Theme.bad)
                    }
                }
                .padding(Theme.gutter)
            }
        }
        .navigationTitle(device.product == "marquee" ? "Pigeon Marquee Settings" : "Pigeon Clock Settings")
        .navigationBarTitleDisplayMode(.inline)
        .task { await live.follow(caps: caps) }
    }

    /// Why the switches are off, and the way out.
    private func lockedBanner(_ lock: PigeonScreenKind) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.fill").foregroundStyle(Theme.accent)
            Text("Locked to the \(lock.title.lowercased())").font(Theme.uiBold(16)).foregroundStyle(.white)
            Spacer(minLength: 0)
            Button("Unlock") { Task { await live.setLock(nil) } }
                .font(Theme.uiBold(16)).disabled(live.busy || !reachable)
        }
        .tile()
    }
}

/// A screen's button, drawn as the screen itself, with its switch beside it.
private struct ScreenButton<Destination: View>: View {
    let kind: PigeonScreenKind
    @ObservedObject var live: PigeonLiveModel
    let settings: PigeonSettings?
    @ViewBuilder let destination: () -> Destination

    private var on: Bool { live.isOn(kind) }

    var body: some View {
        HStack(spacing: 14) {
            NavigationLink(destination: destination) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        LCDLabel(text: kind.title, size: 18, color: Theme.accent)
                        if live.lock == kind {
                            Image(systemName: "lock.fill").font(.system(size: 13)).foregroundStyle(Theme.accent)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").foregroundStyle(Theme.inactive)
                    }
                    ScreenPreview(kind: kind, live: live, settings: settings).compositingGroup().opacity(on ? 1 : 0.35)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(kind.title)
            if live.choice(kind) != nil {
                Toggle("Show \(kind.title)", isOn: Binding(get: { on }, set: { v in Task { await live.set(kind, on: v) } }))
                    .labelsHidden()
                    .tint(Theme.switchOn)
                    .disabled(live.lock != nil || live.busy)
            }
        }
        .tile()
    }
}

/// A lock's switch, at the top of the clock's and the visualizer's own pages.
struct LockTile: View {
    let kind: PigeonScreenKind
    let note: String
    @ObservedObject var live: PigeonLiveModel

    var body: some View {
        Toggle(isOn: Binding(get: { live.lock == kind }, set: { v in Task { await live.setLock(v ? kind : nil) } })) {
            VStack(alignment: .leading, spacing: 4) {
                LCDLabel(text: "\(kind.title) Lock", size: 18, color: Theme.accent)
                Text(note).font(Theme.ui(12)).foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(Theme.switchOn)
        .disabled(live.busy)
        .tile()
    }
}

/// Now Playing's page: fix what the Pigeon detected, or pick a title when nothing is playing.
struct PickTitleView: View {
    @ObservedObject var live: PigeonLiveModel
    @ObservedObject var settings: PigeonSettingsModel
    let deviceName: String
    /// Settled on the way in, so a search being typed isn't swapped out when playback starts or stops.
    @State private var manual: Bool

    init(live: PigeonLiveModel, settings: PigeonSettingsModel, deviceName: String) {
        self.live = live
        self.settings = settings
        self.deviceName = deviceName
        _manual = State(initialValue: live.nowPlaying?.source != "detected")
    }

    var body: some View {
        NowPlayingFixView(client: live.client, deviceName: deviceName, manual: manual, live: live) {
            NowPlayingLookControls(live: live, settings: settings)
        }
    }
}

/// The top of Now Playing's page: the screen as the Pigeon draws it, then its BACKDROP and
/// STATUS / CLOCK switches (each only when this Pigeon offers it).
struct NowPlayingLookControls: View {
    @ObservedObject var live: PigeonLiveModel
    @ObservedObject var settings: PigeonSettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScreenPreview(kind: .nowPlaying, live: live, settings: settings.data)
            if let d = settings.data {
                if d.optionValues["backdrop"] != nil {
                    let dark = d.options["color_format"] == "dark"
                    Toggle(isOn: Binding(get: { !dark && d.options["backdrop"] != "off" },
                                         set: { v in Task { await settings.setOption("backdrop", v ? "on" : "off") } })) {
                        VStack(alignment: .leading, spacing: 3) {
                            LCDLabel(text: "Backdrop", size: 18, color: Theme.accent)
                            Text(dark ? "Off in dark mode (System, Display and Theme)."
                                 : "The title's art behind Now Playing and the paused screen.")
                                .font(Theme.ui(12)).foregroundStyle(Theme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .tint(Theme.switchOn)
                    .disabled(dark || settings.busy)
                }
                if d.optionValues["np_info"] != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        LCDLabel(text: "Status / Clock", size: 18, color: Theme.accent)
                        Picker("Status or clock", selection: Binding(
                            get: { d.options["np_info"] ?? "status" },
                            set: { v in Task { await settings.setOption("np_info", v) } })) {
                            Text("Status").tag("status")
                            Text("Clock").tag("clock")
                        }
                        .pickerStyle(.segmented)
                        .disabled(settings.busy)
                        Text(d.options["np_info"] == "clock"
                             ? "Pigeon's big clock over the backdrop, in place of Now Playing."
                             : "The status bar and running time along the bottom.")
                            .font(Theme.ui(12)).foregroundStyle(Theme.secondaryText)
                    }
                }
                if d.optionValues["np_clock_peek"] != nil {
                    let clockOn = d.options["np_info"] == "clock"
                    Toggle(isOn: Binding(get: { d.options["np_clock_peek"] != "off" },
                                         set: { v in Task { await settings.setOption("np_clock_peek", v ? "on" : "off") } })) {
                        VStack(alignment: .leading, spacing: 3) {
                            LCDLabel(text: "Auto Clock", size: 18, color: Theme.accent)
                            Text(clockOn ? "The clock is always up with Clock on."
                                 : "Every 15 minutes, the clock takes over Now Playing for a few seconds.")
                                .font(Theme.ui(12)).foregroundStyle(Theme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .tint(Theme.switchOn)
                    .disabled(clockOn || settings.busy)
                }
            }
            if let e = settings.errorText { Text(e).font(Theme.ui(13)).foregroundStyle(Theme.bad) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tile()
        .task { if settings.data == nil { await settings.load() } }
    }
}

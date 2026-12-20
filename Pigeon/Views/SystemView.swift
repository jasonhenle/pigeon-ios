import SwiftUI

/// System: the display and theme, then the Pigeon's name, rooms, privacy, feedback, status,
/// maintenance, and taking it off this device.
struct SystemView: View {
    @EnvironmentObject private var store: DeviceStore
    @ObservedObject var settings: PigeonSettingsModel
    @ObservedObject var live: PigeonLiveModel
    let client: PigeonClient
    let device: KnownDevice
    let caps: [String]
    /// After a factory reset has gone through: everything that was read is out of date.
    let onReset: () -> Void

    @State private var info: DeviceInfo?
    @State private var name = ""
    @State private var errorText: String?
    @State private var confirmRemove = false
    /// Bumped after a reset so everything re-reads the device.
    @State private var reload = 0

    private var reachable: Bool { Connectivity.shared.isReachable(device.id) }
    private var hasSettings: Bool { caps.contains("pigeon_settings") }

    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if hasSettings || caps.contains("display_brightness") {
                        VStack(alignment: .leading, spacing: 12) {
                            LCDLabel(text: "Display and Theme", size: 18, color: Theme.accent)
                            displayAndTheme
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).tile()
                    }
                    VStack(alignment: .leading, spacing: 12) { system }
                        .frame(maxWidth: .infinity, alignment: .leading).tile()
                    if let e = errorText ?? settings.errorText, reachable {
                        Text(e).font(Theme.ui(13)).foregroundStyle(Theme.bad)
                    }
                }
                .padding(Theme.gutter)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("System")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if settings.busy { ToolbarItem(placement: .topBarTrailing) { ProgressView() } } }
        .task(id: reload) { await load() }
        .task { await live.follow(caps: caps) }
        .onChange(of: reachable) { _, now in if now { reload += 1 } }
        .alert("Remove \(device.name)?", isPresented: $confirmRemove) {
            // The Devices list closes this Pigeon's pages once it is gone.
            Button("Remove", role: .destructive) { Task { await store.unpair(device) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(KnownDevice.removeNote) }
    }

    @ViewBuilder private var displayAndTheme: some View {
        if caps.contains("display_brightness") {
            BrightnessControl(client: client).id(reload)
        }
        if hasSettings {
            if let d = settings.data {
                let dark = d.options["color_format"] == "dark"
                OptionRow(model: settings, data: d, key: "color_format", title: "Theme",
                          labels: ["color": "Standard", "dark": "Dark mode"],
                          note: dark ? "The whole display in shades of red on black, with no backdrop. "
                              + "Pick a color to go back to a standard theme." : nil)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Color").font(Theme.ui(13)).foregroundStyle(Theme.secondaryText)
                    ColorSwatches(model: settings, data: d)
                        .opacity(dark ? 0.4 : 1)
                }
            } else if settings.errorText == nil {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder private var system: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Name").font(Theme.ui(13)).foregroundStyle(Theme.secondaryText)
            TextField("Name", text: $name)
                .font(Theme.uiBold(18))
                .submitLabel(.done)
                .onSubmit { Task { await rename() } }
                .padding(10)
                .background(Theme.tileRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        if caps.contains("rooms") {
            Divider().overlay(Theme.inactive)
            RoomsCard(client: client, canReset: caps.contains("room_reset"), embedded: true).id(reload)
        }
        Divider().overlay(Theme.inactive)
        if caps.contains("history") || caps.contains("privacy") {
            NavigationLink { PrivacyView(client: client, caps: caps) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Privacy").font(Theme.uiBold(16)).foregroundStyle(.white)
                        Text(caps.contains("privacy") ? "Data sharing and now playing history."
                             : "Now playing history.")
                            .font(Theme.ui(12)).foregroundStyle(Theme.secondaryText)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(Theme.inactive)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Divider().overlay(Theme.inactive)
        }
        FeedbackButton(device: device, pigeonVersion: settings.data?.version ?? info?.version)
        Divider().overlay(Theme.inactive)
        VStack(alignment: .leading, spacing: 8) {
            row("Now playing", reachable ? (live.nowPlaying?.title ?? "Nothing") : "Not connected")
            row("Version", settings.data?.version ?? info?.version ?? "—")
            row("Address", "\(device.host):\(device.port)")
        }
        if caps.contains("restart") || caps.contains("update") || caps.contains("factory_reset") {
            MaintenanceControls(client: client, caps: caps) { Task { await afterReset() } }
        }
        Button(role: .destructive) { confirmRemove = true } label: {
            Text("Remove from this device").font(Theme.uiBold(16))
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                .foregroundStyle(Theme.bad)
                .background(Theme.tileRaised, in: Capsule())
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).font(Theme.ui(15)).foregroundStyle(Theme.secondaryText)
            Spacer()
            Text(v).font(Theme.uiBold(15)).foregroundStyle(.white).multilineTextAlignment(.trailing)
        }
    }

    private func load() async {
        if let new = try? await client.device() { info = new }
        name = info?.name ?? device.name
        if hasSettings, settings.data == nil { await settings.load() }
    }

    /// After a factory reset nothing the page shows may come from before it: forget the kept answers
    /// and re-read now and again while the Pigeon finishes resetting (it replies before it is done).
    private func afterReset() async {
        info = nil
        for delay in [0.0, 2.5, 6.0] {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            ResponseCache.remove(device.id)
            settings.forget()
            live.forget()
            onReset()
            reload += 1
        }
    }

    private func rename() async {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != device.name else { return }
        do {
            let updated: DeviceInfo = try await client.send("PATCH", "/device", body: ["name": trimmed])
            store.rename(id: device.id, to: updated.name)
            errorText = nil
        } catch { errorText = error.localizedDescription }
    }
}

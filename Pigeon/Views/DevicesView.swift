import SwiftUI

struct DevicesView: View {
    @EnvironmentObject private var store: DeviceStore
    @EnvironmentObject private var browser: DeviceBrowser
    @State private var showAdd = false
    @State private var showScanner = false
    @EnvironmentObject private var setup: SetupCoordinator
    /// The Pigeon whose pages are open, if any: the app wears its color only there.
    @State private var path: [KnownDevice] = []
    /// Swiped away, waiting for a yes.
    @State private var removing: KnownDevice?

    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "?"
        let b = info?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (build \(b))"
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Group {
                    if store.devices.isEmpty { welcome }
                    ForEach(store.devices) { d in
                        // A button, not a link: a List draws its own arrow on links, and the row has one.
                        Button { store.selectedID = d.id; path = [d] } label: {
                            DeviceRow(device: d, client: store.client(for: d), selected: d.id == store.selectedID)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(.isButton)
                        // Removing unpairs, so it asks first: no full swipe.
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button { removing = d } label: { Label("Delete", systemImage: "trash") }.tint(Theme.bad)
                        }
                    }
                    ReportLinkTile()
                    Text("App version \(Self.appVersion)")
                        .font(Theme.ui(13)).foregroundStyle(Theme.secondaryText)
                        .frame(maxWidth: .infinity).padding(.top, 8)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 6, leading: Theme.gutter, bottom: 6, trailing: Theme.gutter))
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.canvas.ignoresSafeArea())
            .alert("Remove \(removing?.name ?? "this Pigeon")?",
                   isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                   presenting: removing) { d in
                Button("Remove", role: .destructive) { Task { await store.unpair(d) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text(KnownDevice.removeNote) }
            .navigationTitle("Devices")
            .navigationDestination(for: KnownDevice.self) { DeviceDetailView(device: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    // White whatever color any Pigeon wears: adding a Pigeon belongs to none of them.
                    Button { showAdd = true } label: { Image(systemName: "plus").foregroundStyle(.white) }
                        .tint(.white)
                        .accessibilityLabel("Add a Pigeon")
                }
            }
            .sheet(isPresented: $showAdd) { AddDeviceView() }
            .sheet(isPresented: $showScanner) { QRScanSheet() }
        }
        // A scanned Pigeon code beats a manual add (or anything else) that is under way.
        .onChange(of: setup.interruptions) { _, _ in
            showAdd = false
            showScanner = false
        }
        .onChange(of: showAdd || showScanner) { _, open in setup.sheetOpen = open }
        .onAppear { ThemeStore.shared.follow(path.first?.id) }
        .onChange(of: path) { _, p in ThemeStore.shared.follow(p.first?.id) }
        .onChange(of: store.devices.map(\.id)) { old, ids in
            for id in old where !ids.contains(id) { ThemeStore.shared.forget(id) }
            // Removed from its own System page: there is nothing left to show there.
            if let open = path.first, !ids.contains(open.id) { path = [] }
        }
    }

    private var welcome: some View {
        VStack(spacing: 14) {
            LCDLabel(text: "Pigeon Remote", size: 34)
            Text("Scan the code on a new Pigeon's screen, or tap + to find one on this network.")
                .font(Theme.ui(16)).foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
            Button { showScanner = true } label: {
                Label("Scan Code", systemImage: "qrcode.viewfinder")
                    .font(Theme.uiBold(17)).foregroundStyle(.black)
                    .frame(maxWidth: 320).padding(.vertical, 14)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity).padding(.top, 40)
    }
}


/// A Pigeon in the list: its name, and what it is playing as Pigeon shows it
/// (the title's logo over its backdrop, or the song over its album art).
struct DeviceRow: View {
    let device: KnownDevice
    let client: PigeonClient
    let selected: Bool
    @StateObject private var glance = DeviceGlanceModel()

    private var reachable: Bool { Connectivity.shared.isReachable(device.id) }
    private var colorKey: String? { ThemeStore.shared.key(for: device.id) }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    // The Pigeon's theme color, as a dot: which color it is set to, not a decoration.
                    if let key = colorKey {
                        Circle().fill(ThemeStore.color(for: key)).frame(width: 12, height: 12)
                            .accessibilityLabel("\(key.capitalized) theme")
                    }
                    LCDLabel(text: device.name, size: 26)
                }
                HStack(spacing: 6) {
                    Text(device.product == "marquee" ? "Pigeon Marquee" : "Pigeon Clock")
                    if !reachable {
                        Text("·")
                        Image(systemName: "wifi.slash").font(.system(size: 11, weight: .semibold))
                        Text("Not connected")
                    }
                }
                .font(Theme.ui(14)).foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 0)
            if reachable, let np = glance.nowPlaying, np.title?.isEmpty == false {
                NowPlayingArtView(nowPlaying: np, client: client, compact: true)
                    .frame(width: 136)
            }
            Image(systemName: "chevron.right").foregroundStyle(Theme.inactive)
        }
        .tile(selected: selected)
        .onAppear { glance.start(client, deviceID: device.id) }
        .onChange(of: client.cacheKey("")) { _, _ in glance.start(client, deviceID: device.id) }
        .onDisappear { glance.stop() }
    }
}

/// One Pigeon: its clock settings (a live copy of its screen) and System.
struct DeviceDetailView: View {
    @EnvironmentObject private var store: DeviceStore
    let device: KnownDevice

    var body: some View {
        DevicePage(client: store.client(for: device), device: device)
            .id(store.client(for: device).cacheKey(""))  // a new address: start over with a client that reaches it
            .navigationTitle(device.name)
            .navigationBarTitleDisplayMode(.inline)
    }
}

private struct DevicePage: View {
    @EnvironmentObject private var setup: SetupCoordinator
    @StateObject private var settings: PigeonSettingsModel
    @StateObject private var live: PigeonLiveModel
    let client: PigeonClient
    let device: KnownDevice

    @State private var capabilities: Capabilities?
    @State private var errorText: String?
    /// Setup on the device is not finished (the user left the wizard with "Later").
    @State private var setupPending = false
    /// The Pigeon has no TMDb key and this app couldn't give it one: no artwork until it has one.
    @State private var tmdbMissing = false
    /// Bumped after a reset so everything re-reads the device.
    @State private var reload = 0

    init(client: PigeonClient, device: KnownDevice) {
        _settings = StateObject(wrappedValue: PigeonSettingsModel(client: client))
        _live = StateObject(wrappedValue: PigeonLiveModel(client: client))
        self.client = client
        self.device = device
    }

    private var caps: [String] { capabilities?.capabilities ?? [] }
    private var hasSettings: Bool { caps.contains("pigeon_settings") }

    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !reachable { offlineBanner }
                    if setupPending { finishSetup }
                    if tmdbMissing && reachable { artworkOff }
                    NavigationLink {
                        PigeonClockSettingsView(live: live, settings: settings, caps: caps, device: device)
                    } label: { screenButton }
                        .buttonStyle(.plain)
                        .disabled(capabilities == nil)
                    NavigationLink {
                        SystemView(settings: settings, live: live, client: client, device: device, caps: caps) {
                            reload += 1
                        }
                    } label: { systemButton }
                        .buttonStyle(.plain)
                    if let e = errorText ?? settings.errorText {
                        Text(e).font(Theme.ui(13)).foregroundStyle(Theme.bad)
                    }
                }
                // On an iPad the Pigeon's screen would otherwise fill the whole page.
                .frame(maxWidth: 640).frame(maxWidth: .infinity)
                .padding(Theme.gutter)
            }
            .refreshable { await load() }
        }
        .task(id: reload) { await load() }
        .task(id: caps) { await live.follow(caps: caps) }
        // Back in reach: read everything again. While out of reach, check every few seconds.
        .onChange(of: reachable) { _, now in if now { reload += 1 } }
        .task(id: reachable) {
            while !reachable, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                await client.ping()
            }
        }
        .onChange(of: settings.data) { _, d in
            if let d { ThemeStore.shared.remember(ThemeStore.key(for: d), for: device.id) }
        }
    }

    /// The way into the clock's settings, drawn as what the Pigeon's own screen shows right now.
    private var screenButton: some View {
        VStack(alignment: .leading, spacing: 12) {
            buttonTitle(device.product == "marquee" ? "Pigeon Marquee Settings" : "Pigeon Clock Settings")
            // Out of reach nobody knows what it is showing; the clock is always true.
            ScreenPreview(kind: reachable ? live.showing : .clock, live: live, settings: settings.data,
                          mirror: reachable)
        }
        .tile()
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var systemButton: some View {
        VStack(alignment: .leading, spacing: 4) {
            buttonTitle("System")
            Text("Display and theme, name, rooms, privacy and updates")
                .font(Theme.ui(13)).foregroundStyle(Theme.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tile()
        .contentShape(Rectangle())
    }

    private func buttonTitle(_ text: String) -> some View {
        HStack {
            LCDLabel(text: text, size: 18, color: Theme.accent)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").foregroundStyle(Theme.inactive)
        }
    }

    private var reachable: Bool { Connectivity.shared.isReachable(device.id) }

    /// Away from the Pigeon's network: the page still shows what it last knew.
    private var offlineBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "wifi.slash").font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.secondaryText).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text("Not connected").font(Theme.uiBold(17)).foregroundStyle(.white)
                Text("Pigeon Remote reaches \(device.name) over its Wi-Fi. This is what it showed last; "
                     + "changes work again once this device is back on that network.")
                    .font(Theme.ui(13)).foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tile()
        .accessibilityElement(children: .combine)
    }

    private var finishSetup: some View {
        Button { setup.request = .device(id: device.id) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Finish setting up").font(Theme.uiBold(18)).foregroundStyle(.white)
                    Text("Location, player and audio").font(Theme.ui(14))
                        .foregroundStyle(Theme.secondaryText)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(Theme.accent)
            }
            .tile(selected: true)
        }
        .buttonStyle(.plain)
    }

    private var artworkOff: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "photo.badge.exclamationmark").foregroundStyle(Theme.bad)
            VStack(alignment: .leading, spacing: 4) {
                Text("Artwork is off").font(Theme.uiBold(18)).foregroundStyle(.white)
                Text("This Pigeon has no TMDb key, so it can't show posters or backdrops. Update Pigeon Remote, then open this Pigeon again.")
                    .font(Theme.ui(14)).foregroundStyle(Theme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tile()
    }

    private func load() async {
        // Out of reach, the kept answers still fill the page while live ones fail.
        if let new = try? await client.capabilities() { capabilities = new }
        // Unreachable is said once, by the banner, not again as an error at the foot of the page.
        errorText = capabilities == nil && reachable
            ? "Couldn't load \(device.name)'s settings. Pull down to try again." : nil
        if hasSettings {
            await settings.load()
            if !reachable { settings.errorText = nil }
        }
        if caps.contains("setup"), let s = try? await client.setup() {
            setupPending = !s.isDone
        }
        if caps.contains("tmdb_credentials") {
            tmdbMissing = await TmdbProvisioner.ensure(client) == .missing
        }
    }

}

/// The clock: 12 / 24 hour, face, °F / °C, zip code and time zone.
struct ClockSettingsView: View {
    @ObservedObject var model: PigeonSettingsModel
    @ObservedObject var live: PigeonLiveModel
    /// The Pigeon can be locked to its clock (`screens`).
    let canLock: Bool

    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if canLock {
                        LockTile(kind: .clock, note: "Shows only the clock. Turn it off to bring back the screens you had on.",
                                 live: live)
                    }
                    if let d = model.data {
                        VStack(alignment: .leading, spacing: 14) {
                            OptionRow(model: model, data: d, key: "time_format", title: "Hours",
                                      labels: ["12": "12 hr", "24": "24 hr"])
                            OptionRow(model: model, data: d, key: "clock_format", title: "Clock face",
                                      labels: ["digital": "Digital", "analog": "Analog"])
                            OptionRow(model: model, data: d, key: "temp_format", title: "Temperature",
                                      labels: ["f": "°F", "c": "°C"])
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).tile()
                        LocationFields(model: model, data: d)
                            .frame(maxWidth: .infinity, alignment: .leading).tile()
                    } else if model.errorText == nil {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 40)
                    }
                    if let e = model.errorText ?? live.errorText { Text(e).font(Theme.ui(13)).foregroundStyle(Theme.bad) }
                }
                .padding(Theme.gutter)
            }
        }
        .navigationTitle("Clock")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if model.busy { ToolbarItem(placement: .topBarTrailing) { ProgressView() } } }
        .task { if model.data == nil { await model.load() } }
    }
}

// MARK: Room

@MainActor
final class RoomsModel: ObservableObject {
    @Published private(set) var data: RoomsResponse?
    @Published private(set) var busy = false
    @Published var errorText: String?
    @Published private(set) var notice: String?
    private let client: PigeonClient
    init(client: PigeonClient) { self.client = client }

    func load() async {
        do { data = try await client.rooms(); errorText = nil } catch { errorText = error.localizedDescription }
    }

    func choose(_ room: Room) async {
        guard !room.current else { return }
        await run { self.data = try await self.client.switchRoom(room.id) }
    }

    func rename(_ room: Room, to name: String) async {
        let n = name.trimmingCharacters(in: .whitespaces).uppercased()  // Pigeon only shows capitals
        guard !n.isEmpty, n != room.name else { return }
        await run { self.data = try await self.client.renameRoom(room.id, to: n) }
    }

    /// Starts the device-side search for a player (`player`) or audio receiver (`audio`) in this room.
    func reset(_ room: Room) async {
        await run { self.data = try await self.client.resetRoom(room.id) }
    }

    /// Adding a player / audio device pairs in the current room: switch to `room` first, then `open`
    /// the pairing sheet (which starts the Pigeon's search and is driven from the app).
    func add(_ room: Room, kind: String, open: @escaping () -> Void) async {
        if !room.current { await run { self.data = try await self.client.switchRoom(room.id) } }
        if errorText == nil { open() }
    }

    private func run(_ work: @escaping () async throws -> Void) async {
        busy = true
        notice = nil
        defer { busy = false }
        do { try await work(); errorText = nil } catch { errorText = error.localizedDescription }
    }
}

struct RoomsCard: View {
    @StateObject private var model: RoomsModel
    /// "player" or "audio" while the Add sheet is up.
    @State private var adding: PairingKind?
    @State private var renaming: Room?
    @State private var resetting: Room?
    @State private var switching: Room?
    @State private var newName = ""
    /// The device can empty a single room (trash icon).
    let canReset: Bool
    /// Inside another tile (the System section): no tile of its own.
    let embedded: Bool
    private let deviceID: String?
    private let client: PigeonClient

    struct PairingKind: Identifiable { let id: String }

    private var reachable: Bool { deviceID.map(Connectivity.shared.isReachable) ?? true }

    init(client: PigeonClient, canReset: Bool = false, embedded: Bool = false) {
        _model = StateObject(wrappedValue: RoomsModel(client: client))
        self.client = client
        self.canReset = canReset
        self.embedded = embedded
        deviceID = client.deviceID
    }

    var body: some View {
        Group {
            if embedded { rooms } else { rooms.tile() }
        }
        .task { await model.load() }
        .sheet(item: $adding, onDismiss: { Task { await model.load() } }) { k in
            DevicePairingSheet(client: client, kind: k.id)
        }
        .alert("Rename room", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("ROOM NAME", text: $newName)
                .textInputAutocapitalization(.characters)
                .onChange(of: newName) { _, v in if v != v.uppercased() { newName = v.uppercased() } }
            Button("Save") { if let r = renaming { Task { await model.rename(r, to: newName) } } }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let p = model.data?.presets, !p.isEmpty { Text("e.g. " + p.prefix(4).joined(separator: ", ")) }
        }
        .alert("Switch to \(switching?.name.uppercased() ?? "room")?",
               isPresented: Binding(get: { switching != nil }, set: { if !$0 { switching = nil } })) {
            Button("Switch") { if let r = switching { Task { await model.choose(r) } } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Pigeon will use this room's player and audio receiver instead.")
        }
        .alert("Reset \(resetting?.name.uppercased() ?? "room")?",
               isPresented: Binding(get: { resetting != nil }, set: { if !$0 { resetting = nil } })) {
            Button("Reset", role: .destructive) { if let r = resetting { Task { await model.reset(r) } } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Unpairs this room's player and audio receiver and puts its name back to ROOM \(resetting?.slot ?? 1). Other rooms aren't changed.")
        }
    }

    private var rooms: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                LCDLabel(text: "Room", size: 18, color: Theme.accent)
                Spacer()
                if model.busy { ProgressView() }
            }
            Text("Players and receivers belong to a room. Switching rooms changes which ones this Pigeon uses.")
                .font(Theme.ui(13)).foregroundStyle(Theme.secondaryText)
            ForEach(model.data?.rooms ?? []) { r in
                HStack {
                    // Ask first: a stray tap while scrolling would switch players.
                    Button { if !r.current { switching = r } } label: {
                        HStack(spacing: 10) {
                            Image(systemName: r.current ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(r.current ? Theme.accent : Theme.inactive)
                            Text(r.name.uppercased()).font(Theme.uiBold(17)).foregroundStyle(.white)
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                    Menu {
                        Button { newName = r.name.uppercased(); renaming = r } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        Button { Task { await model.add(r, kind: "player") { adding = .init(id: "player") } } } label: {
                            Label("Add player", systemImage: "appletv")
                        }
                        Button { Task { await model.add(r, kind: "audio") { adding = .init(id: "audio") } } } label: {
                            Label("Add audio", systemImage: "hifispeaker")
                        }
                    } label: {
                        Image(systemName: "pencil").foregroundStyle(Theme.secondaryText)
                            .frame(width: 36, height: 36).contentShape(Rectangle())
                    }
                    if canReset {
                        Button { resetting = r } label: {
                            Image(systemName: "trash").foregroundStyle(Theme.secondaryText)
                                .frame(width: 36, height: 36).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Reset \(r.name)")
                    }
                }
                .padding(.vertical, 6)
            }
            if let n = model.notice { Text(n).font(Theme.ui(13)).foregroundStyle(Theme.ok) }
            if !reachable {
                // The page's banner already says why; nothing here is an error.
                if model.data == nil {
                    Text("Rooms show here once this device is back on this Pigeon's Wi-Fi.")
                        .font(Theme.ui(13)).foregroundStyle(Theme.secondaryText)
                }
            } else if let e = model.errorText {
                Text(e).font(Theme.ui(13)).foregroundStyle(Theme.bad)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Restart and update

@MainActor
final class MaintenanceModel: ObservableObject {
    enum Phase: Equatable { case idle, working(String), upToDate, available(String), done(String) }
    @Published private(set) var phase: Phase = .idle
    @Published var errorText: String?
    private let client: PigeonClient
    init(client: PigeonClient) { self.client = client }

    var busy: Bool { if case .working = phase { return true }; return false }

    func restart() async {
        phase = .working("Restarting…")
        do {
            try await client.restart()
            errorText = nil
            phase = .done("Restarting. It'll be back in about a minute.")
        } catch { errorText = error.localizedDescription; phase = .idle }
    }

    func reset() async -> Bool {
        phase = .working("Resetting…")
        do {
            try await client.factoryReset()
            errorText = nil
            phase = .done("Pigeon is back to its default settings.")
            return true
        } catch { errorText = error.localizedDescription; phase = .idle; return false }
    }

    func check() async {
        phase = .working("Checking for updates…")
        do {
            let u = try await client.checkUpdate()
            if let e = u.error { errorText = "Couldn't check: \(e)"; phase = .idle; return }
            errorText = nil
            if u.applying { phase = .done("An update is already installing."); return }
            phase = u.updateAvailable ? .available(u.remoteVersion ?? "") : .upToDate
        } catch { errorText = error.localizedDescription; phase = .idle }
    }

    func install() async {
        phase = .working("Starting update…")
        do {
            try await client.applyUpdate()
            errorText = nil
            phase = .done("Installing. Pigeon restarts itself when it's finished.")
        } catch { errorText = error.localizedDescription; phase = .idle }
    }
}

/// Check for updates, Factory Reset Pigeon and Restart Pigeon, for the System section.
struct MaintenanceControls: View {
    @StateObject private var model: MaintenanceModel
    let caps: [String]
    /// Called once a reset has gone through, so the other cards can re-read the device.
    let onReset: () -> Void
    @State private var confirmRestart = false
    @State private var confirmInstall = false
    @State private var confirmReset = false

    init(client: PigeonClient, caps: [String], onReset: @escaping () -> Void = {}) {
        _model = StateObject(wrappedValue: MaintenanceModel(client: client))
        self.caps = caps
        self.onReset = onReset
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch model.phase {
            case .working(let t):
                HStack(spacing: 8) {
                    ProgressView()
                    Text(t).font(Theme.ui(14)).foregroundStyle(Theme.secondaryText)
                }
            case .upToDate: Text("Pigeon is up to date.").font(Theme.ui(14)).foregroundStyle(Theme.ok)
            case .available(let v): Text("Version \(v) is available.").font(Theme.uiBold(14)).foregroundStyle(Theme.ok)
            case .done(let t): Text(t).font(Theme.ui(14)).foregroundStyle(Theme.ok)
            case .idle: EmptyView()
            }
            if let e = model.errorText { Text(e).font(Theme.ui(13)).foregroundStyle(Theme.bad) }

            if caps.contains("update") {
                if case .available(let v) = model.phase {
                    button("Update to \(v)", filled: true) { confirmInstall = true }
                } else {
                    button("Check for updates", filled: false) { Task { await model.check() } }
                }
            }
            if caps.contains("factory_reset") {
                button("Factory Reset Pigeon", filled: false) { confirmReset = true }
            }
            if caps.contains("restart") {
                button("Restart Pigeon", filled: false) { confirmRestart = true }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(model.busy)
        .alert("Restart Pigeon?", isPresented: $confirmRestart) {
            Button("Restart", role: .destructive) { Task { await model.restart() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The screen goes dark for about a minute while it starts back up.") }
        .alert("Install the update?", isPresented: $confirmInstall) {
            Button("Update") { Task { await model.install() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Pigeon downloads the update, installs it and restarts. Your settings are kept.") }
        .alert("Factory Reset Pigeon?", isPresented: $confirmReset) {
            Button("Factory Reset", role: .destructive) {
                Task {
                    guard await model.reset() else { return }
                    try? await Task.sleep(for: .seconds(1.5))  // the device resets just after it replies
                    onReset()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Theme, clock, location, rooms and paired players and receivers go back to their defaults. This can't be undone. This device stays connected.")
        }
    }

    private func button(_ title: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Theme.uiBold(16)).frame(maxWidth: .infinity).padding(.vertical, 12)
                .foregroundStyle(filled ? Color.black : Color.white)
                .background(filled ? Theme.accent : Theme.tileRaised, in: Capsule())
        }
    }
}

// MARK: Pigeon-page settings

@MainActor
final class PigeonSettingsModel: ObservableObject {
    @Published private(set) var data: PigeonSettings?
    @Published var zipText = ""
    @Published private(set) var busy = false
    @Published var errorText: String?
    private let client: PigeonClient
    init(client: PigeonClient) { self.client = client }

    /// Drop what was read (after a factory reset), so nothing stale shows while it reloads.
    func forget() {
        data = nil
        zipText = ""
        errorText = nil
    }

    func load() async {
        do {
            let d = try await client.pigeonSettings()
            data = d
            zipText = d.zip ?? ""
            errorText = nil
        } catch { errorText = error.localizedDescription }
    }

    func setOption(_ key: String, _ value: String) async {
        await send(.init(zip: nil, timezone: nil, options: [key: value], uiColor: nil))
    }

    /// Picking a color also leaves the old dark mode, like the device's theme menu.
    func setColor(_ key: String) async {
        await send(.init(zip: nil, timezone: nil, options: ["color_format": "color"], uiColor: key))
    }

    func setTimezone(_ name: String) async {
        await send(.init(zip: nil, timezone: name, options: nil, uiColor: nil))
    }

    func saveZip() async {
        await send(.init(zip: zipText.trimmingCharacters(in: .whitespaces), timezone: nil, options: nil, uiColor: nil))
        // The device looks the timezone up in the background; refresh once it's had a moment.
        try? await Task.sleep(for: .seconds(3))
        await load()
    }

    private func send(_ patch: PigeonSettingsPatch) async {
        busy = true
        defer { busy = false }
        do { data = try await client.patchPigeonSettings(patch); errorText = nil }
        catch { errorText = error.localizedDescription }
    }
}

/// One of the device's two-way switches. Hidden when the device doesn't offer the option.
struct OptionRow: View {
    @ObservedObject var model: PigeonSettingsModel
    let data: PigeonSettings
    let key: String
    let title: String
    let labels: [String: String]
    var note: String? = nil

    var body: some View {
        if let values = data.optionValues[key] {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(Theme.ui(13)).foregroundStyle(Theme.secondaryText)
                Picker(title, selection: Binding(
                    get: { data.options[key] ?? values.first ?? "" },
                    set: { v in Task { await model.setOption(key, v) } })) {
                    ForEach(values, id: \.self) { v in Text(labels[v] ?? v).tag(v) }
                }
                .pickerStyle(.segmented)
                if let note { Text(note).font(Theme.ui(12)).foregroundStyle(Theme.secondaryText) }
            }
        }
    }
}

/// The theme colors as large tiles (three across). Picking one themes the Pigeon and this app.
struct ColorSwatches: View {
    @ObservedObject var model: PigeonSettingsModel
    let data: PigeonSettings

    /// White took the place of the Standard / Simple switch; firmware from before that
    /// doesn't list it but does accept it.
    private var choices: [String] {
        data.uiColorChoices.contains("white") ? data.uiColorChoices : data.uiColorChoices + ["white"]
    }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
            ForEach(choices, id: \.self) { key in
                // In dark mode no color is the theme (the app wears red); the tiles stay pickable.
                let selected = data.options["color_format"] != "dark" && ThemeStore.key(for: data) == key
                Button { Task { await model.setColor(key) } } label: {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(ThemeStore.color(for: key))
                        .frame(height: 68)
                        .overlay {
                            if selected {
                                Image(systemName: "checkmark").font(.system(size: 22, weight: .bold))
                                    .foregroundStyle(.black)
                            }
                        }
                        .padding(5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(selected ? Color.white : .clear, lineWidth: 3)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(key.capitalized)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.vertical, 2)
    }
}

struct LocationFields: View {
    @ObservedObject var model: PigeonSettingsModel
    let data: PigeonSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Zip code").font(Theme.ui(13)).foregroundStyle(Theme.secondaryText)
            HStack {
                TextField("5 digits", text: $model.zipText)
                    .keyboardType(.numberPad).font(Theme.uiBold(17))
                    .padding(10)
                    .background(Theme.tileRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Button("Save") { Task { await model.saveZip() } }
                    .font(Theme.uiBold(16))
                    .disabled(model.zipText.count != 5 || model.zipText == (data.zip ?? ""))
            }
            Text("Time zone").font(Theme.ui(13)).foregroundStyle(Theme.secondaryText)
            Menu {
                ForEach(data.timezoneChoices, id: \.self) { tz in
                    Button(tz) { Task { await model.setTimezone(tz) } }
                }
            } label: {
                HStack {
                    Text(data.timezone ?? "System default").font(Theme.uiBold(16)).foregroundStyle(.white)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").foregroundStyle(Theme.secondaryText)
                }
                .padding(10)
                .background(Theme.tileRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            Text("Setting a zip code also sets the time zone.").font(Theme.ui(12)).foregroundStyle(Theme.secondaryText)
        }
    }
}

// MARK: Brightness

@MainActor
final class BrightnessModel: ObservableObject {
    @Published var level: Double = 100
    @Published private(set) var info: DisplayInfo?
    @Published var errorText: String?
    private let client: PigeonClient
    private var pending: Task<Void, Never>?
    init(client: PigeonClient) { self.client = client }

    func load() async {
        do {
            let d = try await client.display()
            info = d
            level = Double(d.brightness)
            errorText = nil
        } catch { errorText = error.localizedDescription }
    }

    /// Called while dragging: send at most one request every 150 ms so the screen follows live.
    func levelChanged() {
        pending?.cancel()
        let target = Int(level.rounded())
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            do { self.info = try await self.client.setBrightness(target); self.errorText = nil }
            catch { self.errorText = error.localizedDescription }
        }
    }
}

struct BrightnessControl: View {
    @StateObject private var model: BrightnessModel
    init(client: PigeonClient) { _model = StateObject(wrappedValue: BrightnessModel(client: client)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Brightness").font(Theme.ui(13)).foregroundStyle(Theme.secondaryText)
                Spacer()
                LCDLabel(text: "\(Int(model.level.rounded()))%", size: 22)
            }
            HStack(spacing: 12) {
                Image(systemName: "sun.min").foregroundStyle(Theme.secondaryText)
                Slider(value: $model.level,
                       in: Double(model.info?.min ?? 10)...Double(model.info?.max ?? 100), step: 1)
                    .onChange(of: model.level) { _, _ in model.levelChanged() }
                Image(systemName: "sun.max.fill").foregroundStyle(.white)
            }
            if let info = model.info {
                Text(info.mode == "backlight" ? "Dims the panel's backlight." : "Dims the picture on this display.")
                    .font(Theme.ui(12)).foregroundStyle(Theme.secondaryText)
            }
            if let e = model.errorText { Text(e).font(Theme.ui(13)).foregroundStyle(Theme.bad) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await model.load() }
    }
}

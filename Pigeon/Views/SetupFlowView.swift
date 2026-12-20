import SwiftUI
import UIKit

/// First-run setup, started by scanning a Pigeon's Welcome screen (or after pairing one that still
/// needs setup): find it on the network, pair, then location, player, audio, done.
///
/// A Pigeon with no network puts its own hotspot in the QR code: join that, pair over it, send the
/// home Wi-Fi (`PUT /wifi`), then find the Pigeon again on the home network and carry on. The same
/// path reconnects a set-up Pigeon showing "Wi-Fi lost" (no pairing: this device already has its token).
@MainActor
final class SetupFlowModel: ObservableObject {
    enum Phase: Equatable {
        case connecting(String)
        case failed(String)
        /// Choose the network the Pigeon should join (it is reached over its own hotspot).
        case wifi
        case location
        case player
        case audio
        case finished
    }

    /// Wizard steps in order, with the step names the device records (`PUT /setup`).
    static let steps: [Phase] = [.location, .player, .audio]

    @Published private(set) var phase: Phase = .connecting("Getting ready…")
    @Published private(set) var busy = false
    @Published var errorText: String?
    @Published var zip = ""
    @Published private(set) var settings: PigeonSettings?
    /// The player / audio search for the current step, followed and driven from here.
    @Published private(set) var pairing: DevicePairingModel?
    @Published private(set) var skipped: [String] = []
    @Published private(set) var deviceName = "Pigeon"
    /// Ask whether to share now playing data: once, as setup finishes, if this Pigeon was never asked.
    @Published var askShareData = false
    private(set) var deviceID: String?

    // Wi-Fi over the Pigeon's hotspot
    @Published private(set) var wifi: WifiStatus?
    @Published private(set) var wifiChoice: String?
    @Published private(set) var otherNetwork = false
    @Published var otherName = ""
    @Published var wifiPassword = ""
    /// The Pigeon was already set up and lost its network ("Wi-Fi lost"), rather than first-run setup.
    @Published private(set) var recovery = false
    /// The network the Pigeon joined from here, for the last screen.
    @Published private(set) var joinedSSID: String?
    var joiner: HotspotJoining = SystemHotspot()
    static let hotspotAddress = "10.42.0.1"
    /// How long to look for the Pigeon on the home network after sending it there.
    static let homeSearchSeconds: TimeInterval = 50
    private var hotspot: SetupLink.Hotspot?
    /// The Pigeon's address on its hotspot, from the QR code.
    private var hotspotHome: (host: String, port: Int)?
    /// Set while this device talks to the Pigeon over its hotspot.
    private var hotspotAddr: (host: String, port: Int)?

    private var store: DeviceStore?
    private var browser: DeviceBrowser?
    private var client: PigeonClient? {
        guard let store, let id = deviceID, let d = store.devices.first(where: { $0.id == id }) else { return nil }
        if let a = hotspotAddr {  // not its saved address, and no Connectivity bookkeeping: this is temporary
            return PigeonClient(host: a.host, port: a.port, token: store.token(for: id), pin: d.pin)
        }
        return store.client(for: d)
    }

    static func stepName(_ p: Phase) -> String? {
        switch p {
        case .location: return "location"
        case .player: return "player"
        case .audio: return "audio"
        default: return nil
        }
    }

    var stepNumber: Int? { Self.steps.firstIndex(of: phase).map { $0 + 1 } }

    /// There is an earlier step to go back to.
    var canGoBack: Bool { (Self.steps.firstIndex(of: phase) ?? 0) > 0 }

    /// Time zone this device uses, when the Pigeon offers it.
    var deviceTimeZone: String? {
        let tz = TimeZone.current.identifier
        return settings?.timezoneChoices.contains(tz) == true ? tz : nil
    }

    /// The connect-and-pair work. The model owns it, not the view's `.task`: SwiftUI can cancel a view's
    /// task when the screen briefly disappears (iOS's "Join Wi-Fi" prompt), which would abandon setup and
    /// drop the hotspot halfway through a join. Only `close()` cancels it.
    private var flow: Task<Void, Never>?

    func start(_ request: SetupCoordinator.Request, store: DeviceStore, browser: DeviceBrowser) async {
        guard flow == nil else { return }
        let work = Task { await self.run(request, store: store, browser: browser) }
        flow = work
        await work.value
    }

    private func run(_ request: SetupCoordinator.Request, store: DeviceStore, browser: DeviceBrowser) async {
        self.store = store
        self.browser = browser
        switch request {
        case .device(let id):
            deviceID = id
            deviceName = store.devices.first { $0.id == id }?.name ?? "Pigeon"
            await beginWizard()
        case .link(let link):
            deviceName = link.name
            await connect(link, store: store, browser: browser)
        }
    }

    // MARK: Connect and pair

    private func connect(_ link: SetupLink, store: DeviceStore, browser: DeviceBrowser) async {
        if let hs = link.hotspot {
            await connectOverHotspot(link, hs, store: store)
            return
        }
        phase = .connecting("Looking for \(link.name)…")
        browser.start()
        var addr: (host: String, port: Int)?
        // The address on the Pigeon's screen first: no mDNS lookup to wait on. Checked by id here and by
        // the certificate pin when pairing, so a stale address can't reach the wrong device.
        if let host = link.host {
            let port = link.port ?? 8780
            let hello: Hello? = try? await PigeonClient(host: host, port: port).send("GET", "/hello", timeout: 4)
            if hello?.id == link.deviceID { addr = (host, port) }
        }
        // Otherwise wait for its mDNS advertisement and an address; a lookup can time out, so keep trying.
        let deadline = Date().addingTimeInterval(25)
        while addr == nil, Date() < deadline {
            if let found = browser.devices.first(where: { $0.id == link.deviceID }) {
                addr = await DeviceBrowser.resolve(found.endpoint)
                if addr != nil { break }
            }
            try? await Task.sleep(for: .milliseconds(400))
            if Task.isCancelled { return }
        }
        guard let addr else {
            phase = .failed("Couldn't find \(link.name). Make sure this device is on the same Wi-Fi network as "
                            + "the Pigeon, then scan the code again.")
            return
        }
        await pair(link, at: addr, store: store)
    }

    /// The Pigeon has no network: join its hotspot, then pair over it.
    private func connectOverHotspot(_ link: SetupLink, _ hs: SetupLink.Hotspot, store: DeviceStore) async {
        phase = .connecting("Joining \(link.name)'s Wi-Fi…")
        let a = (host: link.host ?? Self.hotspotAddress, port: link.port ?? 8780)
        do {
            try await joiner.join(ssid: hs.ssid, passphrase: hs.passphrase)
        } catch HotspotJoinError.declined {
            phase = .failed(HotspotJoinError.declined.localizedDescription)
            return
        } catch {
            // iOS can refuse the join yet already be on that network (the user joined it in Settings):
            // the Pigeon answering is the real test.
            guard await reach(a, id: link.deviceID, seconds: 5) else {
                phase = .failed(error.localizedDescription)
                return
            }
        }
        hotspot = hs
        hotspotHome = a
        // iOS can report a join that hasn't happened yet: wait until the Pigeon itself answers.
        phase = .connecting("Connecting to \(link.name)…")
        guard await reach(a, id: link.deviceID, seconds: 20) else {
            fail("Joined \(link.name)'s Wi-Fi but couldn't reach it. Scan the code on the Pigeon's screen again.")
            return
        }
        hotspotAddr = a
        await pair(link, at: a, store: store)
    }

    /// Whether the Pigeon with `id` answers at `a` within `seconds`.
    private func reach(_ a: (host: String, port: Int), id: String, seconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if Task.isCancelled { return false }
            let hello: Hello? = try? await PigeonClient(host: a.host, port: a.port).send("GET", "/hello", timeout: 3)
            if hello?.id == id { return true }
            try? await Task.sleep(for: .milliseconds(700))
        }
        return false
    }

    /// Leave the Pigeon's hotspot (iOS goes back to the home network) and fail with `message`.
    private func fail(_ message: String) {
        leaveHotspot()
        phase = .failed(message)
    }

    private func leaveHotspot() {
        if let hs = hotspot { joiner.leave(ssid: hs.ssid) }
        hotspot = nil
        hotspotAddr = nil
    }

    /// Pair at `addr` (or pick up a pairing this device already has), then the next step.
    private func pair(_ link: SetupLink, at addr: (host: String, port: Int), store: DeviceStore) async {
        deviceID = link.deviceID

        // Already paired with this device (setup was interrupted): pick up where it stopped.
        if store.devices.contains(where: { $0.id == link.deviceID }), store.token(for: link.deviceID) != nil {
            if hotspotAddr == nil { store.updateAddress(id: link.deviceID, host: addr.host, port: addr.port) }
            if (try? await client?.setup()) != nil {
                await afterPairing()
                return
            }
        }

        phase = .connecting("Pairing with \(link.name)…")
        let hello: Hello
        do {
            hello = try await PigeonClient(host: addr.host, port: addr.port).hello()
        } catch {
            fail(error.localizedDescription)
            return
        }
        guard hello.id == link.deviceID else {
            fail("A different Pigeon answered. Scan the code again.")
            return
        }
        // The fingerprint came from the Pigeon's screen, so it is trusted as is; only the port comes
        // from the network (a wrong one just fails the pinned connection).
        var pin: TLSPin?
        if let fp = link.fingerprint {
            guard let tls = hello.tls else {
                fail("Couldn't connect to \(link.name) securely. Scan the code again.")
                return
            }
            pin = TLSPin(port: tls.port, fingerprint: fp)
        } else {
            pin = hello.tls?.pin
        }
        guard let code = link.code else {
            if link.hotspot != nil, hello.setup?.isDone == true {
                fail("\(link.name) is paired with another iPhone or iPad. Reconnect it from that device, or "
                     + "factory reset the Pigeon to start over.")
            } else {
                fail("\(link.name) is being set up from another device. Finish there, or factory reset "
                     + "the Pigeon to start over.")
            }
            return
        }
        do {
            let r = try await PigeonClient(host: addr.host, port: addr.port, pin: pin)
                .claim(code: code, controllerName: UIDevice.current.name, controllerID: store.controllerID)
            deviceName = r.device.name
            store.add(KnownDevice(id: r.device.id, name: r.device.name, product: hello.product,
                                  host: addr.host, port: addr.port, pin: pin), token: r.token)
        } catch PigeonError.transport {
            fail("Couldn't connect to \(link.name) securely. Scan the code again.")
            return
        } catch PigeonError.api(_, "not_claimed", _) {
            fail("That code has expired. Scan the code on the Pigeon's screen again.")
            return
        } catch {
            fail(error.localizedDescription)
            return
        }
        await afterPairing()
    }

    private func afterPairing() async {
        if hotspot != nil { await beginWifi() } else { await beginWizard() }
    }

    // MARK: Wi-Fi (over the Pigeon's hotspot)

    private func beginWifi() async {
        guard let client else { fail("This Pigeon isn't paired with this device."); return }
        phase = .connecting("Checking Wi-Fi…")
        do {
            let w = try await client.wifi()
            wifi = w
            let done = (try? await client.setup())?.isDone ?? false
            recovery = w.mode == "recovery" || done
            if w.state == "failed", !w.error.isEmpty { errorText = Self.joinErrorText(w.error, ssid: w.ssid) }
            if wifiChoice == nil, w.networks.contains(where: { $0.ssid == w.ssid }) { wifiChoice = w.ssid }
            phase = .wifi
        } catch {
            fail(error.localizedDescription)
        }
    }

    func choose(_ ssid: String) {
        wifiChoice = ssid
        otherNetwork = false
        errorText = nil
    }

    func chooseOther() {
        otherNetwork = true
        wifiChoice = nil
        errorText = nil
    }

    /// The name to send: the network picked from the list, or the one typed.
    var chosenSSID: String? {
        let name = otherNetwork ? otherName : (wifiChoice ?? "")
        return name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : name
    }

    /// A password field is shown: typed networks may be secured; listed ones say so.
    var needsPassword: Bool {
        if otherNetwork { return true }
        guard let c = wifiChoice else { return false }
        return wifi?.networks.first { $0.ssid == c }?.secured ?? true
    }

    var canJoin: Bool { chosenSSID != nil && !busy }

    /// What is wrong with a join before sending it, in words; `nil` when it can go.
    static func wifiProblem(ssid: String, password: String, secured: Bool) -> String? {
        if ssid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Choose a network." }
        if ssid.utf8.count > 32 { return "That network name is too long." }
        if password.isEmpty { return secured ? "Enter the password for \(ssid)." : nil }
        let hex64 = password.count == 64 && password.allSatisfy(\.isHexDigit)
        if !(8...63).contains(password.count) && !hex64 { return "Wi-Fi passwords are 8 to 63 characters." }
        return nil
    }

    /// The Pigeon's reason for a failed join (`GET /wifi` `error`), in words.
    static func joinErrorText(_ reason: String, ssid: String) -> String {
        let name = ssid.isEmpty ? "that network" : ssid
        switch reason {
        case "incorrect password": return "The password for \(name) didn't work. Check it and try again."
        case "network not found":
            return "The Pigeon couldn't find \(name). Check the name (capitals matter) and that the Pigeon is in range."
        case "not allowed to join":
            return "This Pigeon isn't allowed to change its Wi-Fi. It needs a fresh Pigeon SD card."
        default: return "The Pigeon couldn't connect to \(name). Try again."
        }
    }

    enum JoinResult: Equatable {
        case joined(host: String, port: Int)
        case failed(String)
        case lost
    }

    func joinWifi() async {
        guard let name = chosenSSID else { errorText = "Choose a network."; return }
        let pw = needsPassword ? wifiPassword : ""
        if let problem = Self.wifiProblem(ssid: name, password: pw, secured: !otherNetwork && needsPassword) {
            errorText = problem
            return
        }
        guard let client, let hs = hotspot else { return }
        busy = true
        do {
            _ = try await client.joinWifi(ssid: name, password: pw)
            errorText = nil
        } catch {
            busy = false
            errorText = error.localizedDescription
            return
        }
        busy = false
        phase = .connecting("\(deviceName) is joining \(name)…")
        switch await waitForJoin(hotspot: hs) {
        case .joined(let host, let port):
            if let id = deviceID { store?.updateAddress(id: id, host: host, port: port) }
            hotspot = nil
            joinedSSID = name
            wifiPassword = ""
            if recovery { phase = .finished } else { await beginWizard() }
        case .failed(let reason):
            wifiPassword = ""
            errorText = Self.joinErrorText(reason, ssid: name)
            phase = .wifi
        case .lost:
            leaveHotspot()
            phase = .failed("Pigeon Remote couldn't find \(deviceName) on \(name) or on its own Wi-Fi. Make sure this "
                            + "iPhone is on \(name) and open Pigeon Remote again. If the Pigeon still shows a code, "
                            + "scan it again.")
        }
    }

    /// After `PUT /wifi`: the Pigeon drops its hotspot and joins. Go back to the home network and look
    /// for it there; if it isn't there, it most likely failed and brought its hotspot back, so rejoin
    /// that and ask why.
    private func waitForJoin(hotspot hs: SetupLink.Hotspot) async -> JoinResult {
        guard let store, let id = deviceID, let browser else { return .lost }
        let pin = store.devices.first { $0.id == id }?.pin
        try? await Task.sleep(for: .seconds(3))  // the Pigeon leaves its hotspot 1.5 s after answering
        joiner.leave(ssid: hs.ssid)
        hotspotAddr = nil
        browser.start()
        let deadline = Date().addingTimeInterval(Self.homeSearchSeconds)
        while Date() < deadline {
            if Task.isCancelled { return .lost }
            if let found = browser.devices.first(where: { $0.id == id }),
               let a = await DeviceBrowser.resolve(found.endpoint) {
                let c = PigeonClient(host: a.host, port: a.port, token: store.token(for: id), pin: pin)
                if let w = try? await c.wifi(), w.state == "joined" { return .joined(host: a.host, port: a.port) }
            }
            try? await Task.sleep(for: .seconds(2))
        }
        phase = .connecting("Checking with \(deviceName)…")
        guard let home = hotspotHome, (try? await joiner.join(ssid: hs.ssid, passphrase: hs.passphrase)) != nil else {
            return .lost
        }
        let deadline2 = Date().addingTimeInterval(40)
        while Date() < deadline2 {
            if Task.isCancelled { return .lost }
            let c = PigeonClient(host: home.host, port: home.port, token: store.token(for: id), pin: pin)
            if let w = try? await c.wifi(), let r = Self.hotspotOutcome(w) {
                hotspotAddr = home
                wifi = w
                return r
            }
            try? await Task.sleep(for: .seconds(2))
        }
        return .lost
    }

    /// What the Pigeon's hotspot says after a join, or `nil` to keep waiting.
    static func hotspotOutcome(_ w: WifiStatus) -> JoinResult? {
        switch w.state {
        case "failed": return .failed(w.error)
        case "up": return .failed("")  // back up without a reason (it was restarted)
        default: return nil  // joining, starting: not settled yet
        }
    }

    // MARK: Wizard

    private func beginWizard() async {
        guard let client else { phase = .failed("This Pigeon isn't paired with this device."); return }
        // First thing, so artwork works on the Pigeon while the rest of setup runs.
        _ = await TmdbProvisioner.ensure(client)
        do {
            let s = try await client.setup()
            skipped = s.skipped
            if s.isDone { await finish(); return }
            settings = try? await client.pigeonSettings()
            zip = settings?.zip ?? ""
            let resume = Self.steps.first { Self.stepName($0) == s.step } ?? .location
            await go(to: resume)
        } catch PigeonError.api(_, "unsupported", _) {
            await finish()  // firmware without setup: nothing to walk through
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func go(to next: Phase) async {
        // Leaving a player / audio step closes its search, so the Pigeon never shows both at once.
        if let p = pairing {
            pairing = nil
            await p.leave()
        }
        errorText = nil
        if next == .finished {
            await run {
                guard let client = self.client else { return }
                // Record a skip of the last step too; complete keeps whatever was reported last.
                _ = try await client.setSetupProgress(step: "finish", skipped: self.skipped)
                self.skipped = try await client.completeSetup().skipped
            }
            if errorText == nil { await finish() }
            return
        }
        phase = next
        if (next == .player || next == .audio), let client {
            pairing = DevicePairingModel(client: client, kind: next == .audio ? "audio" : "player")
        }
        if let name = Self.stepName(next) {
            _ = try? await client?.setSetupProgress(step: name, skipped: skipped)
        }
    }

    /// Back to the previous step (its answer stays; Continue or Skip moves on again).
    func back() async {
        guard let i = Self.steps.firstIndex(of: phase), i > 0 else { return }
        await go(to: Self.steps[i - 1])
    }

    /// Leaving with "Later": close any search the wizard started, and leave the Pigeon's hotspot.
    func close() async {
        flow?.cancel()
        if let p = pairing {
            pairing = nil
            await p.leave()
        }
        leaveHotspot()
    }

    private func finish() async {
        phase = .finished
        // Firmware without the privacy switch (422) or an error: nothing to ask.
        if let p = try? await client?.privacy(), !p.asked { askShareData = true }
    }

    func chooseShareData(_ on: Bool) async {
        await run {
            guard let client = self.client else { return }
            _ = try await client.setShareData(on)
        }
    }

    private func advance() async {
        let i = Self.steps.firstIndex(of: phase) ?? Self.steps.count
        await go(to: i + 1 < Self.steps.count ? Self.steps[i + 1] : .finished)
    }

    func skip() async {
        if let name = Self.stepName(phase), !skipped.contains(name) { skipped.append(name) }
        await advance()
    }

    func next() async {
        if let name = Self.stepName(phase) { skipped.removeAll { $0 == name } }
        await advance()
    }

    func saveZip() async {
        let z = zip.trimmingCharacters(in: .whitespaces)
        guard z.count == 5, z.allSatisfy(\.isNumber) else { errorText = "Enter a 5-digit ZIP code."; return }
        await run {
            guard let client = self.client else { return }
            self.settings = try await client.patchPigeonSettings(.init(zip: z, timezone: nil, options: nil, uiColor: nil))
        }
        if errorText == nil { await next() }
    }

    func useDeviceTimeZone() async {
        guard let tz = deviceTimeZone else { return }
        await run {
            guard let client = self.client else { return }
            self.settings = try await client.patchPigeonSettings(.init(zip: nil, timezone: tz, options: nil, uiColor: nil))
        }
        if errorText == nil { await next() }
    }

    private func run(_ work: @escaping () async throws -> Void) async {
        busy = true
        defer { busy = false }
        do { try await work(); errorText = nil } catch { errorText = error.localizedDescription }
    }
}

struct SetupFlowView: View {
    let request: SetupCoordinator.Request
    @EnvironmentObject private var store: DeviceStore
    @EnvironmentObject private var browser: DeviceBrowser
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = SetupFlowModel()

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.canvas.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let n = model.stepNumber {
                            Text("STEP \(n) OF \(SetupFlowModel.steps.count)")
                                .font(Theme.uiBold(13)).foregroundStyle(Theme.accent)
                        }
                        content
                        if let e = model.errorText {
                            Text(e).font(Theme.ui(14)).foregroundStyle(Theme.bad)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.gutter)
                    .padding(.top, 12)
                }
            }
            .navigationTitle("Set up \(model.deviceName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.canGoBack {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { Task { await model.back() } } label: {
                            Label("Back", systemImage: "chevron.left").labelStyle(.titleAndIcon)
                        }
                        .disabled(model.busy)
                    }
                }
                if model.phase != .finished {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Later") { Task { await model.close(); dismiss() } }
                    }
                }
            }
        }
        .interactiveDismissDisabled()
        .task { await model.start(request, store: store, browser: browser) }
        .alert("Help improve Pigeon?", isPresented: $model.askShareData) {
            Button("Share") { Task { await model.chooseShareData(true) } }
            Button("Don't Share", role: .cancel) { Task { await model.chooseShareData(false) } }
        } message: {
            Text("\(DataSharing.title)? \(DataSharing.note) You can change this anytime in System › Privacy.")
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .connecting(let message):
            HStack(spacing: 12) {
                ProgressView()
                Text(message).font(Theme.ui(17)).foregroundStyle(.white)
            }
            .padding(.top, 40)
            .frame(maxWidth: .infinity)

        case .failed(let message):
            Heading(title: "Couldn't set up", text: message)
            PrimaryButton(title: "Close") { dismiss() }

        case .wifi:
            wifiStep

        case .location:
            Heading(title: "Where is it?", text: "Enter ZIP code for timezone. Pigeon also uses it for the weather.")
            TextField("ZIP code", text: $model.zip)
                .font(Theme.lcd(44))
                .keyboardType(.numberPad)
                .textContentType(.postalCode)
                .onChange(of: model.zip) { _, v in model.zip = String(v.filter(\.isNumber).prefix(5)) }
                .tile()
            PrimaryButton(title: "Continue", busy: model.busy, disabled: model.zip.count != 5) {
                Task { await model.saveZip() }
            }
            if let tz = model.deviceTimeZone {
                SecondaryButton(title: "Use this device's time zone (\(tz.replacingOccurrences(of: "_", with: " ")))") {
                    Task { await model.useDeviceTimeZone() }
                }
            }
            SecondaryButton(title: "Skip for now") { Task { await model.skip() } }

        case .player:
            pairingStep(
                title: "Connect a player",
                text: "Pigeon shows what's playing on your Apple TV, Roku or other streaming player.")

        case .audio:
            pairingStep(
                title: "Connect audio",
                text: "Pair your AV receiver so Pigeon can show its volume.")

        case .finished:
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(Theme.ok)
                if model.recovery, let ssid = model.joinedSSID {
                    Heading(title: "\(model.deviceName) is back online", text: "It's on \(ssid) now.")
                } else {
                    Heading(title: "\(model.deviceName) is set up", text: finishedText)
                }
            }
            .padding(.top, 24)
            PrimaryButton(title: "Done") {
                if let id = model.deviceID { store.selectedID = id }
                dismiss()
            }
        }
    }

    private var finishedText: String {
        let names = model.skipped.compactMap { ["location": "location", "player": "a player", "audio": "audio"][$0] }
        guard !names.isEmpty else { return "Everything's ready." }
        return "You can add \(names.joined(separator: " and ")) anytime from this Pigeon's settings in the app."
    }

    @ViewBuilder private var wifiStep: some View {
        Heading(title: model.recovery ? "Reconnect to Wi-Fi" : "Connect to Wi-Fi",
                text: model.recovery
                    ? "\(model.deviceName) lost its Wi-Fi. Choose the network it should use now."
                    : "Choose the Wi-Fi network \(model.deviceName) should use.")
        VStack(spacing: 0) {
            ForEach(model.wifi?.networks ?? [], id: \.ssid) { n in
                Button { model.choose(n.ssid) } label: {
                    networkRow(n.ssid, selected: !model.otherNetwork && model.wifiChoice == n.ssid) {
                        if n.secured { Image(systemName: "lock.fill").font(.system(size: 13)) }
                        Image(systemName: "wifi", variableValue: Double(n.bars) / 3)
                    }
                }
                Divider().overlay(Theme.tileRaised)
            }
            Button { model.chooseOther() } label: {
                networkRow("Other network…", selected: model.otherNetwork) { EmptyView() }
            }
        }
        .tile()
        if model.otherNetwork {
            TextField("Network name", text: $model.otherName)
                .font(Theme.ui(17))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .tile()
        }
        if model.needsPassword {
            SecureField("Password", text: $model.wifiPassword)
                .font(Theme.ui(17))
                .textContentType(.password)
                .tile()
        }
        PrimaryButton(title: "Join", busy: model.busy, disabled: !model.canJoin) {
            Task { await model.joinWifi() }
        }
        Text("This iPhone leaves the Pigeon's Wi-Fi while the Pigeon joins, then finds it on your network.")
            .font(Theme.ui(13)).foregroundStyle(Theme.secondaryText)
    }

    private func networkRow<Trailing: View>(_ title: String, selected: Bool,
                                            @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(selected ? Theme.accent : Theme.secondaryText)
            Text(title).font(Theme.ui(17)).foregroundStyle(.white).lineLimit(1)
            Spacer(minLength: 8)
            trailing().foregroundStyle(Theme.secondaryText)
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func pairingStep(title: String, text: String) -> some View {
        Heading(title: title, text: text)
        if let pairing = model.pairing {
            DevicePairingPanel(model: pairing) {
                // Continue only once something is paired (or the Pigeon's own screen is doing the
                // picking, so the app can't tell); until then the button skips, so it says so.
                if pairing.paired || pairing.onDeviceOnly {
                    PrimaryButton(title: "Continue", busy: model.busy) { Task { await model.next() } }
                } else {
                    SecondaryButton(title: "Skip") { Task { await model.skip() } }
                }
            }
            SkipBeforeSearch(pairing: pairing) { Task { await model.skip() } }
        } else {
            SecondaryButton(title: "Skip for now") { Task { await model.skip() } }
        }
    }
}

/// "Skip for now" under a pairing step until a search starts; after that the panel's own Skip takes over.
private struct SkipBeforeSearch: View {
    @ObservedObject var pairing: DevicePairingModel
    let action: () -> Void
    var body: some View {
        if !pairing.started { SecondaryButton(title: "Skip for now", action: action) }
    }
}

private struct Heading: View {
    let title: String
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.uiBold(28)).foregroundStyle(.white)
            Text(text).font(Theme.ui(16)).foregroundStyle(Theme.secondaryText)
        }
    }
}

private struct PrimaryButton: View {
    let title: String
    var busy = false
    var disabled = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack {
                Text(title).font(Theme.uiBold(17)).opacity(busy ? 0 : 1)
                if busy { ProgressView().tint(.black) }
            }
            .foregroundStyle(.black)
            .frame(maxWidth: .infinity).padding(.vertical, 15)
            .background(Theme.accent.opacity(disabled ? 0.4 : 1),
                        in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        }
        .disabled(busy || disabled)
    }
}

private struct SecondaryButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(Theme.uiBold(16)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 13)
                .background(Theme.tile, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        }
    }
}

// MARK: Pairing a player or audio device from the app

/// Follows the Pigeon's own search for a player or audio device and drives it from here: the
/// results, the pick and the Apple TV codes (1 of 2, 2 of 2), so nobody has to touch the Pigeon.
/// Firmware that can't be driven (no `/rooms/{id}/pairing/{kind}`) falls back to picking on its screen.
@MainActor
final class DevicePairingModel: ObservableObject {
    let kind: String
    @Published private(set) var status: PairingStatus?
    /// A search was started from here.
    @Published private(set) var started = false
    /// Older firmware: the pick happens on the Pigeon's screen.
    @Published private(set) var onDeviceOnly = false
    @Published private(set) var busy = false
    @Published var pin = ""
    @Published var errorText: String?

    private let client: PigeonClient
    private var room: String?
    private var poll: Task<Void, Never>?

    init(client: PigeonClient, kind: String) {
        self.client = client
        self.kind = kind
    }

    var noun: String { kind == "audio" ? "audio devices" : "players" }
    var state: String { status?.state ?? (started ? "scanning" : "idle") }
    var paired: Bool { state == "paired" }

    func search() async {
        busy = true
        defer { busy = false }
        do {
            let rooms = try await client.rooms()
            room = rooms.current
            try await client.startPairing(room: rooms.current, kind: kind)
            started = true
            status = nil
            pin = ""
            errorText = nil
            follow()
        } catch { errorText = error.localizedDescription }
    }

    private func follow() {
        poll?.cancel()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                if self.onDeviceOnly || self.paired { return }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func refresh() async {
        guard let room else { return }
        do {
            apply(try await client.pairingStatus(room: room, kind: kind))
        } catch PigeonError.api(404, _, _) {
            onDeviceOnly = true
        } catch {}
    }

    private func apply(_ s: PairingStatus) {
        // A new code step (1 → 2) starts with an empty field.
        if s.state == "pin", s.pinStep != status?.pinStep || status?.state != "pin" { pin = "" }
        status = s
    }

    func choose(_ device: PairingStatus.Device) async {
        guard let room else { return }
        busy = true
        defer { busy = false }
        do {
            apply(try await client.selectPairingDevice(room: room, kind: kind, index: device.index))
            errorText = nil
        } catch { errorText = error.localizedDescription }
    }

    func submitPIN() async {
        guard let room, pin.count == 4, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            apply(try await client.sendPairingPIN(room: room, kind: kind, pin: pin))
            errorText = nil
        } catch {
            errorText = error.localizedDescription
            pin = ""
        }
    }

    /// Stop following; close the search on the Pigeon unless it ended in a pairing.
    func leave() async {
        poll?.cancel()
        poll = nil
        if started, !paired, let room { await client.cancelPairing(room: room, kind: kind) }
        started = false
    }
}

struct DevicePairingPanel<Done: View>: View {
    @ObservedObject var model: DevicePairingModel
    /// Shown under the panel once a search is under way (the wizard's Continue).
    @ViewBuilder var done: () -> Done

    var body: some View {
        if !model.started {
            PrimaryButton(title: "Search for \(model.noun)", busy: model.busy) { Task { await model.search() } }
        } else if model.onDeviceOnly {
            status("Pigeon is searching for \(model.noun). Pick yours on the Pigeon's screen, then tap Continue.")
            done()
            SecondaryButton(title: "Search again") { Task { await model.search() } }
        } else {
            content
            done()
        }
        if let e = model.errorText {
            Text(e).font(Theme.ui(14)).foregroundStyle(Theme.bad)
        }
    }

    @ViewBuilder private var content: some View {
        let s = model.status
        switch model.state {
        case "results":
            let devices = s?.devices ?? []
            if devices.isEmpty {
                Text("No \(model.noun) found. Make sure yours is on and on the same Wi-Fi as the Pigeon.")
                    .font(Theme.ui(15)).foregroundStyle(Theme.secondaryText)
            } else {
                Text("Choose yours").font(Theme.uiBold(15)).foregroundStyle(Theme.secondaryText)
                ForEach(devices) { d in
                    Button { Task { await model.choose(d) } } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(d.name).font(Theme.uiBold(17)).foregroundStyle(.white)
                                if let detail = [d.model, d.address].compactMap({ $0 }).first {
                                    Text(detail).font(Theme.ui(13)).foregroundStyle(Theme.secondaryText)
                                }
                            }
                            Spacer()
                            if d.name == s?.saved {
                                Image(systemName: "checkmark").foregroundStyle(Theme.ok)
                            } else {
                                Image(systemName: "chevron.right").foregroundStyle(Theme.inactive)
                            }
                        }
                        .tile()
                    }
                    .buttonStyle(.plain)
                    .disabled(model.busy)
                }
            }
            SecondaryButton(title: "Search again") { Task { await model.search() } }

        case "pin":
            let step = s?.pinStep ?? 1, steps = s?.pinSteps ?? 1
            if steps > 1 {
                // Apple TV asks for two codes in a row; make it obvious which one this is.
                VStack(alignment: .leading, spacing: 10) {
                    Text("CODE \(step) OF \(steps)")
                        .font(Theme.uiBold(30)).foregroundStyle(Theme.accent)
                    HStack(spacing: 6) {
                        ForEach(1...steps, id: \.self) { i in
                            Capsule().fill(i <= step ? Theme.accent : Theme.inactive).frame(height: 6)
                        }
                    }
                    Text(step == 1 ? "Your TV will show \(steps) codes, one after the other."
                                   : "Your TV is showing a new code. Enter this one too.")
                        .font(Theme.ui(14)).foregroundStyle(Theme.secondaryText)
                }
                .padding(.bottom, 4)
            } else {
                Text("CODE").font(Theme.uiBold(13)).foregroundStyle(Theme.accent)
            }
            Text("Enter the 4-digit code showing on your TV\(s?.deviceName.map { " (\($0))" } ?? "").")
                .font(Theme.ui(15)).foregroundStyle(.white)
            TextField("0000", text: $model.pin)
                .font(Theme.lcd(56))
                .multilineTextAlignment(.center)
                .keyboardType(.numberPad)
                .onChange(of: model.pin) { _, v in
                    let digits = String(v.filter(\.isNumber).prefix(4))
                    if digits != v { model.pin = digits }
                    if digits.count == 4 { Task { await model.submitPIN() } }
                }
                .tile()

        case "pairing":
            let step = s?.pinStep
            status(step.map { "Checking code \($0) of \(s?.pinSteps ?? 2)…" }
                   ?? "Pairing with \(s?.deviceName ?? "it")…")

        case "paired":
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 26)).foregroundStyle(Theme.ok)
                Text("Paired with \(s?.deviceName ?? s?.saved ?? "it").").font(Theme.uiBold(17)).foregroundStyle(.white)
            }
            .tile()

        case "failed":
            Text(s?.error ?? "Pairing didn't work.").font(Theme.ui(15)).foregroundStyle(Theme.bad)
            SecondaryButton(title: "Search again") { Task { await model.search() } }

        default:
            status("Searching for \(model.noun)…")
        }
    }

    private func status(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ProgressView()
            Text(text).font(Theme.ui(15)).foregroundStyle(.white)
            Spacer(minLength: 0)
        }
        .tile()
    }
}

/// "Add player" / "Add audio" for a room, outside the setup wizard.
struct DevicePairingSheet: View {
    @StateObject private var model: DevicePairingModel
    @Environment(\.dismiss) private var dismiss

    init(client: PigeonClient, kind: String) {
        _model = StateObject(wrappedValue: DevicePairingModel(client: client, kind: kind))
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.canvas.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Heading(title: model.kind == "audio" ? "Add audio" : "Add a player",
                                text: model.kind == "audio"
                                    ? "Pair the AV receiver for this room so Pigeon can show its volume."
                                    : "Pair the Apple TV, Roku or other player for this room.")
                        DevicePairingPanel(model: model) { EmptyView() }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.gutter)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(model.paired ? "Done" : "Cancel") { dismiss() }
                }
            }
        }
        .task { await model.search() }
        .onDisappear { Task { await model.leave() } }
    }
}

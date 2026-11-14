import SwiftUI

struct RootView: View {
    @EnvironmentObject private var store: DeviceStore
    @EnvironmentObject private var browser: DeviceBrowser
    @EnvironmentObject private var setup: SetupCoordinator
    @EnvironmentObject private var linker: ReportLinker
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        DevicesView()
            .background(Theme.canvas)
            .tint(Theme.accent)
            .fullScreenCover(item: $setup.request) { SetupFlowView(request: $0) }
            // Keep every Pigeon paired with the linked Pigeon Report (no-op until linked).
            .task { await linker.syncAll(store) }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await linker.syncAll(store) } }
            }
            .onChange(of: store.devices.map(\.id)) { old, new in
                for d in store.devices where !old.contains(d.id) && new.contains(d.id) {
                    Task { await linker.sync(d, store: store) }
                }
            }
            .onChange(of: browser.devices) { _, found in
                // Keep known devices reachable when their IP changes.
                for d in found where store.devices.contains(where: { $0.id == d.id }) {
                    Task {
                        if let r = await DeviceBrowser.resolve(d.endpoint) {
                            store.updateAddress(id: d.id, host: r.host, port: r.port)
                            if let known = store.devices.first(where: { $0.id == d.id }), known.pin == nil,
                               let hello = try? await PigeonClient(host: r.host, port: r.port).hello(),
                               hello.id == d.id, let tls = hello.tls {
                                store.adoptPin(id: d.id, tls.pin)
                            }
                        }
                    }
                }
            }
    }
}

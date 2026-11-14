import SwiftUI

@main
struct PigeonApp: App {
    @StateObject private var store = DeviceStore()
    @StateObject private var browser = DeviceBrowser()
    @StateObject private var setup = SetupCoordinator()
    @StateObject private var linker = ReportLinker()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(browser)
                .environmentObject(setup)
                .environmentObject(linker)
                .onOpenURL { url in
                    // pigeon://report-link#… from Pigeon Report on a Mac, else pigeon://setup#… from a Pigeon.
                    if let link = ReportLinkCode(url: url) { Task { await linker.accept(link, store: store) } }
                    else { setup.open(url) }
                }
                .preferredColorScheme(.dark)
                .onAppear { browser.start() }
        }
    }
}

import SwiftUI

/// The Devices screen's Pigeon Report tile. Only there once this app is linked from the Mac app,
/// so people who never use Pigeon Report never see it.
struct ReportLinkTile: View {
    @EnvironmentObject private var linker: ReportLinker
    @EnvironmentObject private var store: DeviceStore

    var body: some View {
        if let server = linker.server {
            NavigationLink { ReportLinkView() } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Pigeon Report").font(Theme.uiBold(16)).foregroundStyle(.white)
                        Text(summary(server)).font(Theme.ui(12)).foregroundStyle(Theme.secondaryText)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer()
                    if linker.linking { ProgressView() }
                    Image(systemName: "chevron.right").foregroundStyle(Theme.inactive)
                }
                .contentShape(Rectangle())
                .tile()
            }
            .buttonStyle(.plain)
        } else if linker.linking {
            HStack { ProgressView(); Text("Linking with Pigeon Report…").font(Theme.ui(14)) }.tile()
        }
        if let e = linker.linkError {
            Text(e).font(Theme.ui(13)).foregroundStyle(Theme.bad).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func summary(_ s: ReportServer) -> String {
        let total = store.devices.count
        let ok = store.devices.filter { linker.states[$0.id] == .reporting }.count
        let attention = store.devices.filter {
            if case .reporting = linker.states[$0.id] ?? .checking { return false }
            if case .checking = linker.states[$0.id] ?? .checking { return false }
            return true
        }.count
        var text = "\(s.name) · \(ok) of \(total) Pigeon\(total == 1 ? "" : "s") reporting"
        if attention > 0 { text += " · \(attention) need\(attention == 1 ? "s" : "") attention" }
        return text
    }
}

/// Which Pigeons report to the linked Pigeon Report, and what to do about the ones that don't.
struct ReportLinkView: View {
    @EnvironmentObject private var linker: ReportLinker
    @EnvironmentObject private var store: DeviceStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmUnlink = false

    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let s = linker.server {
                        Text("Pigeon Remote pairs every Pigeon it controls with \(s.name), including ones you add later. "
                             + "A Pigeon sends reports only while its data sharing is on (System › Privacy).")
                            .font(Theme.ui(13)).foregroundStyle(Theme.secondaryText)
                        ForEach(store.devices) { d in row(d) }
                        Button("Check All Again") { Task { await linker.syncAll(store, force: true) } }
                            .font(Theme.uiBold(15)).padding(.top, 6)
                        Button("Unlink This Device", role: .destructive) { confirmUnlink = true }
                            .font(Theme.uiBold(15)).padding(.top, 10)
                    }
                }
                .padding(Theme.gutter)
            }
            .refreshable { await linker.syncAll(store, force: true) }
        }
        .navigationTitle("Pigeon Report")
        .navigationBarTitleDisplayMode(.inline)
        .task { await linker.syncAll(store, force: true) }  // show what's true now (sharing may have changed)
        .confirmationDialog("Unlink from Pigeon Report?", isPresented: $confirmUnlink, titleVisibility: .visible) {
            Button("Unlink", role: .destructive) { linker.unlink(); dismiss() }
        } message: {
            Text("Pigeons already paired keep reporting. Remove them in Pigeon Report on the Mac to stop that.")
        }
    }

    @ViewBuilder
    private func row(_ d: KnownDevice) -> some View {
        let state = linker.states[d.id] ?? .checking
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(d.name).font(Theme.uiBold(16)).foregroundStyle(.white)
                Spacer()
                badge(state).font(Theme.ui(12))
            }
            switch state {
            case .sharingOff:
                Text("Paired, but this Pigeon's data sharing is off, so it sends nothing.")
                    .font(Theme.ui(12)).foregroundStyle(Theme.secondaryText)
                Button("Turn On Data Sharing") { Task { await linker.turnOnSharing(d, store: store) } }
                    .font(Theme.uiBold(14))
                Text(DataSharing.note).font(Theme.ui(11)).foregroundStyle(Theme.secondaryText)
            case .otherServer(let name):
                Text("Reports to \(name).").font(Theme.ui(12)).foregroundStyle(Theme.secondaryText)
                Button("Report to \(linker.server?.name ?? "this Pigeon Report") Instead") {
                    Task { await linker.sync(d, store: store, takeOver: true) }
                }
                .font(Theme.uiBold(14))
            case .needsUpdate:
                Text("Update this Pigeon to pair it from here.").font(Theme.ui(12)).foregroundStyle(Theme.secondaryText)
            case .unreachable:
                Text("Not on this network right now. It's paired the next time it is.")
                    .font(Theme.ui(12)).foregroundStyle(Theme.secondaryText)
            case .failed(let msg):
                Text(msg).font(Theme.ui(12)).foregroundStyle(Theme.bad)
                Button("Try Again") { Task { await linker.sync(d, store: store) } }.font(Theme.uiBold(14))
            case .checking, .reporting:
                EmptyView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tile()
    }

    @ViewBuilder
    private func badge(_ s: ReportLinker.State) -> some View {
        switch s {
        case .checking: ProgressView()
        case .reporting: Label("Reporting", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .sharingOff: Label("Sharing off", systemImage: "pause.circle").foregroundStyle(.orange)
        case .otherServer: Label("Other server", systemImage: "arrow.triangle.branch").foregroundStyle(.orange)
        case .needsUpdate: Label("Needs update", systemImage: "arrow.down.circle").foregroundStyle(.orange)
        case .unreachable: Label("Away", systemImage: "wifi.slash").foregroundStyle(Theme.secondaryText)
        case .failed: Label("Not paired", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.bad)
        }
    }
}

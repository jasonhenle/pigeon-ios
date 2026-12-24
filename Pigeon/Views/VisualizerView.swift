import SwiftUI

/// The device's full-screen visualizers: pick the one it shows (as the encoder does).
@MainActor
final class VisualizerModel: ObservableObject {
    @Published private(set) var data: VisualizerState?
    @Published private(set) var busy = false
    @Published var errorText: String?
    let client: PigeonClient
    init(client: PigeonClient) { self.client = client }

    func load() async {
        do { data = try await client.visualizer(); errorText = nil }
        catch { errorText = error.localizedDescription }
    }

    func select(_ preset: VisualizerPreset) async { await send(VisualizerPatch(active: preset.index, vizLock: nil)) }

    private func send(_ patch: VisualizerPatch) async {
        busy = true
        defer { busy = false }
        do { data = try await client.patchVisualizer(patch); errorText = nil }
        catch { errorText = error.localizedDescription }
    }
}

struct VisualizerView: View {
    @StateObject private var model: VisualizerModel

    @ObservedObject var live: PigeonLiveModel

    init(client: PigeonClient, live: PigeonLiveModel) {
        _model = StateObject(wrappedValue: VisualizerModel(client: client))
        self.live = live
    }

    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let d = model.data {
                        LockTile(kind: .visualizer,
                                 note: "Shows only the visualizer, and the clock until audio comes in. "
                                     + "Turn it off to bring back the screens you had on.",
                                 live: live)
                        LCDLabel(text: "Showing", size: 18, color: Theme.accent)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                            ForEach(d.presets) { card($0, active: $0.index == d.active) }
                        }
                    } else if model.errorText == nil {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                    if let e = model.errorText ?? live.errorText { Text(e).font(Theme.ui(13)).foregroundStyle(Theme.bad) }
                }
                .padding(Theme.gutter)
            }
            .refreshable { await model.load() }
        }
        .navigationTitle("Visualizer")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if model.busy { ToolbarItem(placement: .topBarTrailing) { ProgressView() } } }
        .task { await model.load() }
    }

    /// A visualizer: its preview playing in the theme color, its name, and whether it is the one showing.
    private func card(_ preset: VisualizerPreset, active: Bool) -> some View {
        Button { Task { await model.select(preset) } } label: {
            VStack(alignment: .leading, spacing: 10) {
                if let sheet = VisualizerPreviews.sheet(style: preset.style, name: preset.name) {
                    VisualizerPreview(sheet: sheet)
                }
                HStack {
                    Text(VisualizerNames.display(preset.name)).font(Theme.uiBold(16)).foregroundStyle(.white)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Spacer()
                    Image(systemName: active ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22))
                        .foregroundStyle(active ? Theme.accent : Theme.inactive)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .tile(selected: active)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(VisualizerNames.display(preset.name))
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

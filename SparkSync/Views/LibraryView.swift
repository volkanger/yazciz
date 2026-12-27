import SwiftUI

struct LibraryView: View {
    @Environment(Library.self) private var library
    @Environment(SparkCentral.self) private var spark
    @State private var showSettings = false

    var body: some View {
        @Bindable var library = library
        NavigationStack {
            ScrollView {
                StatusCard().padding(.horizontal)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 16) {
                    ForEach(library.pages) { page in
                        NavigationLink(value: page.id) { PageCell(page: page) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Delete Page", systemImage: "trash", role: .destructive) { library.delete(page) }
                            }
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Spark Pages")
            .navigationDestination(for: String.self) { PageView(id: $0) }
            .toolbar {
                Button("Settings", systemImage: "gearshape") { showSettings = true }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .task { await library.savePendingPhotos() }
            .alert("Problem", isPresented: Binding(get: { library.problem != nil }, set: { if !$0 { library.problem = nil } })) {
                Button("OK") {}
            } message: {
                Text(library.problem ?? "")
            }
        }
    }
}

struct StatusCard: View {
    @Environment(SparkCentral.self) private var spark

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            action
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
    }

    @ViewBuilder private var action: some View {
        switch spark.status {
        case .notPaired:
            Button("Pair") { spark.startPairing() }.buttonStyle(.borderedProminent)
        case .searching, .pressButton:
            Button("Cancel") { spark.cancelPairing() }
        case .connecting, .syncing:
            ProgressView()
        case .failed:
            if spark.isPaired {
                Button("Retry") { spark.retry() }.buttonStyle(.bordered)
            } else {
                Button("Pair") { spark.startPairing() }.buttonStyle(.borderedProminent)
            }
        case .ready, .bluetoothOff, .notAllowed:
            EmptyView()
        }
    }

    private var title: String {
        switch spark.status {
        case .bluetoothOff: "Bluetooth is off"
        case .notAllowed: "Bluetooth isn't allowed"
        case .notPaired: "Pair your Spark"
        case .searching: "Looking for your Spark"
        case .connecting: "Connecting"
        case .pressButton: "Press the Spark's button now"
        case .ready: "Ready to sync"
        case .syncing(_, let total): total == 0 ? "Connected" : "Syncing"
        case .failed: "That didn't work"
        }
    }

    private var detail: String {
        switch spark.status {
        case .bluetoothOff: return "Turn it on in Control Center."
        case .notAllowed: return "Allow Bluetooth for Yazçiz! in Settings."
        case .notPaired, .searching: return "Hold the Spark's button for 6 seconds, until the light blinks blue."
        case .connecting: return "Keep the Spark nearby."
        case .pressButton: return "One short press confirms the pairing."
        case .ready:
            let last = spark.lastSync.map { " Last sync: \($0.formatted(date: .abbreviated, time: .shortened))." } ?? ""
            return "Press the Spark's button to send your pages." + last
        case .syncing(let page, let total): return total == 0 ? "Checking for pages." : "Page \(page) of \(total)"
        case .failed(let message): return message
        }
    }
}

struct PageCell: View {
    @Environment(Library.self) private var library
    let page: Page
    @State private var image: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Color.white
                if let image { Image(uiImage: image).resizable().scaledToFit() }
            }
            .aspectRatio(148.0 / 210.0, contentMode: .fit)
            .clipShape(.rect(cornerRadius: 8))
            Text(page.date.formatted(date: .abbreviated, time: .shortened))
                .font(.caption).foregroundStyle(.secondary)
        }
        .task(id: page) {
            let store = library.store, page = self.page
            image = await Task.detached {
                InkRenderer.image(store.strokes(of: page), layout: PageLayout(quarterTurns: page.quarterTurns), width: 500)
            }.value
        }
    }
}

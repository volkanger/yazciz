import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(Library.self) private var library
    @Environment(SparkCentral.self) private var spark
    @Environment(\.dismiss) private var dismiss
    @State private var choosingFolder = false

    var body: some View {
        @Bindable var library = library
        NavigationStack {
            Form {
                Section("Spark") {
                    if let battery = spark.battery {
                        LabeledContent("Battery", value: "\(battery.percent)%" + (battery.isCharging ? ", charging" : ""))
                    }
                    Button(spark.isPaired ? "Pair Again" : "Pair") {
                        spark.startPairing()
                        dismiss()
                    }
                    if spark.isPaired {
                        Button("Forget This Spark", role: .destructive) { spark.forget() }
                    }
                }
                Section {
                    Toggle("Save to Photos", isOn: $library.savesToPhotos)
                        .onChange(of: library.savesToPhotos) { _, isOn in
                            if isOn { Task { await library.savePendingPhotos() } }
                        }
                } footer: {
                    Text("Adds an image of every page to your photo library.")
                }
                Section {
                    LabeledContent("Folder", value: library.exportFolderName ?? "None")
                    Button("Choose Folder") { choosingFolder = true }
                    if library.exportFolderName != nil {
                        Button("Stop Copying", role: .destructive) { library.clearExportFolder() }
                    }
                } header: {
                    Text("Copy PDFs to")
                } footer: {
                    Text("Pick a folder in iCloud Drive to get every page on your Mac.")
                }
                Section {
                    ShareLink("Share Bluetooth Log", item: spark.log.joined(separator: "\n"))
                        .disabled(spark.log.isEmpty)
                } footer: {
                    Text("Protocol based on Tuhi (GPL-2.0-or-later), github.com/tuhiproject/tuhi")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url): library.setExportFolder(url)
                case .failure(let error): library.problem = error.localizedDescription
                }
            }
        }
    }
}

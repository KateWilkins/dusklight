import SwiftUI
import UniformTypeIdentifiers

/// Prompts the user to import their own dumped Twilight Princess .iso or .rvz image.
/// No Nintendo assets or ROMs are bundled with Dusklight.
struct DiscSetupView: View {
    @Bindable var model: PlayerModel
    @State private var showingImporter = false
    @State private var errorMessage: String?

    private static let discTypes: [UTType] = [
        UTType(filenameExtension: "iso") ?? .data,
        UTType(filenameExtension: "rvz") ?? .data,
        UTType(filenameExtension: "gcm") ?? .data
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("Your Copy of Twilight Princess") {
                    if let disc = model.discInfo {
                        LabeledContent("File", value: disc.fileName)
                        LabeledContent("Format", value: disc.format)
                        LabeledContent("Region", value: disc.region)
                    } else {
                        Text("No disc image imported yet.")
                            .foregroundStyle(.secondary)
                    }

                    Button("Import .iso or .rvz Disc Image…") {
                        showingImporter = true
                    }
                    .accessibilityIdentifier("disc.import")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Text("Dusklight contains no copyrighted Nintendo assets. Dump your own GameCube or Wii disc (for example with Dolphin or nodtool) and import the .iso or .rvz file here.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Game Disc")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        model.closeSheet()
                    }
                    .accessibilityIdentifier("disc.done")
                }
            }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: Self.discTypes) { result in
                switch result {
                case .success(let url):
                    do {
                        _ = try model.importDisc(from: url)
                        errorMessage = nil
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
        }
        .frame(minWidth: 500, minHeight: 420)
    }
}

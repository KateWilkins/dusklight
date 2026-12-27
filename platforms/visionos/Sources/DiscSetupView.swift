import SwiftUI

/// Prompts the user to import their own dumped Twilight Princess .iso or .rvz image.
/// No Nintendo assets or ROMs are bundled with Dusklight.
struct DiscSetupView: View {
    @Bindable var model: PlayerModel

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

                    if model.isImportingDisc {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Copying disc…")
                        }
                        .accessibilityIdentifier("disc.copying")
                    } else {
                        Button("Import .iso or .rvz Disc Image…") {
                            // The Play window closes this sheet, presents the importer, then reopens this sheet.
                            model.requestDiscImport()
                        }
                        .accessibilityIdentifier("disc.import")
                    }
                }

                if let errorMessage = model.discImportError {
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
        }
        .frame(minWidth: 500, minHeight: 420)
    }
}

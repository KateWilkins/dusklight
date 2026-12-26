import SwiftUI

/// Installed mods & texture packs sheet showing the real contents of Documents/mods/.
struct ModsView: View {
    @Bindable var model: PlayerModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if model.mods.isEmpty {
                        ContentUnavailableView(
                            "No Mods Installed",
                            systemImage: "puzzlepiece.extension",
                            description: Text("Import a .dusk archive or mod folder to copy it into Documents/mods/.")
                        )
                    } else {
                        ForEach(model.mods) { mod in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: iconName(for: mod.kind))
                                    .font(.title3)
                                    .foregroundStyle(.tint)
                                    .frame(width: 28, height: 28)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(mod.name)
                                        .font(.headline)
                                    Text("\(mod.author) · \(mod.kind.rawValue)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(mod.description)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(2)
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    model.removeMod(id: mod.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("mod.remove.\(mod.id)")
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } header: {
                    Text("Installed Mods (Documents/mods)")
                } footer: {
                    Text("Dusklight automatically loads .dusk archives and mod folders placed in Documents/mods/ on launch. Imported or removed mods take effect the next time you launch.")
                }

                if let errorMessage = model.modImportError {
                    Section {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Mods & Textures")
            .onAppear {
                model.refreshInstalledMods()
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        // The Play window closes this sheet, presents the importer, then reopens this sheet.
                        model.requestModImport()
                    } label: {
                        Label("Import Mod", systemImage: "plus")
                    }
                    .accessibilityIdentifier("mods.import")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        model.closeSheet()
                    }
                    .accessibilityIdentifier("mods.done")
                }
            }
        }
        .frame(minWidth: 560, minHeight: 520)
    }

    private func iconName(for kind: ModKind) -> String {
        switch kind {
        case .texturePack: return "photo.stack"
        case .assetOverlay: return "shippingbox"
        case .luauScript: return "scroll"
        case .bundledCodeMod: return "cpu"
        }
    }
}

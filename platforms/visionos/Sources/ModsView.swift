import SwiftUI

/// Manages Dusklight mods and HD texture packs (.dusk archives or folders with mod.json).
struct ModsView: View {
    @Bindable var model: PlayerModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.mods) { mod in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(mod.name)
                                        .font(.headline)
                                    Text(mod.kind.rawValue)
                                        .font(.caption)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(.thinMaterial, in: Capsule())
                                }
                                Text(mod.description)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                Text("v\(mod.version) · \(mod.author)")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { mod.enabled },
                                set: { model.setModEnabled(id: mod.id, enabled: $0) }
                            ))
                            .labelsHidden()
                            .accessibilityIdentifier("mod.toggle.\(mod.id)")
                        }
                        .padding(.vertical, 2)
                    }
                    .onMove { offsets, destination in
                        model.moveMods(from: offsets, to: destination)
                    }
                } header: {
                    Text("Load Order (Top = Highest Priority)")
                } footer: {
                    Text("HD texture packs (.dusk or folders), asset/audio overlays, and Luau script mods can be imported at runtime. Native C++ code mods are bundled and signed with the app.")
                }

                if let errorMessage = model.modImportError {
                    Section {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Mods & Textures")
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
}

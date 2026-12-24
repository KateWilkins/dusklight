import SwiftUI
import UniformTypeIdentifiers

/// Manages Dusklight mods and HD texture packs (.dusk archives or folders with mod.json).
struct ModsView: View {
    @Bindable var model: PlayerModel
    @State private var showingImporter = false
    @State private var errorMessage: String?

    private static let modTypes: [UTType] = [
        UTType(filenameExtension: "dusk") ?? .zip,
        .folder
    ]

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

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Mods & Textures")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showingImporter = true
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
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: Self.modTypes) { result in
                switch result {
                case .success(let url):
                    do {
                        _ = try model.importMod(from: url)
                        errorMessage = nil
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
        }
        .frame(minWidth: 560, minHeight: 520)
    }
}

import SwiftUI

/// Mods & Textures panel. Shows the real contents of Documents/texture_replacements/,
/// Documents/texture_replacements_disabled/ and Documents/mods/, with per-item enable/disable
/// and delete, live import progress, and the engine's reported texture registration count.
struct ModsView: View {
    @Bindable var model: PlayerModel

    var body: some View {
        NavigationStack {
            List {
                if model.isImportingMod, let progress = model.modImportProgress {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Importing \(progress.itemName)")
                                .font(.headline)
                                .accessibilityIdentifier("mods.import.item")
                            ProgressView(value: progress.fraction)
                                .accessibilityIdentifier("mods.import.progress")
                            Text("\(progress.phase): \(progress.filesCopied) / \(progress.totalFiles) files · \(PlayerModel.formatBytes(progress.bytesCopied)) / \(PlayerModel.formatBytes(progress.totalBytes))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("mods.import.counts")
                            Button("Cancel Import", role: .cancel) {
                                model.cancelModImport()
                            }
                            .accessibilityIdentifier("mods.import.cancel")
                        }
                    } header: {
                        Text("Import")
                    }
                }

                if let errorMessage = model.modImportError {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("mods.import.error")
                    }
                }
                if let actionError = model.modActionError {
                    Section {
                        Text(actionError)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("mods.action.error")
                    }
                }
                if let summary = model.modImportSummary {
                    Section {
                        Text(summary)
                            .font(.callout)
                            .accessibilityIdentifier("mods.import.summary")
                    }
                }

                Section {
                    if model.texturePacks.isEmpty {
                        Text("No texture packs installed.")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("mods.textures.empty")
                    } else {
                        ForEach(model.texturePacks) { pack in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: "photo.stack")
                                    .font(.title3)
                                    .foregroundStyle(.tint)
                                    .frame(width: 28, height: 28)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(pack.id).font(.headline)
                                    Text("\(pack.replacementTextureCount) replacement texture(s) · \(pack.fileCount) file(s) · \(PlayerModel.formatBytes(pack.sizeBytes))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if !pack.enabled {
                                        Text("Disabled (Documents/texture_replacements_disabled)")
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                Spacer()
                                Toggle("Enabled", isOn: Binding(
                                    get: { pack.enabled },
                                    set: { model.setTexturePack(id: pack.id, enabled: $0) }
                                ))
                                .labelsHidden()
                                .disabled(model.isModOperationInProgress)
                                .accessibilityIdentifier("texturePack.toggle.\(pack.id)")
                                Button(role: .destructive) {
                                    model.deleteTexturePack(id: pack.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .disabled(model.isModOperationInProgress)
                                .accessibilityIdentifier("texturePack.remove.\(pack.id)")
                            }
                            .padding(.vertical, 2)
                            .accessibilityIdentifier("texturePack.row.\(pack.id)")
                        }
                    }
                    engineTextureStatus
                } header: {
                    Text("Texture Packs (Documents/texture_replacements)")
                } footer: {
                    Text("Disabling a pack moves it to Documents/texture_replacements_disabled. Changes reload immediately while the game is running; otherwise they apply when the game starts.")
                }

                Section {
                    if model.packagedMods.isEmpty {
                        Text("No mods installed.")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("mods.empty")
                    } else {
                        ForEach(model.packagedMods) { mod in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: mod.source == .duskArchive ? "shippingbox" : "folder")
                                    .font(.title3)
                                    .foregroundStyle(.tint)
                                    .frame(width: 28, height: 28)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(mod.manifest?.name ?? mod.id).font(.headline)
                                    if let m = mod.manifest {
                                        Text("\(m.author) · v\(m.version) · \(mod.source == .duskArchive ? ".dusk archive" : "mod folder")")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        if !m.description.isEmpty {
                                            Text(m.description)
                                                .font(.caption2)
                                                .foregroundStyle(.tertiary)
                                                .lineLimit(2)
                                        }
                                        Text(engineStateText(mod))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text("Invalid mod: \(mod.manifestError ?? "mod.json could not be read"). Dusklight will not load it.")
                                            .font(.caption)
                                            .foregroundStyle(.red)
                                    }
                                }
                                Spacer()
                                if mod.manifest != nil {
                                    Toggle("Enabled", isOn: Binding(
                                        get: { mod.enabled },
                                        set: { model.setPackagedMod(id: mod.id, enabled: $0) }
                                    ))
                                    .labelsHidden()
                                    .disabled(model.isModOperationInProgress)
                                    .accessibilityIdentifier("mod.toggle.\(mod.id)")
                                }
                                Button(role: .destructive) {
                                    model.removeMod(id: mod.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .disabled(model.isModOperationInProgress)
                                .accessibilityIdentifier("mod.remove.\(mod.id)")
                            }
                            .padding(.vertical, 2)
                            .accessibilityIdentifier("mod.row.\(mod.id)")
                        }
                    }
                } header: {
                    Text("Mods (Documents/mods)")
                } footer: {
                    Text("Newly imported mods are scanned when the app starts, so they load on the next launch.")
                }

                if !model.unrecognizedModItems.isEmpty {
                    Section {
                        ForEach(model.unrecognizedModItems) { item in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: "questionmark.folder")
                                    .font(.title3)
                                    .foregroundStyle(.orange)
                                    .frame(width: 28, height: 28)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.id).font(.headline)
                                    Text(item.reason)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    model.deleteUnrecognizedModItem(id: item.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .disabled(model.isModOperationInProgress)
                                .accessibilityIdentifier("mods.unrecognized.remove.\(item.id)")
                            }
                            .accessibilityIdentifier("mods.unrecognized.row.\(item.id)")
                        }
                    } header: {
                        Text("Unrecognized items in Documents/mods")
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
                        Label("Import", systemImage: "plus")
                    }
                    .disabled(model.isModOperationInProgress)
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

    @ViewBuilder private var engineTextureStatus: some View {
        if let count = model.engineTextureRegistrationCount {
            if model.engineTextureReplacementsEnabled == false {
                Text("Engine: texture replacements are turned off in the game's graphics settings (0 registered).")
                    .font(.caption)
                    .accessibilityIdentifier("mods.textures.engineCount")
            } else {
                Text("Engine: \(count) replacement texture(s) registered.")
                    .font(.caption)
                    .accessibilityIdentifier("mods.textures.engineCount")
            }
        } else {
            Text("Engine not running: the registered texture count is shown once the game is running.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("mods.textures.engineCount")
        }
    }

    private func engineStateText(_ mod: PackagedModInfo) -> String {
        guard let loaded = mod.loadedInEngine else {
            return mod.enabled ? "Enabled" : "Disabled"
        }
        if !loaded {
            return "Not loaded in this session (loads on next launch)"
        }
        if mod.activeInEngine == true {
            return "Loaded and active"
        }
        return mod.enabled ? "Loaded but not active" : "Loaded, disabled"
    }
}

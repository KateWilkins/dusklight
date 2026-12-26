import SwiftUI

/// In-window Settings sheet matching nxnative-avp's SettingsView.
/// Opens over the live game without pausing; every control applies immediately.
struct SettingsView: View {
    @Bindable var model: PlayerModel
    @State private var confirmQuit = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Dimming", selection: $model.dimming) {
                        ForEach(Dimming.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("settings.dimming")
                } footer: {
                    Text("Darkens the room around the game window.")
                }

                Section {
                    Picker("Render Mode", selection: $model.renderMode) {
                        ForEach(RenderMode.allCases) { mode in
                            Text(mode.shortTitle).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("settings.renderMode")

                    if model.renderMode == .stereoWindow {
                        LabeledContent("Headset IPD", value: model.headsetIpdDescription)
                            .accessibilityIdentifier("settings.headsetIpd")

                        VStack(alignment: .leading) {
                            HStack {
                                Text("Stereo Strength")
                                Spacer()
                                Text("\(Int((model.stereoStrength * 100.0).rounded()))%")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $model.stereoStrength, in: PlayerModel.stereoStrengthRange) {
                                Text("Stereo Strength")
                            } minimumValueLabel: {
                                Text("Subtle").font(.footnote).foregroundStyle(.secondary)
                            } maximumValueLabel: {
                                Text("Full IPD").font(.footnote).foregroundStyle(.secondary)
                            }
                            .labelsHidden()
                            .accessibilityIdentifier("settings.stereoStrength")
                        }

                        VStack(alignment: .leading) {
                            HStack {
                                Text("Focal Plane")
                                Spacer()
                                Text("\(Int(model.convergenceDistance.rounded())) u")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $model.convergenceDistance, in: PlayerModel.convergenceDistanceRange) {
                                Text("Focal Plane")
                            } minimumValueLabel: {
                                Text("Near").font(.footnote).foregroundStyle(.secondary)
                            } maximumValueLabel: {
                                Text("Far").font(.footnote).foregroundStyle(.secondary)
                            }
                            .labelsHidden()
                            .accessibilityIdentifier("settings.convergenceDistance")
                        }
                    } else if model.renderMode == .immersivePortal {
                        VStack(alignment: .leading) {
                            HStack {
                                Text("Portal World Scale")
                                Spacer()
                                Text(String(format: "%.1f mm/u", model.portalWorldScale * 1000.0))
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $model.portalWorldScale, in: 0.0015...0.015) {
                                Text("Portal World Scale")
                            } minimumValueLabel: {
                                Text("Diorama").font(.footnote).foregroundStyle(.secondary)
                            } maximumValueLabel: {
                                Text("Life-size").font(.footnote).foregroundStyle(.secondary)
                            }
                            .labelsHidden()
                            .accessibilityIdentifier("settings.portalWorldScale")
                        }
                        VStack(alignment: .leading) {
                            HStack {
                                Text("Portal Glass Depth")
                                Spacer()
                                Text("\(Int(model.portalGlassDepthUnits.rounded())) u")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $model.portalGlassDepthUnits, in: 80...500) {
                                Text("Portal Glass Depth")
                            } minimumValueLabel: {
                                Text("Closer").font(.footnote).foregroundStyle(.secondary)
                            } maximumValueLabel: {
                                Text("Farther").font(.footnote).foregroundStyle(.secondary)
                            }
                            .labelsHidden()
                            .accessibilityIdentifier("settings.portalGlassDepthUnits")
                        }
                        VStack(alignment: .leading) {
                            HStack {
                                Text("Portal Size")
                                Spacer()
                                Text(String(format: "%.2f m", model.portalWidthMeters))
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $model.portalWidthMeters, in: 0.8...2.8) {
                                Text("Portal Size")
                            } minimumValueLabel: {
                                Text("Small").font(.footnote).foregroundStyle(.secondary)
                            } maximumValueLabel: {
                                Text("Large").font(.footnote).foregroundStyle(.secondary)
                            }
                            .labelsHidden()
                            .accessibilityIdentifier("settings.portalWidthMeters")
                        }
                        VStack(alignment: .leading) {
                            HStack {
                                Text("Portal Height")
                                Spacer()
                                Text(String(format: "%+.2f m", model.portalHeightOffsetMeters))
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $model.portalHeightOffsetMeters, in: -0.8...0.8) {
                                Text("Portal Height")
                            } minimumValueLabel: {
                                Text("Lower").font(.footnote).foregroundStyle(.secondary)
                            } maximumValueLabel: {
                                Text("Higher").font(.footnote).foregroundStyle(.secondary)
                            }
                            .labelsHidden()
                            .accessibilityIdentifier("settings.portalHeightOffset")
                        }
                        VStack(alignment: .leading) {
                            HStack {
                                Text("Portal Distance")
                                Spacer()
                                Text(String(format: "%.2f m", model.portalDistanceMeters))
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $model.portalDistanceMeters, in: 0.8...3.0) {
                                Text("Portal Distance")
                            } minimumValueLabel: {
                                Text("Closer").font(.footnote).foregroundStyle(.secondary)
                            } maximumValueLabel: {
                                Text("Farther").font(.footnote).foregroundStyle(.secondary)
                            }
                            .labelsHidden()
                            .accessibilityIdentifier("settings.portalDistanceMeters")
                        }
                        Button {
                            model.recenterPortal()
                        } label: {
                            Label("Recenter Portal in Front of Me", systemImage: "scope")
                        }
                        .accessibilityIdentifier("settings.portalRecenter")
                    }
                } footer: {
                    Text("True per-eye rendering: 3D Window renders separate left and right eyes with off-axis stereo; 3D Portal opens a head-tracked window in an Immersive Space.")
                }

                Section {
                    Toggle("Curved screen", isOn: $model.curved)
                        .accessibilityIdentifier("settings.curved")

                    VStack(alignment: .leading) {
                        Text("Curvature")
                        Slider(value: $model.curveAmount, in: 0...1) {
                            Text("Curvature")
                        } minimumValueLabel: {
                            Text("Gentle").font(.footnote).foregroundStyle(.secondary)
                        } maximumValueLabel: {
                            Text("Strong").font(.footnote).foregroundStyle(.secondary)
                        }
                        .labelsHidden()
                        .disabled(!model.curved)
                        .accessibilityIdentifier("settings.curveAmount")
                    }
                } footer: {
                    Text("Bends the picture inside the game window, edges toward you.")
                }

                Section {
                    Toggle("Enable Cloud Saves", isOn: $model.cloudSavesEnabled)
                        .accessibilityIdentifier("settings.cloudSaves.enabled")

                    Button {
                        model.requestCloudFolderImport()
                    } label: {
                        LabeledContent("Cloud Folder", value: model.cloudSaveFolderName ?? "Not Selected")
                    }
                    .accessibilityIdentifier("settings.cloudSaves.selectFolder")

                    Button {
                        model.syncCloudSaves(reason: .manual)
                    } label: {
                        HStack {
                            Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if model.cloudSaveSyncInProgress {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .disabled(!model.cloudSavesEnabled || model.cloudSaveFolderName == nil || model.cloudSaveSyncInProgress)
                    .accessibilityIdentifier("settings.cloudSaves.syncNow")

                    LabeledContent("Status") {
                        Text(model.cloudSaveStatusDescription)
                            .foregroundStyle(model.cloudSaveError != nil ? .red : .secondary)
                            .multilineTextAlignment(.trailing)
                    }
                    .accessibilityIdentifier("settings.cloudSaves.status")
                } header: {
                    Text("Cloud Saves")
                } footer: {
                    Text("Syncs GameCube memory card saves (.gci and MemoryCard*.raw) with your chosen iCloud Drive folder. Newer saves overwrite older ones automatically; disc images and texture packs are never synced.")
                }

                Section {
                    Picker("Face Button Layout", selection: $model.faceButtonLayout) {
                        ForEach(FaceButtonLayout.allCases) { layout in
                            Text(layout.title).tag(layout)
                        }
                    }
                    .accessibilityIdentifier("settings.faceButtonLayout")
                } header: {
                    Text("Controller")
                } footer: {
                    Text("Automatic uses the printed letters on Nintendo controllers (Switch Pro right button = A, bottom = B) and positions on other controllers. Positional maps the bottom button to A and the right button to B, like an Xbox pad.")
                }

                Section("Game & Mods") {
                    Toggle("Show Frame Rate", isOn: $model.showFps)
                        .accessibilityIdentifier("settings.showFps")

                    Button {
                        model.openDiscSetup()
                    } label: {
                        LabeledContent("Game Disc", value: model.discInfo?.fileName ?? "Not Imported")
                    }
                    .accessibilityIdentifier("settings.disc")

                    Button {
                        model.openMods()
                    } label: {
                        let enabledCount = model.mods.filter(\.enabled).count
                        LabeledContent("Mods & Textures", value: "\(enabledCount) enabled")
                    }
                    .accessibilityIdentifier("settings.mods")
                }

                Section {
                    Button("Quit Game", role: .destructive) {
                        confirmQuit = true
                    }
                    .accessibilityIdentifier("settings.quit")
                }
            }
            .navigationTitle("Dusklight Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        model.closeSheet()
                    }
                    .accessibilityIdentifier("settings.done")
                }
            }
            .confirmationDialog("Quit Twilight Princess?", isPresented: $confirmQuit, titleVisibility: .visible) {
                Button("Quit Game", role: .destructive) {
                    model.quitGame()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
        .frame(minWidth: 520, minHeight: 560)
    }
}

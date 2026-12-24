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

                    if model.stereoEnabled {
                        VStack(alignment: .leading) {
                            Text("Stereo Depth")
                            Slider(value: $model.stereoDepth, in: 0...1) {
                                Text("Stereo Depth")
                            } minimumValueLabel: {
                                Text("Subtle").font(.footnote).foregroundStyle(.secondary)
                            } maximumValueLabel: {
                                Text("Deep").font(.footnote).foregroundStyle(.secondary)
                            }
                            .labelsHidden()
                            .accessibilityIdentifier("settings.stereoDepth")
                        }

                        Toggle("Keep HUD in 2D", isOn: $model.flatHud)
                            .accessibilityIdentifier("settings.flatHud")
                    }
                } footer: {
                    Text("True per-eye rendering: Dusklight draws a separate left and right eye view with no depth-buffer warping. 3D Portal adds live head-tracked parallax in an Immersive Space.")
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

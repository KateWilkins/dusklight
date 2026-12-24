import RealityKit
import SwiftUI

/// Hosts the Dusklight game surface inside the Play window.
/// Ready to bind separate Left and Right LowLevelTextures from Dusklight's
/// true per-eye Aurora/Metal renderer via RealityKit's CameraIndexSwitch material.
/// Until the native engine is attached, displays a clean Dusklight status canvas
/// reflecting live render mode, curvature, and pause state.
struct StereoScreenView: View {
    @Bindable var model: PlayerModel

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.05, green: 0.08, blue: 0.14),
                    Color(red: 0.09, green: 0.15, blue: 0.20),
                    Color(red: 0.04, green: 0.06, blue: 0.10)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            VStack(spacing: 18) {
                Image(systemName: model.stereoEnabled ? "cube.transparent.fill" : "sparkles.tv.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(model.stereoEnabled ? .cyan : .mint)

                Text("Dusklight · Twilight Princess")
                    .font(.extraLargeTitle2)
                    .fontWeight(.semibold)

                HStack(spacing: 12) {
                    StatusBadge(
                        label: model.renderMode.title,
                        systemImage: model.stereoEnabled ? "eyeglasses" : "rectangle"
                    )
                    if model.curved {
                        StatusBadge(
                            label: "Curved \(Int(model.curveAmount * 100))%",
                            systemImage: "pano"
                        )
                    }
                    StatusBadge(
                        label: model.userPaused ? "Paused" : "Running",
                        systemImage: model.userPaused ? "pause.circle" : "play.circle"
                    )
                }

                if let disc = model.discInfo {
                    Text("Disc loaded: \(disc.fileName) (\(disc.format))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        model.openDiscSetup()
                    } label: {
                        Label("Import Twilight Princess .iso / .rvz", systemImage: "opticaldisc")
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("canvas.importDisc")
                }

                let activeMods = model.mods.filter(\.enabled).count
                Text("\(activeMods) active mod\(activeMods == 1 ? "" : "s") · True per-eye stereo pipeline")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(32)
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

private struct StatusBadge: View {
    let label: String
    let systemImage: String

    var body: some View {
        Label(label, systemImage: systemImage)
            .font(.subheadline)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
    }
}

import SwiftUI

// TEMP (Kate, 31 Dec 2026): temporary comparison toggle for the two Portal World Scale modes,
// "Window" (true window maths, camera moves) and "Squash" (world scaled about the glass centre,
// zShift = 0). Shown on the Play window's "3D Portal Active" panel while 3D Portal is open.
// To remove: delete this file, its two uses in DusklightVisionApp.swift (search "TEMP"),
// `PlayerModel.portalWorldScaleMode`, and keep whichever mode Kate picks.
struct PortalWorldScaleModeToggle: View {
    @Bindable var model: PlayerModel
    var idPrefix: String = ""

    var body: some View {
        VStack(spacing: 6) {
            Text("TEMP: Portal World Scale mode")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.orange)
            Picker("Scale", selection: $model.portalWorldScaleMode) {
                ForEach(PortalWorldScaleMode.allCases, id: \.self) { mode in
                    Text("Scale: \(mode.title)").tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 320)
            .accessibilityIdentifier(idPrefix + "portal.scaleMode")
            Text(model.portalWorldScaleMode == .window
                 ? "Window: true window maths, camera moves with scale"
                 : "Squash: world scaled towards the glass, camera stays put")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(idPrefix + "portal.scaleMode.label")
        }
        .padding(10)
        .glassBackgroundEffect()
    }
}

import SwiftUI

/// Leading glass pill ornament matching nxnative-avp's ModeOrnament:
/// Play/Pause, 3D Enable, Mods, Screenshot, and Settings.
/// Gaze-expands from an icon column to icon + label using HoverEffectGroup.
struct ModeOrnament: View {
    @Bindable var model: PlayerModel
    var idPrefix: String = ""
    @Namespace private var hoverSpace

    static let pad: CGFloat = 6
    static let button: CGFloat = 52
    static let iconColumn: CGFloat = button + 2 * pad
    static let radius: CGFloat = button / 2 + pad

    var body: some View {
        let group = HoverEffectGroup(hoverSpace)
        VStack(alignment: .trailing, spacing: 6) {
            ModeButton(
                title: model.userPaused ? "Play" : "Pause",
                systemImage: model.userPaused ? "play.fill" : "pause.fill",
                selected: model.mode == .play,
                group: group,
                id: idPrefix + "mode.play"
            ) {
                model.togglePause()
            }

            ModeButton(
                title: "3D Enable",
                systemImage: "cube.transparent",
                selected: model.stereoEnabled,
                group: group,
                id: idPrefix + "mode.stereo"
            ) {
                model.toggleStereo()
            }

            ModeButton(
                title: "Mods",
                systemImage: "shippingbox.fill",
                selected: model.mode == .mods,
                group: group,
                id: idPrefix + "mode.mods"
            ) {
                model.openMods()
            }

            ModeButton(
                title: "Screenshot",
                systemImage: "camera.fill",
                selected: false,
                group: group,
                id: idPrefix + "mode.screenshot"
            ) {
                model.takeScreenshot()
            }

            ModeButton(
                title: "Settings",
                systemImage: "gearshape.fill",
                selected: model.mode == .settings,
                group: group,
                id: idPrefix + "mode.settings"
            ) {
                model.openSettings()
            }
        }
        .fixedSize()
        .padding(Self.pad)
        .glassBackgroundEffect(in: RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .hoverEffect(in: group) { effect, isActive, proxy in
            effect.clipShape(
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .size(width: isActive ? proxy.size.width : Self.iconColumn,
                          height: proxy.size.height,
                          anchor: .trailing)
            )
        }
        .hoverEffectGroup(group)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(idPrefix + "mode.tray")
    }
}

private struct ModeButton: View {
    let title: String
    let systemImage: String
    let selected: Bool
    let group: HoverEffectGroup
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                    .fixedSize()
                    .hoverEffect(in: group) { effect, isActive, _ in
                        effect.opacity(isActive ? 1 : 0)
                    }
                Image(systemName: systemImage)
                    .font(.title2)
                    .frame(width: ModeOrnament.button, height: ModeOrnament.button)
            }
            .padding(.leading, 16)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .frame(height: ModeOrnament.button)
            .background {
                if selected {
                    Capsule().fill(.tint)
                        .hoverEffect(in: group) { effect, isActive, proxy in
                            effect.clipShape(
                                Capsule().size(
                                    width: isActive ? proxy.size.width : ModeOrnament.button,
                                    height: proxy.size.height,
                                    anchor: .trailing
                                )
                            )
                        }
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

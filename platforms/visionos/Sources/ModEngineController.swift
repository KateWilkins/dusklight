import Foundation

/// Engine-side mod / texture operations. Implementations that talk to the running engine
/// block the calling thread until the engine thread has run the command, so call them off main.
protocol ModEngineControlling: AnyObject, Sendable {
    /// True while the native engine thread is running and processing commands.
    var engineCommandsAvailable: Bool { get }
    /// True if the engine was started in this process and has since exited.
    var engineExited: Bool { get }
    /// True if the engine was started in this process (running or exited).
    var engineWasStarted: Bool { get }
    func reloadTextureReplacements(timeout: TimeInterval) -> TextureReloadOutcome
    func textureReplacementCount(timeout: TimeInterval) -> TextureReloadOutcome
    func setModEnabled(id: String, enabled: Bool, timeout: TimeInterval) -> ModEngineStateOutcome
    func modState(id: String, timeout: TimeInterval) -> ModEngineStateOutcome
}

enum EngineCommandStatus: Equatable, Sendable {
    case ok
    case engineNotRunning
    case timedOut
    case failed
}

struct TextureReloadOutcome: Equatable, Sendable {
    var status: EngineCommandStatus
    var registrationCount: Int
    var enabledInSettings: Bool
}

struct ModEngineStateOutcome: Equatable, Sendable {
    var status: EngineCommandStatus
    var loaded: Bool
    var enabled: Bool
    var active: Bool
}

/// Used by unit tests and UI tests (MockDusklightGuest): no engine, so nothing is ever running.
final class NoEngineModController: ModEngineControlling, @unchecked Sendable {
    var engineCommandsAvailable: Bool { false }
    var engineExited: Bool { false }
    var engineWasStarted: Bool { false }
    private(set) var reloadCalls = 0
    func reloadTextureReplacements(timeout: TimeInterval) -> TextureReloadOutcome {
        reloadCalls += 1
        return TextureReloadOutcome(status: .engineNotRunning, registrationCount: 0, enabledInSettings: true)
    }
    func textureReplacementCount(timeout: TimeInterval) -> TextureReloadOutcome {
        TextureReloadOutcome(status: .engineNotRunning, registrationCount: 0, enabledInSettings: true)
    }
    func setModEnabled(id: String, enabled: Bool, timeout: TimeInterval) -> ModEngineStateOutcome {
        ModEngineStateOutcome(status: .engineNotRunning, loaded: false, enabled: enabled, active: false)
    }
    func modState(id: String, timeout: TimeInterval) -> ModEngineStateOutcome {
        ModEngineStateOutcome(status: .engineNotRunning, loaded: false, enabled: true, active: false)
    }
}

/// Talks to the native engine through DusklightVisionBridge.
final class NativeModEngineController: ModEngineControlling, @unchecked Sendable {
    private let bridge: () -> DuskVisionBridgeRef?

    init(bridge: @escaping () -> DuskVisionBridgeRef?) {
        self.bridge = bridge
    }

    var engineCommandsAvailable: Bool { dusk_vision_bridge_engine_commands_available() }

    var engineWasStarted: Bool {
        guard let b = bridge() else { return false }
        return dusk_vision_bridge_is_engine_started(b)
    }

    var engineExited: Bool {
        guard let b = bridge() else { return false }
        return dusk_vision_bridge_is_engine_started(b) && dusk_vision_bridge_is_engine_stopped(b)
    }

    private func status(_ r: DuskVisionEngineCommandResult) -> EngineCommandStatus {
        switch r {
        case DUSK_VISION_CMD_OK: return .ok
        case DUSK_VISION_CMD_ENGINE_NOT_RUNNING: return .engineNotRunning
        case DUSK_VISION_CMD_TIMEOUT: return .timedOut
        default: return .failed
        }
    }

    func reloadTextureReplacements(timeout: TimeInterval) -> TextureReloadOutcome {
        var count: UInt64 = 0
        var enabled = false
        let r = dusk_vision_bridge_reload_texture_replacements(&count, &enabled, timeout)
        return TextureReloadOutcome(status: status(r), registrationCount: Int(count), enabledInSettings: enabled)
    }

    func textureReplacementCount(timeout: TimeInterval) -> TextureReloadOutcome {
        var count: UInt64 = 0
        var enabled = false
        let r = dusk_vision_bridge_texture_replacement_count(&count, &enabled, timeout)
        return TextureReloadOutcome(status: status(r), registrationCount: Int(count), enabledInSettings: enabled)
    }

    func setModEnabled(id: String, enabled: Bool, timeout: TimeInterval) -> ModEngineStateOutcome {
        var state = DuskVisionModState(loaded: false, enabled: true, active: false)
        let r = id.withCString { dusk_vision_bridge_set_mod_enabled($0, enabled, &state, timeout) }
        return ModEngineStateOutcome(status: status(r), loaded: state.loaded, enabled: state.enabled, active: state.active)
    }

    func modState(id: String, timeout: TimeInterval) -> ModEngineStateOutcome {
        var state = DuskVisionModState(loaded: false, enabled: true, active: false)
        let r = id.withCString { dusk_vision_bridge_get_mod_state($0, &state, timeout) }
        return ModEngineStateOutcome(status: status(r), loaded: state.loaded, enabled: state.enabled, active: state.active)
    }
}

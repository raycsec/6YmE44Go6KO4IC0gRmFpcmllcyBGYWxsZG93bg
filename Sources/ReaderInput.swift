import Foundation

/// Snapshot on launch or when a scene becomes active. Never read defaults on
/// pointer movement. System click, selection, text entry and IME stay native.
struct ReaderInput: Equatable, Sendable {
    enum Device: CaseIterable { case keyboard, mouse, gamepad }
    enum Route: Equatable { case system, resignField, game }

    let keyboard: Bool
    let mouse: Bool
    let gamepad: Bool
    let swapPaceKeys: Bool
    let reverseWheel: Bool
    let swapGamepadButtons: Bool

    static let keyboardSetting = "ReaderKeyboardEnabled"
    static let mouseSetting = "ReaderMouseEnabled"
    static let gamepadSetting = "ReaderGamepadEnabled"
    static let swapPaceKeysSetting = "ReaderSwapPaceKeys"
    static let reverseWheelSetting = "ReaderReverseWheel"
    static let swapGamepadButtonsSetting = "ReaderSwapGamepadButtons"

    init(settings: UserDefaults = .standard) {
        func enabled(_ key: String) -> Bool {
            settings.object(forKey:key) == nil || settings.bool(forKey:key)
        }
        keyboard = enabled(Self.keyboardSetting)
        mouse = enabled(Self.mouseSetting)
        gamepad = enabled(Self.gamepadSetting)
        // Unset mappings preserve the controls used by existing installations.
        swapPaceKeys = settings.bool(forKey: Self.swapPaceKeysSetting)
        reverseWheel = settings.bool(forKey: Self.reverseWheelSetting)
        swapGamepadButtons = settings.bool(forKey: Self.swapGamepadButtonsSetting)
    }

    /// A focused search owns arrows, Return, shortcuts and text. Back first
    /// removes focus. A modal editor has a separate cancellation ticket.
    func route(_ device: Device, available: Bool, editing: Bool,
               prompt: Bool, back: Bool) -> Route {
        guard available else { return .system }
        switch device {
        case .keyboard: guard keyboard else { return .system }
        case .mouse: guard mouse else { return .system }
        case .gamepad: guard gamepad else { return .system }
        }
        if editing {
            guard back else { return .system }
            if !prompt { return .resignField }
        }
        return .game
    }
}

/// The two Control keys each own a hold. Releasing one must not stop the
/// other. Repeated key-down events and stale key-ups after suspension are inert.
struct ReaderControlHold {
    enum Side: Hashable { case left, right }
    private struct Claim { let contact: ObjectIdentifier? }
    private var held = [Side:Claim]()

    mutating func begin(_ side: Side, contact: AnyObject? = nil) -> Bool {
        guard held[side] == nil else { return false }
        held[side] = Claim(contact:contact.map(ObjectIdentifier.init))
        return held.count == 1
    }

    mutating func end(_ side: Side, contact: AnyObject? = nil) -> Bool {
        // A cancelled press can finish after a new press on the same side.
        guard let owner=held[side], owner.contact == contact.map(ObjectIdentifier.init) else { return false }
        held[side]=nil
        return held.isEmpty
    }

    mutating func cancel() -> Bool {
        guard !held.isEmpty else { return false }
        held.removeAll(keepingCapacity:true)
        return true
    }
}

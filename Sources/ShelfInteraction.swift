/// Resolves a key against the current reader surface. This value owns no
/// views or playback state, so a change of layout cannot consume a choice.
struct ShelfInteraction {
    enum Command: Equatable {
        case reader(ReaderKey.Action)
        case focus(Int)
        case confirm
    }

    let panel: ReaderPanel?
    let hidden: Bool
    let stopped: Bool
    let skipping: Bool
    let choiceCount: Int

    private var showsChoices: Bool {
        panel == nil && !hidden && stopped && choiceCount > 0
    }

    func acceptsChoice(_ row: Int) -> Bool {
        showsChoices && row >= 0 && row < choiceCount
    }

    func command(for key: ReaderKey, focus: Int?) -> Command? {
        if showsChoices {
            switch key {
            case .enter:
                // An unfocused Enter is consumed without selecting a default.
                return .confirm
            case .up, .down, .left, .right:
                let forward = key == .down || key == .right
                guard let focus, acceptsChoice(focus) else {
                    return .focus(forward ? 0 : choiceCount - 1)
                }
                if forward { return .focus(focus == choiceCount - 1 ? 0 : focus + 1) }
                return .focus(focus == 0 ? choiceCount - 1 : focus - 1)
            default: break
            }
        }
        return key.action(panel: panel, hidden: hidden, stopped: stopped, skipping: skipping)
            .map(Command.reader)
    }
}

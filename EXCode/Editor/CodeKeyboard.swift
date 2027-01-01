import UIKit

/// The keyboard of the half-folded screen: laid out as a laptop's is, with the code keys on top, and exactly as tall as
/// the half that lies flat. The system's is taller than that.
final class CodeKeyboard: UIInputView, UIInputViewAudioFeedback {
    enum Key: Equatable {
        /// A character, and what it is with Shift.
        case character(String, shifted: String)
        case pair(String)
        case tab, delete, newline, shift, space, undo, redo, left, right, up, down
    }

    private enum Shift { case off, once, locked }

    private weak var textView: CodeTextView?
    private var rows: [[(key: Key, weight: CGFloat, button: UIButton)]] = []
    private var shift = Shift.off { didSet { relabel() } }
    private var repeating: Task<Void, Never>?
    private var height: NSLayoutConstraint?

    var enableInputClicksWhenVisible: Bool { true }

    private static func characters(_ plain: String, _ shifted: String) -> [(Key, CGFloat)] {
        zip(plain, shifted).map { (.character(String($0), shifted: String($1)), 1) }
    }

    static let layout: [[(Key, CGFloat)]] = [
        [(.tab, 1.3), (.pair("{}"), 1), (.pair("()"), 1), (.pair("[]"), 1), (.pair("\"\""), 1), (.undo, 1), (.redo, 1),
         (.left, 1), (.up, 1), (.down, 1), (.right, 1)],
        characters("`1234567890-=", "~!@#$%^&*()_+") + [(.delete, 1.6)],
        characters("qwertyuiop[]\\", "QWERTYUIOP{}|"),
        characters("asdfghjkl;'", "ASDFGHJKL:\"") + [(.newline, 1.8)],
        [(.shift, 1.8)] + characters("zxcvbnm,./", "ZXCVBNM<>?"),
        [(.space, 1)],
    ]

    init(textView: CodeTextView) {
        self.textView = textView
        super.init(frame: CGRect(x: 0, y: 0, width: 669, height: 476), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        translatesAutoresizingMaskIntoConstraints = false
        height = heightAnchor.constraint(equalToConstant: 476)
        height?.priority = .defaultHigh
        height?.isActive = true
        for row in Self.layout {
            rows.append(row.map { key, weight in (key, weight, button(for: key)) })
        }
        relabel()
        NotificationCenter.default.addObserver(
            self, selector: #selector(settle), name: UIResponder.keyboardDidShowNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Where the fold is, from the top of the screen.
    private var crease: CGFloat? {
        window?.windowScene.map { ($0.screen.bounds.height / 2).rounded(.down) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let crease, let screen = window?.windowScene?.screen.bounds { height?.constant = screen.height - crease }
    }

    /// Takes up any difference between the height asked for and where the system put the top edge.
    @objc private func settle(_ note: Notification) {
        guard let crease, let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              abs(frame.minY - crease) > 1 else { return }
        height?.constant += frame.minY - crease
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let area = bounds.inset(by: UIEdgeInsets(top: 6, left: 6, bottom: max(safeAreaInsets.bottom, 6), right: 6))
        let gap: CGFloat = 6
        // The code keys and the space bar are shorter rows than those typed on.
        let short: CGFloat = 42
        let tall = (area.height - 2 * short - gap * CGFloat(rows.count - 1)) / CGFloat(rows.count - 2)
        var y = area.minY
        for (number, row) in rows.enumerated() {
            let total = row.reduce(0) { $0 + $1.weight }
            let unit = (area.width - gap * CGFloat(row.count - 1)) / total
            var x = area.minX
            let height = number == 0 || number == rows.count - 1 ? short : tall
            for item in row {
                item.button.frame = CGRect(x: x, y: y, width: unit * item.weight, height: height)
                x += unit * item.weight + gap
            }
            y += height + gap
        }
    }

    private func button(for key: Key) -> UIButton {
        var style = UIButton.Configuration.plain()
        style.baseForegroundColor = .label
        style.contentInsets = .zero
        style.background.cornerRadius = 8
        switch key {
        case .character, .space, .pair: style.background.backgroundColor = .secondarySystemBackground
        default: style.background.backgroundColor = .tertiarySystemFill
        }
        let button = UIButton(configuration: style)
        button.addAction(UIAction { [weak self] _ in self?.down(key) }, for: .touchDown)
        button.addAction(UIAction { [weak self] _ in self?.repeating?.cancel() },
                         for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        button.accessibilityTraits = .keyboardKey
        addSubview(button)
        return button
    }

    private func relabel() {
        for item in rows.joined() {
            var style = item.button.configuration
            var title: String?
            var symbol: String?
            var name: String?
            switch item.key {
            case .character(let plain, let shifted): title = shift == .off ? plain : shifted
            case .pair(let pair): title = pair
            case .tab: (symbol, name) = ("arrow.right.to.line", "Tab")
            case .delete: (symbol, name) = ("delete.left", "Delete")
            case .newline: (symbol, name) = ("return", "Return")
            case .shift: (symbol, name) = (shift == .off ? "shift" : shift == .once ? "shift.fill" : "capslock.fill", "Shift")
            case .space: (title, name) = ("space", "Space")
            case .undo: (symbol, name) = ("arrow.uturn.backward", "Undo")
            case .redo: (symbol, name) = ("arrow.uturn.forward", "Redo")
            case .left: (symbol, name) = ("arrow.left", "Move Left")
            case .right: (symbol, name) = ("arrow.right", "Move Right")
            case .up: (symbol, name) = ("arrow.up", "Move Up")
            case .down: (symbol, name) = ("arrow.down", "Move Down")
            }
            style?.image = symbol.flatMap { UIImage(systemName: $0) }
            style?.attributedTitle = title.map {
                AttributedString($0, attributes: AttributeContainer([
                    .font: UIFont.monospacedSystemFont(ofSize: item.key == .space ? 15 : 21, weight: .regular),
                ]))
            }
            item.button.configuration = style
            item.button.accessibilityLabel = name ?? title
        }
    }

    private func down(_ key: Key) {
        UIDevice.current.playInputClick()
        press(key)
        // Held down, these carry on.
        guard [.delete, .left, .right, .up, .down].contains(key) else { return }
        repeating?.cancel()
        repeating = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            while !Task.isCancelled, let self {
                press(key)
                try? await Task.sleep(for: .milliseconds(70))
            }
        }
    }

    /// Does what the key does, going through the editor's own checks as typing on the system's keyboard would.
    func press(_ key: Key) {
        guard let textView else { return }
        switch key {
        case .character(let plain, let shifted):
            type(shift == .off ? plain : shifted)
            if shift == .once { shift = .off }
        case .pair(let pair): textView.insertPair(pair)
        case .space: type(" ")
        case .newline: type("\n")
        case .tab: textView.insertIndent()
        case .delete: delete()
        // Twice holds it down, a third time lets go.
        case .shift: shift = shift == .off ? .once : shift == .once ? .locked : .off
        case .undo: textView.undoManager?.undo()
        case .redo: textView.undoManager?.redo()
        case .left: textView.moveCursor(by: -1)
        case .right: textView.moveCursor(by: 1)
        case .up: textView.completions.isHidden ? textView.moveLine(.up) : textView.previousSuggestion()
        case .down: textView.completions.isHidden ? textView.moveLine(.down) : textView.nextSuggestion()
        }
    }

    private func type(_ text: String) {
        guard let textView else { return }
        if textView.delegate?.textView?(textView, shouldChangeTextIn: textView.selectedRange, replacementText: text) ?? true {
            textView.insertText(text)
        }
    }

    private func delete() {
        guard let textView else { return }
        var range = textView.selectedRange
        if range.length == 0 {
            guard range.location > 0 else { return }
            range = (textView.text as NSString).rangeOfComposedCharacterSequence(at: range.location - 1)
        }
        if textView.delegate?.textView?(textView, shouldChangeTextIn: range, replacementText: "") ?? true {
            textView.deleteBackward()
        }
    }
}

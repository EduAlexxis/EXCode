import SwiftUI

/// Plain-text code editor with line numbers and indent guides.
final class CodeTextView: UITextView {
    static var codeFont: UIFont {
        let size = CGFloat(Preferences.codeFontSize)
        let chosen: UIFont? = switch EditorPreferences.currentTypeface {
        case .system: nil
        case .menlo: UIFont(name: "Menlo-Regular", size: size)
        case .courier: UIFont(name: "CourierNewPSMT", size: size)
        }
        return UIFontMetrics(forTextStyle: .body)
            .scaledFont(for: chosen ?? .monospacedSystemFont(ofSize: size, weight: .regular))
    }

    /// How code is drawn before it is coloured.
    static var textAttributes: [NSAttributedString.Key: Any] {
        let font = codeFont
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = EditorPreferences.spacing.points
        paragraph.tabStops = []
        paragraph.defaultTabInterval = (String(repeating: " ", count: EditorPreferences.width) as NSString)
            .size(withAttributes: [.font: font]).width
        return [.font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph]
    }
    /// The settings the text on screen was drawn with.
    private var appearance = ""
    private var wraps = true
    var onJump: (() -> Void)?

    let completions = CompletionList()
    private var completionTask: Task<Void, Never>?
    /// Where the name the suggestions are for begins.
    private var completionStart = 0
    /// The file this shows, for asking about it.
    var fileURL: URL?

    /// Errors and warnings in this file, marked on their lines.
    var problems: [Builder.Problem] = [] {
        didSet {
            guard problems != oldValue else { return }
            gutter.setNeedsDisplay()
            makeFixButtons()
        }
    }
    /// Lines to stop on, shown as tags behind their numbers.
    var breakpoints: Set<Int> = [] {
        didSet { if breakpoints != oldValue { gutter.setNeedsDisplay() } }
    }
    /// The line the debugger is stopped on.
    var pausedLine: Int? {
        didSet { if pausedLine != oldValue { gutter.setNeedsDisplay() } }
    }
    /// A tap on a line's number.
    var onToggleBreakpoint: ((Int) -> Void)?
    /// Lines added or taken out above breakpoints carry them along.
    var onBreakpointsMoved: ((Set<Int>) -> Void)?
    private let gutterTaps = GutterTaps()
    private var fixButtons: [(line: Int, button: UIButton)] = []
    /// The choices under a Fix button. A system menu would swallow the button while open.
    private var fixCard: (line: Int, view: UIView)?

    private let gutter = GutterView()
    /// Room for three digits, however large the code is.
    private var gutterWidth: CGFloat {
        // Breakpoints sit on the numbers, so the debugger keeps them.
        showsNumbers ? max(52, Self.codeFont.pointSize * 2.3 + 16) : 18
    }
    private var showsNumbers: Bool {
        Preferences.isOn(EditorPreferences.showsLineNumbers) || Preferences.isOn(Preferences.showsDebugger, otherwise: false)
    }

    init(text: String, highlights: Bool) {
        // TextKit 1: the gutter asks the layout manager where each line is.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: .zero)
        container.widthTracksTextView = true
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)

        self.highlights = highlights
        backgroundColor = .clear
        font = Self.codeFont
        textColor = .label
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        alwaysBounceVertical = true
        keyboardDismissMode = .interactive
        inputAccessoryView = keyBar()
        isFindInteractionEnabled = true
        textContainerInset = UIEdgeInsets(top: 12, left: gutterWidth, bottom: 40, right: 12)
        self.text = text
        typingAttributes = Self.textAttributes

        gutter.textView = self
        addSubview(gutter)
        completions.isHidden = true
        completions.choose = { [weak self] in self?.complete(with: $0) }
        addSubview(completions)
        gutterTaps.textView = self
        let tap = UITapGestureRecognizer(target: gutterTaps, action: #selector(GutterTaps.tapped(_:)))
        tap.delegate = gutterTaps
        addGestureRecognizer(tap)
        applySettings()
    }

    private func line(atY y: CGFloat) -> Int {
        let point = CGPoint(x: 0, y: y - textContainerInset.top)
        guard textStorage.length > 0 else { return 1 }
        if point.y > layoutManager.usedRect(for: textContainer).maxY { return 0 }
        let glyph = layoutManager.glyphIndex(for: point, in: textContainer)
        let location = layoutManager.characterIndexForGlyph(at: glyph)
        return (text as NSString).substring(to: location).components(separatedBy: "\n").count
    }

    /// Scrolls a line into the middle without taking the keyboard.
    func reveal(line: Int) {
        layoutIfNeeded()
        let location = min(start(ofLine: line), max(textStorage.length - 1, 0))
        guard textStorage.length > 0 else { return }
        let glyph = layoutManager.glyphIndexForCharacter(at: location)
        let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let y = fragment.midY + textContainerInset.top - bounds.height / 2
        let most = max(contentSize.height - bounds.height + adjustedContentInset.bottom, 0)
        setContentOffset(CGPoint(x: 0, y: min(max(y, 0), most)), animated: false)
    }

    /// Keeps breakpoints on their lines as the text above them changes. Called before the change.
    func moveBreakpoints(replacing range: NSRange, with replacement: String) {
        guard !breakpoints.isEmpty else { return }
        let source = text as NSString
        let removed = source.substring(with: range).filter(\.isNewline).count
        let added = replacement.filter(\.isNewline).count
        guard removed != added else { return }
        let before = source.substring(to: range.location).components(separatedBy: "\n")
        let first = before.count
        // A new line typed ahead of a line's code pushes that line down, breakpoint and all.
        let ahead = before.last?.allSatisfy(\.isWhitespace) == true && removed == 0
        let moved = Set(breakpoints.compactMap { line -> Int? in
            if line < first || (line == first && !ahead) { return line }
            if line > first, line <= first + removed { return nil }
            return line + added - removed
        })
        guard moved != breakpoints else { return }
        breakpoints = moved
        onBreakpointsMoved?(moved)
    }

    /// Takes the taps on the line numbers, leaving the rest to the text.
    private final class GutterTaps: NSObject, UIGestureRecognizerDelegate {
        weak var textView: CodeTextView?

        private func isInGutter(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let textView else { return false }
            return recognizer.location(in: textView).x - textView.contentOffset.x < textView.gutterWidth - 4
        }

        @objc func tapped(_ recognizer: UITapGestureRecognizer) {
            guard let textView else { return }
            let line = textView.line(atY: recognizer.location(in: textView).y)
            if line > 0 { textView.onToggleBreakpoint?(line) }
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            textView?.onToggleBreakpoint != nil && isInGutter(recognizer)
        }

        // The text's own taps would put the cursor down and bring the keyboard up.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UITapGestureRecognizer && isInGutter(recognizer)
        }
    }

    required init?(coder: NSCoder) { fatalError("Not used from storyboards") }

    private var highlights = false

    // Settings are changed away from the editor, so coming back into view is when to read them.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { applySettings() }
    }

    func applySettings() {
        if appearance != EditorPreferences.appearanceSignature {
            appearance = EditorPreferences.appearanceSignature
            font = Self.codeFont
            typingAttributes = Self.textAttributes
            textContainerInset.left = gutterWidth
            highlight()
            setNeedsLayout()
        }
        let wraps = Preferences.isOn(Preferences.wrapsLines)
        guard wraps != self.wraps else { return }
        self.wraps = wraps
        textContainer.widthTracksTextView = wraps
        textContainer.size = CGSize(
            width: wraps ? max(bounds.width - textContainerInset.left - textContainerInset.right, 0) : 100_000,
            height: .greatestFiniteMagnitude
        )
        if wraps { contentOffset.x = 0 }
        setNeedsLayout()
    }

    // MARK: Editing commands

    /// Takes spaces off the ends of lines, except the one being typed on.
    func trimTrailingSpace() {
        let source = text as NSString
        let cursorLine = source.lineRange(for: NSRange(location: min(selectedRange.location, source.length), length: 0))
        var cursor = selectedRange.location
        var ranges: [NSRange] = []
        var location = 0
        while location < source.length {
            let line = source.lineRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(line)
            if line.location == cursorLine.location, isFirstResponder { continue }
            var end = NSMaxRange(line)
            while end > line.location, [10, 13].contains(source.character(at: end - 1)) { end -= 1 }
            var start = end
            while start > line.location, [9, 32].contains(source.character(at: start - 1)) { start -= 1 }
            if start < end { ranges.append(NSRange(location: start, length: end - start)) }
        }
        guard !ranges.isEmpty else { return }
        let selected = selectedRange.length
        // From the end, so that earlier places stay where they were found.
        for range in ranges.reversed() {
            guard let from = position(from: beginningOfDocument, offset: range.location),
                  let to = position(from: from, offset: range.length), let gone = textRange(from: from, to: to)
            else { continue }
            replace(gone, withText: "")
            if NSMaxRange(range) <= cursor { cursor -= range.length }
        }
        selectedRange = NSRange(location: min(cursor, (text as NSString).length), length: selected)
        highlight()
    }

    /// Types the other half of a bracket or quote, or steps over one already there. True if it did.
    func typePair(_ typed: String, at range: NSRange) -> Bool {
        guard Preferences.isOn(EditorPreferences.closesPairs), typed.count == 1, range.length == 0 else { return false }
        let source = text as NSString
        func character(_ index: Int) -> String {
            index >= 0 && index < source.length ? source.substring(with: NSRange(location: index, length: 1)) : ""
        }
        let next = character(range.location), previous = character(range.location - 1)
        if [")", "]", "}", "\""].contains(typed), next == typed {
            selectedRange = NSRange(location: range.location + 1, length: 0)
            return true
        }
        guard let closer = ["(": ")", "[": "]", "{": "}", "\"": "\""][typed],
              next.isEmpty || next.first?.isWhitespace == true || ")]},.:".contains(next),
              // A quote after a word or a backslash ends something instead.
              typed != "\"" || !(previous.first?.isLetter == true || previous.first?.isNumber == true
                                  || previous == "\\" || previous == "\"")
        else { return false }
        insertPair(typed + closer)
        return true
    }

    /// Where the name at or just before the cursor starts, in UTF-8 bytes.
    var nameOffset: Int? {
        let source = text as NSString
        func isName(_ index: Int) -> Bool {
            guard index >= 0, index < source.length, let scalar = UnicodeScalar(source.character(at: index)) else { return false }
            return CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
        }
        var start = selectedRange.location
        if !isName(start) { start -= 1 }
        guard isName(start) else { return nil }
        while isName(start - 1) { start -= 1 }
        return source.substring(to: start).utf8.count
    }

    @objc func jumpToDefinition() { onJump?() }

    /// Comments out the lines of the selection, or brings them back if all of them already are.
    @objc func toggleComment() {
        let source = text as NSString
        let selection = selectedRange
        var lines = source.lineRange(for: selection)
        // The final newline stays where it is.
        if lines.length > 0, source.character(at: NSMaxRange(lines) - 1) == 10 { lines.length -= 1 }
        let old = source.substring(with: lines).components(separatedBy: "\n")
        let written = old.filter { !$0.allSatisfy(\.isWhitespace) }
        guard !written.isEmpty else { return }
        let removes = written.allSatisfy { $0.drop(while: \.isWhitespace).hasPrefix("//") }
        let indent = written.map { $0.prefix(while: \.isWhitespace).count }.min() ?? 0
        let new = old.map { line -> String in
            if line.allSatisfy(\.isWhitespace) { return line }
            guard removes else { return line.prefix(indent) + "// " + line.dropFirst(indent) }
            let space = line.prefix(while: \.isWhitespace)
            var rest = line.dropFirst(space.count + 2)
            if rest.hasPrefix(" ") { rest = rest.dropFirst() }
            return String(space) + rest
        }.joined(separator: "\n")
        guard let from = position(from: beginningOfDocument, offset: lines.location),
              let to = position(from: from, offset: lines.length), let range = textRange(from: from, to: to)
        else { return }
        replace(range, withText: new)
        // Several lines stay selected; a lone cursor keeps its place in the line.
        let change = (new as NSString).length - lines.length
        selectedRange = selection.length > 0
            ? NSRange(location: lines.location, length: (new as NSString).length)
            : NSRange(location: max(lines.location, selection.location + change), length: 0)
        delegate?.textViewDidChange?(self)
        hideCompletions()
    }

    /// The narrow layout adds a symbol bar above the keyboard and marks the cursor's line.
    var isCompact = false {
        didSet {
            guard isCompact != oldValue else { return }
            inputAccessoryView = keepsKeyboard ? nil : keyBar()
            reloadInputViews()
            gutter.setNeedsDisplay()
        }
    }

    /// Half folded there is no putting the keyboard away, by key or by swiping it down.
    var keepsKeyboard = false {
        didSet {
            guard keepsKeyboard != oldValue else { return }
            keyboardDismissMode = keepsKeyboard ? .none : .interactive
            // Half folded, a keyboard of our own that fits the lower half, its code keys included.
            inputView = keepsKeyboard ? CodeKeyboard(textView: self) : nil
            inputAccessoryView = keepsKeyboard ? nil : keyBar()
            reloadInputViews()
        }
    }

    override var selectedTextRange: UITextRange? {
        didSet { gutter.setNeedsDisplay() }
    }

    @discardableResult
    override func becomeFirstResponder() -> Bool {
        defer { gutter.setNeedsDisplay() }
        return super.becomeFirstResponder()
    }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        defer { gutter.setNeedsDisplay() }
        hideCompletions()
        hideFixes()
        return super.resignFirstResponder()
    }

    // MARK: Fix-its

    private func toggleFixes(line: Int) {
        let wasOpen = fixCard?.line == line
        hideFixes()
        guard !wasOpen, let button = fixButtons.first(where: { $0.line == line })?.button else { return }
        hideCompletions()

        let stack = UIStackView()
        stack.axis = .vertical
        for problem in problems where problem.line == line {
            for fix in problem.fixes {
                var style = UIButton.Configuration.plain()
                style.baseForegroundColor = .label
                style.contentInsets = .init(top: 10, leading: 12, bottom: 10, trailing: 12)
                style.attributedTitle = AttributedString(fix.title, attributes: .init([.font: UIFont.preferredFont(forTextStyle: .subheadline)]))
                style.titleLineBreakMode = .byWordWrapping
                let row = UIButton(configuration: style, primaryAction: UIAction { [weak self] _ in
                    self?.hideFixes()
                    self?.apply(fix, for: problem)
                })
                row.contentHorizontalAlignment = .leading
                stack.addArrangedSubview(row)
            }
        }
        let card = UIView()
        card.backgroundColor = .secondarySystemBackground
        card.layer.cornerRadius = 10
        card.layer.borderWidth = 1
        card.layer.borderColor = UIColor.separator.cgColor
        card.clipsToBounds = true
        card.addSubview(stack)

        let width = min(340, bounds.width - 16)
        let height = stack.systemLayoutSizeFitting(
            CGSize(width: width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
        ).height
        stack.frame = CGRect(x: 0, y: 0, width: width, height: height)
        // Above the line when there's no room under it.
        let fits = button.frame.maxY + height + 4 <= contentOffset.y + bounds.height - adjustedContentInset.bottom
        card.frame = CGRect(x: max(8, button.frame.maxX - width),
                            y: fits ? button.frame.maxY + 4 : button.frame.minY - height - 4, width: width, height: height)
        card.alpha = 0
        addSubview(card)
        fixCard = (line, card)
        UIView.animate(withDuration: 0.15) { card.alpha = 1 }
    }

    func hideFixes() {
        fixCard?.view.removeFromSuperview()
        fixCard = nil
    }

    private func makeFixButtons() {
        hideFixes()
        fixButtons.forEach { $0.button.removeFromSuperview() }
        fixButtons = Dictionary(grouping: problems.filter { !$0.fixes.isEmpty }, by: \.line).map { line, here in
            // The right-hand end of the message's pill.
            let isError = here.contains(where: \.isError)
            let button = UIButton(type: .system)
            button.setTitle("Fix", for: .normal)
            button.setTitleColor(isError ? .white : .black, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .semibold)
            button.backgroundColor = isError ? .systemRed : .systemYellow
            button.layer.cornerRadius = 5
            button.layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
            button.addAction(UIAction { [weak self] _ in self?.toggleFixes(line: line) }, for: .touchUpInside)
            addSubview(button)
            return (line, button)
        }
        setNeedsLayout()
    }

    /// Makes the compiler's suggested edits, unless the text has changed since.
    func apply(_ fix: Builder.Fix, for problem: Builder.Problem) {
        guard text == problem.checked else { return }
        let bytes = Array(text.utf8)
        func position(_ offset: Int) -> Int { String(decoding: bytes.prefix(offset), as: UTF8.self).utf16.count }
        let edits = fix.edits.filter { $0.offset + $0.length <= bytes.count }.sorted { $0.offset > $1.offset }
        for edit in edits {
            let start = position(edit.offset)
            guard let from = self.position(from: beginningOfDocument, offset: start),
                  let to = self.position(from: from, offset: position(edit.offset + edit.length) - start),
                  let range = textRange(from: from, to: to)
            else { continue }
            replace(range, withText: edit.text)
        }
        problems = []
        delegate?.textViewDidChange?(self)
        hideCompletions()
    }

    private func start(ofLine line: Int) -> Int {
        let source = text as NSString
        var location = 0
        for _ in 1..<max(line, 1) where location < source.length {
            location = NSMaxRange(source.lineRange(for: NSRange(location: location, length: 0)))
        }
        return location
    }

    /// Puts the cursor at a line and column, counted from one, and scrolls there.
    func go(toLine line: Int, column: Int) {
        let source = text as NSString
        let location = start(ofLine: line)
        let range = source.lineRange(for: NSRange(location: min(location, source.length), length: 0))
        let target = min(location + max(column, 1) - 1, max(NSMaxRange(range) - 1, location), source.length)
        becomeFirstResponder()
        selectedRange = NSRange(location: target, length: 0)
        layoutIfNeeded()
        scrollRangeToVisible(selectedRange)
    }

    /// Types an opening and closing pair and leaves the cursor between them.
    func insertPair(_ pair: String) {
        insertText(pair)
        moveCursor(by: -1)
    }

    func moveCursor(by offset: Int) {
        guard let range = selectedTextRange,
              let position = position(from: offset < 0 ? range.start : range.end, offset: offset)
        else { return }
        selectedTextRange = textRange(from: position, to: position)
    }

    /// The cursor to the line above or below, as near as it can be to straight up or down.
    func moveLine(_ direction: UITextLayoutDirection) {
        guard let range = selectedTextRange,
              let position = position(from: direction == .up ? range.start : range.end, in: direction, offset: 1)
        else { return }
        selectedTextRange = textRange(from: position, to: position)
        scrollRangeToVisible(selectedRange)
    }

    /// Every screen but the iPad's has the symbol keys over its keyboard, however wide it is.
    private func keyBar() -> UIView? {
        isCompact || !UIDevice.current.isActualPad ? makeKeyBar() : nil
    }

    private func makeKeyBar() -> UIView {
        func key(_ label: String, symbol: String? = nil, name: String, action: @escaping (CodeTextView) -> Void) -> UIButton {
            var style = UIButton.Configuration.plain()
            style.baseForegroundColor = .label
            style.contentInsets = .zero
            if let symbol {
                style.image = UIImage(systemName: symbol)
            } else {
                style.attributedTitle = AttributedString(label, attributes: AttributeContainer([.font: CodeTextView.codeFont]))
            }
            let button = UIButton(configuration: style, primaryAction: UIAction { [weak self] _ in
                if let self { action(self) }
            })
            button.accessibilityLabel = name
            return button
        }
        var keys = [
            key("", symbol: "arrow.right.to.line", name: "Indent") { $0.insertText(EditorPreferences.indent) },
            key("{ }", name: "Braces") { $0.insertPair("{}") },
            key("( )", name: "Parentheses") { $0.insertPair("()") },
            key("[ ]", name: "Brackets") { $0.insertPair("[]") },
            key("", symbol: "arrow.left", name: "Move Left") { $0.moveCursor(by: -1) },
            key("", symbol: "arrow.right", name: "Move Right") { $0.moveCursor(by: 1) },
        ]
        keys.append(key("", symbol: "keyboard.chevron.compact.down", name: "Hide Keyboard") { _ = $0.resignFirstResponder() })
        let stack = UIStackView(arrangedSubviews: keys)
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false

        let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: 320, height: 48), inputViewStyle: .keyboard)
        bar.autoresizingMask = .flexibleWidth
        bar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: bar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
        ])
        return bar
    }

    func highlight() {
        if highlights {
            SyntaxHighlighter.apply(to: textStorage)
        } else {
            textStorage.setAttributes(Self.textAttributes, range: NSRange(location: 0, length: textStorage.length))
        }
        gutter.setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Keeps the overlay on the visible area while scrolling.
        if !wraps {
            // A text view doesn't make room sideways by itself.
            let width = max(layoutManager.usedRect(for: textContainer).width + textContainerInset.left + textContainerInset.right,
                            bounds.width)
            if abs(contentSize.width - width) > 1 { contentSize.width = width }
        }
        gutter.frame = bounds
        bringSubviewToFront(gutter)
        gutter.setNeedsDisplay()
        for (line, button) in fixButtons {
            let location = start(ofLine: line)
            button.isHidden = location >= textStorage.length
            if button.isHidden { continue }
            let glyph = layoutManager.glyphIndexForCharacter(at: location)
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            button.frame = CGRect(x: bounds.maxX - 48, y: fragment.minY + textContainerInset.top + 1,
                                  width: 40, height: fragment.height - 2)
            bringSubviewToFront(button)
        }
        if let fixCard { bringSubviewToFront(fixCard.view) }
        bringSubviewToFront(completions)
    }

    override var keyCommands: [UIKeyCommand]? {
        var commands = [
            UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(insertIndent)),
            UIKeyCommand(input: "/", modifierFlags: .command, action: #selector(toggleComment)),
            UIKeyCommand(input: "j", modifierFlags: [.command, .control], action: #selector(jumpToDefinition)),
        ]
        if !completions.isHidden {
            commands += [
                UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(previousSuggestion)),
                UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(nextSuggestion)),
                UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(hideCompletions)),
            ]
        }
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands
    }

    @objc func insertIndent() {
        if completions.isHidden { insertText(EditorPreferences.indent) } else { completions.accept() }
    }

    @objc func previousSuggestion() { completions.move(by: -1) }
    @objc func nextSuggestion() { completions.move(by: 1) }

    // MARK: Completion

    /// The part of a name already typed before the cursor.
    private var typedName: String {
        let before = (text as NSString).substring(to: selectedRange.location)
        return String(before.reversed().prefix { $0.isLetter || $0.isNumber || $0 == "_" }.reversed())
    }

    /// Asks for suggestions once typing pauses, after a name or a dot.
    func suggest() {
        completionTask?.cancel()
        guard Preferences.isOn(EditorPreferences.completes), let fileURL, isFirstResponder, selectedRange.length == 0
        else { return hideCompletions() }
        let name = typedName
        let before = (text as NSString).substring(to: selectedRange.location)
        let afterDot = before.dropLast(name.count).hasSuffix(".")
        guard afterDot || name.first?.isNumber == false else { return hideCompletions() }
        let asked = selectedRange.location
        completionTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled else { return }
            let items = await CompletionService.shared.completions(
                in: fileURL, text: text, offset: before.utf8.count - name.utf8.count, prefix: name
            )
            guard !Task.isCancelled, selectedRange.location == asked, typedName == name else { return }
            let ordered = items
            guard !ordered.isEmpty, !(ordered.count == 1 && ordered[0].insert == name), let cursor = selectedTextRange?.start
            else { return hideCompletions() }
            completionStart = asked - (name as NSString).length
            completions.show(Array(ordered.prefix(30)))
            let caret = caretRect(for: cursor)
            let width = min(360, bounds.width - 16)
            let height = CompletionList.rowHeight * CGFloat(min(ordered.count, 5))
            let x = min(max(8, caret.minX - 20), bounds.width - width - 8)
            // Above the line when there's no room under it.
            let fits = caret.maxY + height + 4 <= contentOffset.y + bounds.height - adjustedContentInset.bottom
            completions.frame = CGRect(x: x, y: fits ? caret.maxY + 4 : caret.minY - height - 4, width: width, height: height)
            completions.isHidden = false
            bringSubviewToFront(completions)
        }
    }

    /// Puts the suggestions away once the cursor is anywhere but in the name they are for.
    func hideCompletionsIfLeft() {
        guard !completions.isHidden else { return }
        let source = text as NSString
        let cursor = selectedRange.location
        let isStillThere = selectedRange.length == 0 && cursor >= completionStart && cursor <= source.length
            && source.substring(with: NSRange(location: completionStart, length: cursor - completionStart))
                .allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
        if !isStillThere { hideCompletions() }
    }

    @objc func hideCompletions() {
        completionTask?.cancel()
        completions.isHidden = true
    }

    private func complete(with item: CompletionService.Item) {
        let length = (typedName as NSString).length
        selectedRange = NSRange(location: selectedRange.location - length, length: length)
        hideCompletions()
        insertText(item.insert)
        // Inside the brackets, where the first argument goes.
        if item.cursor >= 0 { moveCursor(by: item.cursor - item.insert.count) }
        hideCompletions()
    }

    private final class GutterView: UIView {
        weak var textView: CodeTextView?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isOpaque = false
            isUserInteractionEnabled = false
            contentMode = .redraw
        }

        required init?(coder: NSCoder) { fatalError("Not used from storyboards") }

        /// Tints a line with a problem, puts its symbol by the number and its message after the code.
        private func mark(_ line: Int, y: CGFloat, height: CGFloat, textEnd: CGFloat) {
            guard let textView, let context = UIGraphicsGetCurrentContext() else { return }
            let here = textView.problems.filter { $0.line == line }
            guard let problem = here.first(where: \.isError) ?? here.first else { return }
            let color: UIColor = problem.isError ? .systemRed : .systemYellow
            context.setFillColor(color.withAlphaComponent(0.16).cgColor)
            context.fill(CGRect(x: 0, y: y, width: bounds.width, height: height))

            let symbol = UIImage(systemName: problem.isError ? "xmark.octagon.fill" : "exclamationmark.triangle.fill",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 11))?
                .withTintColor(color, renderingMode: .alwaysOriginal)
            if let symbol {
                symbol.draw(at: CGPoint(x: 6, y: y + (height - symbol.size.height) / 2))
            }

            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.preferredFont(forTextStyle: .caption1), .foregroundColor: UIColor.label,
                .paragraphStyle: paragraph,
            ]
            let message = (here.count > 1 ? "\(here.count) — " : "") + problem.message
            let size = (message as NSString).size(withAttributes: attributes)
            // The Fix button takes the right end.
            let fixable = here.contains { !$0.fixes.isEmpty }
            let trailing: CGFloat = fixable ? 56 : 16
            let room = bounds.width - textEnd - 16 - trailing
            guard room > 80 else { return }
            let width = min(size.width, room)
            let pill = CGRect(x: bounds.width - width - 12 - trailing + 8, y: y + 1, width: width + 12, height: height - 2)
            color.withAlphaComponent(0.3).setFill()
            UIBezierPath(roundedRect: pill, byRoundingCorners: fixable ? [.topLeft, .bottomLeft] : .allCorners,
                         cornerRadii: CGSize(width: 5, height: 5)).fill()
            (message as NSString).draw(in: CGRect(x: pill.minX + 6, y: y + (height - size.height) / 2,
                                                  width: width, height: size.height), withAttributes: attributes)
        }

        override func draw(_ rect: CGRect) {
            guard let textView, let context = UIGraphicsGetCurrentContext() else { return }
            let layout = textView.layoutManager
            let text = textView.text as NSString
            let inset = textView.textContainerInset
            let offset = textView.contentOffset.y
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: CodeTextView.codeFont.pointSize * 0.9, weight: .regular),
                .foregroundColor: UIColor.secondaryLabel,
            ]
            let width = EditorPreferences.width
            let characterWidth = (" " as NSString).size(withAttributes: [.font: CodeTextView.codeFont]).width
            let indentWidth = characterWidth * CGFloat(width)
            let showsNumbers = textView.showsNumbers
            let showsGuides = Preferences.isOn(EditorPreferences.showsGuides)
            var previousIndent = 0

            func drawLine(_ number: Int, y: CGFloat, height: CGFloat, indent: Int) {
                let label = "\(number)" as NSString
                let size = label.size(withAttributes: attributes)
                if textView.pausedLine == number {
                    context.setFillColor(UIColor.systemGreen.withAlphaComponent(0.24).cgColor)
                    context.fill(CGRect(x: 0, y: y, width: self.bounds.width, height: height))
                }
                var numbering = attributes
                if textView.breakpoints.contains(number) {
                    // A tag pointing at the line, as in Xcode.
                    let right = textView.gutterWidth - 7
                    let tag = UIBezierPath()
                    tag.move(to: CGPoint(x: 6, y: y + 2))
                    tag.addLine(to: CGPoint(x: right - 7, y: y + 2))
                    tag.addLine(to: CGPoint(x: right, y: y + height / 2))
                    tag.addLine(to: CGPoint(x: right - 7, y: y + height - 2))
                    tag.addLine(to: CGPoint(x: 6, y: y + height - 2))
                    tag.close()
                    UIColor.systemBlue.setFill()
                    tag.fill()
                    numbering[.foregroundColor] = UIColor.white
                }
                if showsNumbers {
                    // Level with the text, which sits above the space between lines.
                    label.draw(at: CGPoint(x: textView.gutterWidth - 14 - size.width,
                                           y: y + (height - EditorPreferences.spacing.points - size.height) / 2),
                               withAttributes: numbering)
                }
                context.setFillColor(UIColor.separator.cgColor)
                for level in 0..<(showsGuides ? indent : 0) {
                    let x = inset.left + textView.textContainer.lineFragmentPadding + CGFloat(level) * indentWidth
                        - textView.contentOffset.x
                    if x < textView.gutterWidth - 8 { continue }
                    context.fill(CGRect(x: x, y: y, width: 1, height: height))
                }
            }

            let column = UserDefaults.standard.integer(forKey: EditorPreferences.pageGuide)
            if column > 0 {
                context.setFillColor(UIColor.separator.cgColor)
                let x = inset.left + textView.textContainer.lineFragmentPadding + CGFloat(column) * characterWidth
                    - textView.contentOffset.x
                if x > textView.gutterWidth { context.fill(CGRect(x: x, y: 0, width: 1, height: self.bounds.height)) }
            }

            // Until chosen, only the narrow layout marks the line.
            if Preferences.isOn(EditorPreferences.highlightsLine, otherwise: !UIDevice.current.isActualPad), textView.isFirstResponder,
               let cursor = textView.selectedTextRange?.start {
                let caret = textView.caretRect(for: cursor)
                context.setFillColor(UIColor.tintColor.withAlphaComponent(0.14).cgColor)
                context.fill(CGRect(x: 0, y: caret.minY - offset, width: self.bounds.width, height: caret.height))
            }

            // Code scrolled sideways passes under the numbers.
            if !textView.wraps {
                context.setFillColor(UIColor.systemBackground.cgColor)
                context.fill(CGRect(x: 0, y: 0, width: textView.gutterWidth - 8, height: self.bounds.height))
            }

            var number = 1
            var location = 0
            while location < text.length {
                let line = text.lineRange(for: NSRange(location: location, length: 0))
                let glyphs = layout.glyphRange(forCharacterRange: line, actualCharacterRange: nil)
                let bounds = layout.boundingRect(forGlyphRange: glyphs, in: textView.textContainer)
                let y = bounds.minY + inset.top - offset
                if y > self.bounds.height { return }

                let content = text.substring(with: line)
                let spaces = content.prefix { $0 == " " }.count
                let tabs = content.prefix { $0 == "\t" }.count
                // Blank lines carry the guides of the line above.
                let indent = content.allSatisfy(\.isWhitespace) ? previousIndent : tabs + spaces / width
                previousIndent = indent
                if y + bounds.height > 0 {
                    let first = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                    drawLine(number, y: y, height: first.height, indent: indent)
                    let used = layout.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                    mark(number, y: y, height: first.height, textEnd: inset.left + used.maxX - textView.contentOffset.x)
                }
                number += 1
                location = NSMaxRange(line)
            }
            // The empty line after a final newline.
            if text.length == 0 || text.hasSuffix("\n") {
                let extra = layout.extraLineFragmentRect
                let height = extra.height > 0 ? extra.height : CodeTextView.codeFont.lineHeight
                drawLine(number, y: extra.minY + inset.top - offset, height: height, indent: 0)
            }
        }
    }
}

enum SyntaxHighlighter {
    private static let keywords = """
        actor any as associatedtype async await break case catch class continue default defer deinit do else enum \
        extension fallthrough false fileprivate final for func guard if import in init inout internal is let mutating \
        nil nonisolated open operator override private protocol public repeat rethrows return self Self some static \
        struct subscript super switch throw throws true try typealias var weak where while
        """.split(separator: " ").joined(separator: "|")

    /// One expression, so that text inside comments and strings isn't coloured again.
    private static let expression = try! NSRegularExpression(pattern: [
        #"(//[^\n]*|/\*[\s\S]*?\*/)"#,
        #"("""[\s\S]*?"""|"(?:\\.|[^"\\\n])*")"#,
        #"(\b\d[\d_]*(?:\.\d+)?\b)"#,
        #"(@\w+|#\w+|\b(?:\#(keywords))\b)"#,
        #"(\b[A-Z]\w*\b)"#,
    ].joined(separator: "|"))

    private static func color(_ light: UInt32, _ dark: UInt32) -> UIColor {
        UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
                           blue: CGFloat(value & 0xFF) / 255, alpha: 1)
        }
    }

    /// Comment, string, number, keyword, type: the order of the groups above.
    static var colors: [UIColor] {
        switch EditorPreferences.currentTheme {
        case .standard:
            [color(0x5D6C79, 0x7F8C98), color(0xC41A16, 0xFF8170), color(0x1C00CF, 0xD9C97C),
             color(0x9B2393, 0xD58CF7), color(0x0B7A85, 0x6BD8E8)]
        case .classic:
            [color(0x007400, 0x73A74E), color(0xC41A16, 0xFC6A5D), color(0x1C00CF, 0x9686F5),
             color(0xAA0D91, 0xFC5FA3), color(0x3F6E74, 0x9EF1DD)]
        case .sunset:
            [color(0x8A7F72, 0x9A8F82), color(0xB0481A, 0xFFB86C), color(0x8E3B8F, 0xFF92D0),
             color(0xC2185B, 0xFF6B7D), color(0x9A6A00, 0xFFD866)]
        // Only comments are set apart.
        case .plain:
            [.secondaryLabel, .label, .label, .label, .label]
        }
    }

    static func tokens(in text: String) -> [(range: NSRange, group: Int)] {
        expression.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).compactMap { match in
            (1...5).first { match.range(at: $0).location != NSNotFound }.map { (match.range, $0 - 1) }
        }
    }

    @MainActor static func apply(to storage: NSTextStorage) {
        // Very large files stay uncoloured so typing remains responsive.
        guard storage.length < 200_000 else { return }
        storage.beginEditing()
        storage.setAttributes(CodeTextView.textAttributes, range: NSRange(location: 0, length: storage.length))
        let colors = colors
        for token in tokens(in: storage.string) {
            storage.addAttribute(.foregroundColor, value: colors[token.group], range: token.range)
        }
        storage.endEditing()
    }
}

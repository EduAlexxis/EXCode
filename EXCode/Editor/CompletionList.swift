import UIKit

/// The suggestions under the cursor.
final class CompletionList: UIView {
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private(set) var items: [CompletionService.Item] = []
    private var selected = 0
    var choose: (CompletionService.Item) -> Void = { _ in }

    static let rowHeight: CGFloat = 34

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 10
        layer.borderWidth = 1
        layer.borderColor = UIColor.separator.cgColor
        clipsToBounds = true
        stack.axis = .vertical
        scroll.addSubview(stack)
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError("Not used from storyboards") }

    func show(_ items: [CompletionService.Item]) {
        self.items = items
        selected = 0
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for item in items {
            var style = UIButton.Configuration.plain()
            style.baseForegroundColor = .label
            style.contentInsets = .init(top: 0, leading: 10, bottom: 0, trailing: 10)
            var title = AttributedString(item.label, attributes: .init([.font: CodeTextView.codeFont]))
            if !item.detail.isEmpty {
                title += AttributedString("  \(item.detail)", attributes: .init([
                    .font: UIFont.preferredFont(forTextStyle: .caption1), .foregroundColor: UIColor.secondaryLabel,
                ]))
            }
            style.attributedTitle = title
            style.titleLineBreakMode = .byTruncatingTail
            let button = UIButton(configuration: style, primaryAction: UIAction { [weak self] _ in self?.choose(item) })
            button.contentHorizontalAlignment = .leading
            button.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
            stack.addArrangedSubview(button)
        }
        scroll.contentOffset = .zero
        highlight()
        setNeedsLayout()
    }

    func move(by offset: Int) {
        selected = max(0, min(items.count - 1, selected + offset))
        highlight()
        scroll.scrollRectToVisible(CGRect(x: 0, y: CGFloat(selected) * Self.rowHeight, width: 1, height: Self.rowHeight),
                                   animated: false)
    }

    func accept() {
        if items.indices.contains(selected) { choose(items[selected]) }
    }

    private func highlight() {
        for (index, row) in stack.arrangedSubviews.enumerated() {
            row.backgroundColor = index == selected ? .tertiarySystemFill : .clear
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        stack.frame = CGRect(x: 0, y: 0, width: bounds.width, height: CGFloat(items.count) * Self.rowHeight)
        scroll.contentSize = stack.frame.size
    }
}

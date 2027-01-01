import SwiftUI

// EXCode runs on iOS 16. Newer versions get what the system offers, older ones a plainer stand-in.

extension ShapeStyle where Self == Color {
    static var secondaryFill: Color { Color(.secondarySystemFill) }
    static var tertiaryFill: Color { Color(.tertiarySystemFill) }
    static var quaternaryFill: Color { Color(.quaternarySystemFill) }
    static var separatorLine: Color { Color(.separator) }
}

extension View {
    /// `onChange(of:initial:)`, which starts with iOS 17.
    @ViewBuilder
    func onUpdate<Value: Equatable>(of value: Value, initial: Bool = false, _ action: @escaping () -> Void) -> some View {
        if #available(iOS 17, *) {
            onChange(of: value, initial: initial) { action() }
        } else {
            onChange(of: value) { _ in action() }.onAppear { if initial { action() } }
        }
    }

    @ViewBuilder
    func onUpdate<Value: Equatable>(of value: Value, initial: Bool = false,
                                    _ action: @escaping (Value, Value) -> Void) -> some View {
        if #available(iOS 17, *) {
            onChange(of: value, initial: initial) { action($0, $1) }
        } else {
            onChange(of: value) { [value] new in action(value, new) }.onAppear { if initial { action(value, value) } }
        }
    }

    @ViewBuilder
    func bouncesOnlyWhenNeeded() -> some View {
        if #available(iOS 16.4, *) { scrollBounceBehavior(.basedOnSize) } else { self }
    }

    /// Before iOS 16.4 a sheet keeps the system's own background.
    @ViewBuilder
    func sheetBackground<Style: ShapeStyle>(_ style: Style) -> some View {
        if #available(iOS 16.4, *) { presentationBackground(style) } else { self }
    }

    @ViewBuilder
    func inlineTitle() -> some View {
        if #available(iOS 17, *) { toolbarTitleDisplayMode(.inline) } else { navigationBarTitleDisplayMode(.inline) }
    }

    /// A large title in the bar itself where there is such a thing.
    @ViewBuilder
    func inlineLargeTitle(unless large: Bool = false) -> some View {
        if #available(iOS 17, *) {
            toolbarTitleDisplayMode(large ? .large : .inlineLarge)
        } else {
            navigationBarTitleDisplayMode(large ? .large : .inline)
        }
    }

    @ViewBuilder
    func horizontalShare(_ share: CGFloat) -> some View {
        if #available(iOS 17, *) {
            containerRelativeFrame(.horizontal) { width, _ in width * share }
        } else {
            frame(maxWidth: UIScreen.main.bounds.width * share)
        }
    }

    @ViewBuilder
    func startsScrolled(to anchor: UnitPoint) -> some View {
        if #available(iOS 17, *) { defaultScrollAnchor(anchor) } else { self }
    }

    @ViewBuilder
    func bounce<Value: Equatable>(on value: Value) -> some View {
        if #available(iOS 17, *) { symbolEffect(.bounce, value: value) } else { self }
    }

    @ViewBuilder
    func prominentGlassButton() -> some View {
        if #available(iOS 26, *) { buttonStyle(.glassProminent) } else { buttonStyle(.borderedProminent) }
    }

    @ViewBuilder
    func minimizedSearch() -> some View {
        if #available(iOS 26, *) { searchToolbarBehavior(.minimize) } else { self }
    }

    @ViewBuilder
    func fittedSheet() -> some View {
        if #available(iOS 18, *) { presentationSizing(.fitted) } else { self }
    }

    /// A bar above the content that the content scrolls under.
    @ViewBuilder
    func topBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(iOS 26, *) {
            safeAreaBar(edge: .top, spacing: 0, content: bar)
        } else {
            safeAreaInset(edge: .top, spacing: 0, content: bar)
        }
    }
}

/// Runs `body` animated, then `completion` once the animation is over.
@MainActor
func animate(_ animation: Animation, duration: Double, _ body: () -> Void, completion: @escaping () -> Void) {
    if #available(iOS 17, *) {
        withAnimation(animation) { body() } completion: { completion() }
    } else {
        withAnimation(animation) { body() }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: completion)
    }
}

/// The button that closes a sheet.
struct CloseButton: View {
    let action: () -> Void

    var body: some View {
        if #available(iOS 26, *) {
            Button(role: .close, action: action)
        } else {
            Button("Close", action: action)
        }
    }
}

/// The button that confirms a sheet.
struct DoneButton: View {
    let action: () -> Void

    var body: some View {
        if #available(iOS 26, *) {
            Button("Done", role: .confirm, action: action)
        } else {
            Button("Done", action: action).fontWeight(.semibold)
        }
    }
}

/// A rounded panel that follows the corners of the screen on iOS 26.
func cornerPanel() -> AnyShape {
    if #available(iOS 26, *) {
        AnyShape(ConcentricRectangle(corners: .concentric(minimum: 16), isUniform: false))
    } else {
        AnyShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// `ContentUnavailableView`, which starts with iOS 17.
struct UnavailableView<Title: View, Message: View, Actions: View>: View {
    private let title: Title
    private let message: Message
    private let actions: Actions

    init(@ViewBuilder label: () -> Title, @ViewBuilder description: () -> Message = { EmptyView() },
         @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        title = label()
        message = description()
        self.actions = actions()
    }

    var body: some View {
        if #available(iOS 17, *) {
            ContentUnavailableView { title } description: { message } actions: { actions }
        } else {
            VStack(spacing: 10) {
                title.font(.title2.bold())
                message.font(.subheadline).foregroundStyle(.secondary)
                actions.padding(.top, 8)
            }
            .multilineTextAlignment(.center)
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

extension UnavailableView where Title == Label<Text, Image>, Message == Text?, Actions == EmptyView {
    init(_ title: LocalizedStringKey, systemImage: String, description: Text? = nil) {
        self.init(label: { Label(title, systemImage: systemImage) }, description: { description })
    }

    static func search(text: String) -> Self {
        Self("No Results for “\(text)”", systemImage: "magnifyingglass",
             description: Text("Check the spelling or try a new search."))
    }
}

/// The iOS version new projects and previews are built for: 26, or this device's own when it's older.
let deploymentVersion: String = {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    return version.majorVersion >= 26 ? "26.0" : "\(version.majorVersion).\(version.minorVersion)"
}()

extension View {
    /// Space at the sides of what a scroll view holds.
    @ViewBuilder
    func horizontalContentMargins(_ length: CGFloat) -> some View {
        if #available(iOS 17, *) {
            contentMargins(.horizontal, length, for: .scrollContent)
        } else {
            padding(.horizontal, length)
        }
    }
}

extension View {
    /// The colour behind a screen in a navigation stack.
    @ViewBuilder
    func navigationBackground(_ color: Color) -> some View {
        if #available(iOS 18, *) {
            containerBackground(color, for: .navigation)
        } else {
            background(color.ignoresSafeArea())
        }
    }
}

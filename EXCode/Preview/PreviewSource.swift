import Foundation

/// Turns a project's sources into ones that compile as a library with one entry point: the view to show.
nonisolated enum PreviewSource {
    /// Takes `#Preview` blocks out of `text`, as their macro isn't available here, and returns what was inside them.
    static func removePreviews(_ text: inout String) -> [String] {
        var bodies: [String] = []
        while let start = text.range(of: #"(?m)^[ \t]*#Preview\b"#, options: .regularExpression) {
            guard let open = text[start.upperBound...].firstIndex(of: "{"), let close = closing(open, in: text) else { break }
            bodies.append(String(text[text.index(after: open)..<close]))
            text.removeSubrange(start.lowerBound...close)
        }
        return bodies
    }

    /// The brace that closes the one at `open`, passing over braces in strings and comments.
    private static func closing(_ open: String.Index, in text: String) -> String.Index? {
        var depth = 0
        var index = open
        var inString = false
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            if inString {
                if character == "\\", next < text.endIndex { index = text.index(after: next); continue }
                if character == "\"" { inString = false }
            } else if character == "\"" {
                inString = true
            } else if text[index...].hasPrefix("//") {
                index = text[index...].firstIndex(of: "\n") ?? text.endIndex
                continue
            } else if text[index...].hasPrefix("/*") {
                index = text[index...].range(of: "*/")?.upperBound ?? text.endIndex
                continue
            } else if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 { return index }
            }
            index = next
        }
        return nil
    }

    /// The first view declared in `text`, to show when the file has no `#Preview`.
    static func firstView(in text: String) -> String? {
        text.firstMatch(of: /struct\s+(\w+)\s*:\s*(?:SwiftUI\.)?View\b/).map { String($0.1) }
    }

    static func entry(showing body: String) -> String {
        """
        import SwiftUI
        import UIKit

        private final class ExcodeAnchor {}

        /// The folder of this library, which holds the compiled assets.
        nonisolated var excodeResources: Bundle {
            var info = Dl_info()
            dladdr(Unmanaged.passUnretained(ExcodeAnchor.self as AnyObject).toOpaque(), &info)
            guard let path = info.dli_fname.map({ String(cString: $0) }) else { return .main }
            return Bundle(path: (path as NSString).deletingLastPathComponent) ?? .main
        }

        // Looked up by name alone, images and colors would be searched for in the app showing the preview. These come
        // before the system's own, whether the name is typed in quotes or held in a variable.
        extension Image { init(_ name: String) { self.init(name, bundle: excodeResources) } }
        extension Color { init(_ name: String) { self.init(name, bundle: excodeResources) } }
        extension UIImage { convenience init?(named name: String) { self.init(named: name, in: excodeResources, with: nil) } }
        extension UIColor {
            convenience init?(named name: String) { self.init(named: name, in: excodeResources, compatibleWith: nil) }
        }

        @MainActor @ViewBuilder private func excodeBody() -> some View {
        \(body)
        }

        @_cdecl("excodePreview")
        public func excodePreview() -> UnsafeMutableRawPointer {
            MainActor.assumeIsolated {
                let accent = UIColor(named: "AccentColor", in: excodeResources, compatibleWith: nil)
                let root = excodeBody().tint(accent.map { SwiftUI.Color(uiColor: $0) })
                return Unmanaged.passRetained(UIHostingController(rootView: root)).toOpaque()
            }
        }
        """
    }
}

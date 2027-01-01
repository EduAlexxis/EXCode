import Foundation

/// Reads an `.ips` crash report: a line about the file, then the report as JSON.
nonisolated enum CrashReport {
    static func summary(_ text: String) -> String? {
        guard let end = text.firstIndex(of: "\n"),
              let report = try? JSONSerialization.jsonObject(with: Data(text[end...].utf8)) as? [String: Any]
        else { return nil }

        let exception = report["exception"] as? [String: Any]
        let kind = [exception?["type"] as? String, (exception?["signal"] as? String).map { "(\($0))" }]
            .compactMap { $0 }.joined(separator: " ")
        var lines = ["error: The app crashed. \(kind)".trimmingCharacters(in: .whitespaces)]
        if let reason = (report["termination"] as? [String: Any])?["indicator"] as? String { lines.append(reason) }
        // What the app itself said as it gave up, such as the message of a `fatalError`.
        for messages in (report["asi"] as? [String: [String]] ?? [:]).values { lines += messages }

        let images = report["usedImages"] as? [[String: Any]] ?? []
        if let number = report["faultingThread"] as? Int,
           let threads = report["threads"] as? [[String: Any]], threads.indices.contains(number),
           let frames = threads[number]["frames"] as? [[String: Any]] {
            for (index, frame) in frames.prefix(12).enumerated() {
                let image = (frame["imageIndex"] as? Int).flatMap { images.indices.contains($0) ? images[$0]["name"] : nil }
                var line = "  \(index)  \(image as? String ?? "?")  "
                line += frame["symbol"] as? String ?? "+\(frame["imageOffset"] as? Int ?? 0)"
                if let file = frame["sourceFile"] as? String, let row = frame["sourceLine"] as? Int {
                    line += "  \(file):\(row)"
                }
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n")
    }
}

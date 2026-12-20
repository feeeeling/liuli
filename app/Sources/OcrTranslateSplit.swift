import Foundation

enum OcrTranslateSplit {
    struct Result {
        var source: String
        var translation: String
        var raw: String
    }

    static func parse(_ raw: String) -> Result {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let marked = split(text, start: "<<<原文>>>", end: "<<<译文>>>") {
            return Result(source: marked.0, translation: marked.1, raw: text)
        }
        if let labeled = splitLabeled(text) {
            return Result(source: labeled.0, translation: labeled.1, raw: text)
        }
        return Result(source: "", translation: "", raw: text)
    }

    /// Incrementally splits live `ocr-translate` streaming output so `<<<原文>>>` markers
    /// never leak into the translation pane while the model is still transcribing source text.
    static func parseStreaming(_ raw: String) -> (source: String?, translation: String, transcribingSource: Bool) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (nil, "", false) }

        if let transRange = raw.range(of: "<<<译文>>>") {
            var src: String?
            if let srcRange = raw.range(of: "<<<原文>>>"), srcRange.upperBound <= transRange.lowerBound {
                let s = raw[srcRange.upperBound ..< transRange.lowerBound]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { src = s }
            }
            let trans = raw[transRange.upperBound...]
                .replacingOccurrences(of: "<<<词典>>>[\\s\\S]*$", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (src, trans, false)
        }

        if let srcRange = raw.range(of: "<<<原文>>>") {
            var partialSource = String(raw[srcRange.upperBound...])
            // Strip partial trailing `<<<译文>>>` prefix while streaming
            for len in stride(from: min(7, partialSource.count), through: 1, by: -1) {
                let prefix = String("<<<译文>>>".prefix(len))
                if partialSource.hasSuffix(prefix) {
                    partialSource.removeLast(len)
                    break
                }
            }
            let clean = partialSource.trimmingCharacters(in: .whitespacesAndNewlines)
            return (clean.isEmpty ? nil : clean, "", true)
        }

        // Hold back if the stream has only emitted `<` or `<<<原` so far
        if "<<<原文>>>".hasPrefix(trimmed) {
            return (nil, "", true)
        }

        return (nil, raw, false)
    }

    private static func split(_ text: String, start: String, end: String) -> (String, String)? {
        guard let startRange = text.range(of: start),
              let endRange = text.range(of: end, range: startRange.upperBound ..< text.endIndex)
        else { return nil }
        let source = text[startRange.upperBound ..< endRange.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let translation = text[endRange.upperBound...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if source.isEmpty, translation.isEmpty { return nil }
        return (source, translation)
    }

    private static func splitLabeled(_ text: String) -> (String, String)? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let index = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "译文" })
        else { return nil }
        var sourceLines = Array(lines[..<index])
        if sourceLines.first?.trimmingCharacters(in: .whitespaces) == "原文" {
            sourceLines.removeFirst()
        }
        let source = sourceLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let translation = lines[(index + 1)...].joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if source.isEmpty, translation.isEmpty { return nil }
        return (source, translation)
    }
}

import AppKit

@MainActor
struct OCRCopy {
    private let pasteboard: NSPasteboard
    private var expected: Int?

    init(_ pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        expected = pasteboard.changeCount
    }

    mutating func publish(_ text: String) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard expected == pasteboard.changeCount else {
            expected = nil
            return false
        }
        let version = pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else {
            expected = nil
            return false
        }
        expected = version
        return true
    }
}

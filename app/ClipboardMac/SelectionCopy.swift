import AppKit
import Foundation

public struct PasteboardBackup {
    public let items: [[NSPasteboard.PasteboardType: Data]]

    @MainActor
    public init(pasteboard: NSPasteboard = .general) {
        items = pasteboard.pasteboardItems?.map { item in
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    dict[type] = data
                }
            }
            return dict
        } ?? []
    }

    @MainActor
    public func restore(to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        let nsItems: [NSPasteboardItem] = items.compactMap { dict in
            guard !dict.isEmpty else { return nil }
            let item = NSPasteboardItem()
            for (type, data) in dict {
                item.setData(data, forType: type)
            }
            return item
        }
        if !nsItems.isEmpty {
            pasteboard.writeObjects(nsItems)
        }
    }
}

public enum PasteboardSelectionCopy {
    @MainActor
    public static func waitUntilReleased(
        timeout: Duration = .milliseconds(800),
        pollInterval: Duration = .milliseconds(15),
        isHeld: () -> Bool
    ) async {
        let deadline = ContinuousClock.now + timeout
        while isHeld(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: pollInterval)
        }
    }

    @MainActor
    public static func capture(
        pasteboard: NSPasteboard = .general,
        timeout: Duration = .milliseconds(500),
        pollInterval: Duration = .milliseconds(15),
        waitForRelease: @MainActor () async -> Void = {},
        canContinue: @MainActor () -> Bool = { true },
        postCopy: @MainActor () async -> Void
    ) async -> String? {
        await waitForRelease()
        guard canContinue() else { return nil }

        let backup = PasteboardBackup(pasteboard: pasteboard)
        let before = pasteboard.changeCount
        await postCopy()

        let deadline = ContinuousClock.now + timeout
        var lastObservedChange = before
        var copiedText: String?
        while true {
            let current = pasteboard.changeCount
            if current != before {
                lastObservedChange = current
                if let value = pasteboard.string(forType: .string), !value.isEmpty {
                    copiedText = value
                    lastObservedChange = pasteboard.changeCount
                    break
                }
            }
            if ContinuousClock.now >= deadline { break }
            try? await Task.sleep(for: pollInterval)
        }

        guard lastObservedChange != before else { return nil }
        if pasteboard.changeCount == lastObservedChange {
            backup.restore(to: pasteboard)
        }
        if let copiedText, !copiedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return copiedText
        }
        return nil
    }
}

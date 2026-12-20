import AppKit
import ApplicationServices

struct ReadingSnapshot: Equatable, Sendable {
    var appName = ""
    var windowTitle = ""
    var url = ""
    var nearbyText = ""

    var isEmpty: Bool {
        appName.isEmpty && windowTitle.isEmpty && url.isEmpty && nearbyText.isEmpty
    }

    var badgeLabel: String {
        let cleanTitle = windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !appName.isEmpty && !cleanTitle.isEmpty {
            let shortTitle = cleanTitle.count > 26 ? String(cleanTitle.prefix(26)) + "…" : cleanTitle
            return "\(appName) · \(shortTitle)"
        }
        if !appName.isEmpty { return appName }
        return String(cleanTitle.prefix(28))
    }

    func formatted() -> String {
        var lines: [String] = []
        if !appName.isEmpty { lines.append("应用：\(appName)") }
        if !windowTitle.isEmpty { lines.append("窗口：\(windowTitle)") }
        if !url.isEmpty { lines.append("网址：\(url)") }
        if !nearbyText.isEmpty { lines.append("选区周边段落：\n\(nearbyText)") }
        return lines.joined(separator: "\n")
    }
}

enum ReadingCapture {
    private static let liuliBundleID = "app.liuli.desktop"
    private static let excludedBundlePrefixes = [
        "com.1password",
        "com.agilebits",
        "com.bitwarden",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.lastpass",
        "com.dashlane",
        "org.keepassxc",
    ]

    static func snapshot(around selectedText: String? = nil) -> ReadingSnapshot {
        guard let app = NSWorkspace.shared.frontmostApplication else { return ReadingSnapshot() }
        let bundleID = app.bundleIdentifier ?? ""
        if bundleID == liuliBundleID { return ReadingSnapshot() }
        if excludedBundlePrefixes.contains(where: { bundleID.lowercased().hasPrefix($0.lowercased()) }) {
            return ReadingSnapshot()
        }

        var snap = ReadingSnapshot()
        snap.appName = app.localizedName ?? ""

        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        if let window = copyElement(appEl, kAXFocusedWindowAttribute as String) {
            snap.windowTitle = copyString(window, kAXTitleAttribute as String)
            snap.url = firstURL(window)
        }
        if snap.url.isEmpty {
            snap.url = firstURL(appEl)
        }

        let focused = copyElement(appEl, kAXFocusedUIElementAttribute as String)
            ?? copyElement(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as String)
        if let focused {
            let subrole = copyString(focused, kAXSubroleAttribute as String)
            if subrole == (kAXSecureTextFieldSubrole as String) {
                return ReadingSnapshot()
            }
            if snap.url.isEmpty {
                snap.url = firstURL(focused)
            }
            snap.nearbyText = extractSurroundingParagraph(element: focused, selectedHint: selectedText)
        }
        return snap
    }

    private static func extractSurroundingParagraph(element: AXUIElement, selectedHint: String?) -> String {
        // 1. Try parameterized range around kAXSelectedTextRangeAttribute (works in large documents & editors)
        var rawRange: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rawRange) == .success,
           let axVal = rawRange,
           CFGetTypeID(axVal) == AXValueGetTypeID()
        {
            var cfRange = CFRange(location: 0, length: 0)
            if AXValueGetValue(axVal as! AXValue, .cfRange, &cfRange), cfRange.location >= 0 {
                let start = max(0, cfRange.location - 320)
                let length = min(900, max(cfRange.length + 640, 480))
                var expanded = CFRange(location: start, length: length)
                if let param = AXValueCreate(.cfRange, &expanded) {
                    var sliceObj: AnyObject?
                    if AXUIElementCopyParameterizedAttributeValue(
                        element,
                        kAXStringForRangeParameterizedAttribute as CFString,
                        param,
                        &sliceObj
                    ) == .success,
                       let text = sliceObj as? String
                    {
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            return clip(trimmed, 800)
                        }
                    }
                }
            }
        }

        // 2. Fallback to kAXValueAttribute on element (or immediate parent) centered around selectedHint
        var value = copyString(element, kAXValueAttribute as String)
        if value.isEmpty, let parent = copyElement(element, kAXParentAttribute as String) {
            value = copyString(parent, kAXValueAttribute as String)
        }
        guard !value.isEmpty else { return "" }

        if let hint = selectedHint?.trimmingCharacters(in: .whitespacesAndNewlines),
           !hint.isEmpty,
           let range = value.range(of: hint)
        {
            let lower = value.index(range.lowerBound, offsetBy: -320, limitedBy: value.startIndex) ?? value.startIndex
            let upper = value.index(range.upperBound, offsetBy: 320, limitedBy: value.endIndex) ?? value.endIndex
            let prefix = lower > value.startIndex ? "…" : ""
            let suffix = upper < value.endIndex ? "…" : ""
            return prefix + String(value[lower ..< upper]).trimmingCharacters(in: .whitespacesAndNewlines) + suffix
        }

        return clip(value, 700)
    }

    private static func copyElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value
        else { return nil }
        return (value as! AXUIElement)
    }

    private static func copyString(_ element: AXUIElement, _ attribute: String) -> String {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return ""
        }
        if let text = value as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let url = value as? URL { return url.absoluteString }
        return ""
    }

    private static func firstURL(_ element: AXUIElement, depth: Int = 0) -> String {
        for name in ["AXURL", kAXDocumentAttribute as String] {
            let raw = copyString(element, name)
            if raw.hasPrefix("http://") || raw.hasPrefix("https://") || raw.hasPrefix("file://") {
                return raw
            }
        }
        if depth >= 3 { return "" }
        var children: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
              let list = children as? [AXUIElement]
        else { return "" }
        for child in list.prefix(8) {
            let found = firstURL(child, depth: depth + 1)
            if !found.isEmpty { return found }
        }
        return ""
    }

    private static func clip(_ text: String, _ limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= limit { return trimmed }
        return String(trimmed.prefix(limit)) + "…"
    }
}

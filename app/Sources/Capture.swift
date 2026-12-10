import AppKit
import ApplicationServices
import ClipboardMac
import CoreGraphics
import ScreenCaptureKit
import Vision

enum SelectionCaptureResult: Equatable, Sendable {
    case text(String)
    case empty
    case accessibilityDenied
    case passwordField
}

enum SelectionCapture {
    private enum AXResult {
        case text(String)
        case passwordField
        case none
    }

    @MainActor
    static func readSelectedText(
        fromMenu: Bool = false,
        triggerKeyCode: CGKeyCode? = nil
    ) async -> SelectionCaptureResult {
        Permissions.promptAccessibility()
        guard Permissions.accessibilityTrusted else {
            return .accessibilityDenied
        }
        if fromMenu {
            // Allow the menu bar dropdown to close so focus returns to the frontmost app.
            try? await Task.sleep(for: .milliseconds(120))
        }
        switch axSelectedText() {
        case .text(let text):
            return .text(text)
        case .passwordField:
            return .passwordField
        case .none:
            break
        }
        let targetPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let text = await PasteboardSelectionCopy.capture(
            waitForRelease: {
                await PasteboardSelectionCopy.waitUntilReleased {
                    modifiersOrTriggerHeld(triggerKeyCode: triggerKeyCode)
                }
            },
            canContinue: {
                guard let targetPID else { return true }
                return NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID
            },
            postCopy: {
                await postCommandC()
            }
        )
        if let text {
            return .text(text)
        }
        return .empty
    }

    private static func axSelectedText() -> AXResult {
        guard var element = focusedElement() else { return .none }
        for _ in 0..<5 {
            if isSecureTextField(element) {
                return .passwordField
            }
            if let text = selectedText(from: element) {
                return .text(text)
            }
            guard let parent = parentElement(of: element) else { break }
            let role = stringAttribute(parent, kAXRoleAttribute as CFString)
            if role == (kAXWindowRole as String) || role == (kAXApplicationRole as String) {
                break
            }
            element = parent
        }
        return .none
    }

    private static func focusedElement() -> AXUIElement? {
        let systemWide = AXUIElementCreateSystemWide()
        var focused: AnyObject?
        if AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focused
        ) == .success, let focused {
            return (focused as! AXUIElement)
        }
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            let appElement = AXUIElementCreateApplication(pid)
            var appFocused: AnyObject?
            if AXUIElementCopyAttributeValue(
                appElement,
                kAXFocusedUIElementAttribute as CFString,
                &appFocused
            ) == .success, let appFocused {
                return (appFocused as! AXUIElement)
            }
        }
        return nil
    }

    private static func parentElement(of element: AXUIElement) -> AXUIElement? {
        var parent: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parent) == .success,
              let parent
        else { return nil }
        return (parent as! AXUIElement)
    }

    private static func stringAttribute(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value as? String
    }

    private static func isSecureTextField(_ element: AXUIElement) -> Bool {
        stringAttribute(element, kAXSubroleAttribute as CFString) == (kAXSecureTextFieldSubrole as String)
    }

    private static func selectedText(from element: AXUIElement) -> String? {
        if let text = stringAttribute(element, kAXSelectedTextAttribute as CFString),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return text
        }

        var rangeObject: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeObject) == .success,
           let rangeObject,
           CFGetTypeID(rangeObject) == AXValueGetTypeID()
        {
            let axRange = rangeObject as! AXValue
            var cfRange = CFRange()
            if AXValueGetType(axRange) == .cfRange,
               AXValueGetValue(axRange, .cfRange, &cfRange),
               cfRange.length > 0
            {
                var rangedText: AnyObject?
                if AXUIElementCopyParameterizedAttributeValue(
                    element,
                    kAXStringForRangeParameterizedAttribute as CFString,
                    axRange,
                    &rangedText
                ) == .success,
                   let text = rangedText as? String,
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    return text
                }
            }
        }

        // WebKit / Safari / Mail / Notes often expose multi-node selections via text markers.
        var markerRange: AnyObject?
        if AXUIElementCopyAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, &markerRange) == .success,
           let markerRange
        {
            var markerText: AnyObject?
            if AXUIElementCopyParameterizedAttributeValue(
                element,
                "AXStringForTextMarkerRange" as CFString,
                markerRange,
                &markerText
            ) == .success,
               let text = markerText as? String,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                return text
            }
        }

        return nil
    }

    private static func modifiersOrTriggerHeld(triggerKeyCode: CGKeyCode?) -> Bool {
        let modifierMask: CGEventFlags = [.maskAlternate, .maskControl, .maskShift, .maskCommand]
        let flags = CGEventSource.flagsState(.combinedSessionState)
        if !flags.intersection(modifierMask).isEmpty {
            return true
        }
        if let triggerKeyCode, CGEventSource.keyState(.combinedSessionState, key: triggerKeyCode) {
            return true
        }
        return false
    }

    private static func postCommandC() async {
        let source = CGEventSource(stateID: .privateState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: 0x08, keyDown: true)
        down?.flags = .maskCommand
        let up = CGEvent(keyboardEventSource: source, virtualKey: 0x08, keyDown: false)
        up?.flags = .maskCommand
        down?.post(tap: .cgSessionEventTap)
        try? await Task.sleep(for: .milliseconds(8))
        up?.post(tap: .cgSessionEventTap)
    }
}

enum VisionOCR {
    static func recognize(_ image: NSImage) -> String {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return "" }
        var result = ""
        let request = VNRecognizeTextRequest { request, _ in
            let observations = (request.results as? [VNRecognizedTextObservation]) ?? []
            result = observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
        try? VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
        return result
    }
}

enum ScreenCapture {
    static func image(rect cocoaRect: CGRect, excludingWindowNumbers: [Int] = []) async -> NSImage? {
        if cocoaRect.width < 2 || cocoaRect.height < 2 { return nil }
        let quartz = cocoaToQuartz(cocoaRect)
        // While our overlay is up, never use the display-wide still API — it includes the dimmer.
        if !excludingWindowNumbers.isEmpty {
            if let image = await captureFiltered(cocoaRect, excludingWindowNumbers: excludingWindowNumbers) {
                return image
            }
            return nil
        }
        if let image = await captureStill(quartz, size: cocoaRect.size) {
            return image
        }
        if let image = await captureFiltered(cocoaRect, excludingWindowNumbers: []) {
            return image
        }
        return screencaptureCLI(quartz)
    }

    /// Screenshot-only APIs. Do not use SCStreamConfiguration — that path can prompt for system audio / microphone.
    private static func captureStill(_ quartz: CGRect, size: CGSize) async -> NSImage? {
        if #available(macOS 26.0, *) {
            do {
                let config = SCScreenshotConfiguration()
                config.showsCursor = false
                let output = try await SCScreenshotManager.captureScreenshot(rect: quartz, configuration: config)
                if let cgImage = output.sdrImage {
                    return NSImage(cgImage: cgImage, size: size)
                }
            } catch {
                NSLog("[liuli] SCScreenshotConfiguration: \(error)")
            }
        }
        if #available(macOS 15.2, *) {
            do {
                let cgImage = try await SCScreenshotManager.captureImage(in: quartz)
                return NSImage(cgImage: cgImage, size: size)
            } catch {
                NSLog("[liuli] captureImage(in:): \(error)")
            }
        }
        return nil
    }

    private static func captureFiltered(_ cocoaRect: CGRect, excludingWindowNumbers: [Int]) async -> NSImage? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(cocoaRect) }) ?? NSScreen.main else {
                NSLog("[liuli] ScreenCaptureKit: no screen for rect \(cocoaRect)")
                return nil
            }
            let screenID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            guard let display = content.displays.first(where: { $0.displayID == screenID }) ?? content.displays.first else {
                NSLog("[liuli] ScreenCaptureKit: no display")
                return nil
            }
            let source = CGRect(
                x: cocoaRect.origin.x - screen.frame.origin.x,
                y: screen.frame.maxY - cocoaRect.maxY,
                width: cocoaRect.width,
                height: cocoaRect.height
            ).integral
            let exclude = content.windows.filter { excludingWindowNumbers.contains(Int($0.windowID)) }
            let filter = SCContentFilter(display: display, excludingWindows: exclude)
            if #available(macOS 26.0, *) {
                let shot = SCScreenshotConfiguration()
                shot.showsCursor = false
                shot.sourceRect = source
                let scale = max(screen.backingScaleFactor, 1)
                shot.width = max(Int((source.width * scale).rounded()), 1)
                shot.height = max(Int((source.height * scale).rounded()), 1)
                let output = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: shot)
                if let cgImage = output.sdrImage {
                    return NSImage(cgImage: cgImage, size: NSSize(width: source.width, height: source.height))
                }
            }
            let config = SCStreamConfiguration()
            config.capturesAudio = false
            if #available(macOS 15.0, *) {
                config.captureMicrophone = false
            }
            let scale = max(screen.backingScaleFactor, 1)
            config.sourceRect = source
            config.width = max(Int((source.width * scale).rounded()), 1)
            config.height = max(Int((source.height * scale).rounded()), 1)
            config.showsCursor = false
            config.captureResolution = .best
            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return NSImage(cgImage: cgImage, size: NSSize(width: source.width, height: source.height))
        } catch {
            NSLog("[liuli] ScreenCaptureKit: \(error)")
            return nil
        }
    }

    static func jpegBase64(_ image: NSImage, maxEdge: CGFloat = 1600, quality: CGFloat = 0.82) -> String? {
        let resized = resize(image, maxEdge: maxEdge) ?? image
        let cgImage = resized.cgImage(forProposedRect: nil, context: nil, hints: nil)
            ?? resized.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.cgImage }
        guard let cgImage else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
        else { return nil }
        return data.base64EncodedString()
    }

    private static func cocoaToQuartz(_ rect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height
            ?? NSScreen.main?.frame.height
            ?? 0
        return CGRect(
            x: rect.origin.x,
            y: primaryHeight - rect.origin.y - rect.height,
            width: rect.width,
            height: rect.height
        )
    }

    private static func screencaptureCLI(_ quartzRect: CGRect) -> NSImage? {
        let url = FileManager.default.temporaryDirectory.appending(path: "liuli-capture.png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = [
            "-x",
            "-R",
            "\(Int(quartzRect.origin.x)),\(Int(quartzRect.origin.y)),\(Int(quartzRect.width)),\(Int(quartzRect.height))",
            url.path,
        ]
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                NSLog("[liuli] screencapture exit \(process.terminationStatus)")
                return nil
            }
            return NSImage(contentsOf: url)
        } catch {
            NSLog("[liuli] screencapture: \(error)")
            return nil
        }
    }

    private static func resize(_ image: NSImage, maxEdge: CGFloat) -> NSImage? {
        let size = image.size
        let longest = max(size.width, size.height)
        if longest <= maxEdge { return image }
        let scale = maxEdge / longest
        let newSize = NSSize(width: size.width * scale, height: size.height * scale)
        let scaled = NSImage(size: newSize)
        scaled.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: newSize))
        scaled.unlockFocus()
        return scaled
    }
}

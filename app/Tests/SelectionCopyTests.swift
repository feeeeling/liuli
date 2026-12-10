import AppKit
@testable import ClipboardMac
import Foundation
import Testing

@MainActor @Test func selectionCopyCapturesDelayedAppCopyAndRestoresRichClipboard() async throws {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("liuli-selection-delayed-\(UUID())"))
    defer { pasteboard.releaseGlobally() }

    let original = NSPasteboardItem()
    original.setString("original clipboard text", forType: .string)
    original.setString("<b>original clipboard text</b>", forType: .html)
    pasteboard.clearContents()
    #expect(pasteboard.writeObjects([original]))

    let captured = await PasteboardSelectionCopy.capture(
        pasteboard: pasteboard,
        timeout: .milliseconds(400),
        pollInterval: .milliseconds(10),
        postCopy: {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(130))
                pasteboard.clearContents()
                pasteboard.setString("Cursor selected text", forType: .string)
            }
        }
    )

    #expect(captured == "Cursor selected text")
    #expect(pasteboard.string(forType: .string) == "original clipboard text")
    #expect(pasteboard.string(forType: .html) == "<b>original clipboard text</b>")
}

@MainActor @Test func selectionCopyWaitsForModifiersBeforePostingCopy() async throws {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("liuli-selection-mod-\(UUID())"))
    defer { pasteboard.releaseGlobally() }

    var checks = 0
    var modifiersWereReleasedWhenCopying = false
    let captured = await PasteboardSelectionCopy.capture(
        pasteboard: pasteboard,
        timeout: .milliseconds(300),
        pollInterval: .milliseconds(10),
        waitForRelease: {
            await PasteboardSelectionCopy.waitUntilReleased(
                timeout: .milliseconds(300),
                pollInterval: .milliseconds(10)
            ) {
                checks += 1
                return checks < 4
            }
        },
        postCopy: {
            modifiersWereReleasedWhenCopying = checks >= 4
            pasteboard.clearContents()
            pasteboard.setString("Clean Cmd+C selection", forType: .string)
        }
    )

    #expect(modifiersWereReleasedWhenCopying)
    #expect(captured == "Clean Cmd+C selection")
    #expect(pasteboard.string(forType: .string) == nil)
}

@MainActor @Test func selectionCopyNeverFallsBackToStaleClipboard() async throws {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("liuli-selection-empty-\(UUID())"))
    defer { pasteboard.releaseGlobally() }

    pasteboard.clearContents()
    pasteboard.setString("manually copied earlier", forType: .string)

    let captured = await PasteboardSelectionCopy.capture(
        pasteboard: pasteboard,
        timeout: .milliseconds(80),
        pollInterval: .milliseconds(10),
        postCopy: {}
    )

    #expect(captured == nil)
    #expect(pasteboard.string(forType: .string) == "manually copied earlier")
}

@MainActor @Test func selectionCopyAbortsIfFrontmostAppChanges() async throws {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("liuli-selection-abort-\(UUID())"))
    defer { pasteboard.releaseGlobally() }

    var posted = false
    let captured = await PasteboardSelectionCopy.capture(
        pasteboard: pasteboard,
        timeout: .milliseconds(100),
        pollInterval: .milliseconds(10),
        canContinue: { false },
        postCopy: {
            posted = true
            pasteboard.clearContents()
            pasteboard.setString("should not happen", forType: .string)
        }
    )

    #expect(!posted)
    #expect(captured == nil)
}

@MainActor @Test func selectionCopyRestoresClipboardWhenAppCopiesNonText() async throws {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("liuli-selection-nontext-\(UUID())"))
    defer { pasteboard.releaseGlobally() }

    pasteboard.clearContents()
    pasteboard.setString("keep me", forType: .string)

    let captured = await PasteboardSelectionCopy.capture(
        pasteboard: pasteboard,
        timeout: .milliseconds(80),
        pollInterval: .milliseconds(10),
        postCopy: {
            pasteboard.clearContents()
            pasteboard.setData(Data([0x89, 0x50, 0x4E, 0x47]), forType: .png)
        }
    )

    #expect(captured == nil)
    #expect(pasteboard.string(forType: .string) == "keep me")
}

import ApplicationServices
import AppKit
import CoreGraphics
import UserNotifications

enum Permissions {
    nonisolated(unsafe) private static var didPromptAccessibility = false

    static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? "app.liuli.desktop"
    }

    static var bundlePath: String {
        Bundle.main.bundlePath
    }

    static var accessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    static func promptAccessibility(force: Bool = false) {
        if AXIsProcessTrusted() { return }
        guard force || !didPromptAccessibility else { return }
        didPromptAccessibility = true
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    @discardableResult
    static func resetTCC(service: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", service, bundleIdentifier]
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            NSLog("[liuli] tccutil reset \(service) failed: \(error)")
            return false
        }
    }

    static func resetAndPromptAccessibility() {
        resetTCC(service: "Accessibility")
        didPromptAccessibility = false
        promptAccessibility(force: true)
        openAccessibilitySettings()
    }

    static func resetAndOpenScreenRecording() {
        resetTCC(service: "ScreenCapture")
        _ = CGRequestScreenCaptureAccess()
        openScreenRecordingSettings()
    }

    static var screenRecordingTrusted: Bool {
        CGPreflightScreenCaptureAccess()
    }

    static var isBundledApp: Bool {
        Bundle.main.bundleIdentifier == "app.liuli.desktop"
    }

    static func requestNotifications() {
        guard isBundledApp else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    static func openScreenRecordingSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    private static func open(_ spec: String) {
        if let url = URL(string: spec) {
            NSWorkspace.shared.open(url)
        }
    }
}

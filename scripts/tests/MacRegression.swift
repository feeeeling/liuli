import AppKit
import Foundation

enum Failure: Error { case unexpectedSuccess, mismatch(String) }

@MainActor
func expectFailure(_ operation: () async throws -> Void) async throws {
    do { try await operation() } catch is DaemonError { return }
    throw Failure.unexpectedSuccess
}

func check(_ condition: Bool, _ description: String) throws {
    if !condition { throw Failure.mismatch(description) }
}

@main
struct MacRegression {
    @MainActor
    static func main() async throws {
        let temp = URL(fileURLWithPath: CommandLine.arguments[1])
        if CommandLine.arguments.last == "occupied" {
            await DaemonProcess.restart()
            defer { DaemonProcess.stop() }
            try await expectFailure { _ = try await DaemonClient.shared.health() }
            print("Occupied daemon port rejected OK")
            return
        }
        if CommandLine.arguments.last == "custom" {
            await DaemonProcess.ensureStarted()
            defer { DaemonProcess.stop() }
            for _ in 0..<3 {
                let current = try await DaemonClient.shared.health()
                try check(current.provider == ProcessInfo.processInfo.environment["LIULI_PORT"], "custom port")
                await DaemonProcess.restart()
            }
            try check(try await DaemonClient.shared.health().model == "fixture", "repeated restart")
            print("Custom port and repeated restarts OK")
            return
        }
        let store = HistoryStore(directory: temp)
        let entries = (1...201).map {
            HistoryEntry(id: String($0), timestamp: Date(), mode: .translate,
                         source: "source", result: "result", targetLang: "zh")
        }
        let file = temp.appending(path: "history.jsonl")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let archive = try entries.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        try archive.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        let ids = entries.suffix(40).reversed().map(\.id)
        try check(store.load().map(\.id) == ids, "legacy migration order")
        try check(try String(contentsOf: file, encoding: .utf8).split(separator: "\n").count == 40, "disk limit")
        try store.save(Array(entries.reversed()))
        try check(HistoryStore(directory: temp).load().map(\.id) == ids, "restart")
        let protected = temp.appending(path: "protected")
        let locked = HistoryStore(directory: protected)
        try locked.save([entries[0]])
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: protected.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: protected.path) }
        do {
            try locked.clear()
            throw Failure.unexpectedSuccess
        } catch is CocoaError {}
        try check(locked.load().count == 1, "failed clear preserves history")
        try store.clear()
        try store.clear()
        try check(store.load().isEmpty, "clear")
        print("History migration, retention and clear OK")

        let board = NSPasteboard(name: .init("liuli-test-\(UUID())"))
        defer { board.releaseGlobally() }
        var before = OCRCopy(board)
        board.clearContents()
        board.setString("user", forType: .string)
        try check(!before.publish("draft") && !before.publish("final"), "copy during local OCR")
        var after = OCRCopy(board)
        try check(after.publish("draft"), "draft")
        board.clearContents()
        board.setString("draft", forType: .string)
        try check(!after.publish("final"), "user recopied identical text")
        var normal = OCRCopy(board)
        try check(normal.publish("draft") && normal.publish("final"), "normal refinement")
        print("OCR clipboard ownership OK")

        let client = DaemonClient()
        await client.connect(to: URL(string: CommandLine.arguments[2])!, token: "fake")
        func request(_ value: String) -> DaemonClient.TaskRequest {
            .init(id: "test", mode: .translate, text: value, targetLang: "zh")
        }
        for mode in ["truncated", "invalid", "error", "empty"] {
            try await expectFailure { _ = try await client.completedText(request(mode)) }
        }
        try check(try await client.completedText(request("good")) == "你好", "complete task")
        for provider in ["truncated", "mismatch"] {
            try await expectFailure {
                try await client.login(providerId: provider, type: .oauth, apiKey: "ignored") { _ in }
            }
        }
        try await client.login(providerId: "good", type: .oauth, apiKey: "ignored") { _ in }
        try await expectFailure { try await client.logout(providerId: "fake") }
        try await expectFailure { try await client.answerPrompt(id: "expired", value: "test") }
        print("SSE, OAuth and account errors OK")

        await DaemonProcess.ensureStarted()
        defer { DaemonProcess.stop() }
        try check(try await DaemonClient.shared.health().model == "fixture", "daemon startup")
        await DaemonProcess.restart()
        try check(try await DaemonClient.shared.health().model == "fixture", "daemon restart")
        print("Daemon lifecycle OK")
    }
}

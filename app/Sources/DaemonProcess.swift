import Darwin
import Foundation

@MainActor
enum DaemonProcess {
    private static var process: Process?
    private static var generation = 0

    static func ensureStarted() async {
        if process?.isRunning == true { return }
        await restart()
    }

    static func stop() {
        generation += 1
        if let child = process, child.isRunning { child.terminate() }
        process = nil
    }

    static func restart() async {
        stop()
        let attempt = generation
        let client = DaemonClient.shared
        let env = ProcessInfo.processInfo.environment
        await client.disconnect()
        guard generation == attempt else { return }
        if let external = env["LIULI_URL"], let url = URL(string: external) {
            await client.connect(to: url, token: env["LIULI_TOKEN"] ?? "")
            return
        }
        let token = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appending(path: "Liuli-\(UUID())")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700])
        } catch { return }
        defer { try? FileManager.default.removeItem(at: directory) }
        let ready = directory.appending(path: "port")
        launch(token: token, ready: ready)
        guard let child = process else { return }
        for _ in 0 ..< 300 {
            guard generation == attempt, child.isRunning else { return }
            if let line = try? String(contentsOf: ready, encoding: .utf8), line.hasSuffix("\n"),
               let port = UInt16(line.dropLast()), port > 0,
               let url = URL(string: "http://127.0.0.1:\(port)") {
                await client.connect(to: url, token: token)
                if (try? await client.health()) != nil { return }
            }
            if Task.isCancelled { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if generation == attempt {
            stop()
            await client.disconnect()
        }
    }

    private static func launch(token: String, ready: URL) {
        guard let node = NodeLocator.nodeURL(),
              let daemonDir = NodeLocator.daemonDirectory()
        else { return }

        let bundled = daemonDir.appending(path: "index.mjs")
        let distBundled = daemonDir.appending(path: "dist/index.mjs")
        let tsx = daemonDir.appending(path: "node_modules/.bin/tsx")
        let entry = daemonDir.appending(path: "src/index.ts")

        let child = Process()
        child.executableURL = node
        // Prefer TypeScript when present so `make dev` (symlink to source) picks up
        // daemon edits. Packaged builds only ship index.mjs.
        if FileManager.default.fileExists(atPath: tsx.path),
           FileManager.default.fileExists(atPath: entry.path)
        {
            child.arguments = [tsx.path, entry.path]
        } else if FileManager.default.fileExists(atPath: bundled.path) {
            child.arguments = [bundled.path]
        } else if FileManager.default.fileExists(atPath: distBundled.path) {
            child.arguments = [distBundled.path]
        } else {
            return
        }
        child.currentDirectoryURL = daemonDir
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = NodeLocator.expandedPATH()
        env["LIULI_TOKEN"] = token
        env["LIULI_PORT"] = env["LIULI_PORT"] ?? "0"
        env["LIULI_READY_FILE"] = ready.path
        env["NODE_USE_ENV_PROXY"] = "1"
        env["NO_PROXY"] = env["NO_PROXY"] ?? "127.0.0.1,localhost,::1"
        env["PI_CODING_AGENT_DIR"] = resolveAgentDirectory(environment: env)
        for (key, value) in ProxyDiscovery.environment() {
            if env[key] == nil || env[key]?.isEmpty == true {
                env[key] = value
            }
        }
        child.environment = env
        let logs = env["LIULI_LOG_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
                .appending(path: "Logs/Liuli")
        if let logs {
            try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            let file = logs.appending(path: "daemon.log")
            FileManager.default.createFile(atPath: file.path, contents: nil)
            let handle = try? FileHandle(forWritingTo: file)
            child.standardOutput = handle
            child.standardError = handle
        }
        do {
            try child.run()
            process = child
        } catch {
            NSLog("[liuli] failed to start daemon: \(error)")
        }
    }

    static func resolveAgentDirectory(environment: [String: String]) -> String {
        if let custom = environment["PI_CODING_AGENT_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty
        {
            return custom
        }
        let fm = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let target = home.appending(path: ".liuli/agent", directoryHint: .isDirectory)
        let legacy = home.appending(path: ".pi/agent", directoryHint: .isDirectory)
        try? fm.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for fileName in ["auth.json", "models.json", "settings.json"] {
            let dst = target.appending(path: fileName)
            let src = legacy.appending(path: fileName)
            if !fm.fileExists(atPath: dst.path), fm.fileExists(atPath: src.path) {
                try? fm.copyItem(at: src, to: dst)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dst.path)
            }
        }
        return target.path
    }
}

enum NodeLocator {
    static func nodeURL() -> URL? {
        let bundled = Bundle.main.resourceURL?
            .appending(path: "runtime/node")
        if let bundled, FileManager.default.isExecutableFile(atPath: bundled.path) {
            return bundled
        }
        for dir in expandedPATH().split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(dir)).appending(path: "node")
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    static func daemonDirectory() -> URL? {
        if let env = ProcessInfo.processInfo.environment["LIULI_DAEMON_DIR"] {
            return URL(fileURLWithPath: env)
        }
        let fm = FileManager.default
        let resources = Bundle.main.resourceURL?.appending(path: "daemon")
        if let resources, fm.fileExists(atPath: resources.appending(path: "index.mjs").path)
            || fm.fileExists(atPath: resources.appending(path: "src/index.ts").path)
        {
            return resources
        }
        let exec = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
        let relatives = [
            exec.deletingLastPathComponent().appending(path: "../daemon"),
            exec.deletingLastPathComponent().appending(path: "../../daemon"),
            exec.deletingLastPathComponent().appending(path: "../../../daemon"),
            URL(fileURLWithPath: fm.currentDirectoryPath).appending(path: "daemon"),
            URL(fileURLWithPath: fm.currentDirectoryPath).appending(path: "../daemon"),
        ]
        for url in relatives {
            let resolved = url.standardizedFileURL
            if fm.fileExists(atPath: resolved.appending(path: "src/index.ts").path) {
                return resolved
            }
        }
        return nil
    }

    static func expandedPATH() -> String {
        let home = NSHomeDirectory()
        var parts = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        var extras = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.local/share/fnm/aliases/default/bin",
        ]
        let versionsRoot = URL(fileURLWithPath: "\(home)/.local/share/fnm/node-versions")
        if let versions = try? FileManager.default.contentsOfDirectory(
            at: versionsRoot,
            includingPropertiesForKeys: nil
        ) {
            for version in versions {
                extras.append(version.appending(path: "installation/bin").path)
            }
        }
        parts.append(contentsOf: extras)
        var seen = Set<String>()
        return parts.filter { seen.insert($0).inserted }.joined(separator: ":")
    }
}

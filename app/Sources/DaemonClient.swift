import Foundation

struct DaemonHealth: Decodable, Sendable {
    var ok: Bool
    var model: String?
    var provider: String?
    var vision: Bool?
    var error: String?
}

struct ProvidersResponse: Decodable {
    var providers: [ProviderInfo]
}

struct ModelsResponse: Decodable {
    var current: String?
    var warning: String?
    var models: [ModelInfo]
}

enum DaemonError: LocalizedError {
    case unreachable
    case http(Int)
    case server(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .unreachable: "无法连接守护进程"
        case .http(let code): "守护进程返回 HTTP \(code)"
        case .server(let message): message
        case .invalidResponse: "守护进程响应无效"
        }
    }
}

actor DaemonClient {
    static let shared = DaemonClient()

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 300
        config.timeoutIntervalForResource = 600
        config.httpMaximumConnectionsPerHost = 4
        config.connectionProxyDictionary = [
            "HTTPEnable": 0,
            "HTTPSEnable": 0,
            "SOCKSEnable": 0,
        ]
        return URLSession(configuration: config)
    }()

    struct TaskRequest: Encodable {
        var id: String
        var mode: TaskMode
        var action: String = "task"
        var keepSession: Bool = false
        var conversationId: String?
        var text: String?
        var context: String?
        var reading: String?
        var wikiRoot: String?
        var wikiRoots: [String]?
        var defaultWikiRoot: String?
        var includeVocab: Bool = false
        var noCache: Bool = false
        var imageBase64: String?
        var mimeType: String?
        var targetLang: String
    }

    struct WikiCapturePayload: Encodable {
        var term: String?
        var content: String
        var context: String?
        var reading: String?
        var wikiRoots: [String]?
        var defaultWikiRoot: String?
        var targetLang: String
    }

    private var token = ""
    private var endpoint: URL?

    func connect(to url: URL, token: String) {
        endpoint = url
        self.token = token
    }

    func disconnect() {
        endpoint = nil
        token = ""
    }

    private func requestFor(_ path: String) throws -> URLRequest {
        guard let endpoint else { throw DaemonError.unreachable }
        return URLRequest(url: endpoint.appending(path: path))
    }

    private func sendChecked(_ request: URLRequest) async throws {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DaemonError.invalidResponse }
        guard (200 ..< 300).contains(http.statusCode) else {
            if let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String {
                throw DaemonError.server(message)
            }
            throw DaemonError.http(http.statusCode)
        }
    }

    private func applyAuth(_ request: inout URLRequest) {
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
    }

    func health() async throws -> DaemonHealth {
        var request = try requestFor("/health")
        request.timeoutInterval = 2
        applyAuth(&request)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw DaemonError.unreachable
        }
        return try decode(DaemonHealth.self, from: data)
    }

    func providers() async throws -> [ProviderInfo] {
        var request = try requestFor("/v1/providers")
        request.timeoutInterval = 8
        applyAuth(&request)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw DaemonError.unreachable
        }
        return try decode(ProvidersResponse.self, from: data).providers
    }

    func models() async throws -> ModelsResponse {
        var request = try requestFor("/v1/models")
        request.timeoutInterval = 20
        applyAuth(&request)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw DaemonError.unreachable
        }
        return try decode(ModelsResponse.self, from: data)
    }

    func setModel(_ id: String) async throws -> DaemonHealth {
        var request = try requestFor("/v1/model")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["id": id])
        request.timeoutInterval = 15
        applyAuth(&request)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            throw DaemonError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return try decode(DaemonHealth.self, from: data)
    }

    func logout(providerId: String) async throws {
        var request = try requestFor("/v1/auth/logout")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["providerId": providerId])
        request.timeoutInterval = 10
        applyAuth(&request)
        try await sendChecked(request)
    }

    func answerPrompt(id: String, value: String) async throws {
        var request = try requestFor("/v1/auth/answer")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["id": id, "value": value])
        request.timeoutInterval = 5
        applyAuth(&request)
        try await sendChecked(request)
    }

    func cancelLogin() async {
        guard var request = try? requestFor("/v1/auth/cancel") else { return }
        request.httpMethod = "POST"
        request.timeoutInterval = 2
        applyAuth(&request)
        _ = try? await session.data(for: request)
    }

    func abort() async {
        guard var request = try? requestFor("/v1/abort") else { return }
        request.httpMethod = "POST"
        request.timeoutInterval = 2
        applyAuth(&request)
        _ = try? await session.data(for: request)
    }

    func captureWiki(_ payload: WikiCapturePayload) async throws -> WikiCaptureResponse {
        var request = try requestFor("/v1/wiki/capture")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(payload)
        request.timeoutInterval = 60
        applyAuth(&request)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DaemonError.invalidResponse }
        guard (200 ..< 300).contains(http.statusCode) else {
            if let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String {
                throw DaemonError.server(message)
            }
            throw DaemonError.http(http.statusCode)
        }
        return try decode(WikiCaptureResponse.self, from: data)
    }

    func completedText(_ task: TaskRequest) async throws -> String {
        try await stream(task) { _ in }
    }

    @discardableResult
    func stream(
        _ task: TaskRequest,
        onVocab: (@Sendable ([VocabItem]) async -> Void)? = nil,
        onWikiRefs: (@Sendable ([WikiRefItem]) async -> Void)? = nil,
        onDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> String {
        var request = try requestFor("/v1/task")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        var payload: [String: Any] = [
            "id": task.id,
            "mode": task.mode.rawValue,
            "action": task.action,
            "keepSession": task.keepSession,
            "includeVocab": task.includeVocab,
            "noCache": task.noCache,
            "targetLang": task.targetLang,
        ]
        if let id = task.conversationId { payload["conversationId"] = id }
        if let text = task.text { payload["text"] = text }
        if let context = task.context { payload["context"] = context }
        if let reading = task.reading { payload["reading"] = reading }
        if let wikiRoot = task.wikiRoot { payload["wikiRoot"] = wikiRoot }
        if let wikiRoots = task.wikiRoots, !wikiRoots.isEmpty { payload["wikiRoots"] = wikiRoots }
        if let defaultWiki = task.defaultWikiRoot, !defaultWiki.isEmpty { payload["defaultWikiRoot"] = defaultWiki }
        if let image = task.imageBase64 { payload["imageBase64"] = image }
        if let mime = task.mimeType { payload["mimeType"] = mime }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        request.timeoutInterval = 120
        applyAuth(&request)

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw DaemonError.invalidResponse }
        if !(200 ..< 300).contains(http.statusCode) {
            throw await daemonHTTPError(status: http.statusCode, bytes: bytes)
        }
        var assembled = ""
        try await consumeSSE(bytes) { event, json in
            switch event {
            case "delta":
                if let text = json["text"] as? String, !text.isEmpty {
                    assembled += text
                    await onDelta(text)
                }
            case "vocab":
                if let onVocab,
                   let itemsObj = json["items"],
                   let data = try? JSONSerialization.data(withJSONObject: itemsObj),
                   let items = try? JSONDecoder().decode([VocabItem].self, from: data)
                {
                    await onVocab(items)
                }
            case "wiki_refs":
                if let onWikiRefs,
                   let refsObj = json["refs"],
                   let data = try? JSONSerialization.data(withJSONObject: refsObj),
                   let refs = try? JSONDecoder().decode([WikiRefItem].self, from: data)
                {
                    await onWikiRefs(refs)
                }
            case "done":
                guard let text = json["text"] as? String else {
                    throw DaemonError.invalidResponse
                }
                if text.hasPrefix(assembled) {
                    if text != assembled {
                        await onDelta(String(text.dropFirst(assembled.count)))
                    }
                }
                assembled = text
            case "error":
                throw DaemonError.server((json["message"] as? String) ?? "daemon error")
            default:
                break
            }
        }
        return assembled
    }

    func login(
        providerId: String,
        type: AuthKind,
        apiKey: String?,
        onEvent: @escaping @Sendable (LoginSSEEvent) async throws -> Void
    ) async throws {
        var request = try requestFor("/v1/auth/login")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        var body: [String: String] = [
            "providerId": providerId,
            "type": type.rawValue,
        ]
        if type == .apiKey, let apiKey { body["apiKey"] = apiKey }
        request.httpBody = try JSONEncoder().encode(body)
        request.timeoutInterval = 600
        applyAuth(&request)

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw DaemonError.invalidResponse }
        if !(200 ..< 300).contains(http.statusCode) {
            throw DaemonError.http(http.statusCode)
        }
        try await consumeSSE(bytes) { event, json in
            if event == "error" {
                throw DaemonError.server((json["message"] as? String) ?? "login failed")
            }
            if event == "done", json["providerId"] as? String != providerId {
                throw DaemonError.invalidResponse
            }
            try await onEvent(LoginSSEEvent.parse(event: event, json: json))
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            let snippet = String(data: data.prefix(200), encoding: .utf8) ?? "binary"
            throw DaemonError.server("守护进程返回了无法解析的数据：\(snippet)")
        }
    }

    private func consumeSSE(
        _ bytes: URLSession.AsyncBytes,
        handle: (String, [String: Any]) async throws -> Void
    ) async throws {
        var event = "message"
        var dataLines: [String] = []
        var completed = false

        func dispatch(_ pending: (String, String), on client: isolated DaemonClient) async throws {
            let (name, body) = pending
            guard !completed, let json = sseJSONObject(body) else { throw DaemonError.invalidResponse }
            try await handle(name, json)
            completed = name == "done"
        }

        func takePending() -> (String, String)? {
            guard !dataLines.isEmpty else {
                event = "message"
                return nil
            }
            let pending = dataLines.joined(separator: "\n")
            dataLines.removeAll()
            let currentEvent = event
            event = "message"
            return (currentEvent, pending)
        }

        func feedLine(_ line: String) -> (String, String)? {
            if line.hasPrefix("event:") {
                let pending = dataLines.isEmpty ? nil : takePending()
                event = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                return pending
            } else if line.hasPrefix("data:") {
                dataLines.append(line.dropFirst(5).trimmingCharacters(in: .whitespaces))
                return nil
            } else if line.isEmpty || line.allSatisfy(\.isWhitespace) {
                return takePending()
            }
            return nil
        }

        var lineBytes: [UInt8] = []
        lineBytes.reserveCapacity(256)
        for try await byte in bytes {
            try Task.checkCancellation()
            if byte == 0x0A {
                if lineBytes.last == 0x0D {
                    lineBytes.removeLast()
                }
                let line = String(decoding: lineBytes, as: UTF8.self)
                lineBytes.removeAll(keepingCapacity: true)
                if let pending = feedLine(line) { try await dispatch(pending, on: self) }
            } else {
                lineBytes.append(byte)
            }
        }
        if !lineBytes.isEmpty {
            if lineBytes.last == 0x0D {
                lineBytes.removeLast()
            }
            let line = String(decoding: lineBytes, as: UTF8.self)
            if let pending = feedLine(line) { try await dispatch(pending, on: self) }
        }
        if let pending = takePending() { try await dispatch(pending, on: self) }
        try Task.checkCancellation()
        guard completed else { throw DaemonError.server("连接已中断，请重试") }
    }
}

private func daemonHTTPError(status: Int, bytes: URLSession.AsyncBytes) async -> DaemonError {
    var body = ""
    do {
        for try await line in bytes.lines {
            body += line
            if body.count > 800 { break }
        }
    } catch {
        return .http(status)
    }
    if let data = body.data(using: .utf8),
       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    {
        let message = (json["error"] as? String) ?? (json["message"] as? String)
        if let message, !message.isEmpty {
            return .server(message)
        }
    }
    let snippet = body.trimmingCharacters(in: .whitespacesAndNewlines)
    if !snippet.isEmpty {
        return .server("HTTP \(status)：\(snippet.prefix(200))")
    }
    return .http(status)
}

private func sseJSONObject(_ raw: String) -> [String: Any]? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let payload = trimmed.data(using: .utf8) else { return nil }
    return (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any]
}

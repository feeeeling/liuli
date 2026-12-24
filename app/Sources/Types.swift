import Foundation

enum TaskMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case translate
    case ocr
    case ocrTranslate = "ocr-translate"
    case latex

    var id: String { rawValue }

    var title: String {
        switch self {
        case .translate: "翻译"
        case .ocr: "OCR"
        case .ocrTranslate: "图译"
        case .latex: "LaTeX"
        }
    }
}

enum TargetLang: String, CaseIterable, Identifiable, Sendable {
    case auto
    case zh
    case en
    case ja
    case ko
    case fr
    case de
    case zhTW = "zh-TW"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: "自动"
        case .zh: "简体中文"
        case .en: "English"
        case .ja: "日本語"
        case .ko: "한국어"
        case .fr: "Français"
        case .de: "Deutsch"
        case .zhTW: "繁體中文"
        }
    }
}

enum AuthKind: String, Codable, Sendable {
    case apiKey = "api_key"
    case oauth

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AuthKind(rawValue: raw) ?? .apiKey
    }
}

struct ProviderInfo: Codable, Identifiable, Sendable {
    var id: String
    var name: String
    var authTypes: [AuthKind]
    var configured: Bool
    var source: String?
    var loginLabel: String?
}

struct ModelInfo: Codable, Identifiable, Sendable {
    var id: String
    var provider: String
    var name: String
    var vision: Bool

    var qualifiedID: String { "\(provider)/\(id)" }
}

struct LoginPrompt: Identifiable, Sendable {
    var id: String
    var type: String
    var message: String
    var placeholder: String?
    var options: [LoginOption]
}

struct LoginOption: Identifiable, Sendable {
    var id: String
    var label: String
    var description: String?
}

struct LoginLink: Identifiable, Sendable {
    var id: String { url }
    var label: String
    var url: String
}

struct LoginSSEEvent: Sendable {
    var event: String
    var url: String?
    var instructions: String?
    var message: String?
    var userCode: String?
    var verificationUri: String?
    var links: [LoginLink]
    var prompt: LoginPrompt?

    static func parse(event: String, json: [String: Any]) -> LoginSSEEvent {
        let options = (json["options"] as? [[String: Any]] ?? []).compactMap { item -> LoginOption? in
            guard let id = item["id"] as? String, let label = item["label"] as? String else { return nil }
            return LoginOption(id: id, label: label, description: item["description"] as? String)
        }
        let links = (json["links"] as? [[String: Any]] ?? []).compactMap { item -> LoginLink? in
            guard let url = item["url"] as? String, !url.isEmpty else { return nil }
            let label = (item["label"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? url
            return LoginLink(label: label, url: url)
        }
        let prompt: LoginPrompt? = event == "prompt"
            ? LoginPrompt(
                id: json["id"] as? String ?? UUID().uuidString,
                type: json["type"] as? String ?? "text",
                message: json["message"] as? String ?? "",
                placeholder: json["placeholder"] as? String,
                options: options
            )
            : nil
        return LoginSSEEvent(
            event: event,
            url: json["url"] as? String,
            instructions: json["instructions"] as? String,
            message: json["message"] as? String,
            userCode: json["userCode"] as? String,
            verificationUri: json["verificationUri"] as? String,
            links: links,
            prompt: prompt
        )
    }
}

struct HistoryEntry: Codable, Identifiable, Sendable {
    var id: String
    var timestamp: Date
    var mode: TaskMode
    var source: String
    var result: String
    var targetLang: String
}

struct FollowUpMessage: Identifiable, Equatable, Sendable {
    enum Role: String, Sendable {
        case user
        case assistant
    }

    var id: String
    var role: Role
    var text: String
    var wikiRefs: [WikiRefItem] = []
}

enum PanelFontScale: String, CaseIterable, Identifiable, Codable, Sendable {
    case compact
    case standard
    case comfortable

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact: "紧凑"
        case .standard: "标准"
        case .comfortable: "舒适"
        }
    }

    var delta: CGFloat {
        switch self {
        case .compact: -1.5
        case .standard: 0
        case .comfortable: 1.5
        }
    }
}

struct VocabItem: Codable, Identifiable, Equatable, Sendable {
    var id: String { source.lowercased() }
    var source: String
    var target: String?
    var phonetic: String?
    var pos: [String]?
    var contextMeaning: String?
    var example: String?
    var exampleTranslation: String?
}

struct WikiRefItem: Codable, Identifiable, Equatable, Sendable {
    var id: String { fullPath.isEmpty ? "\(vault):\(path)" : fullPath }
    var vault: String
    var path: String
    var fullPath: String
    var title: String
}

struct WikiCaptureResponse: Codable, Sendable {
    var ok: Bool
    var action: String
    var vault: String
    var path: String
    var fullPath: String
    var title: String
    var summary: String
}

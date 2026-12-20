import AVFoundation
import Foundation
import NaturalLanguage
import Observation

@MainActor
@Observable
final class SpeechController: NSObject {
    var speakingTag: String?
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var delegateProxy: DelegateProxy?

    override init() {
        super.init()
        let proxy = DelegateProxy { [weak self] in
            Task { @MainActor in
                self?.speakingTag = nil
            }
        }
        delegateProxy = proxy
        synthesizer.delegate = proxy
    }

    func toggleSpeak(_ rawText: String, tag: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if speakingTag == tag && synthesizer.isSpeaking {
            stop()
            return
        }
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: String(text.prefix(1500)))
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        if let lang = Self.detectBCP47(text),
           let voice = AVSpeechSynthesisVoice(language: lang)
        {
            utterance.voice = voice
        }
        speakingTag = tag
        synthesizer.speak(utterance)
    }

    func stop() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        speakingTag = nil
    }

    private static func detectBCP47(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let dominant = recognizer.dominantLanguage else {
            return text.range(of: "\\p{Han}", options: .regularExpression) != nil ? "zh-CN" : "en-US"
        }
        switch dominant {
        case .simplifiedChinese: return "zh-CN"
        case .traditionalChinese: return "zh-TW"
        case .japanese: return "ja-JP"
        case .korean: return "ko-KR"
        case .french: return "fr-FR"
        case .german: return "de-DE"
        case .spanish: return "es-ES"
        case .english: return "en-US"
        default: return dominant.rawValue
        }
    }
}

private final class DelegateProxy: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private let onFinish: @Sendable () -> Void

    init(onFinish: @escaping @Sendable () -> Void) {
        self.onFinish = onFinish
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        onFinish()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        onFinish()
    }
}

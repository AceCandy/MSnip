import AVFoundation
import CoreServices
import Foundation
import MSnipCore
import NaturalLanguage

/// 零依赖 macOS 系统内建词典查询（`DCSCopyTextDefinition`）与原生语音朗读（`AVSpeechSynthesizer`）
enum SystemDictionaryLookup {
    /// 后台线程查询系统内建词典（牛津英汉/美式/现代汉语等系统已启用词典），不阻塞主线程 UI
    static func lookupOffMain(_ raw: String) async -> SystemDictionaryEntry? {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TextTranslationPipeline.isLikelyDictionaryQuery(query) else { return nil }
        return await Task.detached(priority: .userInitiated) {
            let ns = query as NSString
            guard let unmanaged = DCSCopyTextDefinition(nil, ns, CFRangeMake(0, ns.length)) else {
                return nil
            }
            let text = unmanaged.takeRetainedValue() as String
            return TextTranslationPipeline.parseSystemDictionaryEntry(text, fallbackQuery: query)
        }.value
    }
}

/// 按需懒初始化、关窗即释放的原生语音朗读器（零包体积增量、零驻留内存）
@MainActor
final class SpeechPronouncer: NSObject, AVSpeechSynthesizerDelegate {
    private var synthesizer: AVSpeechSynthesizer?
    private var cachedRankedVoices: [String: AVSpeechSynthesisVoice] = [:]
    private var activeSpeech: (utterance: AVSpeechUtterance, ownerID: String)?
    var activeOwnerID: String? { activeSpeech?.ownerID }
    var onStateChanged: ((String?) -> Void)?
    var onDidStart: (() -> Void)?

    func toggleSpeak(text: String, ownerID: String, preferredLanguageCode: String? = nil) {
        if activeOwnerID == ownerID {
            stop()
            return
        }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        stop()
        let synth = synthesizer ?? {
            let s = AVSpeechSynthesizer()
            s.delegate = self
            synthesizer = s
            return s
        }()

        let utterance = AVSpeechUtterance(string: cleaned)
        let langID = resolveVoiceLanguage(text: cleaned, hintCode: preferredLanguageCode)
        utterance.voice = resolveBestVoice(for: langID)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        activeSpeech = (utterance, ownerID)
        onStateChanged?(ownerID)
        synth.speak(utterance)
    }

    func stop() {
        synthesizer?.stopSpeaking(at: .immediate)
        if activeSpeech != nil {
            activeSpeech = nil
            onStateChanged?(nil)
        }
    }

    /// 窗口关闭时彻底释放合成器与回调，确保零常驻内存
    func stopAndRelease() {
        synthesizer?.stopSpeaking(at: .immediate)
        synthesizer?.delegate = nil
        synthesizer = nil
        cachedRankedVoices.removeAll()
        activeSpeech = nil
        onStateChanged = nil
        onDidStart = nil
    }

    /// 优先跟随 macOS「辅助功能 › 朗读内容」系统偏好，其次自动挑选本机已安装的最高质量 Siri / 神经网络 / 增强音色
    private func resolveBestVoice(for langID: String) -> AVSpeechSynthesisVoice? {
        if let axPrefs = UserDefaults(suiteName: "com.apple.Accessibility") {
            for key in ["SpokenContentDefaultVoiceSelectionsByLanguage", "QuickSpeakDefaultVoiceByLanguage"] {
                if let prefID = SpeechVoiceSelector.preferredVoiceIdentifier(for: langID, from: axPrefs.object(forKey: key)),
                   let voice = AVSpeechSynthesisVoice(identifier: prefID),
                   SpeechVoiceSelector.isLanguageCompatible(voice.language, for: langID) {
                    return voice
                }
            }
        }
        if let cached = cachedRankedVoices[langID] {
            return cached
        }
        let candidates = AVSpeechSynthesisVoice.speechVoices().map { v in
            SpeechVoiceCandidate(
                identifier: v.identifier,
                language: v.language,
                quality: v.quality.rawValue,
                isNovelty: v.voiceTraits.contains(.isNoveltyVoice),
                isPersonal: v.voiceTraits.contains(.isPersonalVoice)
            )
        }
        let picked = SpeechVoiceSelector.bestVoiceIdentifier(for: langID, candidates: candidates)
            .flatMap { AVSpeechSynthesisVoice(identifier: $0) }
            ?? AVSpeechSynthesisVoice(language: langID)
        if let picked { cachedRankedVoices[langID] = picked }
        return picked
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.activeSpeech?.utterance === utterance else { return }
            self.onDidStart?()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finish(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finish(utterance)
    }

    // didFinish 到达时 isSpeaking 仍可能为真。按语句身份处理，避免丢掉结束事件或清空新一段的状态。
    private nonisolated func finish(_ utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.activeSpeech?.utterance === utterance else { return }
            self.activeSpeech = nil
            self.onStateChanged?(nil)
        }
    }

    private func resolveVoiceLanguage(text: String, hintCode: String?) -> String {
        if let hint = hintCode?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty, hint != "auto", hint != "auto_zh_en" {
            return bcp47ForSpeech(hint)
        }
        let sample = String(text.prefix(400))
        if let fast = TranslationTargetLang.fastDetectLanguage(sample) {
            return bcp47ForSpeech(fast)
        }
        let normalized = TranslationTargetLang.normalizedForLanguageDetection(sample)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(normalized.isEmpty ? sample : normalized)
        if let dom = recognizer.dominantLanguage, dom != .undetermined {
            switch dom {
            case .simplifiedChinese:  return "zh-CN"
            case .traditionalChinese: return "zh-TW"
            default:                  return bcp47ForSpeech(dom.rawValue)
            }
        }
        let resolved = TranslationTargetLang.resolve(target: .autoZhEn, sampleText: sample)
        return bcp47ForSpeech(resolved.sourceApple)
    }

    private func bcp47ForSpeech(_ code: String) -> String {
        switch code {
        case "zh-Hans", "zh", "wyw": return "zh-CN"
        case "zh-Hant":              return "zh-TW"
        case "yue":                  return "zh-HK"
        case "en":                   return "en-US"
        case "ja":                   return "ja-JP"
        case "ko":                   return "ko-KR"
        case "fr":                   return "fr-FR"
        case "de":                   return "de-DE"
        case "es":                   return "es-ES"
        case "ru":                   return "ru-RU"
        case "pt":                   return "pt-BR"
        case "it":                   return "it-IT"
        default:                     return code
        }
    }
}

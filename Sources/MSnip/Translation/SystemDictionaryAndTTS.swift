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

/// 按需懒初始化、关窗即释放的原生语音朗读器。
@MainActor
final class SpeechPronouncer: NSObject, AVSpeechSynthesizerDelegate {
    private var synthesizer: AVSpeechSynthesizer?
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
        guard let utterance = makeUtterance(text: cleaned, preferredLanguageCode: preferredLanguageCode) else {
            onStateChanged?(nil)
            ToastHUD.show(message: L("系统暂无该语言的朗读声音"), essential: true)
            return
        }
        let synth = synthesizer ?? {
            let s = AVSpeechSynthesizer()
            s.delegate = self
            synthesizer = s
            return s
        }()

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
        activeSpeech = nil
        onStateChanged = nil
        onDidStart = nil
    }

    /// 每次朗读都重新查询偏好和系统声音。切换、下载或移除声音后，下次点击就能生效。
    func makeUtterance(text: String, preferredLanguageCode: String?,
                       preferences: UserDefaults? = UserDefaults(suiteName: "com.apple.Accessibility")) -> AVSpeechUtterance? {
        let language = resolveVoiceLanguage(text: text, hintCode: preferredLanguageCode)
        // voice 留空时系统可能用另一种语言的全局默认声音朗读。
        guard let voice = resolveBestVoice(for: language, preferences: preferences) else { return nil }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        return utterance
    }

    private func resolveBestVoice(for langID: String, preferences: UserDefaults?) -> AVSpeechSynthesisVoice? {
        if let preferences {
            for key in ["SpokenContentDefaultVoiceSelectionsByLanguage", "QuickSpeakDefaultVoiceByLanguage"] {
                let ids = SpeechVoiceSelector.preferredVoiceIdentifiers(for: langID, from: preferences.object(forKey: key))
                for id in ids {
                    // macOS 15 查不到编号时可能返回同语种的默认声音，仍需继续尝试下一项偏好。
                    if let voice = AVSpeechSynthesisVoice(identifier: id), voice.identifier == id,
                       SpeechVoiceSelector.isLanguageCompatible(voice.language, for: langID) { return voice }
                }
            }
        }
        // 系统能为多种语言返回同一个多语音色。中文另核对地区，避免粤语和普通话串用。
        if let voice = AVSpeechSynthesisVoice(language: langID),
           !langID.hasPrefix("zh-") || SpeechVoiceSelector.isLanguageCompatible(voice.language, for: langID) {
            return voice
        }
        // 通常无需枚举音色。系统没有对应的默认声音时，才在本机同语种候选中按音质选取。
        let candidates = AVSpeechSynthesisVoice.speechVoices().map { v in
            SpeechVoiceCandidate(
                identifier: v.identifier,
                language: v.language,
                quality: v.quality.rawValue,
                isNovelty: v.voiceTraits.contains(.isNoveltyVoice),
                isPersonal: v.voiceTraits.contains(.isPersonalVoice)
            )
        }
        return SpeechVoiceSelector.bestVoiceIdentifier(for: langID, candidates: candidates)
            .flatMap { AVSpeechSynthesisVoice(identifier: $0) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        runOnMain { [weak self] in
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
        runOnMain { [weak self] in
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
        case "yue", "yue-HK", "zh-Hant-HK": return "zh-HK"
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

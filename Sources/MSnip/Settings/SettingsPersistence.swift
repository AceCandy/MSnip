import Foundation
import MSnipCore

/// 设置窗的存储边界。离屏交互测试用内存替换这些操作，避免触碰用户的配置和钥匙串。
@MainActor
final class SettingsPersistence {
    var saveApp: @MainActor (AppConfig) -> Bool = { $0.save() }
    var loadTranslation: @MainActor () -> TranslationSettingsConfig
    var loadOCR: @MainActor () -> OCRRecognitionConfig
    var loadLatex: @MainActor () -> LatexRecognitionConfig
    var saveTranslation: @MainActor (TranslationSettingsConfig) -> Bool
    var saveOCR: @MainActor (OCRRecognitionConfig, Bool, OCRRecognitionConfig?) -> Bool
    var saveLatex: @MainActor (LatexRecognitionConfig, Bool, LatexRecognitionConfig?) -> Bool
    var notify: @MainActor () -> Void
    var saveWindowSize: @MainActor (NSSize) -> Void

    init(
        loadTranslation: @escaping @MainActor () -> TranslationSettingsConfig = { TranslationService.shared.settings },
        loadOCR: @escaping @MainActor () -> OCRRecognitionConfig = { OCRRecognitionConfig.load() },
        loadLatex: @escaping @MainActor () -> LatexRecognitionConfig = { LatexRecognitionConfig.load() },
        saveTranslation: @escaping @MainActor (TranslationSettingsConfig) -> Bool = { config in TranslationService.shared.updateSettings { $0 = config } },
        saveOCR: @escaping @MainActor (OCRRecognitionConfig, Bool, OCRRecognitionConfig?) -> Bool = { $0.save(useKeychain: $1, previous: $2) },
        saveLatex: @escaping @MainActor (LatexRecognitionConfig, Bool, LatexRecognitionConfig?) -> Bool = { $0.save(useKeychain: $1, previous: $2) },
        notify: @escaping @MainActor () -> Void = { NotificationCenter.default.post(name: .msnipOCRLatexConfigChanged, object: nil) },
        saveWindowSize: @escaping @MainActor (NSSize) -> Void = { size in
            UserDefaults.standard.set(NSStringFromSize(size), forKey: TranslationSettingsWindow.savedSizeDefaultsKey)
        }
    ) {
        self.loadTranslation = loadTranslation; self.loadOCR = loadOCR; self.loadLatex = loadLatex
        self.saveTranslation = saveTranslation; self.saveOCR = saveOCR; self.saveLatex = saveLatex
        self.notify = notify; self.saveWindowSize = saveWindowSize
    }
}

extension SettingsPersistence {
    /// 服务表单只在设置中编辑。翻译窗和识字窗也能改的偏好，以本次编辑过的字段为准。
    func mergingLivePreferences(into draft: TranslationSettingsConfig,
                                basedOn saved: TranslationSettingsConfig?) -> TranslationSettingsConfig {
        guard let saved else { return draft }
        let live = loadTranslation()
        guard live != saved else { return draft }
        var next = draft
        if draft.targetLang == saved.targetLang { next.targetLang = live.targetLang }
        if draft.replaceTargetLang == saved.replaceTargetLang { next.replaceTargetLang = live.replaceTargetLang }
        if draft.autoMergeLineBreaks == saved.autoMergeLineBreaks { next.autoMergeLineBreaks = live.autoMergeLineBreaks }
        if draft.activeProfileID == saved.activeProfileID,
           live.activeProfileID == nil || draft.profiles.contains(where: { $0.id == live.activeProfileID }) {
            next.activeProfileID = live.activeProfileID
        }
        if draft.fallbackProfileID == saved.fallbackProfileID,
           live.fallbackProfileID == nil || draft.profiles.contains(where: { $0.id == live.fallbackProfileID }) {
            next.fallbackProfileID = live.fallbackProfileID
        }
        if draft.compareProfileIDs == saved.compareProfileIDs {
            next.compareProfileIDs = live.compareProfileIDs.filter { id in draft.profiles.contains { $0.id == id } }
        }
        return next
    }
}

// MARK: - 三份配置共用的凭据存储模式

extension TranslationSettingsWindow {
    @discardableResult
    func changeCredentialStorage(to keychain: Bool) -> Bool {
        guard draft.preferKeychainStorage != keychain else { return true }
        defer {
            keychainSwitch?.isOn = draft.preferKeychainStorage
            refreshSaveStatus()
        }
        // 在旧存储模式下读取所有凭据，包括从未打开过的识字页。
        reloadRecognitionConfigs()
        if !keychain {
            // 先让两份 JSON 可独立读取，再关闭钥匙串读取。途中失败仍能用旧模式打开。
            let ocrWritten = persistence.saveOCR(ocrLatex.ocrConfig, false, ocrLatex.savedOCR)
            let latexWritten = persistence.saveLatex(ocrLatex.latexConfig, false, ocrLatex.savedLatex)
            guard ocrWritten && latexWritten else {
                restoreKeychainAfterFailedMigration(ocr: ocrWritten, latex: latexWritten)
                return false
            }
        }
        draft.preferKeychainStorage = keychain
        guard persistDraft(notify: false) else {
            draft.preferKeychainStorage = !keychain
            if !keychain { restoreKeychainAfterFailedMigration(ocr: true, latex: true) }
            return false
        }
        if keychain {
            // 先允许读钥匙串，再逐个迁入。即使部分失败，尚未迁入的 JSON 仍可读取。
            ocrLatex.savedOCR = nil; ocrLatex.savedLatex = nil
            saveOCRAndLatexConfigs(notifyForTranslation: true)
            return ocrLatex.savedOCR != nil && ocrLatex.savedLatex != nil
        } else {
            ocrLatex.savedOCR = ocrLatex.ocrConfig; ocrLatex.savedLatex = ocrLatex.latexConfig
            persistence.notify()
            return true
        }
    }

    private func restoreKeychainAfterFailedMigration(ocr: Bool, latex: Bool) {
        if ocr && !persistence.saveOCR(ocrLatex.ocrConfig, true, ocrLatex.savedOCR) { ocrLatex.savedOCR = nil }
        if latex && !persistence.saveLatex(ocrLatex.latexConfig, true, ocrLatex.savedLatex) { ocrLatex.savedLatex = nil }
    }
}

import CoreGraphics
import Foundation
import MSnipCore

/// 受控返回读取不到、写入失败和清除失败。仅在本测试线程上操作。
private final class TestCredentialStore: CredentialStoring, @unchecked Sendable {
    var entries: [String: String] = [:]
    var readUnavailable = false
    var refusedWrite: String?
    var refuseDelete = false

    func readSecret(account: String) -> String? { try? checkedSecret(account: account) }
    func checkedSecret(account: String) throws -> String? {
        if readUnavailable { throw CocoaError(.fileReadNoPermission) }
        return entries[account]
    }
    func writeSecret(_ secret: String, account: String) -> Bool {
        guard refusedWrite != account else { return false }
        entries[account] = secret
        return true
    }
    func deleteSecret(account: String) -> Bool {
        guard !refuseDelete else { return false }
        entries[account] = nil
        return true
    }
}

func testStorageAndExportFailures() {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let vault = TestCredentialStore()
    let url = dir.appendingPathComponent("providers.json")
    let profile = TranslationProviderProfile.makePreset(.openAICompatible)
    let account = "translation.profile.\(profile.id.uuidString)"
    var cfg = TranslationSettingsConfig(preferKeychainStorage: true, profiles: [profile])
    cfg.profiles[0].apiKey = "fixture-key"
    vault.refusedWrite = account
    check(!cfg.save(to: url, secretStore: vault) && !FileManager.default.fileExists(atPath: url.path),
          "钥匙串拒绝写入时不能回落到明文 JSON")
    vault.refusedWrite = nil
    check(cfg.save(to: url, secretStore: vault), "密钥保存成功")
    let original = try? Data(contentsOf: url)
    vault.readUnavailable = true
    var changed = TranslationSettingsConfig.load(from: url, secretStore: vault)
    var leaving = changed
    leaving.preferKeychainStorage = false
    check(!leaving.save(to: url, secretStore: vault, previous: changed) && (try? Data(contentsOf: url)) == original,
          "凭据仓拒绝读取时不得关闭唯一的读取通道")
    vault.readUnavailable = false
    check(!leaving.save(to: url, secretStore: vault, previous: changed) && vault.entries[account] == "fixture-key",
          "加载空值后恢复授权也不能将空值当成主动清空")
    changed.autoMergeLineBreaks.toggle()
    check(changed.save(to: url, secretStore: vault) && vault.entries[account] == "fixture-key",
          "读取失败后保存无关字段不删除唯一密钥")
    check(TranslationSettingsConfig.load(from: url, secretStore: vault).profiles[0].apiKey == "fixture-key",
          "下次读取应能恢复密钥")
    let second = TranslationProviderProfile.makePreset(.openAICompatible)
    cfg.profiles[0].apiKey = "updated-key"
    cfg.profiles.append(second)
    cfg.profiles[1].apiKey = "second-key"
    vault.refusedWrite = "translation.profile.\(second.id.uuidString)"
    let saved = try? Data(contentsOf: url)
    check(original != nil && !cfg.save(to: url, secretStore: vault) && vault.entries[account] == "fixture-key"
          && (try? Data(contentsOf: url)) == saved, "多条凭据部分写入失败须回滚")
    var ocr = OCRRecognitionConfig()
    ocr.baiduSecretKey = "ocr-fixture"
    let ocrURL = dir.appendingPathComponent("ocr.json")
    vault.refusedWrite = "ocr.baidu.secret"
    check(!ocr.save(to: ocrURL, secretStore: vault, useKeychain: true)
          && !FileManager.default.fileExists(atPath: ocrURL.path), "OCR 拒绝写入时不保存明文")
    var latex = LatexRecognitionConfig()
    latex.simpleTexToken = "latex-fixture"
    let latexURL = dir.appendingPathComponent("latex.json")
    vault.refusedWrite = "latex.simpletex.token"
    check(!latex.save(to: latexURL, secretStore: vault, useKeychain: true)
          && !FileManager.default.fileExists(atPath: latexURL.path), "公式拒绝写入时不保存明文")
    vault.refusedWrite = nil
    let restored = TranslationSettingsConfig.load(from: url, secretStore: vault)
    let renameBlocked = dir.appendingPathComponent("blocked-destination")
    try? FileManager.default.createDirectory(at: renameBlocked, withIntermediateDirectories: false)
    check(!cfg.save(to: renameBlocked, secretStore: vault, previous: restored) && vault.entries == [account: "fixture-key"],
          "发布配置文件失败应恢复已修改的旧值，并移除刚新建的密钥")
    var cleared = restored
    cleared.profiles[0].apiKey = ""
    vault.refuseDelete = true
    check(!cleared.save(to: url, secretStore: vault, previous: restored) && vault.entries[account] == "fixture-key"
          && (try? Data(contentsOf: url)) == saved, "拒绝清空密钥时需恢复原文件")
    vault.refuseDelete = false
    let bad = url.appendingPathComponent("not-a-directory")
    let reduced = TranslationSettingsConfig(preferKeychainStorage: true)
    check(!reduced.save(to: bad, secretStore: vault, previous: restored) && vault.entries[account] != nil,
          "移除服务时文件提交失败仍保留其密钥")
    check(cleared.save(to: url, secretStore: vault, previous: restored) && vault.entries[account] == nil,
          "只有确实清空的已有密钥才被删除")
    check(restored.save(to: url, secretStore: vault) && reduced.save(to: url, secretStore: vault, previous: restored)
          && vault.entries[account] == nil, "移除服务成功后清理对应的钥匙串条目")
    check(ocr.save(to: ocrURL, secretStore: vault, useKeychain: true)
          && latex.save(to: latexURL, secretStore: vault, useKeychain: true), "识字和公式成功迁入")
    vault.readUnavailable = true
    let missingOCR = OCRRecognitionConfig.load(from: ocrURL, secretStore: vault)
    let missingLatex = LatexRecognitionConfig.load(from: latexURL, secretStore: vault)
    vault.readUnavailable = false
    check(!missingOCR.save(to: ocrURL, secretStore: vault, useKeychain: false, previous: missingOCR)
          && !missingLatex.save(to: latexURL, secretStore: vault, useKeychain: false, previous: missingLatex),
          "之前未读出识字和公式凭据时不能误关闭钥匙串")
    check(missingOCR.save(to: ocrURL, secretStore: vault, useKeychain: true, previous: missingOCR)
          && missingLatex.save(to: latexURL, secretStore: vault, useKeychain: true, previous: missingLatex)
          && vault.entries["ocr.baidu.secret"] == ocr.baiduSecretKey
          && vault.entries["latex.simpletex.token"] == latex.simpleTexToken, "读取失败后保存识字和公式配置仍保留凭据")
    check(ocr.save(to: ocrURL, secretStore: vault, useKeychain: false, previous: ocr)
          && latex.save(to: latexURL, secretStore: vault, useKeychain: false, previous: latex)
          && OCRRecognitionConfig.load(from: ocrURL) == ocr && LatexRecognitionConfig.load(from: latexURL) == latex
          && vault.entries.isEmpty, "经用户关闭钥匙串后，重启应能独立从本地文件读取凭据")
    testSafeImageWrite(in: dir)
}

private func testSafeImageWrite(in directory: URL) {
    do {
        let requested = directory.appendingPathComponent("a.jpg")
        let sibling = directory.appendingPathComponent("a.png")
        let duplicate = directory.appendingPathComponent("a-2.png")
        let original = Data([42]), replacement = Data([18])
        try original.write(to: sibling)
        try original.write(to: duplicate)
        let saved = try CaptureImageExporter.write(replacement, actualFormat: .png, to: requested, confirmedFormat: .jpeg)
        check(saved.lastPathComponent == "a-3.png" && (try? Data(contentsOf: saved)) == replacement
              && (try? Data(contentsOf: sibling)) == original && (try? Data(contentsOf: duplicate)) == original,
              "回退的 PNG 不能覆盖用户没有选择的文件")
        let quick = try CaptureImageExporter.write(replacement, actualFormat: .png, to: sibling)
        check(quick.lastPathComponent == "a-4.png", "快存重名时递增序号")
        let confirmed = try CaptureImageExporter.write(replacement, actualFormat: .png, to: sibling, confirmedFormat: .png)
        check(confirmed == sibling && (try? Data(contentsOf: sibling)) == replacement, "确认过的同格式目标允许覆盖")
        let jpeg = directory.appendingPathComponent("image.JPEG")
        try original.write(to: jpeg)
        let late = try CaptureImageExporter.write(replacement, actualFormat: .jpeg, to: jpeg)
        check(late.lastPathComponent == "image-2.JPEG" && (try? Data(contentsOf: jpeg)) == original,
              "编码期间新出现的同名文件也应避让，并保留用户选用的扩展名")
        let ctx = CGContext(data: nil, width: 16, height: 66_000, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let tall = ctx?.makeImage() else { check(false, "无法构建细长图"); return }
        for format in [CaptureExportFormat.jpeg, .heic, .avif] {
            let r = CaptureImageExporter.encodeWithFallback(cgImage: tall, scaleFactor: 1, format: format)
            check(r?.actualFormat == .png && r?.data.starts(with: [137,80,78,71]) == true,
                  "超长图编码器必须回退到 PNG")
        }
    } catch { check(false, "图片导出回归测试异常：\(error)") }
}

func testTranslationCacheProvenance() {
    var cache = TranslationSessionCache()
    let a = UUID(), b = UUID()
    func lookup(_ id: UUID) -> String? {
        cache.lookup(source: "abc", sourceLang: .auto, targetLang: .ja, mode: .translate, polishTone: .natural,
                     profileID: id, isParallel: true)?.text
    }
    func store(_ text: String, requested: UUID, actual: UUID) {
        cache.store(text: text, parallelBadge: "time", singleBadge: "provider",
                    source: "abc", sourceLang: .auto, targetLang: .ja, mode: .translate, polishTone: .natural,
                    requestedID: requested, actualID: actual)
    }
    store("old", requested: a, actual: a)
    store("from B", requested: a, actual: b)
    check(lookup(a) == nil && lookup(b) == "from B", "回退只缓存到实际返回译文的引擎，重试后不能命中旧的主引擎结果")
    store("from A", requested: a, actual: a)
    check(lookup(a) == "from A" && lookup(b) == "from B", "主服务恢复后两个引擎独立命中")
    cache.store(text: "word\u{1F}word", parallelBadge: "timer", singleBadge: "service\u{1F}name",
                source: "abc", sourceLang: .auto, targetLang: .ja, mode: .polish, polishTone: .natural,
                requestedID: b, actualID: b)
    func polish(_ tone: PolishTone) -> (badge: String, text: String)? {
        cache.lookup(source: "abc", sourceLang: .auto, targetLang: .ja, mode: .polish, polishTone: tone,
                     profileID: b, isParallel: false)
    }
    check(polish(.natural)?.badge == "service\u{1F}name" && polish(.natural)?.text == "word\u{1F}word"
          && polish(.concise) == nil && lookup(b) == "from B", "同源润色和翻译按任务、风格分开，服务名不影响译文")
    for _ in 0..<22 {
        let id = UUID()
        store("later", requested: id, actual: id)
    }
    check(lookup(b) == nil && lookup(a) == "from A", "第 25 条只淘汰最早的缓存")
    cache.removeAll()
    check(lookup(a) == nil && lookup(b) == nil, "清空会话不保留译文")
}

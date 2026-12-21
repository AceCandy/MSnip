import CoreGraphics
import Foundation
import MSnipCore

/// 固定时钟，只在本次测试的临时目录里生成空白样本。
func testTemporaryMediaRetention() {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func file(_ group: TemporaryMedia, _ name: String, _ age: TimeInterval) throws -> URL {
        let dir = group.directory(in: root)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try Data([1]).write(to: url)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }
    func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
    do {
        let recent = try file(.recordings, "MSnip-1700000000000.mp4", 3 * 3600)
        let boundary = try file(.recordings, "MSnip-1700000000001.gif", 86400)
        let expired = try file(.recordings, "MSnip-1700000000002.mp4", 86401)
        let edit = try file(.recordings, "MSnip-edit-1700000000003.gif", 86401)
        let retained = try file(.recordings, "MSnip-1700000000004.gif", 90000)
        let saved = try file(.recordings, "MSnip-20261221-170151-010.mp4", 90000)
        let other = try file(.recordings, "MSnip-notes.txt", 90000)
        let spool = try file(.recordings, ".msnip-gifspool-\(UUID().uuidString).bin", 90000)
        let mixing = try file(.recordings, ".msnip-mix-\(UUID().uuidString).mp4", 90000)
        let directory = root.appendingPathComponent("MSnipClips/MSnip-1700000000005.mp4")
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-90000)], ofItemAtPath: directory.path)
        let link = root.appendingPathComponent("MSnipClips/MSnip-1700000000006.mp4")
        try fm.createSymbolicLink(at: link, withDestinationURL: other)
        TemporaryMedia.recordings.prune(in: root, now: now, canDelete: { false })
        check(exists(expired), "清理过程中剪贴板变化应中止删除")
        TemporaryMedia.recordings.prune(in: root, now: now, keeping: { _ in [retained.lastPathComponent] })
        check(exists(recent) && exists(boundary) && !exists(expired) && !exists(edit), "临时录屏及剪辑仅清理超过 24 小时的文件")
        check(!exists(spool) && !exists(mixing) && exists(retained), "遗留转码文件回收，受保护的录屏保留")
        check(exists(other) && exists(saved) && exists(directory) && exists(link), "保留非临时文件、目录和链接")
        let old = try file(.clipboard, "MSnip-20261221-171717-000.png", 7201)
        let current = try file(.clipboard, "MSnip-20261221-171717-001.png", 7200)
        let drag = try file(.drag, "MSnip-Pin-171717-001.png", 7201)
        let unrelated = try file(.drag, "MSnip-project.png", 7201)
        TemporaryMedia.clipboard.prune(in: root, now: now)
        check(!exists(old) && exists(current) && exists(drag), "剪贴板 PNG 保留两小时，其他目录不受影响")
        TemporaryMedia.drag.prune(in: root, now: now)
        check(!exists(drag) && exists(unrelated), "拖动的 PNG 仅回收 MSnip 生成的文件")
        let png = Data([4, 5, 6])
        guard let published = TemporaryMedia.writePNG(png, in: root),
              let shared = TemporaryMedia.writePNG(png, prefix: "MSnip-Share", in: root)
        else { check(false, "无法生成测试用临时 PNG"); return }
        let later = Date(timeIntervalSinceNow: 7300)
        TemporaryMedia.clipboard.prune(in: root, now: later)
        check(!exists(published) && exists(shared), "剪贴板实际生成的文件名必须符合清理规则")
        TemporaryMedia.drag.prune(in: root, now: later)
        check(!exists(shared), "分享实际生成的文件名必须符合清理规则")
        let external = try file(.drag, "MSnip-1700000000007.mp4", 90000)
        let redirected = root.appendingPathComponent("redirected", isDirectory: true)
        try fm.createDirectory(at: redirected, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: TemporaryMedia.recordings.directory(in: redirected), withDestinationURL: external.deletingLastPathComponent())
        TemporaryMedia.recordings.prune(in: redirected, now: now)
        check(exists(external), "临时目录本身被符号链接替换时不能清理目标目录")
    } catch { check(false, "临时文件清理测试准备失败") }
}

/// 检查两套保留规则始终指向同一份图片，不读写真实暂存架或系统剪贴板。
func testManualScreenshotShelf() {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let queue = DispatchQueue(label: "msnip.shelf.tests")
    let ring = CaptureHistoryRing(directoryURL: dir, maxCount: 2, ioQueue: queue)
    defer { ring.flushPendingWrites(); try? fm.removeItem(at: dir) }
    let context = CGContext(data: nil, width: 84, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    func frame(_ index: Int) -> CGImage {
        context.setFillColor(gray: CGFloat(index) / 100, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 84, height: 48))
        return context.makeImage()!
    }
    let image = frame(0)
    func staged() -> [CaptureHistoryEntry] { ring.shelfEntries(includingRecent: false) }
    func all() -> [CaptureHistoryEntry] { ring.shelfEntries(includingRecent: true) }
    func change(_ entry: CaptureHistoryEntry, keep: Bool) {
        ring.setKeptOnShelf(entry, keep: keep) { _ in }
        ring.flushPendingWrites()
    }
    func capture() -> CaptureHistoryEntry { ring.record(cgImage: image, scaleFactor: 2)! }
    var sequence = 0
    func manual() -> CaptureHistoryEntry {
        sequence += 1
        return ring.record(cgImage: frame(sequence), scaleFactor: 2, forShelf: { _ in })!
    }
    do {
        let first = capture()
        check(staged().isEmpty && all() == [first], "关闭自动收录后普通截图只进最近截图")
        change(first, keep: false)
        check(all().isEmpty && ring.entries == [first] && ring.fileURL(for: first) != nil, "移出暂存架保留历史")
        let reloaded = CaptureHistoryRing(directoryURL: dir)
        check(reloaded.shelfEntries(includingRecent: true).isEmpty, "重启后不能重新出现已移除的卡片")
        change(first, keep: true)
        change(first, keep: true)
        check(all() == [first] && staged() == [first] && ring.entries == [first], "预览暂存不重复加入或重排历史")
        ring.record(cgImage: image, scaleFactor: 2, forShelf: { _ in })
        ring.flushPendingWrites()
        check(staged() == [first] && ring.entries == [first], "剪贴板重复暂存相同原图不生成重复卡片")
        check(ring.managedEntry(for: ring.plannedFileURL(for: first)) == first &&
              ring.managedEntry(for: dir.appendingPathComponent("elsewhere").appendingPathComponent(first.fileName)) == nil,
              "拖回原图复用历史，外部同名文件不串图")
        let files = try fm.contentsOfDirectory(atPath: dir.path)
        check(files.filter { $0.hasSuffix(".png") }.count == 2, "暂存只复用一份原图和缩略图")

        let second = manual()
        ring.flushPendingWrites()
        check(staged() == [second, first] && ring.entries == [second, first], "主动暂存同时可在历史中找到")
        change(second, keep: false)
        check(all() == [first] && ring.loadCGImage(for: second)?.width == 84, "移除手动暂存也不影响原图")
        _ = capture()
        ring.flushPendingWrites()
        check(!ring.entries.contains(first) && ring.fileURL(for: first) != nil, "历史轮换不淘汰手动暂存")
        check(all().count == 2 && all().filter { $0.id == first.id }.count == 1, "自动与手动收录去重")
        ring.updateMaxCount(0)
        ring.flushPendingWrites()
        check(ring.entries.isEmpty && staged() == [first] && ring.shelfThumbnail(for: first) != nil, "关闭历史保留暂存缩略图")
        let third = manual()
        ring.flushPendingWrites()
        check(ring.entries.isEmpty && staged() == [third, first] && ring.record(cgImage: image, scaleFactor: 2) == nil,
              "历史为零时只有主动暂存可写入")
        let restored = CaptureHistoryRing(directoryURL: dir, maxCount: 0)
        check(restored.shelfEntries(includingRecent: false) == staged() && restored.loadCGImage(for: first)?.width == 84,
              "没有历史索引也能重新加载手动暂存")
        change(third, keep: false)
        check(!fm.fileExists(atPath: ring.plannedFileURL(for: third).path), "两处都不再保留时回收原图")

        ring.updateMaxCount(1)
        queue.suspend()
        let inflight = manual()
        ring.clearAll()
        queue.resume()
        ring.flushPendingWrites()
        check(ring.entries.isEmpty && staged() == [inflight, first], "写入中清空历史不撤销主动暂存")
        let ordinary = capture()
        ring.flushPendingWrites()
        let shelfURL = dir.appendingPathComponent("shelf.json")
        try fm.moveItem(at: shelfURL, to: dir.appendingPathComponent("previous"))
        try fm.createDirectory(at: shelfURL, withIntermediateDirectories: false)
        let rejected = manual()
        ring.flushPendingWrites()
        check(ring.entries == [ordinary] && staged() == [inflight, first]
              && !fm.fileExists(atPath: ring.plannedFileURL(for: rejected).path), "暂存索引写失败不丢旧图、不留新文件")
        change(first, keep: false)
        check(staged().contains(first) && ring.fileURL(for: first) != nil, "移除写盘失败保留暂存内容")
        try fm.removeItem(at: shelfURL)
        ring.updateMaxCount(0)
        for _ in staged().count..<CaptureHistoryRing.shelfImageLimit { _ = manual() }
        ring.flushPendingWrites()
        let full = staged()
        let extra = manual()
        ring.flushPendingWrites()
        check(full.count == CaptureHistoryRing.shelfImageLimit && staged() == full && ring.fileURL(for: first) != nil &&
              !fm.fileExists(atPath: ring.plannedFileURL(for: extra).path), "满架时拒绝写入，不顶掉用户主动保留的原图")
    } catch { check(false, "暂存架测试文件操作失败") }
}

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

func testHistoryWriteFailures() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let fm = FileManager.default
    let queue = DispatchQueue(label: "msnip.history.tests")
    let ring = CaptureHistoryRing(directoryURL: directory, maxCount: 1, ioQueue: queue)
    defer { ring.flushPendingWrites(); try? fm.removeItem(at: directory) }
    guard let image = CGContext(data: nil, width: 120, height: 72, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
    else { check(false, "无法创建历史测试图"); return }
    func add() -> CaptureHistoryEntry { ring.record(cgImage: image, scaleFactor: 2)! }
    func paused(_ work: () throws -> Void) rethrows {
        queue.suspend()
        defer { queue.resume() }
        try work()
    }
    do {
        let blocked = directory.appendingPathComponent("blocked")
        try Data([1]).write(to: blocked)
        let unavailable = CaptureHistoryRing(directoryURL: blocked)
        let failed = unavailable.record(cgImage: image, scaleFactor: 2)!
        unavailable.flushPendingWrites()
        check(unavailable.entries.isEmpty && unavailable.menuThumbnail(for: failed) == nil
              && unavailable.residentShelfThumbnailCount == 0, "历史原图写入失败必须撤回条目及所有缩略图")

        let first = add()
        ring.flushPendingWrites()
        let index = directory.appendingPathComponent("index.json")
        let snapshot = try Data(contentsOf: index)
        try fm.removeItem(at: index)
        try fm.createDirectory(at: index, withIntermediateDirectories: false)
        let next = add()
        ring.flushPendingWrites()
        check(ring.entries == [first] && ring.loadCGImage(for: first)?.width == image.width
              && ring.fileURL(for: next) == nil, "历史索引写入失败不能淘汰原有记录或留下孤立原图")
        try fm.removeItem(at: index)
        try snapshot.write(to: index)

        // 停住真正的写盘队列，预览不能等到文件创建后才读取。
        var staged: CaptureHistoryEntry!
        try paused {
            staged = add()
            check(ring.entries == [staged!] && ring.loadCGImage(for: staged) === image
                  && !fm.fileExists(atPath: ring.plannedFileURL(for: staged).path),
                  "写盘排队期间预览直接使用原图和未来路径")
            let thumb = directory.appendingPathComponent("thumb-\(staged.id.uuidString).png")
            try fm.createDirectory(at: thumb, withIntermediateDirectories: false)
        }
        ring.flushPendingWrites()
        let thumb = directory.appendingPathComponent("thumb-\(staged.id.uuidString).png")
        check(ring.entries == [staged!] && ring.fileURL(for: first) == nil && ring.fileURL(for: staged) != nil,
              "缩略图写不进去也必须提交成功写入的原图")
        try fm.removeItem(at: thumb)
        check(ring.shelfThumbnail(for: staged) != nil, "缺失缩略图时从原图补建")
        ring.flushPendingWrites()
        check(fm.fileExists(atPath: thumb.path), "补建的缩略图应存回磁盘")

        ring.updateMaxCount(3)
        paused {
            let unwanted = add()
            let keep = add()
            ring.remove(id: unwanted.id)
            check(ring.entries.map(\.id) == [keep.id, staged.id], "移除排队中的截图不影响其他条目")
        }
        ring.flushPendingWrites()
        check(CaptureHistoryRing(directoryURL: directory).entries.map(\.id) == ring.entries.map(\.id),
              "删除排队中的历史后，磁盘索引应与内存一致")
        paused {
            _ = add()
            ring.clearAll()
            _ = add()
            ring.updateMaxCount(0)
        }
        ring.flushPendingWrites()
        let files = try fm.contentsOfDirectory(atPath: directory.path)
        check(files == ["blocked"] && ring.entries.isEmpty && ring.residentShelfThumbnailCount == 0,
              "写盘中清空或关闭历史不得复活旧条目或残留文件")
    } catch {
        check(false, "截图历史故障回归测试异常：\(error)")
    }
}

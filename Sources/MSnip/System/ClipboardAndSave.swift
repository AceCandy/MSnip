import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import MSnipCore
import UniformTypeIdentifiers

/// 常用快捷保存目录描述符
struct QuickSaveFolder: Equatable {
    let title: String
    let path: String
    let symbol: String
    let isDefault: Bool
}

/// 保留标准文件 URL 拖放。刚截完时只声明格式，不在 mouseDragged 中等整张 PNG 编码。
private final class PendingHistoryFile: NSObject, NSPasteboardWriting {
    let ring: CaptureHistoryRing
    let entry: CaptureHistoryEntry

    init(_ ring: CaptureHistoryRing, _ entry: CaptureHistoryEntry) {
        self.ring = ring
        self.entry = entry
    }

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] { [.fileURL] }
    func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        .promised
    }

    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        ring.fileURL(for: entry, waitForWrite: true)?.dataRepresentation
    }
}

extension CaptureHistoryRing {
    func dragWriter(for entry: CaptureHistoryEntry) -> NSPasteboardWriting? {
        if let url = fileURL(for: entry) { return url as NSURL }
        guard entries.contains(where: { $0.id == entry.id }) else { return nil }
        return PendingHistoryFile(self, entry)
    }
}

/// 剪贴板读写、临时拖拽文件生成与 PNG / 动图导出工具
enum ClipboardAndSave {
    /// 将纯文本（如色值、坐标、OCR 识别结果）写入系统剪贴板
    @discardableResult
    static func copyText(_ text: String, to pb: NSPasteboard = .general) -> Bool {
        let cleared = pb.clearContents()
        return pb.changeCount == cleared && pb.setString(text, forType: .string)
    }

    /// 从剪贴板文本尝试解析颜色值（支持 `#RRGGBB` / `#RGB` / `rgb(r, g, b)`）
    static func readColorFromClipboard() -> RGBAColor? {
        guard let str = NSPasteboard.general.string(forType: .string) else { return nil }
        return RGBAColor.parseColorString(str)
    }

    /// 从剪贴板读取非空纯文本（供贴图快捷键直接生成置顶文本便签卡）
    static func readTextFromClipboard() -> String? {
        guard let str = NSPasteboard.general.string(forType: .string) else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : str
    }

    /// 将 `CGImage` 编码为保留逻辑 DPI 尺寸的 PNG 数据
    static func encodePNG(cgImage: CGImage, scaleFactor: CGFloat) -> Data? {
        ClipboardImagePromise.encodePNG(cgImage: cgImage, scaleFactor: scaleFactor)
    }

    /// 将 Retina 高清 `CGImage` 零阻塞写入系统剪贴板（切到终端/访达时自动动态适配路径与文件 URL，切回普通应用保持纯净图像）
    @MainActor @discardableResult
    static func copyToClipboard(cgImage: CGImage, scaleFactor: CGFloat, forceIncludePath: Bool = false) -> Bool {
        SmartClipboardProjectionManager.shared.writeImage(cgImage, scaleFactor: scaleFactor, forceIncludePath: forceIncludePath)
    }

    /// 在访达中打开并高亮定位目标文件（先在点击事件上下文内激活应用，再显式置顶 Finder 突破 macOS 14+ 后台焦点拦截）
    @MainActor
    static func revealInFinder(_ fileURL: URL) {
        NSApp.activate()
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        let bringFinderFront: @MainActor @Sendable () -> Void = {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder") {
                _ = app.activate(options: [.activateAllWindows])
            }
        }
        bringFinderFront()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: bringFinderFront)
    }

    private static let copiedRecordingKey = "MSnipCopiedTemporaryRecording"
    private static let retainedClipsKey = "MSnipRetainedTemporaryRecordings"
    private static let recoveryLock = NSLock()

    static func copyMediaFileToClipboard(fileURL: URL) {
        copyMediaFileToClipboard(fileURL: fileURL, board: .general, defaults: .standard, root: FileManager.default.temporaryDirectory)
    }

    /// 只记录本程序生成的临时录屏文件名和剪贴板序号，重启后仍可保护同一次复制。
    static func copyMediaFileToClipboard(fileURL: URL, board: NSPasteboard, defaults: UserDefaults, root: URL) {
        let count = board.clearContents()
        guard board.writeObjects([fileURL as NSURL]), board.changeCount == count,
              fileURL.deletingLastPathComponent().standardizedFileURL.path == TemporaryMedia.recordings.directory(in: root).standardizedFileURL.path
        else { return }
        defaults.set([String(count), fileURL.lastPathComponent], forKey: copiedRecordingKey)
    }

    static func retainTemporaryRecording(_ url: URL, defaults: UserDefaults) {
        recoveryLock.lock(); defer { recoveryLock.unlock() }
        var names = defaults.stringArray(forKey: retainedClipsKey) ?? []
        names.append(url.lastPathComponent)
        defaults.set(names, forKey: retainedClipsKey)
    }

    static func scheduleMediaCleanup(atLaunch: Bool) {
        DispatchQueue.global(qos: .utility).async {
            pruneTemporaryMedia(in: FileManager.default.temporaryDirectory, atLaunch: atLaunch,
                                board: .general, defaults: .standard)
        }
    }

    static func pruneTemporaryMedia(in root: URL, atLaunch: Bool, board: NSPasteboard, defaults: UserDefaults,
                                    now: Date = Date()) {
        // 只看序号和格式，不向其他应用索取剪贴板内容，也不会触发延迟生成 PNG。
        let count = board.changeCount
        guard let types = board.types else { return }
        let copied: String?
        if types.contains(.fileURL) {
            // 无法确定其他应用复制的是哪个文件，留到剪贴板变化后的下一次清理。
            guard let receipt = defaults.stringArray(forKey: copiedRecordingKey),
                  receipt.count == 2, receipt[0] == String(count) else { return }
            copied = receipt[1]
        } else { copied = nil }
        // 成功列出目录后再更新恢复名单。扫描期间新增的恢复记录不能被旧快照覆盖。
        let retained = defaults.stringArray(forKey: retainedClipsKey) ?? []
        func protected(_ files: [String]) -> [String] {
            var remaining = retained.filter { files.contains($0) }
            if remaining.count != retained.count {
                recoveryLock.lock(); defer { recoveryLock.unlock() }
                if defaults.stringArray(forKey: retainedClipsKey) == retained {
                    defaults.set(remaining, forKey: retainedClipsKey)
                }
            }
            if let copied { remaining.append(copied) }
            return remaining
        }
        func unchanged() -> Bool { board.changeCount == count }
        TemporaryMedia.recordings.prune(in: root, now: now, keeping: protected, canDelete: unchanged)
        if atLaunch {
            TemporaryMedia.clipboard.prune(in: root, now: now, canDelete: unchanged)
            TemporaryMedia.drag.prune(in: root, now: now, canDelete: unchanged)
        }
    }

    /// 生成供贴图拖拽直投外部应用（微信/飞书/浏览器/Finder）的临时高清 PNG 文件（自动清理超过 2 小时的旧临时项）
    static func writeTempPNGFile(cgImage: CGImage, scaleFactor: CGFloat, prefix: String = "MSnip-Pin") -> URL? {
        guard let pngData = encodePNG(cgImage: cgImage, scaleFactor: scaleFactor) else { return nil }
        return TemporaryMedia.writePNG(pngData, prefix: prefix)
    }

    /// 从剪贴板读取图片（用于桌面按 `⌘2` 触发剪贴板贴图）
    static func readImageFromClipboard() -> NSImage? {
        let pb = NSPasteboard.general
        if let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
           let first = images.first, first.isValid {
            return first
        }
        if let data = pb.data(forType: .png) ?? pb.data(forType: .tiff),
           let img = NSImage(data: data), img.isValid {
            return img
        }
        return nil
    }

    /// 解析免弹窗快存目录（优先使用已配置的保存目录，否则默认归档至 `~/Pictures/MSnip`）
    static func resolveQuickSaveDirectory(preferred: String?) -> URL {
        let fm = FileManager.default
        if let dir = preferred, !dir.isEmpty, fm.fileExists(atPath: dir) {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        let pictures = fm.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Pictures", isDirectory: true)
        let target = pictures.appendingPathComponent("MSnip", isDirectory: true)
        try? fm.createDirectory(at: target, withIntermediateDirectories: true)
        return target
    }

    /// 组装去重后的常用快捷保存目录（默认目录 + 桌面/下载/图片/文稿 + 最近选过的自定义目录）
    static func quickSaveFolders(preferred: String?, recent: [String]) -> [QuickSaveFolder] {
        let fm = FileManager.default
        var seen = Set<String>()
        var result: [QuickSaveFolder] = []

        func appendIfValid(title: String, url: URL, symbol: String, isDefault: Bool = false) {
            let std = url.standardizedFileURL.path
            guard !seen.contains(std) else { return }
            if !isDefault && !fm.fileExists(atPath: std) { return }
            seen.insert(std)
            result.append(QuickSaveFolder(title: title, path: std, symbol: symbol, isDefault: isDefault))
        }

        let defURL = resolveQuickSaveDirectory(preferred: preferred)
        appendIfValid(title: L("默认 · %@", defURL.lastPathComponent), url: defURL, symbol: "star.fill", isDefault: true)

        let stdSpecs: [(FileManager.SearchPathDirectory, String, String)] = [
            (.desktopDirectory, L("桌面"), "menubar.dock.rectangle"),
            (.downloadsDirectory, L("下载"), "arrow.down.circle"),
            (.picturesDirectory, L("图片"), "photo"),
            (.documentDirectory, L("文稿"), "doc")
        ]
        for (dir, label, sym) in stdSpecs {
            if let u = fm.urls(for: dir, in: .userDomainMask).first {
                appendIfValid(title: label, url: u, symbol: sym)
            }
        }
        var extraAdded = 0
        for p in recent where extraAdded < 3 {
            let u = URL(fileURLWithPath: p, isDirectory: true)
            let before = result.count
            appendIfValid(title: u.lastPathComponent, url: u, symbol: "folder")
            if result.count > before { extraAdded += 1 }
        }
        return result
    }

    enum QuickSaveDirectory: Sendable {
        case selected(String), preferred(String?)

        var url: URL {
            switch self {
            case .selected(let path): return URL(fileURLWithPath: path, isDirectory: true)
            case .preferred(let path): return resolveQuickSaveDirectory(preferred: path)
            }
        }
    }

    private static let quickSaveQueue = DispatchQueue(label: "MSnip.quickSave", qos: .userInitiated, autoreleaseFrequency: .workItem)

    /// 连续快存按用户操作顺序处理，同一时间只编码一张。只有保存结果交回主线程。
    static func quickSaveImage(
        cgImage: CGImage, scaleFactor: CGFloat, directory: QuickSaveDirectory,
        format: CaptureExportFormat, exportAt1x: Bool, filenameTemplate: String,
        completion: @escaping @MainActor @Sendable (URL?) -> Void
    ) {
        let requestedAt = Date()
        quickSaveQueue.async {
            let url = writeQuickSave(cgImage: cgImage, scaleFactor: scaleFactor, dirURL: directory.url,
                                     format: format, exportAt1x: exportAt1x, filenameTemplate: filenameTemplate, date: requestedAt)
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(url) } }
        }
    }

    static func flushPendingQuickSaves() { quickSaveQueue.sync {} }

    private static func writeQuickSave(
        cgImage: CGImage, scaleFactor: CGFloat, dirURL: URL,
        format: CaptureExportFormat, exportAt1x: Bool, filenameTemplate: String, date: Date
    ) -> URL? {
        guard let result = CaptureImageExporter.encodeWithFallback(
            cgImage: cgImage, scaleFactor: scaleFactor, format: format, exportAt1x: exportAt1x
        ) else {
            MSnipLog.error(.export, "Image encoding failed format=\(format.rawValue) \(cgImage.width)×\(cgImage.height)")
            return nil
        }
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let fileName = SaveFilenameTemplate.render(
            template: filenameTemplate, date: date,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            fileExtension: result.actualFormat.fileExtension,
            appendMillisIfNoMillis: true
        )
        do {
            return try CaptureImageExporter.write(result.data, actualFormat: result.actualFormat,
                                                   to: dirURL.appendingPathComponent(fileName))
        } catch {
            MSnipLog.error(.export, "Quick save (\(result.actualFormat.fileExtension)) failed", error: error)
            return nil
        }
    }

    /// 用户确认后在快存队列完成编码和落盘，退出前也会等待这个任务。
    @MainActor
    static func savePNGInteractive(
        cgImage: CGImage,
        scaleFactor: CGFloat,
        initialDirectory: String?,
        format: CaptureExportFormat = .png,
        exportAt1x: Bool = false,
        filenameTemplate: String = SaveFilenameTemplate.defaultTemplate,
        completion: @escaping @MainActor @Sendable (URL) -> Void
    ) {
        let effectiveDefault = format.resolvedForCurrentOS
        let defaultName = SaveFilenameTemplate.render(
            template: filenameTemplate,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            fileExtension: effectiveDefault.fileExtension,
            appendMillisIfNoMillis: false
        )

        let panel = NSSavePanel()
        panel.title = L("保存截图")
        panel.nameFieldStringValue = defaultName
        let supported = CaptureExportFormat.supportedFormats
        panel.allowedContentTypes = [effectiveDefault.utType] + supported.filter { $0 != effectiveDefault }.map(\.utType)
        panel.canCreateDirectories = true
        panel.level = .modalPanel
        panel.directoryURL = resolveQuickSaveDirectory(preferred: initialDirectory)

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let requested = CaptureExportFormat.from(fileExtension: url.pathExtension) ?? effectiveDefault
        // 新文件在编码期间也可能被其他保存任务占用。只有面板确认过的旧文件允许覆盖。
        let overwrite = FileManager.default.fileExists(atPath: url.path) ? requested : nil
        quickSaveQueue.async {
            do {
                guard let result = CaptureImageExporter.encodeWithFallback(
                    cgImage: cgImage, scaleFactor: scaleFactor, format: requested, exportAt1x: exportAt1x
                ) else { throw CocoaError(.fileWriteUnknown) }
                let saved = try CaptureImageExporter.write(result.data, actualFormat: result.actualFormat,
                                                            to: url, confirmedFormat: overwrite)
                DispatchQueue.main.async { completion(saved) }
            } catch {
                MSnipLog.error(.export, "Save panel write (\(requested.fileExtension)) failed", error: error)
                DispatchQueue.main.async {
                    let alert = NSAlert()
                    alert.messageText = L("保存图片失败")
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    alert.runModal()
                }
            }
        }
    }
}

// MARK: - 录屏媒体异步微缩略图加载器

/// 视频（MP4/MOV）与动图/静图异步离主线程首帧缩略图加载器（有界正/负缓存，零阻塞主线程，杜绝坏文件死循环）。
/// 按用途分两种尺寸：暂存架卡片用 224 像素并缓存（与图片卡片同尺寸，每张约 0.1–0.2 MB）；
/// 速览卡用 480 像素、只交给当前卡片不进缓存，卡片关闭即释放
@MainActor
enum MediaThumbnailLoader {
    enum Use {
        case shelfCard, quickCard
        var maxPixel: Int { self == .shelfCard ? 224 : 480 }
    }

    /// 与暂存架最多 16 项一致：卡片全部命中缓存，不会因淘汰反复重新加载
    private static let maxCached = 16
    private static let maxFailed = 32
    private static let retryCooldown: TimeInterval = 30.0

    private static var cache: [String: NSImage] = [:]
    private static var cacheOrder: [String] = []
    private static var failedAt: [String: TimeInterval] = [:]
    private static var inFlight: [String: [@MainActor (NSImage?) -> Void]] = [:]

    /// 只有暂存架卡片的缩略图进缓存
    static func cachedShelfThumbnail(for url: URL) -> NSImage? {
        cache[url.standardizedFileURL.path]
    }

    static func loadThumbnail(
        for url: URL,
        use: Use,
        completion: @escaping @MainActor (NSImage?) -> Void
    ) {
        let path = url.standardizedFileURL.path
        if use == .shelfCard, let hit = cache[path] { completion(hit); return }
        let now = ProcessInfo.processInfo.systemUptime
        if let failTime = failedAt[path], now - failTime < retryCooldown {
            completion(nil); return
        }
        let flightKey = "\(path)#\(use.maxPixel)"
        if inFlight[flightKey] != nil {
            inFlight[flightKey]?.append(completion)
            return
        }
        inFlight[flightKey] = [completion]
        let fileURL = url.standardizedFileURL
        Task.detached(priority: .utility) {
            let detached = await extractFirstFrame(url: fileURL, maxPixelSize: use.maxPixel).map { ImageTransform.detachedCopy($0) }
            await MainActor.run {
                let img = detached.map { NSImage(cgImage: $0, size: NSSize(width: CGFloat($0.width) * 0.5, height: CGFloat($0.height) * 0.5)) }
                if let img {
                    failedAt.removeValue(forKey: path)
                    if use == .shelfCard { store(img, forKey: path) }
                } else {
                    recordFailure(forKey: path)
                }
                let callbacks = inFlight.removeValue(forKey: flightKey) ?? []
                callbacks.forEach { $0(img) }
            }
        }
    }

    private static func store(_ img: NSImage, forKey key: String) {
        cache[key] = img
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        while cacheOrder.count > maxCached {
            let evicted = cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }

    private static func recordFailure(forKey key: String) {
        failedAt[key] = ProcessInfo.processInfo.systemUptime
        if failedAt.count > maxFailed, let oldest = failedAt.min(by: { $0.value < $1.value })?.key {
            failedAt.removeValue(forKey: oldest)
        }
    }

    nonisolated private static func extractFirstFrame(url: URL, maxPixelSize: Int) async -> CGImage? {
        let ext = url.pathExtension.lowercased()
        if ["mp4", "mov", "m4v"].contains(ext) {
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
            return try? await gen.image(at: .zero).image
        }
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary)
    }
}

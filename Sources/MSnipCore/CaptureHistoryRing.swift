import AppKit
import CoreGraphics
import Foundation
import ImageIO

/// 单条最近截图历史元数据（原图按需从磁盘缓存读取，闲置时零原图内存常驻）
public struct CaptureHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let scaleFactor: CGFloat
    public let fileName: String
    public let isCollage: Bool

    var thumbFileName: String { "thumb-\(id.uuidString).png" }

    public init(id: UUID = UUID(), createdAt: Date = Date(), pixelWidth: Int, pixelHeight: Int, scaleFactor: CGFloat, fileName: String, isCollage: Bool = false) {
        self.id = id; self.createdAt = createdAt; self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight
        self.scaleFactor = scaleFactor; self.fileName = fileName; self.isCollage = isCollage
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); createdAt = try c.decode(Date.self, forKey: .createdAt)
        pixelWidth = try c.decode(Int.self, forKey: .pixelWidth); pixelHeight = try c.decode(Int.self, forKey: .pixelHeight)
        scaleFactor = try c.decode(CGFloat.self, forKey: .scaleFactor); fileName = try c.decode(String.self, forKey: .fileName)
        isCollage = try c.decodeIfPresent(Bool.self, forKey: .isCollage) ?? false
    }
}

private extension Array where Element == CaptureHistoryEntry {
    func index(ofID id: UUID) -> Int? { firstIndex { $0.id == id } }
}

/// 历史截图保留数量规则与解析（纯逻辑，可单测）
public enum CaptureHistoryLimitPolicy {
    public static let defaultLimit = 15
    public static let validRange = 0...200
    public static let stepSize = 5

    public static func clamped(_ value: Int) -> Int {
        min(validRange.upperBound, max(validRange.lowerBound, value))
    }

    public static func stepped(from value: Int, delta: Int) -> Int {
        clamped(clamped(value) + delta * stepSize)
    }

    /// 空串视为 0（不保留历史）；非法字符保留原值
    public static func parse(_ raw: String, fallback: Int) -> Int {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return 0 }
        guard let parsed = Int(trimmed) else { return clamped(fallback) }
        return clamped(parsed)
    }
}

/// 底部悬浮轻提示停留时间规则与解析（单位秒，0 表示静音常规轻提示）
public enum ToastDurationPolicy {
    public static let defaultSeconds: Double = 2.0
    public static let validRange: ClosedRange<Double> = 0.0...30.0

    public static func clamped(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return defaultSeconds }
        let bounded = min(validRange.upperBound, max(validRange.lowerBound, seconds))
        let rounded = (bounded * 10.0).rounded() / 10.0
        return rounded < 0.05 ? 0.0 : rounded
    }

    /// 5 秒以内按 0.5 秒步进，5 秒以上按 1 秒步进（双向严格对称）
    public static func stepped(from seconds: Double, delta: Int) -> Double {
        var cur = clamped(seconds)
        guard delta != 0 else { return cur }
        let dir = delta > 0 ? 1 : -1
        for _ in 0..<abs(delta) {
            let inc: Double = (dir > 0) ? (cur < 5.0 - 0.001 ? 0.5 : 1.0) : (cur <= 5.0 + 0.001 ? 0.5 : 1.0)
            cur = clamped(cur + Double(dir) * inc)
        }
        return cur
    }

    /// 空串视为 0（关闭）；非法文本保留原值
    public static func parse(_ raw: String, fallback: Double) -> Double {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "s", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "秒", with: "")
            .trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return 0.0 }
        guard let parsed = Double(trimmed), parsed.isFinite else { return clamped(fallback) }
        return clamped(parsed)
    }

    public static func formatInput(_ seconds: Double) -> String {
        let c = clamped(seconds)
        if c <= 0 { return "0" }
        let whole = c.rounded()
        if abs(c - whole) < 0.01 { return "\(Int(whole))" }
        return String(format: "%.1f", c)
    }

    /// 计算实际停留时长：0 返回 nil（静音常规通知）；`keepWhenMuted` 为真（异常/报错/权限/关键交互）时仍保留停留；
    /// 带交互按钮的通知适当延长至 2 倍（封顶 12 秒）
    public static func resolvedHoldSeconds(configured: Double, isInteractive: Bool, keepWhenMuted: Bool = false) -> Double? {
        let base = clamped(configured)
        if base <= 0 {
            guard keepWhenMuted else { return nil }
            return isInteractive ? 5.0 : 2.3
        }
        return isInteractive ? max(base, min(base * 2.0, 12.0)) : base
    }

    /// 耗时任务进行中提示的延迟弹出秒数：常规提示开启时立即弹出（0）；关闭时延迟 0.8 秒，
    /// 避免离线识字/翻译等毫秒级任务闪现，真正耗时的任务仍显示交互卡以支持取消或切换双栏
    public static func pendingDelaySeconds(configured: Double) -> Double {
        clamped(configured) > 0 ? 0.0 : 0.8
    }
}

/// 磁盘持久化的线程安全最近截图环形历史库：
/// - 异步后台编码落盘，主线程 `record()` 亚毫秒返回；
/// - 预烘焙 `212×124 px` 紧凑卡片缩略图供菜单栏与顶部暂存架零阻塞共用（不常驻全尺寸原图、不阻塞主线程等待 PNG 落盘）；
///   它只在写盘前留在内存，写完即丢，之后用到时再从 thumb 文件读。
public final class CaptureHistoryRing: @unchecked Sendable {
    private static let sharedQueue = DispatchQueue(label: "top.xy.msnip.history.io", qos: .utility)
    private let ioQueue: DispatchQueue
    private let onWriteFailure: (@MainActor @Sendable () -> Void)?

    private struct Pending {
        let entry: CaptureHistoryEntry
        let image: CGImage
        let thumb: CGImage?
        let finished = DispatchGroup()
    }

    private var _maxCount: Int
    public var maxCount: Int {
        stateLock.lock(); defer { stateLock.unlock() }
        return _maxCount
    }
    public let directoryURL: URL
    private let indexURL: URL

    private let stateLock = NSLock()
    // 按入队顺序串行提交。待写入的图可以立即预览，原图和索引都写成后才淘汰上一张。
    private var committed: [CaptureHistoryEntry] = []
    private var pending: [Pending] = []
    // 暂存架与历史共用 PNG。手动暂存独立持有原图，自动收录时移除的只记 ID。
    private struct ShelfIndex: Codable {
        var kept: [CaptureHistoryEntry] = []
        var hidden: [UUID] = []
    }
    private var shelf = ShelfIndex()
    private var shelfURL: URL { directoryURL.appendingPathComponent("shelf.json") }
    public enum ShelfResult: Sendable {
        case success(UUID), full, failed
        public var entryID: UUID? {
            if case .success(let id) = self { return id }
            return nil
        }
    }
    public typealias ShelfCompletion = @MainActor @Sendable (ShelfResult) -> Void
    /// 暂存架读过的大缩略图，暂存架闲置销毁时由 `releaseShelfThumbnailCache()` 清空
    private var thumbCache: [UUID: CGImage] = [:]
    private var menuIconCache: [UUID: NSImage] = [:]

    public var entries: [CaptureHistoryEntry] {
        stateLock.lock(); defer { stateLock.unlock() }
        return recentLocked()
    }

    private func recentLocked() -> [CaptureHistoryEntry] {
        if pending.isEmpty { return committed }
        return pending.map(\.entry) + committed.prefix(_maxCount - pending.count)
    }

    private func pendingIndexLocked(_ id: UUID) -> Int? {
        pending.firstIndex { $0.entry.id == id }
    }

    private func pendingItemLocked(_ id: UUID) -> Pending? {
        guard let i = pendingIndexLocked(id) else { return nil }
        return pending[i]
    }

    public static let shelfImageLimit = 24

    public func shelfEntries(includingRecent: Bool) -> [CaptureHistoryEntry] {
        stateLock.lock(); defer { stateLock.unlock() }
        guard includingRecent else { return shelf.kept }
        var result = shelf.kept
        for entry in recentLocked() {
            if result.count >= shelf.kept.count + Self.shelfImageLimit { break }
            if !shelf.hidden.contains(entry.id) && shelf.kept.index(ofID: entry.id) == nil {
                result.append(entry)
            }
        }
        return result
    }

    public func isKeptOnShelf(_ id: UUID) -> Bool {
        stateLock.withLock { shelf.kept.index(ofID: id) != nil }
    }

    /// 识别从预览或速览卡拖回来的截图。外部同名文件不能与历史共用删除和保留规则。
    public func managedEntry(for url: URL) -> CaptureHistoryEntry? {
        guard url.isFileURL, url.deletingLastPathComponent().standardizedFileURL.path == directoryURL.standardizedFileURL.path
        else { return nil }
        let name = url.lastPathComponent
        return stateLock.withLock {
            pending.first { $0.entry.fileName == name }?.entry
                ?? committed.first { $0.fileName == name } ?? shelf.kept.first { $0.fileName == name }
        }
    }

    public var originalEntries: [CaptureHistoryEntry] {
        entries.filter { !$0.isCollage }
    }

    public convenience init(directoryURL: URL? = nil, maxCount: Int = CaptureHistoryLimitPolicy.defaultLimit,
                            onWriteFailure: (@MainActor @Sendable () -> Void)? = nil) {
        self.init(directoryURL: directoryURL, maxCount: maxCount, ioQueue: Self.sharedQueue, onWriteFailure: onWriteFailure)
    }

    package init(directoryURL: URL?, maxCount: Int, ioQueue: DispatchQueue,
                 onWriteFailure: (@MainActor @Sendable () -> Void)? = nil) {
        self.ioQueue = ioQueue
        self.onWriteFailure = onWriteFailure
        self._maxCount = CaptureHistoryLimitPolicy.clamped(maxCount)
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        self.directoryURL = directoryURL ?? base.appendingPathComponent("top.xy.msnip/History", isDirectory: true)
        self.indexURL = self.directoryURL.appendingPathComponent("index.json")
        try? FileManager.default.createDirectory(at: self.directoryURL, withIntermediateDirectories: true)
        loadIndex()
    }

    /// 动态调整历史截图保留上限（0 表示关闭历史并立即清空；调小时同步裁剪超出上限的最旧条目并清理磁盘文件）
    public func updateMaxCount(_ newMax: Int) {
        let clamped = CaptureHistoryLimitPolicy.clamped(newMax)
        stateLock.lock(); defer { stateLock.unlock() }
        guard _maxCount != clamped else { return }
        _maxCount = clamped
        while pending.count > clamped { purgeCachesLocked(pending.removeLast().entry.id) }
        let excess = trimCommittedLocked()
        if !excess.isEmpty || clamped == 0 || !pending.isEmpty { enqueueRemovalLocked(excess) }
    }

    private func trimCommittedLocked() -> [CaptureHistoryEntry] {
        guard committed.count > _maxCount else { return [] }
        let excess = Array(committed.dropFirst(_maxCount))
        committed.removeLast(excess.count)
        for e in excess { purgeCachesLocked(e.id) }
        return excess
    }

    private func purgeCachesLocked(_ id: UUID) {
        thumbCache[id] = nil
        menuIconCache[id] = nil
    }

    /// 菜单栏展开时按需后台预热 56×36 轻量菜单图标（绝不在冷启动期解码 212×124 大缩略图，零冷启动 CG Raster 常驻）
    public func prewarmMenuIconsAsync() {
        let missing: [CaptureHistoryEntry] = {
            stateLock.lock(); defer { stateLock.unlock() }
            return committed.filter { menuIconCache[$0.id] == nil }
        }()
        guard !missing.isEmpty else { return }
        ioQueue.async { [weak self] in
            guard let self else { return }
            for e in missing { _ = self.menuThumbnail(for: e) }
        }
    }

    /// 内存里还留着的 212×124 大缩略图张数（写盘中的加暂存架读过的），供单测核对不会常驻
    public var residentShelfThumbnailCount: Int {
        stateLock.lock(); defer { stateLock.unlock() }
        return pending.reduce(thumbCache.count) { $0 + ($1.thumb == nil ? 0 : 1) }
    }

    /// 顶部暂存架闲置销毁时释放 212×124 大卡片缩略图缓存（磁盘 thumb 文件仍在，下次悬停毫秒级重读）
    public func releaseShelfThumbnailCache() {
        stateLock.lock()
        thumbCache.removeAll(keepingCapacity: false)
        stateLock.unlock()
    }

    @discardableResult
    public func record(cgImage: CGImage, scaleFactor: CGFloat, date: Date = Date(), isCollage: Bool = false,
                       forShelf completion: ShelfCompletion? = nil) -> CaptureHistoryEntry? {
        guard cgImage.width > 0, cgImage.height > 0, completion != nil || maxCount > 0 else {
            if let completion { DispatchQueue.main.async { completion(.failed) } }
            return nil
        }
        let id = UUID(), normScale = max(1.0, scaleFactor)
        let entry = CaptureHistoryEntry(
            id: id, createdAt: date, pixelWidth: cgImage.width, pixelHeight: cgImage.height,
            scaleFactor: normScale, fileName: "shot-\(id.uuidString).png", isCollage: isCollage
        )

        let thumbCG = Self.makeThumbnailCGImage(from: cgImage)
        let menuNS = thumbCG.flatMap { Self.makeMenuNSImage(from: $0) }
        let item = Pending(entry: entry, image: cgImage, thumb: thumbCG)
        stateLock.lock(); defer { stateLock.unlock() }
        if _maxCount > 0 {
            if let menuNS { menuIconCache[id] = menuNS }
            pending.insert(item, at: 0)
            if pending.count > _maxCount { purgeCachesLocked(pending.removeLast().entry.id) }
        } else if completion == nil { return nil }
        // 只有手动暂存需要在历史被清空或淘汰后继续写入。普通历史只捕获元数据。
        let retained = completion == nil ? nil : item
        ioQueue.async(group: item.finished) { [self] in
            persist(entry, retained: retained, completion: completion)
        }
        return entry
    }

    private func persist(_ entry: CaptureHistoryEntry, retained: Pending?, completion: ShelfCompletion?) {
        let id = entry.id
        guard let item = retained ?? stateLock.withLock({ pendingItemLocked(id) }) else { return }
        var shelfResult = ShelfResult.failed
        defer {
            if let completion { DispatchQueue.main.async { [shelfResult] in completion(shelfResult) } }
        }
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let original = plannedFileURL(for: entry)
            try writePNG(item.image, scale: entry.scaleFactor, to: original)
            // 剪贴板与原始图片拖放没有历史 ID。只在主动暂存时比较同尺寸 PNG，比较在写盘队列进行。
            if completion != nil {
                let candidates = stateLock.withLock { shelf.kept + committed.prefix(Self.shelfImageLimit) }
                if let duplicate = candidates.first(where: { old in
                    old.pixelWidth == entry.pixelWidth && old.pixelHeight == entry.pixelHeight &&
                        FileManager.default.contentsEqual(atPath: original.path, andPath: plannedFileURL(for: old).path)
                }) {
                    _ = stateLock.withLock { discardPendingLocked(id) }
                    deleteFiles(entry)
                    shelfResult = try changeShelf(duplicate, keep: true)
                    return
                }
            }
            if let thumb = item.thumb {
                // 缩略图缺失时可以用原图按需补建。
                try? writePNG(thumb, scale: 2, to: directoryURL.appendingPathComponent(entry.thumbFileName))
            }
            if completion != nil {
                shelfResult = try changeShelf(entry, keep: true)
                guard shelfResult.entryID != nil else {
                    _ = stateLock.withLock { discardPendingLocked(id) }
                    deleteFiles(entry)
                    return
                }
            }
            let next: [CaptureHistoryEntry]? = stateLock.withLock {
                guard pendingIndexLocked(id) != nil else { return nil }
                return [entry] + committed.prefix(_maxCount - 1)
            }
            guard let next else { deleteFiles(entry); return }
            try writeIndex(next)
        } catch {
            let failed = stateLock.withLock { discardPendingLocked(id) }
            deleteFiles(entry)
            if failed && (completion == nil || shelfResult.entryID != nil) {
                MSnipLog.warning(.capture, "History write failed", error: error)
                if let onWriteFailure { DispatchQueue.main.async { onWriteFailure() } }
            }
            return
        }
        // 写索引时也可能清空、调整上限或删除。不能把旧快照整体覆盖回内存。
        let evicted: [CaptureHistoryEntry]? = stateLock.withLock {
            guard let index = pendingIndexLocked(id) else { return nil }
            pending.remove(at: index)
            committed.insert(entry, at: 0)
            return trimCommittedLocked()
        }
        if let evicted {
            for old in evicted { deleteFiles(old) }
        } else {
            deleteFiles(entry)
            refreshIndex()
        }
    }

    public func flushPendingWrites() { ioQueue.sync {} }

    /// 与写入和清理共用串行队列，刚截完就加入时，等同一份原图落盘后才提交暂存记录。
    public func setKeptOnShelf(_ entry: CaptureHistoryEntry, keep: Bool, completion: @escaping ShelfCompletion) {
        ioQueue.async { [self] in
            let result = (try? changeShelf(entry, keep: keep)) ?? .failed
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func changeShelf(_ entry: CaptureHistoryEntry, keep: Bool) throws -> ShelfResult {
        let id = entry.id
        guard entry.fileName == "shot-\(id.uuidString).png" else { return .failed }
        let (snapshot, inHistory) = stateLock.withLock {
            var next = shelf
            next.hidden.removeAll { old in old == id || committed.index(ofID: old) == nil }
            return (next, committed.index(ofID: id) != nil || pendingIndexLocked(id) != nil)
        }
        var next = snapshot
        let keptIndex = next.kept.index(ofID: id)
        if keep {
            guard isValidEntry(entry) else { return .failed }
            if keptIndex != nil { return .success(id) }
            guard next.kept.count < Self.shelfImageLimit else { return .full }
            next.kept.insert(entry, at: 0)
        } else {
            if let index = keptIndex {
                next.kept.remove(at: index)
            } else if !inHistory { return .success(id) }
            if inHistory { next.hidden.append(id) }
        }
        try JSONEncoder().encode(next).write(to: shelfURL, options: .atomic)
        stateLock.withLock { shelf = next }
        if !keep && !inHistory {
            stateLock.withLock { purgeCachesLocked(id) }
            deleteFiles(entry)
        }
        return .success(id)
    }

    public func loadCGImage(for entry: CaptureHistoryEntry) -> CGImage? {
        stateLock.lock()
        if let item = pendingItemLocked(entry.id) { stateLock.unlock(); return item.image }
        stateLock.unlock()

        let url = directoryURL.appendingPathComponent(entry.fileName)
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, opts as CFDictionary) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, opts as CFDictionary)
    }

    /// 预览只需要知道未来的路径。显示图片用 loadCGImage，使用磁盘文件前再校验是否存在。
    public func plannedFileURL(for entry: CaptureHistoryEntry) -> URL {
        directoryURL.appendingPathComponent(entry.fileName)
    }

    /// 普通路径查询不等待。只有拖放接收方真正请求文件时，才等这一项完成。
    public func fileURL(for entry: CaptureHistoryEntry, waitForWrite: Bool = false) -> URL? {
        if waitForWrite {
            let finished = stateLock.withLock { pendingItemLocked(entry.id)?.finished }
            finished?.wait()
        }
        guard stateLock.withLock({ containsLocked(entry.id) }) else { return nil }
        let url = plannedFileURL(for: entry)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// 返回顶部暂存架清晰卡片缩略图（零阻塞优先命中内存微缓存或小尺寸 thumb 文件，绝不等待 5K 原图写盘）
    public func shelfThumbnail(for entry: CaptureHistoryEntry) -> NSImage? {
        guard let cg = resolveThumbCG(for: entry) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) * 0.5, height: CGFloat(cg.height) * 0.5))
    }

    /// 返回菜单栏轻量预解码 `@2x` 位图图标（`28 × 18 pt` / `56 × 36 px`），仅在菜单展开时按需生成，不常驻 `212×124` 暂存架大缩略图
    public func menuThumbnail(for entry: CaptureHistoryEntry) -> NSImage? {
        stateLock.lock()
        if let cached = menuIconCache[entry.id] { stateLock.unlock(); return cached }
        let item = pendingItemLocked(entry.id)
        let cachedThumb = thumbCache[entry.id] ?? item?.thumb
        let pendingFull = item?.image
        stateLock.unlock()

        let srcCG: CGImage?
        if let cachedThumb {
            srcCG = cachedThumb
        } else if let pendingFull {
            srcCG = pendingFull
        } else {
            let thumbURL = directoryURL.appendingPathComponent(entry.thumbFileName)
            let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            if let src = CGImageSourceCreateWithURL(thumbURL as CFURL, opts as CFDictionary),
               let rawThumb = CGImageSourceCreateImageAtIndex(src, 0, opts as CFDictionary) {
                srcCG = rawThumb
            } else {
                let shotURL = directoryURL.appendingPathComponent(entry.fileName)
                let downOpts: [CFString: Any] = [
                    kCGImageSourceShouldCache: false,
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 120
                ]
                if let src = CGImageSourceCreateWithURL(shotURL as CFURL, opts as CFDictionary) {
                    srcCG = CGImageSourceCreateThumbnailAtIndex(src, 0, downOpts as CFDictionary)
                } else {
                    srcCG = nil
                }
            }
        }
        guard let srcCG, let icon = Self.makeMenuNSImage(from: srcCG) else { return nil }
        stateLock.withLock {
            if committed.index(ofID: entry.id) != nil { menuIconCache[entry.id] = icon }
        }
        return icon
    }

    private func resolveThumbCG(for entry: CaptureHistoryEntry) -> CGImage? {
        stateLock.lock()
        if let cached = thumbCache[entry.id] { stateLock.unlock(); return cached }
        let item = pendingItemLocked(entry.id)
        stateLock.unlock()
        if let item { return item.thumb ?? Self.makeThumbnailCGImage(from: item.image) }

        let thumbURL = directoryURL.appendingPathComponent(entry.thumbFileName)
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let src = CGImageSourceCreateWithURL(thumbURL as CFURL, opts as CFDictionary),
           let rawThumb = CGImageSourceCreateImageAtIndex(src, 0, opts as CFDictionary),
           let decoded = Self.makeAspectFillCGImage(from: rawThumb, width: max(1, rawThumb.width), height: max(1, rawThumb.height)) {
            cacheThumbnail(decoded, for: entry)
            return decoded
        }

        let shotURL = directoryURL.appendingPathComponent(entry.fileName)
        let downOpts: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 224
        ]
        guard let src = CGImageSourceCreateWithURL(shotURL as CFURL, opts as CFDictionary),
              let downCG = CGImageSourceCreateThumbnailAtIndex(src, 0, downOpts as CFDictionary),
              let bakedCG = Self.makeThumbnailCGImage(from: downCG) else { return nil }
        cacheThumbnail(bakedCG, for: entry)
        ioQueue.async { [weak self] in
            guard let self, self.stateLock.withLock({ self.containsLocked(entry.id) }) else { return }
            try? self.writePNG(bakedCG, scale: 2, to: thumbURL)
        }
        return bakedCG
    }

    private func cacheThumbnail(_ image: CGImage, for entry: CaptureHistoryEntry) {
        stateLock.withLock {
            if containsLocked(entry.id) { thumbCache[entry.id] = image }
        }
    }

    private func containsLocked(_ id: UUID) -> Bool {
        committed.index(ofID: id) != nil || shelf.kept.index(ofID: id) != nil
    }

    private func discardPendingLocked(_ id: UUID) -> Bool {
        guard let i = pendingIndexLocked(id) else { return false }
        pending.remove(at: i)
        purgeCachesLocked(id)
        return true
    }

    public func remove(id: UUID) {
        stateLock.lock(); defer { stateLock.unlock() }
        guard !discardPendingLocked(id), let i = committed.index(ofID: id) else { return }
        purgeCachesLocked(id)
        enqueueRemovalLocked([committed.remove(at: i)])
    }

    public func clearAll() {
        stateLock.lock(); defer { stateLock.unlock() }
        enqueueRemovalLocked(committed)
        pending.removeAll(); committed.removeAll()
        thumbCache.removeAll(); menuIconCache.removeAll()
    }

    private func enqueueRemovalLocked(_ removed: [CaptureHistoryEntry]) {
        ioQueue.async { [self] in
            for entry in removed { deleteFiles(entry) }
            refreshIndex()
        }
    }

    private func deleteFiles(_ entry: CaptureHistoryEntry) {
        guard !isKeptOnShelf(entry.id) else { return }
        try? FileManager.default.removeItem(at: plannedFileURL(for: entry))
        try? FileManager.default.removeItem(at: directoryURL.appendingPathComponent(entry.thumbFileName))
    }

    private func refreshIndex() {
        let entries = stateLock.withLock { committed }
        if entries.isEmpty {
            try? FileManager.default.removeItem(at: indexURL)
        } else {
            do { try writeIndex(entries) }
            catch { MSnipLog.warning(.capture, "History index update failed", error: error) }
        }
    }

    private func writeIndex(_ entries: [CaptureHistoryEntry]) throws {
        try JSONEncoder().encode(entries).write(to: indexURL, options: .atomic)
    }

    private static func makeThumbnailCGImage(from src: CGImage) -> CGImage? {
        makeAspectFillCGImage(from: src, width: 212, height: 124)
    }

    private static func makeMenuNSImage(from src: CGImage) -> NSImage? {
        guard let cg = makeAspectFillCGImage(from: src, width: 56, height: 36, cornerRadius: 5.0, framed: true) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        rep.size = NSSize(width: 28, height: 18)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep); img.cacheMode = .always
        return img
    }

    private static func makeAspectFillCGImage(from src: CGImage, width w: Int, height h: Int, cornerRadius: CGFloat = 0, framed: Bool = false) -> CGImage? {
        let cs = ColorSpaces.sRGB
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let dst = CGRect(x: 0, y: 0, width: w, height: h)
        if cornerRadius > 0 {
            ctx.addPath(CGPath(roundedRect: dst, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
            ctx.clip()
        }
        let srcRatio = CGFloat(src.width) / max(1.0, CGFloat(src.height)), dstRatio = dst.width / dst.height
        let drawRect = srcRatio > dstRatio
            ? CGRect(x: (dst.width - dst.height * srcRatio) * 0.5, y: 0, width: dst.height * srcRatio, height: dst.height)
            : CGRect(x: 0, y: (dst.height - dst.width / srcRatio) * 0.5, width: dst.width, height: dst.width / srcRatio)
        ctx.interpolationQuality = .medium
        ctx.draw(src, in: drawRect)
        if framed {
            ctx.setStrokeColor(CGColor(srgbRed: 0.52, green: 0.56, blue: 0.64, alpha: 0.34))
            ctx.setLineWidth(1.0)
            ctx.addPath(CGPath(roundedRect: dst.insetBy(dx: 0.5, dy: 0.5), cornerWidth: max(1, cornerRadius - 0.5), cornerHeight: max(1, cornerRadius - 0.5), transform: nil))
            ctx.strokePath()
        }
        return ctx.makeImage()
    }

    private func writePNG(_ image: CGImage, scale: CGFloat, to url: URL) throws {
        guard let data = CaptureImageExporter.encode(cgImage: image, scaleFactor: scale, format: .png) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: url, options: .atomic)
    }

    private func isValidEntry(_ entry: CaptureHistoryEntry) -> Bool {
        entry.fileName == "shot-\(entry.id.uuidString).png" && FileManager.default.fileExists(atPath: plannedFileURL(for: entry).path)
    }

    private func loadIndex() {
        if let data = try? Data(contentsOf: shelfURL), let decoded = try? JSONDecoder().decode(ShelfIndex.self, from: data) {
            var seen = Set<UUID>()
            shelf.kept = decoded.kept.filter { isValidEntry($0) && seen.insert($0.id).inserted }
            shelf.hidden = decoded.hidden
        }
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([CaptureHistoryEntry].self, from: data) else { return }
        committed = decoded.filter(isValidEntry)
        let excess = trimCommittedLocked()
        if committed.count != decoded.count { enqueueRemovalLocked(excess) }
    }
}

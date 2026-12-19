import CoreGraphics
import Foundation

/// 录屏剪辑导出倍速档位（预览与导出统一生效）
public enum MediaEditSpeed: Double, CaseIterable, Codable, Sendable {
    case half = 0.5
    case normal = 1.0
    case fast15 = 1.5
    case double = 2.0

    public var label: String {
        switch self {
        case .half:   return "0.5×"
        case .normal: return "1×"
        case .fast15: return "1.5×"
        case .double: return "2×"
        }
    }
}

/// GIF 剪辑与 MP4→GIF 导出画质/体积档位（控制最长边缩放与目标帧率上限）
public enum GIFExportQuality: String, CaseIterable, Codable, Sendable {
    case compact
    case balanced
    case crisp

    public var maxLongSide: Int {
        switch self {
        case .compact:  return 640
        case .balanced: return 960
        case .crisp:    return 1280
        }
    }

    public var targetFPS: Int {
        switch self {
        case .compact:  return 10
        case .balanced: return 12
        case .crisp:    return 15
        }
    }

    public var title: String {
        switch self {
        case .compact:  return L("轻巧")
        case .balanced: return L("标准")
        case .crisp:    return L("清晰")
        }
    }
}

/// 画面空间裁剪常用比例预设（自由 / 16:9 / 4:3 / 1:1）
public enum CropAspectPreset: String, CaseIterable, Sendable {
    case free
    case ratio16x9
    case ratio4x3
    case ratio1x1

    public var title: String {
        switch self {
        case .free:      return L("自由")
        case .ratio16x9: return "16:9"
        case .ratio4x3:  return "4:3"
        case .ratio1x1:  return "1:1"
        }
    }

    /// 宽/高像素比；`nil` 表示自由比例
    public var ratio: CGFloat? {
        switch self {
        case .free:      return nil
        case .ratio16x9: return 16.0 / 9.0
        case .ratio4x3:  return 4.0 / 3.0
        case .ratio1x1:  return 1.0
        }
    }

    /// 在给定原图尺寸内生成居中的最大比例归一化裁切框
    public func centeredNormalizedRect(for mediaSize: CGSize) -> CGRect? {
        guard let targetRatio = ratio, mediaSize.width >= 2, mediaSize.height >= 2 else { return nil }
        let srcRatio = mediaSize.width / mediaSize.height
        let normW: CGFloat
        let normH: CGFloat
        if srcRatio > targetRatio {
            normH = 1.0
            normW = min(1.0, targetRatio / srcRatio)
        } else {
            normW = 1.0
            normH = min(1.0, srcRatio / targetRatio)
        }
        return MediaClipEditPlan.sanitizedCropRect(CGRect(
            x: (1.0 - normW) * 0.5,
            y: (1.0 - normH) * 0.5,
            width: normW,
            height: normH
        ))
    }
}

/// 时间轴片段区间（源视频坐标，单位：秒，满足 `end >= start`）
public struct MediaTimeRange: Equatable, Hashable, Codable, Sendable {
    public var start: Double
    public var end: Double

    public init(start: Double, end: Double) {
        let s = max(0, start.isFinite ? start : 0)
        let e = max(s, end.isFinite ? end : s)
        self.start = s
        self.end = e
    }

    public var duration: Double { max(0, end - start) }
}

/// GIF 导出帧调度项：保留的源帧索引与按倍速换算后的展示时长
public struct GIFFramePlan: Equatable, Sendable {
    public let sourceIndex: Int
    public let delay: Double

    public init(sourceIndex: Int, delay: Double) {
        self.sourceIndex = sourceIndex
        self.delay = delay
    }
}

/// 剪映式磁吸单轨非破坏剪辑方案：
/// - 整条时间轴由有序不重叠的保留片段列表 `clips` 构成，支持 `⌘B` 分割、`⌫` 删除（前后自动磁吸）、拖拽边缘无损微调；
/// - 统一承载画面空间裁切、倍速、静音、GIF 画质挡位与 MP4/GIF 导出格式。
public struct MediaClipEditPlan: Equatable, Sendable {
    public static let minClipDuration: Double = 0.12

    public let totalDuration: Double
    public private(set) var clips: [MediaTimeRange]
    public var speed: MediaEditSpeed
    public var muteAudio: Bool
    /// 归一化画面裁剪框（左上角原点 `0...1`；`nil` 表示全画面）
    public var normalizedCropRect: CGRect?
    public var gifQuality: GIFExportQuality
    public let sourceFormat: RecordingFormat
    public var outputFormat: RecordingFormat

    public init(
        totalDuration: Double,
        sourceFormat: RecordingFormat,
        outputFormat: RecordingFormat? = nil,
        speed: MediaEditSpeed = .normal,
        muteAudio: Bool = false,
        normalizedCropRect: CGRect? = nil,
        gifQuality: GIFExportQuality = .balanced
    ) {
        let dur = max(Self.minClipDuration, totalDuration.isFinite ? totalDuration : 1.0)
        self.totalDuration = dur
        self.clips = [MediaTimeRange(start: 0, end: dur)]
        self.speed = speed
        self.muteAudio = muteAudio
        self.normalizedCropRect = Self.sanitizedCropRect(normalizedCropRect)
        self.gifQuality = gifQuality
        self.sourceFormat = sourceFormat
        self.outputFormat = outputFormat ?? sourceFormat
    }

    // MARK: - 磁吸单轨时间轴操作（分割 / 删除 / 边缘无损微调）

    /// 在磁吸时间轴坐标 `timelineSeconds`（未折算倍速的源保留秒数）处切开所在片段；成功返回新右侧片段索引
    @discardableResult
    public mutating func split(atTimelineSeconds timelineSec: Double) -> Int? {
        let mapped = sourcePosition(forTimelineSeconds: timelineSec)
        guard clips.indices.contains(mapped.clipIndex) else { return nil }
        let clip = clips[mapped.clipIndex]
        let cut = mapped.sourceTime
        guard cut - clip.start >= Self.minClipDuration,
              clip.end - cut >= Self.minClipDuration else { return nil }
        let left = MediaTimeRange(start: clip.start, end: cut)
        let right = MediaTimeRange(start: cut, end: clip.end)
        clips.replaceSubrange(mapped.clipIndex...mapped.clipIndex, with: [left, right])
        return mapped.clipIndex + 1
    }

    /// 删除指定片段（至少保留 1 段）；前后片段在磁吸轨道上自动无缝拼接，返回下一个应选中的片段索引
    @discardableResult
    public mutating func deleteClip(at index: Int) -> Int? {
        guard clips.count > 1, clips.indices.contains(index) else { return nil }
        clips.remove(at: index)
        return min(index, clips.count - 1)
    }

    /// 拖拽微调某一片段的左（入点）或右（出点）边界（非破坏性：可向相邻空隙拉回先前裁掉的源画面）
    @discardableResult
    public mutating func trimClipEdge(at index: Int, isStart: Bool, toSourceTime rawSec: Double) -> Bool {
        guard clips.indices.contains(index), rawSec.isFinite else { return false }
        let clip = clips[index]
        let lowerBound = index > 0 ? clips[index - 1].end : 0.0
        let upperBound = index + 1 < clips.count ? clips[index + 1].start : totalDuration
        if isStart {
            let clamped = min(clip.end - Self.minClipDuration, max(lowerBound, rawSec))
            guard abs(clamped - clip.start) > 0.0005 else { return false }
            clips[index] = MediaTimeRange(start: clamped, end: clip.end)
            return true
        } else {
            let clamped = max(clip.start + Self.minClipDuration, min(upperBound, rawSec))
            guard abs(clamped - clip.end) > 0.0005 else { return false }
            clips[index] = MediaTimeRange(start: clip.start, end: clamped)
            return true
        }
    }

    /// 兼容整体起止边界设置（仅在单片段时直接调整首尾）
    public mutating func setOuterTrim(start: Double, end: Double) {
        guard !clips.isEmpty else { return }
        _ = trimClipEdge(at: 0, isStart: true, toSourceTime: start)
        _ = trimClipEdge(at: clips.count - 1, isStart: false, toSourceTime: end)
    }

    // MARK: - 磁吸时间轴 ↔ 源素材时间映射

    /// 全部保留片段（即磁吸轨道片段列表）
    public func keptSegments() -> [MediaTimeRange] { clips }

    /// 保留的源素材总时长（磁吸轨道总长，未折算倍速）
    public var sourceKeptDuration: Double {
        clips.reduce(0.0) { $0 + $1.duration }
    }

    /// 最终导出成品时长（已折算倍速）
    public var outputDuration: Double {
        max(0.08, sourceKeptDuration / speed.rawValue)
    }

    /// 界面与导出按相同的 0.1 秒精度判断，避免倍速与片段相加的舍入误差。
    public static func displayDuration(_ seconds: Double) -> Double {
        (max(0, seconds) * 10).rounded() / 10
    }

    public var exceedsGIFDurationLimit: Bool {
        sourceFormat == .mp4 && outputFormat == .gif
            && Self.displayDuration(outputDuration) > MediaClipExporter.maxGIFOutputDuration
    }

    /// 各片段在磁吸轨道上的起止时间（单位：源保留秒数）
    public func timelineRanges() -> [MediaTimeRange] {
        var acc = 0.0
        return clips.map { c in
            let r = MediaTimeRange(start: acc, end: acc + c.duration)
            acc += c.duration
            return r
        }
    }

    /// 将磁吸轨道时间 `t`（`0...sourceKeptDuration`）映射至对应的片段索引与源视频时间
    public func sourcePosition(forTimelineSeconds t: Double) -> (clipIndex: Int, sourceTime: Double) {
        guard !clips.isEmpty else { return (0, 0) }
        let clamped = max(0, min(sourceKeptDuration, t.isFinite ? t : 0))
        var acc = 0.0
        for (i, clip) in clips.enumerated() {
            let nextAcc = acc + clip.duration
            if clamped <= nextAcc + 0.0001 || i == clips.count - 1 {
                let offset = min(clip.duration, max(0, clamped - acc))
                return (i, clip.start + offset)
            }
            acc = nextAcc
        }
        let last = clips[clips.count - 1]
        return (clips.count - 1, last.end)
    }

    /// 将源视频时间 `s` 映射回磁吸轨道时间（找不到时返回 `nil`）
    public func timelineSeconds(forSourceTime s: Double, preferredClipIndex: Int? = nil) -> Double? {
        guard !clips.isEmpty, s.isFinite else { return nil }
        let eps = 0.02
        if let pref = preferredClipIndex, clips.indices.contains(pref) {
            let c = clips[pref]
            if s >= c.start - eps && s <= c.end + eps {
                let before = clips[0..<pref].reduce(0.0) { $0 + $1.duration }
                return before + min(c.duration, max(0, s - c.start))
            }
        }
        var acc = 0.0
        for clip in clips {
            if s >= clip.start - eps && s <= clip.end + eps {
                return acc + min(clip.duration, max(0, s - clip.start))
            }
            acc += clip.duration
        }
        return nil
    }

    /// 播放推进时的跳段解析：落在已删缝隙时自动跳到下一保留片段起点；到达总结尾时返回 `nil`
    public func nextPlayableSourcePosition(
        from sourceSec: Double,
        currentClipIndex: Int? = nil,
        epsilon: Double = 0.015
    ) -> (clipIndex: Int, sourceTime: Double)? {
        guard !clips.isEmpty else { return nil }
        if let idx = currentClipIndex, clips.indices.contains(idx) {
            let c = clips[idx]
            if sourceSec >= c.start - epsilon && sourceSec < c.end - epsilon {
                return (idx, max(c.start, sourceSec))
            }
            if sourceSec >= c.end - epsilon {
                if idx + 1 < clips.count {
                    return (idx + 1, clips[idx + 1].start)
                }
                return nil
            }
        }
        for (i, clip) in clips.enumerated() {
            if sourceSec < clip.start - epsilon {
                return (i, clip.start)
            }
            if sourceSec >= clip.start - epsilon && sourceSec < clip.end - epsilon {
                return (i, max(clip.start, sourceSec))
            }
        }
        return nil
    }

    // MARK: - 画面裁切与导出资格判定

    public var hasCrop: Bool { Self.sanitizedCropRect(normalizedCropRect) != nil }

    public static func sanitizedCropRect(_ rect: CGRect?) -> CGRect? {
        guard let r = rect, r.width.isFinite, r.height.isFinite, r.minX.isFinite, r.minY.isFinite else { return nil }
        let x0 = min(max(0, r.minX), 0.92)
        let y0 = min(max(0, r.minY), 0.92)
        let x1 = max(x0 + 0.08, min(1.0, r.maxX))
        let y1 = max(y0 + 0.08, min(1.0, r.maxY))
        let clean = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        if clean.minX <= 0.005 && clean.minY <= 0.005 && clean.width >= 0.99 && clean.height >= 0.99 {
            return nil
        }
        return clean
    }

    public func pixelCropRect(for sourceSize: CGSize, evenAligned: Bool) -> CGRect {
        let sw = max(2, Int(sourceSize.width.rounded()))
        let sh = max(2, Int(sourceSize.height.rounded()))
        guard let norm = Self.sanitizedCropRect(normalizedCropRect) else {
            let w = evenAligned ? max(16, sw & ~1) : sw
            let h = evenAligned ? max(16, sh & ~1) : sh
            return CGRect(x: 0, y: 0, width: w, height: h)
        }
        var x = Int((norm.minX * Double(sw)).rounded())
        var y = Int((norm.minY * Double(sh)).rounded())
        var w = max(16, Int((norm.width * Double(sw)).rounded()))
        var h = max(16, Int((norm.height * Double(sh)).rounded()))
        if evenAligned {
            x &= ~1; y &= ~1
            w = max(16, w & ~1)
            h = max(16, h & ~1)
        }
        x = min(max(0, x), max(0, sw - w))
        y = min(max(0, y), max(0, sh - h))
        w = min(w, sw - x)
        h = min(h, sh - y)
        if evenAligned { w = max(16, w & ~1); h = max(16, h & ~1) }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    public var isIdentityExport: Bool {
        let eps = max(0.01, totalDuration * 0.005)
        let gifRecompress = (sourceFormat == .gif && outputFormat == .gif && gifQuality == .compact)
        return sourceFormat == outputFormat
            && clips.count == 1
            && clips[0].start <= eps
            && clips[0].end >= totalDuration - eps
            && !hasCrop
            && speed == .normal
            && !muteAudio
            && !gifRecompress
    }

    public var isLosslessPassthroughEligible: Bool {
        sourceFormat == .mp4
            && outputFormat == .mp4
            && clips.count == 1
            && !hasCrop
            && speed == .normal
            && !muteAudio
    }

    /// 规划 GIF 导出帧序列：按保留片段筛选 + 倍速缩放时长 + 合并过密微帧
    public func planGIFFrames(
        frameStartTimes: [Double],
        frameDelays: [Double],
        minFrameDelay: Double = 0.03,
        maxFrameDelay: Double = 2.0
    ) -> [GIFFramePlan] {
        let count = min(frameStartTimes.count, frameDelays.count)
        guard count > 0, !clips.isEmpty else { return [] }

        var raw: [GIFFramePlan] = []
        raw.reserveCapacity(count)
        for i in 0..<count {
            let fStart = frameStartTimes[i]
            let fDur = max(0.02, frameDelays[i])
            let fEnd = fStart + fDur
            var overlap = 0.0
            for seg in clips {
                let lo = max(fStart, seg.start)
                let hi = min(fEnd, seg.end)
                if hi > lo { overlap += (hi - lo) }
            }
            if overlap >= min(0.01, fDur * 0.25) {
                raw.append(GIFFramePlan(sourceIndex: i, delay: overlap / speed.rawValue))
            }
        }
        if raw.isEmpty {
            let anchor = clips[0].start
            let bestIdx = (0..<count).min(by: { abs(frameStartTimes[$0] - anchor) < abs(frameStartTimes[$1] - anchor) }) ?? 0
            return [GIFFramePlan(sourceIndex: bestIdx, delay: max(minFrameDelay, min(maxFrameDelay, outputDuration)))]
        }

        var coalesced: [GIFFramePlan] = []
        coalesced.reserveCapacity(raw.count)
        var pendingDelay = 0.0
        for item in raw {
            let combined = item.delay + pendingDelay
            if combined < minFrameDelay && !coalesced.isEmpty {
                pendingDelay = combined
            } else {
                coalesced.append(GIFFramePlan(sourceIndex: item.sourceIndex, delay: min(maxFrameDelay, max(minFrameDelay, combined))))
                pendingDelay = 0.0
            }
        }
        if pendingDelay > 0.001, let last = coalesced.popLast() {
            coalesced.append(GIFFramePlan(sourceIndex: last.sourceIndex, delay: min(maxFrameDelay, last.delay + pendingDelay)))
        }
        return coalesced
    }
}

/// 剪辑器全链路撤销 / 重做历史栈（60 步 CoW 快照，支持连续拖拽合并为单步撤销）
public struct MediaClipEditHistory: Sendable {
    private static let maxSteps = 60

    public let initial: MediaClipEditPlan
    public var current: MediaClipEditPlan
    private var undoStack: [MediaClipEditPlan] = []
    private var redoStack: [MediaClipEditPlan] = []
    private var dragSnapshot: MediaClipEditPlan?

    public init(initial: MediaClipEditPlan) {
        self.initial = initial
        self.current = initial
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var hasEdits: Bool { current != initial }

    @discardableResult
    public mutating func commit(_ transform: (inout MediaClipEditPlan) -> Bool) -> Bool {
        var next = current
        guard transform(&next), next != current else { return false }
        pushUndo(current)
        current = next
        return true
    }

    public mutating func beginTransaction() {
        if dragSnapshot == nil { dragSnapshot = current }
    }

    public mutating func updateWithoutHistory(_ transform: (inout MediaClipEditPlan) -> Void) {
        transform(&current)
    }

    public mutating func commitTransaction() {
        guard let snap = dragSnapshot else { return }
        dragSnapshot = nil
        guard snap != current else { return }
        pushUndo(snap)
    }

    @discardableResult
    public mutating func undo() -> Bool {
        dragSnapshot = nil
        guard let prev = undoStack.popLast() else { return false }
        redoStack.append(current)
        current = prev
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        dragSnapshot = nil
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(current)
        current = next
        return true
    }

    @discardableResult
    public mutating func resetAll() -> Bool {
        dragSnapshot = nil
        guard current != initial else { return false }
        pushUndo(current)
        current = initial
        return true
    }

    private mutating func pushUndo(_ snapshot: MediaClipEditPlan) {
        undoStack.append(snapshot)
        if undoStack.count > Self.maxSteps {
            undoStack.removeFirst(undoStack.count - Self.maxSteps)
        }
        redoStack.removeAll()
    }
}

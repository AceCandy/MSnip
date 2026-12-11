import CoreGraphics
import Foundation

/// 长截图实时预览：按固定宽度缩放的一段窗口（长图变长时不会越缩越窄），以及当前画面在长图里的位置
public struct ScrollStitchPreview: @unchecked Sendable {
    /// 窗口内容，已按输出方向摆正（横向长截图时为横图）
    public let image: CGImage
    public let axis: ScrollStitchAxis
    /// 预览像素 / 原图像素
    public let scale: CGFloat
    /// 以下沿拼接方向计量，单位为原图像素：长图总长、窗口起点与长度、当前画面起点（跟丢时为 nil）与长度
    public let totalLengthPx: Int
    public let windowStartPx: Int
    public let windowLengthPx: Int
    public let viewStartPx: Int?
    public let viewLengthPx: Int

    public init(image: CGImage, axis: ScrollStitchAxis, scale: CGFloat, totalLengthPx: Int, windowStartPx: Int,
                windowLengthPx: Int, viewStartPx: Int?, viewLengthPx: Int) {
        self.image = image; self.axis = axis; self.scale = scale
        self.totalLengthPx = totalLengthPx; self.windowStartPx = windowStartPx; self.windowLengthPx = windowLengthPx
        self.viewStartPx = viewStartPx; self.viewLengthPx = viewLengthPx
    }
}

/// 纵向的两个方向共用页面坐标，首帧顶为 0。只在已采集区间的外端写入新正文。
public final class BidirectionalScrollStitcher: @unchecked Sendable {
    public typealias StepResult = ScrollStitcher.StepResult
    private typealias Frame = ScrollViewTracker.Frame
    private let lock = NSLock()
    private var tracker = ScrollViewTracker()
    private var canvas: ScrollPageCanvas?
    private var direction: ScrollStitchAxis
    private let maxHeight: Int, maxPixels: Int, undoBudget: Int
    private var trim = (top: 0, bottom: 0), lastStart = 0
    /// 已滚到页顶 / 页底的一端认定到头时画面所在的页面位置：这一端按这一帧截齐，不裁上下文，
    /// 保留框外核准过随正文移动的行；回弹时多接的一截（页面被拉出页端露出的底色）也随之去掉
    private var reachedAt: (top: Int?, bottom: Int?) = (nil, nil)
    /// 用户往长图一端外推时记下的画面，见 `edgeProbe`
    private var probe: (serial: Int, atEnd: Bool, start: Frame, seen: Int?)?
    private var probeSerial = 0
    private var ended = false, limited = false
    private var animationBands: UInt16 = 0
    private var motionEvidence = ScrollMotionEvidence()
    private var missedFrames = 0, disputedGap = false

    public init(maxHeightPx: Int = ScrollStitcher.defaultMaxHeightPx, axis: ScrollStitchAxis = .vertical,
                undoByteBudget: Int = 64 * 1024 * 1024, maxOutputPixels: Int = 64 * 1024 * 1024) {
        maxHeight = max(1200, maxHeightPx); maxPixels = max(1, maxOutputPixels)
        undoBudget = max(0, undoByteBudget); direction = axis
    }

    private func activeRows(_ c: ScrollPageCanvas) -> Range<Int> {
        let r = c.range
        let lower = reachedAt.top.map { min(max(r.lowerBound, $0), r.upperBound) } ?? r.lowerBound + trim.top
        let upper = reachedAt.bottom.map { max(min(r.upperBound, $0 + c.height), r.lowerBound) } ?? r.upperBound - trim.bottom
        guard lower < upper else { return r }
        return lower..<upper
    }
    public var axis: ScrollStitchAxis { lock.withLock { direction } }
    public var totalHeightPx: Int { lock.withLock { canvas.map { activeRows($0).count } ?? 0 } }
    public var outputSizePx: (width: Int, height: Int) {
        lock.withLock {
            guard let c = canvas else { return (0, 0) }
            let n = activeRows(c).count
            return direction == .vertical ? (c.width, n) : (n, c.width)
        }
    }
    public var prependedLengthPx: Int { lock.withLock { -(canvas?.range.lowerBound ?? 0) } }
    public var canUndoAppend: Bool { lock.withLock { canvas?.canUndo ?? false } }

    /// 按选区或上下文重拼时，校验同一帧已经由选区认出的页面位置。
    var confirmedViewTop: Int? { lock.withLock { tracker.state == .locked ? tracker.last?.top : nil } }

    func setContextTrim(top: Int, bottom: Int) { lock.withLock { trim = (max(0, top), max(0, bottom)) } }

    enum EdgeCheck: Equatable { case reached(new: Bool), waiting, stale }

    /// 触控板回弹的幅度上限：采集画面高度的三分之一
    private static func bounceSlack(_ c: ScrollPageCanvas, viewport: Int) -> Int { max(c.height, viewport) / 3 }

    /// 用户开始往长图一端外推（atEnd：往下）。画面停在这一端，或回弹后停在离这一端不远处，
    /// 才记下当时的画面并返回编号；之后用 `checkEdge` 判断页面是否到头。viewport 为裁剪前的采集画面高度
    func edgeProbe(atEnd: Bool, viewport: Int) -> Int? {
        lock.withLock {
            guard let c = canvas, !limited, tracker.state == .locked, let v = tracker.last,
                  (0...Self.bounceSlack(c, viewport: viewport)).contains(atEnd ? c.high.view.top - v.top : v.top - c.low.view.top) else { return nil }
            probeSerial += 1
            probe = (probeSerial, atEnd, v, nil)
            return probeSerial
        }
    }

    /// 推过之后画面停住，连续两次检查都在同一处，且同一页面位置的内容没有成片变化（滚动驱动的动画会让页面
    /// 原地不动却换了画面），才认定这一端到头。停住的地方须在起点靠里一侧，或者这一端在推的过程中接长了、
    /// 画面又退了回来：触控板回弹先把页面拉出页端再弹回，往外推时页面不会自己往回走。
    /// 页面往外走过超过回弹幅度，说明它真的在滚动
    func checkEdge(_ serial: Int, viewport: Int) -> EdgeCheck {
        lock.withLock {
            guard let p = probe, p.serial == serial, let c = canvas, !limited, tracker.state == .locked,
                  let v = tracker.last else { return .stale }
            let slack = Self.bounceSlack(c, viewport: viewport), end = p.atEnd ? c.high.view.top : c.low.view.top
            let grown = p.atEnd ? end - p.start.top : p.start.top - end, behind = p.atEnd ? end - v.top : v.top - end
            guard grown <= slack, behind <= slack else { probe = nil; return .stale }
            let beyondStart = p.atEnd ? v.top > p.start.top : v.top < p.start.top
            guard !beyondStart || (grown > 0 && behind > 0) else { probe!.seen = nil; return .waiting }
            guard p.seen == v.top else { probe!.seen = v.top; return .waiting }
            probe = nil
            let body = c.mask.top..<(c.height - c.mask.bottom)
            let diff = Self.changedRows(p.start, v, body: body)
            guard diff.changed < max(48, diff.overlap / 8) else { return .stale }
            let old = p.atEnd ? reachedAt.bottom : reachedAt.top
            if p.atEnd { reachedAt.bottom = v.top } else { reachedAt.top = v.top }
            guard activeRows(c).count <= max(c.height, min(maxHeight, maxPixels / c.width)) else {
                if p.atEnd { reachedAt.bottom = old } else { reachedAt.top = old }
                return .stale
            }
            return .reached(new: old != v.top)
        }
    }

    /// 两帧里同一页面位置、都在正文区内的行，有多少行不同
    private static func changedRows(_ a: Frame, _ b: Frame, body: Range<Int>) -> (changed: Int, overlap: Int) {
        let from = max(a.top + body.lowerBound, b.top + body.lowerBound), to = min(a.top + body.upperBound, b.top + body.upperBound)
        guard from < to else { return (0, 0) }
        var changed = 0
        for p in from..<to where a.digest.rows[p - a.top].fullDiff(to: b.digest.rows[p - b.top]) > 6 { changed += 1 }
        return (changed, to - from)
    }

    /// 两端各比只截选区多出（负数为少了）多少行
    var reachedRows: (top: Int, bottom: Int) {
        lock.withLock {
            guard let c = canvas else { return (0, 0) }
            let r = c.range, active = activeRows(c)
            return (reachedAt.top == nil ? 0 : r.lowerBound + trim.top - active.lowerBound,
                    reachedAt.bottom == nil ? 0 : active.upperBound - (r.upperBound - trim.bottom))
        }
    }

    /// 改用上下文从起点重拼时，沿用旧拼接器已经认出的页顶 / 页底；新拼接器在这一端接得更远时不沿用
    func inheritReached(from other: BidirectionalScrollStitcher) {
        let (at, ends) = other.lock.withLock { (other.reachedAt, other.canvas.map { ($0.low.view.top, $0.high.view.top) }) }
        lock.withLock {
            guard let c = canvas, let ends else { return }
            if ends.0 == c.low.view.top { reachedAt.top = at.top }
            if ends.1 == c.high.view.top { reachedAt.bottom = at.bottom }
        }
    }

    public func reset(axis: ScrollStitchAxis) {
        lock.withLock { direction = axis; canvas = nil; tracker = ScrollViewTracker(); ended = false; limited = false; animationBands = 0; motionEvidence = ScrollMotionEvidence(); missedFrames = 0; disputedGap = false; lastStart = 0; trim = (0, 0); reachedAt = (nil, nil); probe = nil }
    }
    @discardableResult public func undoLastAppend() -> Bool {
        lock.withLock {
            guard let (edge, above) = canvas?.undo(), let c = canvas else { return false }
            if above { reachedAt.top = nil } else { reachedAt.bottom = nil }
            probe = nil
            tracker = ScrollViewTracker()
            for f in [c.first, c.low.view, c.high.view, edge] {
                tracker.lock(f.digest, marks: f.marks, at: f.top, body: c.mask.top..<(c.height - c.mask.bottom), ignoring: c.mask.ignoredBands)
            }
            limited = false; animationBands = 0; motionEvidence = ScrollMotionEvidence(); missedFrames = 0; disputedGap = false
            return true
        }
    }

    func interruptedCapture() -> StepResult {
        lock.withLock {
            missedFrames = min(2, missedFrames + 1)
            return tracker.interrupt()
        }
    }

    public func ingest(frame: CGImage) -> StepResult { ingest(frame: frame, acrossVerifiedGap: false) }

    /// veto：用更大的取景核对这一帧相对最近一次锁定的位移，返回 true 时这一帧按跟丢处理
    func ingest(frame: CGImage, acrossVerifiedGap: Bool, contextPanel: ScrollPixelRect? = nil, veto: ((Int) -> Bool)? = nil) -> StepResult {
        lock.lock(); defer { lock.unlock() }
        guard !ended else { return .unchanged }
        if limited { return .reachedHeightLimit }
        defer {
            if tracker.state == .locked { missedFrames = 0; disputedGap = false }
            else { missedFrames = min(2, missedFrames + 1) }
        }
        guard let input = direction == .horizontal ? ImageTransform.rotateClockwise90(frame) : frame,
              input.width >= 24, input.height >= 32 else {
            return tracker.last == nil ? .unchanged : tracker.interrupt()
        }
        if let last = tracker.last, input.width != last.digest.image.width || input.height != last.digest.image.height {
            return tracker.interrupt()
        }
        let digest = ScrollFrameDigest.build(for: input, contextPanel: contextPanel)
        guard let last = tracker.last else {
            guard let copy = digest.detachedCopy() else { return .mismatchLostOverlap }
            tracker.lock(copy, marks: ScrollLandmarks(digest), at: 0, body: 0..<input.height, ignoring: 0)
            canvas = ScrollPageCanvas(first: tracker.last!, undoBudget: undoBudget)
            if trim.top + trim.bottom > 0, trim.top + trim.bottom < input.height {
                canvas!.selectedRows = trim.top..<(input.height - trim.bottom)
            }
            let n = activeRows(canvas!).count
            limited = n >= min(maxHeight, maxPixels / input.width)
            return direction == .vertical ? .initialized(widthPx: input.width, heightPx: n) : .initialized(widthPx: n, heightPx: input.width)
        }
        if acrossVerifiedGap {
            tracker.miss(digest, marks: ScrollLandmarks(digest), ambiguous: false)
            return .mismatchLostOverlap
        }
        let oldState = tracker.state
        // 停住时的快路只供连续锁定的视口。失步后就算看上去与最后一帧相同，也得有正文地标才能重新锁定。
        if oldState == .locked && zip(digest.rows, last.digest.rows).allSatisfy({ $0.bands == $1.bands && $0.chroma == $1.chroma && $0.energy == $1.energy }) {
            if ScrollFrameDigest.scrollerZoneDiffers(digest, last.digest), let copy = digest.detachedCopy() {
                canvas?.refresh(Frame(top: last.top, digest: copy, marks: last.marks))
            }
            return .unchanged
        }
        let marks = ScrollLandmarks(digest)
        let result = locate(digest, marks: marks)
        guard let top = result.top, let copy = digest.detachedCopy() else {
            tracker.miss(digest, marks: marks, ambiguous: result.ambiguous)
            return .mismatchLostOverlap
        }
        if let veto, veto(top - last.top) {
            tracker.miss(digest, marks: marks, ambiguous: false)
            return .mismatchLostOverlap
        }
        let previousLength = canvas!.length
        guard accept(copy, marks: marks, at: top) else {
            tracker.miss(digest, marks: marks, ambiguous: false)
            return .mismatchLostOverlap
        }
        let acceptedTop = tracker.last!.top
        if oldState != .locked {
            // 逐帧从已定位置反查暂存帧，仅补有唯一地标且接得上边界的帧，最后视口仍指向当前帧。
            let buffered = tracker.takeWaiting()
            var ref = tracker.last!
            for pending in buffered.reversed() {
                let pm = ScrollLandmarks(pending)
                let mask = canvas!.mask
                guard case .found(let dy) = pm.displacement(from: ref.marks, body: mask.top..<(input.height - mask.bottom),
                                                            ignoring: pm.excludedBands(outside: mask.columns(width: input.width))),
                      abs(dy) < input.height, accept(pending, marks: pm, at: ref.top + dy) else { break }
                ref = tracker.last!
            }
            tracker.lock(copy, marks: marks, at: acceptedTop, body: canvas!.mask.top..<(input.height - canvas!.mask.bottom), ignoring: canvas!.mask.ignoredBands)
        }
        if limited { return .reachedHeightLimit }
        let added = canvas!.length - previousLength
        if added > 0 { return .appended(addedPx: added, totalHeightPx: activeRows(canvas!).count) }
        return oldState != .locked || acceptedTop != last.top ? .scrolledBackward : .unchanged
    }

    /// 先从有辨识度的地标取位移，再核对像素。上一次锁定的图已经滚远时，取页面索引里的绝对位置。
    private func locate(_ d: ScrollFrameDigest, marks: ScrollLandmarks) -> (top: Int?, ambiguous: Bool) {
        guard let last = tracker.last, let c = canvas else { return (nil, false) }
        let body = c.mask.top..<(d.image.height - c.mask.bottom)
        let mask = marks.excludedBands(outside: c.mask.columns(width: c.width)) | animationBands
        let local = tracker.displacement(of: marks, from: last.marks, body: body, ignoring: mask)
        var top: Int?
        if case .found(let dy) = local {
            top = last.top + dy
            // 失步之后还能碰到与最后一帧相似的旧段落，要和可核验的历史位置一致。
            if tracker.state == .locked { return (top, false) }
        }
        var tested: Set<Int> = [last.top]
        for edge in [c.first, c.low.view, c.high.view] where tested.insert(edge.top).inserted {
            if case .found(let dy) = tracker.displacement(of: marks, from: edge.marks, body: body, ignoring: mask) {
                let pos = edge.top + dy
                if let top, top != pos { return (nil, true) }
                top = pos
            }
        }
        let past = tracker.revisit(marks, body: body, ignoring: mask, within: c.low.view.top...c.high.view.top, skipping: tested)
        if case .ambiguous = past { return (nil, true) }
        if case .found(let pos) = past {
            if let top, top != pos { return (nil, true) }
            top = pos
        }
        // 旧帧可能只看得到卡片。要从最后一帧所在的端点向外写，端点也须核准同一位移。
        if let position = top, local != .found(position - last.top) {
            let extendsAbove = last.top == c.low.view.top && position < last.top
            let extendsBelow = last.top == c.high.view.top && position > last.top
            if extendsAbove || extendsBelow { top = nil }
        }
        // 演示区重绘会干扰文字地标。正文横线与分区文字可核准首步，或从已锁定的边缘继续向外拼。
        let extending = c.low.view.top != c.high.view.top
        let atEdge = last.top == c.low.view.top || last.top == c.high.view.top
        if local == .unverified, top == nil, !extending || (tracker.state == .locked && atEdge),
           let dy = ScrollLayoutGuides.displacement(from: last, to: d, marks: marks, mask: c.mask, extending: extending),
           !extending || (dy < 0 ? last.top == c.low.view.top : last.top == c.high.view.top) {
            return (last.top + dy, false)
        }
        if local == .unverified, top == nil, c.selectedRows != nil, extending, tracker.state == .locked, atEdge,
           let dy = marks.colorDisplacement(from: last.marks, body: body, ignoring: mask),
           dy < 0 ? last.top == c.low.view.top : last.top == c.high.view.top {
            return (last.top + dy, false)
        }
        if top == nil, extending, atEdge, tracker.state == .locked, animationBands == 0,
           local == .ambiguous || local == .unverified {
            let down = last.top == c.high.view.top
            if let step = ScrollForegroundLayout.displacement(earlier: down ? last.digest : d,
                                                              later: down ? d : last.digest, mask: c.mask) {
                return (last.top + (down ? step : -step), false)
            }
        }
        return (top, local == .ambiguous || local == .unverified)
    }

    private func accept(_ d: ScrollFrameDigest, marks: ScrollLandmarks, at proposedTop: Int) -> Bool {
        var top = proposedTop
        guard let lo = canvas?.low.view, let hi = canvas?.high.view else { return false }
        if top < lo.top || top > hi.top {
            let above = top < lo.top, edge = above ? lo : hi
            let proposed = top - edge.top
            guard !limited, abs(proposed) < d.image.height else { return false }
            let animation = canvas!.mask.animationLanes(edge.digest, d, dy: proposed)
            if animation != 0 {
                // 下帧从演示以外找正文笔画。演示刚好在中央时，滚动正文的地标也可能被它压过。
                if animation.nonzeroBitCount < 14 { animationBands = animation }
                return false
            }
            if tracker.last?.top != edge.top {
                // 一次折返可能在内部旧帧中定位成功。新条带还得和实际写入端有共同的正文，页脚重排时两者未必相同。
                let mask = canvas!.mask
                guard marks.confirms(dy: proposed, against: edge.marks, body: mask.top..<(d.image.height - mask.bottom),
                                     ignoring: marks.excludedBands(outside: mask.columns(width: d.image.width))) else { return false }
            }
            // 折返时另一个已知位置也核准了原坐标。写入端若给出不同位移，这一帧留待重新定位。
            guard let dy = motionEvidence.checkedDisplacement(edge.digest, d, dy: proposed, mask: canvas!.mask),
                  dy == proposed || tracker.last?.top == edge.top else { return false }
            guard ScrollInsetPanel.permitsWrite(from: edge, to: d, marks: marks, dy: dy, mask: canvas!.mask) else { return false }
            if tracker.state != .locked || disputedGap {
                let mask = canvas!.mask, bottom = d.image.height - canvas!.mask.bottom
                let rows = min(mask.top, bottom)..<bottom
                // 刚跳过一帧，写入端只剩很薄的重叠时，也可能整段文字在局部重排。
                let remote = missedFrames >= 2 ? abs(dy) * 3 >= rows.count : abs(dy) * 4 >= rows.count * 3
                if remote,
                   !ScrollMotionEvidence.permitsRemoteWrite(from: edge.digest.sampler, to: d.sampler, dy: dy,
                                                           rows: rows, columns: mask.columns(width: d.image.width),
                                                           overlays: mask.overlays.map { ($0.x, $0.y) }) {
                    // 回到近处重新锁定后，同次补写的缓存帧仍要核对这段已经受过质疑的远移。
                    disputedGap = true
                    return false
                }
            }
            top = edge.top + dy
            let a = above ? d : edge.digest, b = above ? edge.digest : d
            let margins = ScrollFrameDigest.refineStaticMargins(ScrollFrameDigest.detectStaticMargins(a: a.rows, b: b.rows, height: d.image.height),
                                                                 a: a, b: b, height: d.image.height)
            guard canvas!.extend(to: Frame(top: top, digest: d, marks: marks), above: above, margins: margins) else { return false }
            if above { reachedAt.top = nil } else { reachedAt.bottom = nil }
            animationBands = 0
            let limit = max(d.image.height - trim.top - trim.bottom, min(maxHeight, maxPixels / d.image.width))
            let excess = activeRows(canvas!).count - limit
            if excess >= 0 {
                canvas!.clipAtLimit(excess, above: above)
                limited = true
            }
        }
        let m = canvas!.mask
        tracker.lock(d, marks: marks, at: top, body: m.top..<(d.image.height - m.bottom), ignoring: m.ignoredBands)
        return true
    }

    public func finishAndRender() -> CGImage? {
        lock.lock()
        guard !ended, let c = canvas else { lock.unlock(); return nil }
        let r = activeRows(c), axis = direction
        ended = true; canvas = nil; tracker = ScrollViewTracker(); lock.unlock()
        c.releaseHistory()
        return c.render(rows: r, scale: 1, axis: axis, preview: false)
    }

    public func renderPreview(crossPx: Int, longPx: Int) -> ScrollStitchPreview? {
        lock.lock(); defer { lock.unlock() }
        guard let c = canvas, crossPx > 8, longPx > 8 else { return nil }
        let r = activeRows(c), scale = CGFloat(crossPx) / CGFloat(c.width)
        let shown = min(r.count, max(1, Int(CGFloat(longPx) / scale)))
        let n = c.height - trim.top - trim.bottom
        let view = tracker.state == .locked ? tracker.last.map { min(max(0, $0.top + trim.top - r.lowerBound), r.count - n) } : nil
        let start = min(max(0, view.map { $0 + (n - shown) / 2 } ?? lastStart), r.count - shown)
        lastStart = start
        let rows = (r.lowerBound + start)..<(r.lowerBound + start + shown)
        guard let image = c.render(rows: rows, scale: scale, axis: direction, preview: true) else { return nil }
        return ScrollStitchPreview(image: image, axis: direction, scale: scale, totalLengthPx: r.count, windowStartPx: start,
                                   windowLengthPx: shown, viewStartPx: view, viewLengthPx: n)
    }
}

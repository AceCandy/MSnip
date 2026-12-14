import CoreGraphics
import Foundation

/// 矮选区的采集几何。应用和回放传入相同的窗口边界与比例，就会取到相同的像素行。
public enum ScrollContextGeometry {
    /// 只覆盖选区中心的窗口可能在目标后面。允许从屏幕边缘拖起时多框进少量边框。
    package static func fits(_ selection: CGRect, in bounds: CGRect) -> Bool {
        guard !bounds.isEmpty, !bounds.isInfinite, !selection.isEmpty else { return false }
        return bounds.insetBy(dx: -min(16, selection.width / 10), dy: -min(16, selection.height / 10)).contains(selection)
    }

    /// 两个矩形都是左上角原点的逻辑点。返回的选区行以采集帧顶部为 0，单位是物理像素。
    public static func plan(selection: CGRect, within bounds: CGRect, scale: CGFloat)
        -> (captureRect: CGRect, selectionRows: Range<Int>?) {
        let unchanged: (CGRect, Range<Int>?) = (selection, nil)
        guard scale.isFinite, scale > 0, selection.height < 400, fits(selection, in: bounds) else { return unchanged }
        // 和 SCStream 一样分别对原点、高度取整。窗口若卡在半个像素上，允许采集的边缘向内取整。
        let top = (selection.minY * scale).rounded(), height = (selection.height * scale).rounded()
        let up = max(0, top - ceil(bounds.minY * scale)), down = max(0, floor(bounds.maxY * scale) - (top + height))
        guard height >= 32 else { return unchanged }
        // 常规取景外至多再拍半个选区，外侧只有在滚动时核对过才会用于拼接。选区贴着窗口一边时，另一边一直截到
        // 窗口边，滚到页顶、页底时那几行才补得进长图。居中的选区不这样取：窗口边上常有滚动时收起的顶栏，
        // 快甩的重叠区落到那里会截断上下文
        let regular = floor(max(400, 0.8 * bounds.height) * scale)
        var target = min(floor(1000 * scale), regular + floor(height / 2))
        if min(up, down) < floor(bounds.height * scale / 10) { target = min(floor(1000 * scale), max(target, floor(bounds.height * scale))) }
        let extra = min(up + down, target - height)
        guard extra >= 8 * scale else { return unchanged }
        let before = min(up, max(floor(extra / 2), extra - down))
        let rect = CGRect(x: selection.minX, y: (top - before) / scale,
                          width: selection.width, height: (height + extra) / scale)
        return (rect, Int(before)..<Int(before + height))
    }

    /// 在实际拿到的帧中留出最多半个选区作候选边缘；小于 400 像素的帧整幅核对。
    static func coreRows(height: Int, selection: Range<Int>) -> Range<Int> {
        let count = min(height, max(400, selection.count, height - selection.count / 2))
        let top = min(height - count, max(0, selection.lowerBound - (count - selection.count) / 2))
        return top..<(top + count)
    }
}

/// 选区很矮时，截屏时在同一窗口里把选区上下各多截一段（上下文），只用来对齐：两帧能重叠的内容多了，
/// 一帧滚过大半个选区也对得上，选区里一时全是空白也能靠上下文定位；长图最后仍按选区裁剪。
/// 多截的部分不一定跟着选区一起滚（分屏里另一块面板、聊天输入框、窗口工具栏），这些行不能拿来对齐，
/// 也不能指望当成固定栏（固定栏最多认帧高的 30%）。所以第一次滚动时逐行核对：从选区往上、往下，
/// 跟着选区内容一起移动（或空白）的行算进来，遇到原地不动或对不上的行就停，之后整段会话只用这几行
enum ScrollContextBand {
    /// 每行在一步滚动里的表现：跟着走（有字）、空白或两种说法都成立、不跟着走（原地不动或对不上）、
    /// 新露出来的内容（上一帧里没有对应行，没法核对；它总是贴着画面边缘）
    // 后面的状态优先。多次观测可原地合并，已知冲突始终优先于随动。
    enum Kind: UInt8 { case neutral, unverified, follows, contrary }

    /// 整窗确认自行播放的画面时 dy 为零。此时不送入窄框，也不消耗起步观察次数。
    struct Observation {
        var kinds: [Kind]
        let dy: Int
        let bridged: Bool
    }

    /// 只用活动列定位。常规选区和备用取景共用地标与位移核验，后者还需逐行证明两端同速。
    private static func motion(_ a: ScrollFrameDigest, _ b: ScrollFrameDigest, wide: Bool = false) -> (bands: UInt16, dy: Int?) {
        let rows = b.rows.indices
        let moving = ScrollStaticMask.movingBands(a: a.rows, b: b.rows, rows: rows)
        guard moving != 0 else { return (0, nil) }
        let live = ScrollLandmarks(b), ref = ScrollLandmarks(a)
        // 窄框可能完全落在自滚卡片里。先在整窗核对周围的静止正文，再排除不动的列。
        if wide, live.localChange(from: ref, body: rows, ignoring: 0, initial: true) != nil { return (moving, 0) }
        guard case .found(let dy) = live.displacement(from: ref, body: rows, ignoring: ~moving, tracking: wide,
                                                      repaint: wide) else { return (moving, nil) }
        return (moving, dy)
    }

    private static func classify(_ a: ScrollFrameDigest, _ b: ScrollFrameDigest, selection: Range<Int>,
                                 wide core: Range<Int>? = nil) -> Observation? {
        let candidate = motion(a, b, wide: core != nil)
        guard let dy = candidate.dy else { return nil }
        if dy == 0 { return core == nil ? nil : Observation(kinds: [], dy: 0, bridged: false) }
        let masks = ScrollStaticMask.contextBands(previous: a, current: b, dy: dy, moving: candidate.bands)
        if let core { return alignedWindow(ScrollOverlapVerifier(a, b), selection: selection, masks: masks, dy: dy, core: core) }
        guard let rows = scrolling(selection, masks: masks) else { return nil }
        return classifyRows(a.rows, b.rows, selection: rows, masks: masks, displacement: dy)
    }

    /// 快滚首步的有效重叠可能落在常规取景之外。保留选区内的实测行，供加载后的连续位移复核。
    private static func alignedWindow(_ pair: ScrollOverlapVerifier, selection: Range<Int>, masks: [UInt16],
                                      dy: Int, core: Range<Int>) -> Observation? {
        let h = masks.count
        var kinds = [Kind](repeating: .neutral, count: h)
        var supported = 0, first = h, last = 0
        for y in max(0, -dy)..<min(h, h - dy) {
            let old = y + dy, active = masks[y] & masks[old]
            let match = pair.alignedBands(old: old, row: y, active: active, tolerance: 6, motion: 6)
            guard match.matching * 2 > active.nonzeroBitCount, match.moving > 0 else { continue }
            first = min(first, y, old); last = max(last, y, old)
            if selection.contains(y) || selection.contains(old) {
                supported += 1
                kinds[y] = .follows; kinds[old] = .follows
            }
        }
        guard supported >= max(12, selection.count / 8), first < h / 4, last > 3 * h / 4,
              let body = scrolling(0..<h, masks: masks) else { return nil }
        // 固定栏挡住备用边缘时，正文须紧邻实测栏边。
        let top = max(body.lowerBound, core.lowerBound), bottom = min(body.upperBound, core.upperBound)
        guard core.lowerBound == 0 || first < top + (body.lowerBound > 0 ? 8 : 0),
              core.upperBound == h || last >= bottom - (body.upperBound < h ? 8 : 0) else { return nil }
        // 贴近边界的几行留白仍可在下一步露出文字。与页端补行共用 1/64 的余量，
        // 定位不跨过已认出的固定栏，导出范围仍由选区决定。
        let margin = max(1, h / 64)
        if first - body.lowerBound <= margin { first = body.lowerBound }
        if body.upperBound - 1 - last <= margin { last = body.upperBound - 1 }
        kinds[first] = .follows; kinds[last] = .follows
        return Observation(kinds: kinds, dy: dy, bridged: true)
    }

    static func classify(previous: ScrollFrameDigest, current: ScrollFrameDigest, selection: Range<Int>,
                         core: Range<Int>, firstStep: Bool) -> Observation? {
        let height = current.rows.count
        guard height >= 32, previous.rows.count == height, previous.image.width == current.image.width,
              !selection.isEmpty, selection.clamped(to: core) == selection else { return nil }
        guard core.count < height else { return classify(previous, current, selection: selection) }
        if firstStep, let wide = classify(previous, current, selection: selection, wide: core) { return wide }
        let local = (selection.lowerBound - core.lowerBound)..<(selection.upperBound - core.lowerBound)
        guard let a = ScrollContextStitcher.crop(previous.image, rows: core), let b = ScrollContextStitcher.crop(current.image, rows: core),
              var inner = classify(.build(for: a), .build(for: b), selection: local) else { return nil }
        var kinds = [Kind](repeating: .contrary, count: height)
        for y in core { kinds[y] = inner.kinds[y - core.lowerBound] }
        if inner.bridged, let wide = classify(previous, current, selection: selection), wide.dy == inner.dy {
            let edges = [0..<core.lowerBound, core.upperBound..<height]
            // 顶栏可以只占备用边缘的一部分。从常规区往外数，固定行外侧的笔画不能给它内侧作证。
            let witnessed = edges.allSatisfy { edge in
                if edge.isEmpty { return true }
                var adjacent = edge
                if edge.lowerBound == 0, let stop = wide.kinds[edge].lastIndex(of: .contrary) {
                    adjacent = (stop + 1)..<edge.upperBound
                } else if edge.upperBound == height, let stop = wide.kinds[edge].firstIndex(of: .contrary) {
                    adjacent = edge.lowerBound..<stop
                }
                return hasEnoughInk(wide.kinds[adjacent])
            }
            for edge in edges {
                // 两端都有随动笔画才扩带。证据还不够时留给后续帧核准，已知固定的行始终排除。
                for y in edge {
                    let kind = wide.kinds[y]
                    kinds[y] = witnessed || kind == .contrary ? kind : .neutral
                }
            }
        }
        inner.kinds = kinds
        return inner
    }

    /// 大步时整帧地标不能指向别处。仍可能借用上下文时，选区外较大的一侧还需有成段的随动笔画。
    static func permitsStep(from previous: ScrollFrameDigest, to current: ScrollFrameDigest, dy: Int, selection: Range<Int>?) -> Bool {
        let h = current.rows.count
        guard h == previous.rows.count, previous.image.width == current.image.width else { return false }
        let candidate = motion(previous, current)
        if let d = candidate.dy, abs(d - dy) > 2 { return false }
        guard let selection else { return true }
        guard dy != 0, abs(dy) < h - 8, candidate.bands != 0 else { return false }
        let masks = ScrollStaticMask.contextBands(previous: previous, current: current, dy: dy, moving: candidate.bands)
        guard let core = scrolling(selection, masks: masks),
              let observed = classifyRows(previous.rows, current.rows, selection: core, masks: masks, displacement: dy) else { return false }
        let rows = band(in: observed.kinds, selection: core).rows
        let side = core.lowerBound > h - core.upperBound ? rows.lowerBound..<core.lowerBound : core.upperBound..<rows.upperBound
        let sideRows = max(core.lowerBound, h - core.upperBound)
        return hasEnoughInk(observed.kinds[side], minimum: max(24, min(core.count, sideRows) / 2))
    }

    /// 选区一端可能压在吸顶栏下，这几行整帧里不参与对齐，只核对选区里跟着页面滚的那段
    private static func scrolling(_ selection: Range<Int>, masks: [UInt16]) -> Range<Int>? {
        guard let first = selection.first(where: { masks[$0] != 0 }), let last = selection.last(where: { masks[$0] != 0 }) else { return nil }
        return first..<(last + 1)
    }

    private static func hasEnoughInk(_ rows: ArraySlice<Kind>, minimum: Int? = nil) -> Bool {
        let needed = minimum ?? max(12, rows.count / 4)
        var ink = 0
        for row in rows where row == .follows {
            ink += 1
            if ink >= needed { return true }
        }
        return false
    }

    static func classifyRows(_ a: [ScrollRowSig], _ b: [ScrollRowSig], selection: Range<Int>,
                             masks: [UInt16], displacement dy: Int) -> Observation? {
        let h = masks.count
        func same(_ x: ScrollRowSig, _ y: ScrollRowSig, _ mask: UInt16) -> Bool {
            if mask == .max { return x.fullDiff(to: y) <= 6 }
            return mask != 0 && x.maskedDiff(to: y, activeMask: mask, activeCount: Int32(mask.nonzeroBitCount),
                                            huberClamp: false, wholeRowGrad: false) <= 6
        }
        let textured = (0..<h).map { masks[$0] == .max ? b[$0].grad >= 3 : b[$0].hasTexture(in: masks[$0]) }
        let stationary = (0..<h).map { y in
            a[y].changedBands(to: b[y], threshold: 6) & masks[y] == 0
        }
        // 几行清楚的字迹连同行缝整段没变，才算静止面板。行缝、单条分隔线和抗锯齿淡边都可能碰巧对齐。
        func clearInk(_ y: Int) -> Bool {
            if masks[y] == .max { return b[y].grad >= 40 }
            for i in 0..<16 where masks[y] & (1 << i) != 0 && b[y].energy[i] >= 100 { return true }
            return false
        }
        var isStatic = [Bool](repeating: false, count: h)
        var run = 0
        while run < h {
            var end = run, ink = 0
            while end < h && stationary[end] {
                if clearInk(end) { ink += 1 }
                end += 1
            }
            if ink >= 4 { for y in run..<end { isStatic[y] = textured[y] } }
            run = max(end, run + 1)
        }
        func kind(_ y: Int) -> Kind {
            guard masks[y] != 0 else { return .contrary }
            func compare(_ source: [ScrollRowSig], _ target: [ScrollRowSig], _ other: Int) -> Kind {
                guard y > 0, y < h - 1, other > 0, other < h - 1 else { return .unverified }
                let m = masks[y] & masks[other]
                guard m != 0 else { return .unverified }
                if same(source[y], target[other], m) {
                    let ink = m == .max ? source[y].grad >= 3 : source[y].hasTexture(in: m)
                    return ink && !isStatic[y] ? .follows : .neutral
                }
                return !isStatic[y] && stationary[other] ? .unverified : .contrary
            }
            let forward = compare(b, a, y + dy)
            // 一边的对应行可能刚好在输入框或毛玻璃栏下面，另一边的同一视口行仍能直接核验。
            let reverse = compare(a, b, y - dy)
            if forward == .follows || reverse == .follows { return .follows }
            if forward == .neutral || reverse == .neutral { return .neutral }
            if forward == .contrary || reverse == .contrary || isStatic[y] { return .contrary }
            return textured[y] ? .unverified : .neutral
        }
        var kinds = (0..<h).map(kind)
        if abs(dy) >= selection.count && abs(dy) * 2 > h {
            // 只有两端的重叠区已经分开时才跨过几行重绘的阴影。固定栏和遮罩仍然截断上下文。
            var start = 0
            for end in 0..<h where kinds[end] != .contrary {
                if start > 0, end - start <= 6, !(start..<end).contains(where: { isStatic[$0] || masks[$0] == 0 }) {
                    for y in start..<end { kinds[y] = .neutral }
                }
                start = end + 1
            }
        }
        var own = 0, conflict = 0, checked = 0
        for y in selection {
            if kinds[y] == .follows { own += 1; checked += 1 }
            if kinds[y] == .contrary { conflict += 1; if textured[y] { checked += 1 } }
        }
        guard conflict * 4 <= max(4, checked), checked < 4 || own * 10 >= checked * 3 else { return nil }
        // 一次滚过整个选区就到页端时，位移须有唯一地标，上下两个重叠区都须有成片文字逐行对上。
        // 首尾行缺平滑邻居不能核对。超过半屏时只有两片重叠区之间还允许缺少对应行。
        // 取景含窗口顶栏、页头时，按选区所在、连续跟着走的一段核对，和取景本来就没拍到它们一样；
        // 这一段至少要有最小取景那么高
        var lo = selection.lowerBound, hi = selection.upperBound
        while lo > 0 && kinds[lo - 1] != .contrary { lo -= 1 }
        while hi < h && kinds[hi] != .contrary { hi += 1 }
        guard hasEnoughInk(kinds[lo..<hi], minimum: checked < 4 ? 24 : 12) else { return nil }
        let span = hi - lo, shift = abs(dy), overlap = span - shift - 1
        var bridged = false
        if span >= min(h, 400), shift >= selection.count || shift > span / 2, overlap >= 24 {
            let first = kinds[(lo + 1)..<(lo + overlap)], last = kinds[(lo + shift + 1)..<(hi - 1)]
            bridged = [first, last].allSatisfy { part in
                !part.contains(.unverified) && hasEnoughInk(part)
            }
        }
        return Observation(kinds: kinds, dy: dy, bridged: bridged)
    }

    /// 从选区往外找最后一行随动或新露出的正文，遇到冲突即止。
    static func band(in merged: [Kind], selection: Range<Int>) -> (rows: Range<Int>, unverified: Bool) {
        let h = merged.count
        guard !merged.isEmpty else { return (selection, false) }
        var top = selection.lowerBound, bottom = selection.upperBound
        var y = selection.lowerBound - 1
        while y >= 0 && merged[y] != .contrary { if merged[y] != .neutral { top = y }; y -= 1 }
        y = selection.upperBound
        while y < h && merged[y] != .contrary { if merged[y] != .neutral { bottom = y + 1 }; y += 1 }
        let rows = top..<max(top, bottom)
        return (rows, rows.contains { merged[$0] == .unverified && !selection.contains($0) })
    }
}

/// 长截图的拼接入口。采集帧可能比选区高（矮选区多截的上下文）：第一次滚动之前先按选区拼，同时用整帧找跟着选区
/// 一起滚的上下文。找到了就从起点重拼，核对选区已确认的位置，长图和预览只留选区那几行。
/// 应用和回放使用同一份取景计划，先将滚动轴转为竖直，再裁出常规定位带。
public final class ScrollContextStitcher: @unchecked Sendable {
    public typealias StepResult = ScrollStitchStepResult

    private let lock = NSLock()
    private var run = ScrollContextRun(axis: .vertical, selection: nil)
    private var idleChange: ScrollFrameDigest?
    private var coverage: ScrollEndCoverage?
    private var scrolled = false, finished = false

    /// 用户开始往长图一端外推时记下的画面，见 `edgeMark(atEnd:)`
    public final class EdgeMark: Equatable, Sendable {
        package let visual: Bool
        init(visual: Bool) { self.visual = visual }
        // 按对象身份核对。重拼和重启都不复用，外部持有旧标记也不会保留任何画面。
        public static func == (lhs: EdgeMark, rhs: EdgeMark) -> Bool { lhs === rhs }
    }
    public enum EdgeCheck: Equatable, Sendable {
        /// 认定到头；new 为 false 表示这一端早已认定在同一位置
        case reached(new: Bool)
        /// 画面还在动或刚停下，过一会儿再查
        case waiting
        /// 页面确实滚动了、内容原地变了或拼接器换了，这一次推动作废
        case stale
    }

    public init() {}

    public init(capture plan: ScrollCapturePlan) {
        let start = plan.selection.lowerBound - plan.alignment.lowerBound
        let rows = plan.selection == plan.alignment ? nil : start..<(start + plan.selection.count)
        run = ScrollContextRun(axis: plan.axis, selection: rows, normalized: true)
        coverage = ScrollEndCoverage(plan)
    }

    /// 开始采集之前设置：采集帧里第 rows 行是选区（nil：采集帧就是选区）
    public func setSelection(rows: Range<Int>?) {
        lock.lock(); defer { lock.unlock() }
        restart(axis: run.inner.axis, selection: rows)
    }

    public var axis: ScrollStitchAxis { current.axis }
    public var totalHeightPx: Int { current.totalHeightPx }
    public var outputSizePx: (width: Int, height: Int) { current.outputSizePx }
    public var canUndoAppend: Bool { current.canUndoAppend }
    public var prependedLengthPx: Int { current.prependedLengthPx }
    /// 沿当前拼接轴的实测位置；在已截区域里折返时也会变化。
    public var positionPx: Int? { current.confirmedViewTop }
    /// 独立片段里的位移也可用于滚动调速。只有原点相同时，两个坐标才可以相减。
    package typealias Position = (top: Int, origin: ObjectIdentifier?)
    package typealias Progress = (position: Position?, size: (width: Int, height: Int), axis: ScrollStitchAxis, canUndo: Bool, viewport: Int, hasFixedSidePanel: Bool)
    /// 与本帧一起投递给主线程，避免下一帧正在拼接时逐项等待画布锁。
    package var progress: Progress {
        lock.withLock {
            let inner = run.inner
            return (inner.viewPosition(), inner.outputSizePx, inner.axis, inner.canUndoAppend, inner.bodyLength, inner.hasFixedSidePanel)
        }
    }
    /// 初次滚动只能依赖用户选区。核准上下文后才按实际可滚动长度调速。
    public var viewportLengthPx: Int {
        lock.withLock {
            let length = run.inner.bodyLength
            return length > 0 ? length : (coverage?.plan.selection.count ?? run.selection?.count ?? 0)
        }
    }
    /// 对齐用的行（找到上下文之后）；测试与日志用
    public var contextRows: Range<Int>? {
        lock.withLock { run.band.map { coverage?.plan.inCapture($0) ?? $0 } }
    }

    private var current: BidirectionalScrollStitcher { lock.withLock { run.inner } }

    public func reset(axis: ScrollStitchAxis) {
        lock.lock(); defer { lock.unlock() }
        restart(axis: axis, selection: run.selection)
    }

    /// 用户开始往长图一端外推时调用（atEnd：往下），画面停在这一端附近才返回。之后隔一会儿用 `checkEdge` 核对，
    /// 认定到头的一端按当时的画面截齐：补上框外随正文移动的行，去掉触控板回弹时多接的一截
    public func edgeMark(atEnd: Bool) -> EdgeMark? {
        lock.withLock { run.inner.edgeProbe(atEnd: atEnd, viewport: run.captureSize?.height ?? 0) }
    }

    /// 没有系统滚轮事件，画面已经从过冲位置退回时，用滑块复核。
    package func reboundMark(atEnd: Bool) -> EdgeMark? {
        lock.withLock { run.inner.edgeProbe(atEnd: atEnd, viewport: run.captureSize?.height ?? 0, visual: true) }
    }

    public func checkEdge(_ mark: EdgeMark) -> EdgeCheck {
        lock.withLock { run.inner.checkEdge(mark, coverage: coverage) }
    }

    /// 画面已经停了一阵时（自动滚动停在底部）直接核对这一端
    @discardableResult
    public func confirmEdge(atEnd: Bool) -> EdgeCheck {
        guard let mark = reboundMark(atEnd: atEnd) ?? edgeMark(atEnd: atEnd) else { return .stale }
        _ = checkEdge(mark)
        return checkEdge(mark)
    }

    /// 长图开头、末尾各比只截选区多出多少行；回放按它核对输出范围
    public var edgeRows: (top: Int, bottom: Int) { current.reachedRows }

    private func restart(axis: ScrollStitchAxis, selection: Range<Int>?) {
        run = ScrollContextRun(axis: axis, selection: selection)
        coverage = nil
        idleChange = nil; scrolled = false; finished = false
    }

    @discardableResult
    public func undoLastAppend() -> Bool {
        lock.withLock {
            guard run.undo() else { return false }
            if let plan = coverage?.plan { coverage = ScrollEndCoverage(plan) }
            idleChange = nil
            return true
        }
    }
    public func finishAndRender() -> CGImage? {
        let target: BidirectionalScrollStitcher? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            idleChange = nil
            run.clearPending()
            coverage = nil
            return run.inner
        }
        return target?.finishAndRender()
    }
    public func renderPreview(crossPx: Int, longPx: Int) -> ScrollStitchPreview? { current.renderPreview(crossPx: crossPx, longPx: longPx) }

    /// userScrolling 为 false 表示用户闲置（见 `ScrollInputActivity`）：首帧之后的变化不定位、不写入，
    /// 也不替换比较帧。还没滚动过时另留一份闲置画面：开始滚动后的新帧若能和它核准位移，
    /// 说明页面在闲置时改了样（广告撑开、图片加载），改从这份画面起拼；对不上就照旧和首帧比较。
    public func ingest(frame raw: CGImage, userScrolling: Bool = true) -> StepResult {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return .unchanged }
        if !userScrolling && scrolled { return .unchanged }
        guard let coverage else { return process(raw, userScrolling: userScrolling) }
        let plan = coverage.plan
        guard let full = plan.axis == .horizontal ? ImageTransform.rotateClockwise90(raw) : raw,
              full.height == plan.length, run.captureSize.map({ $0.width == full.width }) != false else {
            return run.inner.interruptedCapture()
        }
        let result: StepResult
        if scrolled, let band = run.band {
            // 定位带锁定后直接取一次子图，卡片检测仍严格局限于原来的定位范围。
            result = run.ingest(full, rows: plan.inCapture(band), source: plan.alignment)
        } else if let frame = Self.crop(full, rows: plan.alignment) {
            result = process(frame, userScrolling: userScrolling, owned: frame !== raw, full: full)
        } else { return run.inner.interruptedCapture() }
        if plan.selection.count < plan.length, let position = run.inner.viewPosition(includingCandidate: true),
           userScrolling || result != .unchanged {
            self.coverage?.observe(full, position: position, aligned: run.band ?? run.selection ?? 0..<plan.alignment.count, on: run.inner)
            if case .appended(let added, _) = result { return .appended(addedPx: added, totalHeightPx: run.inner.totalHeightPx) }
        }
        return result
    }

    private func process(_ frame: CGImage, userScrolling: Bool, owned: Bool = false, full: CGImage? = nil) -> StepResult {
        if !userScrolling && run.inner.totalHeightPx > 0 {
            if !scrolled {
                idleChange = run.idleCandidate(frame, replacing: idleChange)
            }
            return .unchanged
        }
        if let idle = idleChange, !scrolled {
            idleChange = nil
            // 试拼不碰原会话，失败时保留原有的页端标记、候选和坐标。
            let trial = ScrollContextRun(axis: run.inner.axis, selection: run.selection, normalized: coverage != nil)
            _ = trial.route(idle.image, cached: idle)
            let step = trial.route(frame, owned: owned)
            if case .appended = step {
                run = trial; scrolled = true
                if let plan = coverage?.plan { coverage = ScrollEndCoverage(plan) }
                return step
            }
        }
        let result = run.route(frame, owned: owned, recovery: scrolled ? nil : coverage, full: full)
        switch result {
        case .appended, .scrolledBackward, .reachedHeightLimit: scrolled = true
        default: break
        }
        return result
    }

    /// 裁剪出的子图和原图共用像素，按原图行宽读会错位。只有整帧才允许原样借用。
    static func crop(_ frame: CGImage, rows: Range<Int>) -> CGImage? {
        if rows == 0..<frame.height { return frame }
        return ScrollStripCanvas.detachCopy(frame, rect: CGRect(x: 0, y: rows.lowerBound, width: frame.width, height: rows.count))
    }
}

/// 一次从首帧起拼的坐标和上下文。所有访问由外层会话的锁串行化。
private final class ScrollContextRun {
    typealias StepResult = ScrollStitchStepResult
    private(set) var selection: Range<Int>?
    private(set) var inner: BidirectionalScrollStitcher
    private(set) var captureSize: (width: Int, height: Int)?
    private(set) var band: Range<Int>?

    private final class Candidates {
        let base: ScrollFrameDigest
        let expanded: Bool
        var lastFrame: ScrollFrameDigest
        var narrowRef: ScrollFrameDigest
        var buffered: [(image: CGImage, confirmedTop: Int?, step: Int?)] = []
        private(set) var steps = 0
        private(set) var kinds: [ScrollContextBand.Kind] = []

        /// 保留选区自身可以复核的位移。整帧重放时不能让邻近分屏或局部动效代替选区作证。
        func observe(_ next: ScrollContextBand.Observation?, selection: Range<Int>) -> Int? {
            guard let next else { return nil }
            steps += 1
            if kinds.isEmpty { kinds = next.kinds }
            else {
                for y in kinds.indices where next.kinds[y].rawValue > kinds[y].rawValue { kinds[y] = next.kinds[y] }
            }
            guard expanded, abs(next.dy) < selection.count else { return nil }
            var moving = 0
            for y in selection where next.kinds[y] == .follows { moving += 1 }
            return moving * 2 >= selection.count ? next.dy : nil
        }

        init(_ first: ScrollFrameDigest, expanded: Bool = false) {
            self.expanded = expanded
            base = first; lastFrame = first; narrowRef = first
        }
    }
    private static let maxBuffered = 6
    private var candidates: Candidates?
    private var settled = false, contextRuledOut = false

    /// 定型后的窄选区只留一张整帧。大步时才计算行摘要，重复核验复用同一份。
    private var fallback: (image: CGImage, digest: ScrollFrameDigest?)?
    private func referenceDigest() -> ScrollFrameDigest? {
        guard let fallback else { return nil }
        if let digest = fallback.digest { return digest }
        let digest = ScrollFrameDigest.build(for: fallback.image, storage: .owned)
        self.fallback?.digest = digest
        return digest
    }
    private let normalized: Bool

    init(axis: ScrollStitchAxis, selection: Range<Int>?, normalized: Bool = false) {
        self.normalized = normalized
        self.selection = selection
        inner = BidirectionalScrollStitcher(axis: axis)
    }

    func clearPending() {
        candidates = nil; fallback = nil; settled = true
    }

    private func settle() {
        fallback = candidates.map { ($0.narrowRef.image, $0.narrowRef) }
        candidates = nil; settled = true
    }

    func undo() -> Bool {
        guard inner.undoLastAppend() else { return false }
        // 只复用已缓存、与撤回落点一致的整帧，不给每步撤回额外保留一张大图。
        let ref = inner.confirmedViewTop.flatMap { top in
            top == 0 ? candidates?.base.image : candidates?.buffered.last { $0.confirmedTop == top }?.image
        }
        clearPending()
        fallback = ref.map { ($0, nil) }
        return true
    }

    /// 闲置期间页面恢复原样时丢弃候选，避免相同的首帧重开会话，丢掉已经确认的页顶。
    func idleCandidate(_ frame: CGImage, replacing previous: ScrollFrameDigest?) -> ScrollFrameDigest? {
        guard let captureSize, captureSize == (frame.width, frame.height) else { return nil }
        let live = ScrollFrameDigest.build(for: frame)
        if let previous, live.changedRows(from: previous, in: live.rows.indices, upTo: 2) < 2 { return previous }
        if inner.axis == .vertical, let base = candidates?.base ?? inner.firstDigest,
           live.changedRows(from: base, in: live.rows.indices, upTo: 2) < 2 { return nil }
        return live.detachedCopy()
    }

    func route(_ frame: CGImage, cached: ScrollFrameDigest? = nil, owned: Bool = false,
               recovery: ScrollEndCoverage? = nil, full: CGImage? = nil) -> StepResult {
        // 裁剪后尺寸可能恰好相同。先核验采集流的原始尺寸，以免选区对上了错误的一块画面。
        let size = (width: frame.width, height: frame.height)
        if let captureSize, captureSize != size { return inner.interruptedCapture() }
        if let sel = selection, sel.isEmpty || sel.lowerBound < 0 || sel.upperBound > size.height { return inner.interruptedCapture() }
        defer { if captureSize == nil, inner.totalHeightPx > 0 { captureSize = size } }
        if inner.axis == .horizontal && !normalized {
            guard let selected = ScrollContextStitcher.crop(frame, rows: selection ?? 0..<size.height) else { return inner.interruptedCapture() }
            return inner.ingest(frame: selected)
        }
        guard let sel = selection, sel.count < size.height else {
            return inner.ingest(frame: frame, storage: cached != nil || owned ? .owned : .borrowed, acrossVerifiedGap: false)
        }
        if settled {
            if let band { return ingest(frame, rows: band) }
            return ingestSettledNarrow(frame, selection: sel)
        }

        let live = cached ?? ScrollFrameDigest.build(for: frame, storage: owned ? .owned : .borrowed)
        guard let pending = candidates else {
            let result = ingest(frame, rows: sel)
            guard let copy = live.detachedCopy() else { settle(); return result }
            candidates = Candidates(copy)
            return result
        }
        let previous = pending.lastFrame
        let core = ScrollContextGeometry.coreRows(height: frame.height, selection: sel)
        let changed = live.changedRows(from: previous, in: core, upTo: max(2, (core.count + 3) / 4))
        // 同一张失步画面可能连续到达。可以跳过上下文分类，但不能跳过相对锁定帧的核验。
        let first = pending.buffered.isEmpty
        let observation = changed < 2 ? nil : ScrollContextBand.classify(previous: previous, current: live, selection: sel,
                                                                       core: core, firstStep: pending.steps == 0)
        if observation?.dy == 0 { return .unchanged }
        // 起步重绘无法定位，或小步已核准两侧都跟着滚时，连同当前帧一起核对同窗的备用边缘。
        // 当前帧也可能是真实快滚，不能丢。选区只交给拼接器一次，重试不再扩大范围。
        let canExpand = observation.map { $0.bridged && abs($0.dy) * 2 <= sel.count } ?? true
        if first, canExpand, changed * 4 >= core.count,
           let recovery, let full, let original = recovery.retryWindow() {
            selection = recovery.plan.selection
            captureSize = (original.image.width, original.image.height)
            candidates = Candidates(original, expanded: true)
            return route(full)
        }
        // 首步已经由上下两段正文独立证实，且滚过了整个选区。选区两端碰巧相同的一行按钮
        // 会给出较小的假位移。窄帧在此处失步，扩大取景后还须再次核对这个落点。
        let firstBridge = first && inner.totalHeightPx == sel.count && observation?.bridged == true ? observation?.dy : nil
        let crossesSelection = firstBridge.map { abs($0) >= sel.count } ?? false
        // 选区里只剩不到一半重叠时，选区两端相似的行容易给出假位移，再用整帧核对
        let reference = pending.narrowRef
        let result = Self.feed(frame, rows: sel, into: inner, acrossVerifiedGap: crossesSelection) { dy in
            abs(dy) * 2 > sel.count && !ScrollContextBand.permitsStep(from: reference, to: live, dy: dy, selection: sel)
        } ?? .unchanged
        guard changed >= 2 else { return result }
        guard let copy = live.detachedCopy() else { settle(); return result }
        pending.lastFrame = copy
        switch result {
        case .initialized, .appended, .scrolledBackward, .unchanged, .refreshed: pending.narrowRef = copy
        default: break
        }
        if first && observation == nil {
            // 光标闪烁或悬停：更新比较帧即可。重拼的首帧仍须代表开始截图的位置。
            if (result == .unchanged || result == .refreshed) && changed * 4 < core.count { return result }
        }
        let confirmedTop: Int?
        switch result {
        case .appended, .scrolledBackward: confirmedTop = inner.confirmedViewTop
        default: confirmedTop = crossesSelection ? firstBridge : nil
        }
        // 选区刚恢复时还需几步判定同速范围。未定位的加载帧只占一半缓存，始终保留原始首帧。
        if pending.expanded, pending.steps == 0, pending.buffered.count >= Self.maxBuffered / 2,
           inner.totalHeightPx == sel.count { pending.buffered.removeFirst() }
        let step = pending.observe(observation, selection: sel)
        pending.buffered.append((copy.image, confirmedTop, step))
        let steps = pending.steps, count = pending.buffered.count
        let found = ScrollContextBand.band(in: pending.kinds, selection: sel)
        let worthIt = steps > 0 && found.rows.count >= sel.count + 8
        // 还有只当作新内容、没核对过的行时，再看一两步
        let provenSingleStep = observation?.bridged == true && inner.totalHeightPx == sel.count
        // 首步遇到大段留白时，正文会在接下来的几步里露出来。选区自己能接上就先展示，
        // 沿用同一份有上限的缓存补足定位范围，避免过早把后续定位限制在一行入场标题上。
        let gap = max(found.rows.lowerBound - core.lowerBound, core.upperBound - found.rows.upperBound)
        let smallStart = confirmedTop.map { abs($0) < sel.count } == true && gap >= sel.count / 2
        let delayed = pending.expanded && count > steps && pending.buffered[0].confirmedTop == nil
        // 最初几帧的动效可能让普通定位带只剩一段标题。连续两步都有选区内的依据时，
        // 试用取景全幅重拼，仍要和选区每一步的位移一致才能切换。
        if delayed, steps >= 2, step != nil, pending.buffered[count - 2].step != nil,
           let accepted = switchToContext(0..<frame.height, selection: sel, pending: pending, verifySteps: true) { return accepted }
        let ready = !found.unverified && !smallStart && (!delayed || steps >= 2)
        if worthIt && (ready || provenSingleStep || steps >= 3 || count >= Self.maxBuffered) {
            let expectGrowth = observation?.bridged == true && count < Self.maxBuffered
            if let accepted = switchToContext(found.rows, selection: sel, pending: pending, expectGrowth: expectGrowth) { return accepted }
        }
        // 未证实位移的动画不能替代首帧，也不能让会话永久退到窄框。
        if count >= Self.maxBuffered, steps == 0, inner.totalHeightPx == sel.count {
            candidates = Candidates(pending.base)
            return result
        }
        if count >= Self.maxBuffered || (!worthIt && steps >= 3) {
            contextRuledOut = !worthIt && steps >= 3
            settle()
        }
        return result
    }

    private func ingestSettledNarrow(_ frame: CGImage, selection sel: Range<Int>) -> StepResult {
        var liveDigest: ScrollFrameDigest?
        let ruledOut = contextRuledOut
        let result = Self.feed(frame, rows: sel, into: inner) { dy in
            guard abs(dy) * 2 > sel.count else { return false }
            // 撤回落点没有整帧参照时，等原位或小步重新锁定。
            guard let prev = self.referenceDigest() else { return true }
            let live = liveDigest ?? .build(for: frame)
            liveDigest = live
            return !ScrollContextBand.permitsStep(from: prev, to: live, dy: dy, selection: ruledOut ? nil : sel)
        } ?? .unchanged
        switch result {
        case .initialized, .appended, .scrolledBackward, .refreshed: break
        case .unchanged where fallback == nil: break
        default: return result
        }
        if let liveDigest {
            fallback = liveDigest.detachedCopy().map { ($0.image, $0) }
        } else {
            let rect = CGRect(x: 0, y: 0, width: frame.width, height: frame.height)
            fallback = ScrollStripCanvas.detachCopy(frame, rect: rect).map { ($0, nil) }
        }
        return result
    }

    /// 选区还没接上任何内容，或接上的部分都在这几帧里：改用上下文从起点那一帧重新拼
    private func switchToContext(_ rows: Range<Int>, selection sel: Range<Int>, pending: Candidates,
                                 verifySteps: Bool = false, expectGrowth: Bool = true) -> StepResult? {
        let fresh = BidirectionalScrollStitcher(axis: inner.axis)
        fresh.setContextTrim(top: sel.lowerBound - rows.lowerBound, bottom: rows.upperBound - sel.upperBound)
        guard var result = Self.feed(pending.base.image, rows: rows, into: fresh, storage: .owned) else { return nil }
        for entry in pending.buffered {
            let previous = verifySteps ? fresh.confirmedViewTop : nil
            guard let step = Self.feed(entry.image, rows: rows, into: fresh, storage: .owned) else { return nil }
            result = step
            if let pos = entry.confirmedTop, fresh.confirmedViewTop != pos { return nil }
            if verifySteps, let dy = entry.step {
                guard let previous, fresh.confirmedViewTop == previous + dy else { return nil }
            }
        }
        // 第一跳的重叠可能只在取景边缘。候选带还没接上一行时保留首帧，等后续滚动核准边缘。
        fresh.inheritReached(from: inner)
        guard !expectGrowth || fresh.totalHeightPx > sel.count,
              fresh.prependedLengthPx >= inner.prependedLengthPx,
              fresh.totalHeightPx - fresh.prependedLengthPx >= inner.totalHeightPx - inner.prependedLengthPx else { return nil }
        inner = fresh; band = rows; clearPending()
        MSnipLog.info(.capture, "Long screenshot context: \(rows.count) rows around a \(sel.count)-row selection")
        if case .appended(let added, _) = result { return .appended(addedPx: added, totalHeightPx: fresh.totalHeightPx) }
        return result
    }

    func ingest(_ frame: CGImage, rows: Range<Int>, source: Range<Int>? = nil) -> StepResult {
        Self.feed(frame, rows: rows, into: inner, source: source) ?? .unchanged
    }

    private static func feed(_ frame: CGImage, rows: Range<Int>, into target: BidirectionalScrollStitcher,
                             storage: ScrollFrameDigest.Storage = .borrowed, acrossVerifiedGap: Bool = false, source: Range<Int>? = nil,
                             veto: ((Int) -> Bool)? = nil) -> StepResult? {
        guard let cropped = ScrollContextStitcher.crop(frame, rows: rows) else { return nil }
        let partial = rows.count < frame.height
        let panel = rows.count < (source?.count ?? frame.height) && target.axis == .vertical
            ? ScrollInsetPanel.projected(from: frame, into: rows, source: source) : nil
        return target.ingest(frame: cropped, storage: partial ? .owned : storage, acrossVerifiedGap: acrossVerifiedGap,
                             contextPanel: panel, veto: veto)
    }
}

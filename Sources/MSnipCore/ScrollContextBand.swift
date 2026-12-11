import CoreGraphics
import Foundation

/// 矮选区的采集几何。应用和回放传入相同的窗口边界与比例，就会取到相同的像素行。
public enum ScrollContextGeometry {
    /// 两个矩形都是左上角原点的逻辑点。返回的选区行以采集帧顶部为 0，单位是物理像素。
    public static func plan(selection: CGRect, within bounds: CGRect, scale: CGFloat)
        -> (captureRect: CGRect, selectionRows: Range<Int>?) {
        let unchanged: (CGRect, Range<Int>?) = (selection, nil)
        guard scale.isFinite, scale > 0, !selection.isEmpty, selection.height < 400, !bounds.isInfinite else { return unchanged }
        // 框选常从屏幕边缘拖起，窗口也可能有几点移出屏幕，选区会比窗口多出几点。上下文只沿纵向取，列与选区相同。
        let slackX = min(16, selection.width / 10), slackY = min(16, selection.height / 10)
        guard bounds.insetBy(dx: -slackX, dy: -slackY).contains(selection) else { return unchanged }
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
    enum Kind: Int8 { case follows = 1, neutral = 0, contrary = -1, unverified = -2 }

    struct Observation {
        let kinds: [Kind]
        let landmarkDisplacement: Int?
        let bridgedDisplacement: Int?
    }

    /// 先让页面跟踪器的地标提出位移，再从选区向外核对。地标可能来自隔壁滚动的面板，不能单凭它扩大选区。
    static func classify(previous: ScrollFrameDigest, current: ScrollFrameDigest, selection: Range<Int>) -> Observation? {
        let a = previous.rows, b = current.rows, h = b.count
        guard h == a.count, previous.image.width == current.image.width, h >= 32, selection.lowerBound >= 0,
              selection.upperBound <= h, !selection.isEmpty else { return nil }
        let moving = ScrollStaticMask.movingBands(a: a, b: b, rows: 0..<h)
        guard moving != 0 else { return nil }
        let marks = ScrollLandmarks(current), other = ScrollLandmarks(previous)
        switch marks.displacement(from: other, body: 0..<h, ignoring: ~moving) {
        case .found(0): return nil
        case .found(let dy):
            let masks = ScrollStaticMask.contextBands(previous: previous, current: current, dy: dy, moving: moving)
            guard let rows = scrolling(selection, masks: masks) else { return nil }
            return classifyRows(a, b, selection: rows, masks: masks, displacement: dy)
        case .ambiguous, .unverified: return nil
        case .missing:
            // 小字号文字的地标有时太少，沿用逐行搜索。远处也能对上时仍然放弃。
            return classifyRows(a, b, selection: selection, masks: Array(repeating: moving, count: h), displacement: nil)
        }
    }

    /// 常规取景与整帧须分别核准同一次快滚。只有额外采到的两端都有同速字迹，才借它们对齐。
    static func classify(previous: ScrollFrameDigest, current: ScrollFrameDigest, selection: Range<Int>,
                         core: Range<Int>) -> Observation? {
        let height = current.rows.count
        guard core.count < height else { return classify(previous: previous, current: current, selection: selection) }
        let local = (selection.lowerBound - core.lowerBound)..<(selection.upperBound - core.lowerBound)
        guard let a = ScrollContextStitcher.crop(previous.image, rows: core), let b = ScrollContextStitcher.crop(current.image, rows: core),
              let inner = classify(previous: .build(for: a), current: .build(for: b), selection: local) else { return nil }
        var kinds = [Kind](repeating: .contrary, count: height)
        kinds.replaceSubrange(core, with: inner.kinds)
        if let dy = inner.bridgedDisplacement,
           let wide = classify(previous: previous, current: current, selection: selection), wide.landmarkDisplacement == dy {
            let edges = [0..<core.lowerBound, core.upperBound..<height].filter { !$0.isEmpty }
            // 顶栏可以只占备用边缘的一部分。从常规区往外数，固定行外侧的笔画不能给它内侧作证。
            let witnessed = edges.allSatisfy { edge in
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
                if witnessed { kinds.replaceSubrange(edge, with: wide.kinds[edge]) }
                else { kinds.replaceSubrange(edge, with: wide.kinds[edge].map { $0 == .contrary ? .contrary : .neutral }) }
            }
        }
        return Observation(kinds: kinds, landmarkDisplacement: inner.landmarkDisplacement, bridgedDisplacement: inner.bridgedDisplacement)
    }

    /// 整帧在选区自己提出的位移下，选区外紧挨着它是否有成段跟着走的有字行。假位移在选区边上就对不上。
    /// 只看选区外较大的一侧：窗口边和选区之间常是吸顶栏，它从页面原位滑到吸顶处，可能碰巧走了这个位移
    static func supports(previous: ScrollFrameDigest, current: ScrollFrameDigest, selection: Range<Int>, dy: Int) -> Bool {
        let a = previous.rows, b = current.rows, h = b.count
        guard h == a.count, previous.image.width == current.image.width, dy != 0, abs(dy) < h - 8 else { return false }
        let moving = ScrollStaticMask.movingBands(a: a, b: b, rows: 0..<h)
        guard moving != 0 else { return false }
        // 整帧地标指向别处时不放行；周期排版里假位移旁边也能有几段碰巧对上
        if case .found(let d) = ScrollLandmarks(current).displacement(from: ScrollLandmarks(previous), body: 0..<h, ignoring: ~moving),
           abs(d - dy) > 2 { return false }
        let masks = ScrollStaticMask.contextBands(previous: previous, current: current, dy: dy, moving: moving)
        guard let core = scrolling(selection, masks: masks),
              let observed = classifyRows(a, b, selection: core, masks: masks, displacement: dy) else { return false }
        let rows = band(merging: [observed.kinds], selection: core).rows
        let side = core.lowerBound > h - core.upperBound ? rows.lowerBound..<core.lowerBound : core.upperBound..<rows.upperBound
        let follows = side.filter { observed.kinds[$0] == .follows }.count
        let sideRows = max(core.lowerBound, h - core.upperBound)
        return follows >= max(24, min(core.count, sideRows) / 2)
    }

    /// 选区一端可能压在吸顶栏下，这几行整帧里不参与对齐，只核对选区里跟着页面滚的那段
    private static func scrolling(_ selection: Range<Int>, masks: [UInt16]) -> Range<Int>? {
        guard let first = selection.first(where: { masks[$0] != 0 }), let last = selection.last(where: { masks[$0] != 0 }) else { return nil }
        return first..<(last + 1)
    }

    private static func hasEnoughInk(_ rows: ArraySlice<Kind>) -> Bool {
        let needed = max(12, rows.count / 4)
        var ink = 0
        for row in rows where row == .follows {
            ink += 1
            if ink >= needed { return true }
        }
        return false
    }

    private static func classifyRows(_ a: [ScrollRowSig], _ b: [ScrollRowSig], selection: Range<Int>,
                                     masks: [UInt16], displacement: Int?) -> Observation? {
        let h = masks.count
        func same(_ x: ScrollRowSig, _ y: ScrollRowSig, _ mask: UInt16) -> Bool {
            if mask == .max { return x.fullDiff(to: y) <= 6 }
            return mask != 0 && x.maskedDiff(to: y, activeMask: mask, activeCount: Int32(mask.nonzeroBitCount),
                                            huberClamp: false, wholeRowGrad: false) <= 6
        }
        let textured = (0..<h).map { masks[$0] == .max ? b[$0].grad >= 3 : b[$0].hasTexture(in: masks[$0]) }
        let stationary = (0..<h).map { y in
            let m = masks[y]
            guard m != 0 else { return true }
            // 判静止比判对齐严格。整行平均误差会把窄正文（行号、刻度、短命令）的变化摊薄到 0。
            for i in 0..<16 where m & (1 << i) != 0 {
                if abs(a[y].bands[i] - b[y].bands[i]) > 6 || abs(a[y].chroma[i] - b[y].chroma[i]) > 6 { return false }
            }
            return true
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
        // 候选搜索与最终逐行分类共用同一次比较。
        @inline(never) func kind(_ y: Int, _ dy: Int) -> Kind {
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
            let reverse = displacement == nil ? Kind.unverified : compare(a, b, y - dy)
            if forward == .follows || reverse == .follows { return .follows }
            if forward == .neutral || reverse == .neutral { return .neutral }
            if forward == .contrary || reverse == .contrary || isStatic[y] { return .contrary }
            return textured[y] ? .unverified : .neutral
        }
        var best: (dy: Int, score: Int)?
        var scores: [(dy: Int, score: Int)] = []
        let candidates = displacement.map { $0...$0 } ?? (-(h - 8)...(h - 8))
        for dy in candidates where dy != 0 {
            // 选区里核对得了的有字行大多得跟着这个位移走（选区一时全是空白、或全是新露出来的内容时不要求，但要更多证据）
            var followed = 0, contrary = 0, checkable = 0
            for y in selection {
                switch kind(y, dy) {
                case .follows: followed += 1; checkable += 1
                case .contrary: contrary += 1; if textured[y] { checkable += 1 }
                default: break
                }
                if contrary * 4 > max(4, checkable + selection.upperBound - 1 - y) { break }  // 后面的行全对上也不够了
            }
            guard contrary * 4 <= max(4, checkable), checkable < 4 || followed * 10 >= checkable * 3 else { continue }
            // 从选区往外数跟着走的行，遇到不跟着走的就停
            var score = followed
            var y = selection.lowerBound - 1
            while y >= 0 { let k = kind(y, dy); if k == .contrary { break }; if k == .follows { score += 1 }; y -= 1 }
            y = selection.upperBound
            while y < h { let k = kind(y, dy); if k == .contrary { break }; if k == .follows { score += 1 }; y += 1 }
            guard score >= (checkable < 4 ? 24 : 12) else { continue }
            scores.append((dy, score))
            if score > (best?.score ?? 0) { best = (dy, score) }
        }
        guard let best else { return nil }
        // 离得较远的另一个位移也差不多说得通时（重复的行），不冒险
        var runnerUp = 0
        for candidate in scores where abs(candidate.dy - best.dy) > 2 { runnerUp = max(runnerUp, candidate.score) }
        guard best.score >= runnerUp + max(6, runnerUp / 4) else { return nil }
        let kinds = (0..<h).map { kind($0, best.dy) }
        // 一次滚过整个选区就到页端时，位移须有唯一地标，上下两个重叠区都须有成片文字逐行对上。
        // 首尾行缺平滑邻居不能核对。超过半屏时只有两片重叠区之间还允许缺少对应行。
        // 取景含窗口顶栏、页头时，按选区所在、连续跟着走的一段核对，和取景本来就没拍到它们一样；
        // 这一段至少要有最小取景那么高
        var lo = selection.lowerBound, hi = selection.upperBound
        while lo > 0 && kinds[lo - 1] != .contrary { lo -= 1 }
        while hi < h && kinds[hi] != .contrary { hi += 1 }
        let span = hi - lo, shift = abs(best.dy), overlap = span - shift - 1
        var bridged = false
        if displacement != nil, span >= min(h, 400), shift >= selection.count || shift > span / 2, overlap >= 24 {
            let first = kinds[(lo + 1)..<(lo + overlap)], last = kinds[(lo + shift + 1)..<(hi - 1)]
            bridged = [first, last].allSatisfy { part in
                !part.contains(.unverified) && hasEnoughInk(part)
            }
        }
        return Observation(kinds: kinds, landmarkDisplacement: displacement, bridgedDisplacement: bridged ? best.dy : nil)
    }

    /// 合并几步的结果：任何一步里不跟着走的行都不能用。从选区往外长，遇到不跟着走的行就停，边上只留到最后一行
    /// 跟着走（或新露出来）的行。unverified 表示里面还有只当作新内容、没核对过的行
    static func band(merging steps: [[Kind]], selection: Range<Int>) -> (rows: Range<Int>, unverified: Bool) {
        guard let h = steps.map(\.count).min(), h > 0 else { return (selection, false) }
        let merged: [Kind] = (0..<h).map { y in
            let ks = steps.map { $0[y] }
            if ks.contains(.contrary) { return .contrary }
            if ks.contains(.follows) { return .follows }
            return ks.contains(.unverified) ? .unverified : .neutral
        }
        var top = selection.lowerBound, bottom = min(h, selection.upperBound)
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
/// 横向长截图只用选区（上下文是纵向多截的）。
public final class ScrollContextStitcher: @unchecked Sendable {
    public typealias StepResult = ScrollStitcher.StepResult

    private let lock = NSLock()
    private var inner = BidirectionalScrollStitcher()
    /// 选区在采集帧里的行；nil 表示采集帧就是选区
    private var selection: Range<Int>?
    private var captureSize: (width: Int, height: Int)?
    private var band: Range<Int>?
    private var settled = false, finished = false
    /// 还没决定时：起点那一帧、之后变了的帧（都是拷贝）、各步核对结果。一般三步就决定，最多攒 maxBuffered 帧
    private static let maxBuffered = 6
    private var base: CGImage?
    private var buffered: [(image: CGImage, confirmedTop: Int?)] = []
    private var steps: [[ScrollContextBand.Kind]] = []
    private var lastFrame: ScrollFrameDigest?
    /// 选区最近一次锁定的那一帧的整帧画面，核对选区自己提出的位移（含失步后重新定位）用
    private var narrowRef: ScrollFrameDigest?
    /// 还没滚动过时，闲置期间最近留下的一帧（拷贝）；见 ingest
    private var idleChange: ScrollFrameDigest?
    private var scrolled = false
    /// 换了拼接器（重新开始、改用上下文重拼）就加一，旧拼接器的页面坐标不再可比
    private var generation = 0

    /// 用户开始往长图一端外推时记下的画面，见 `edgeMark(atEnd:)`
    public struct EdgeMark: Equatable, Sendable {
        fileprivate let generation: Int, serial: Int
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

    /// 开始采集之前设置：采集帧里第 rows 行是选区（nil：采集帧就是选区）
    public func setSelection(rows: Range<Int>?) {
        lock.lock(); defer { lock.unlock() }
        selection = rows
        restart(axis: inner.axis)
    }

    public var axis: ScrollStitchAxis { current.axis }
    public var totalHeightPx: Int { current.totalHeightPx }
    public var outputSizePx: (width: Int, height: Int) { current.outputSizePx }
    public var canUndoAppend: Bool { current.canUndoAppend }
    public var prependedLengthPx: Int { current.prependedLengthPx }
    /// 对齐用的行（找到上下文之后）；测试与日志用
    public var contextRows: Range<Int>? { lock.lock(); defer { lock.unlock() }; return band }

    private var current: BidirectionalScrollStitcher { lock.lock(); defer { lock.unlock() }; return inner }

    public func reset(axis: ScrollStitchAxis) {
        lock.lock(); defer { lock.unlock() }
        restart(axis: axis)
    }

    /// 用户开始往长图一端外推时调用（atEnd：往下），画面停在这一端附近才返回。之后隔一会儿用 `checkEdge` 核对，
    /// 认定到头的一端按当时的画面截齐：补上框外随正文移动的行，去掉触控板回弹时多接的一截
    public func edgeMark(atEnd: Bool) -> EdgeMark? {
        lock.withLock {
            guard inner.axis == .vertical, let serial = inner.edgeProbe(atEnd: atEnd, viewport: captureSize?.height ?? 0) else { return nil }
            return EdgeMark(generation: generation, serial: serial)
        }
    }

    public func checkEdge(_ mark: EdgeMark) -> EdgeCheck {
        lock.withLock {
            guard mark.generation == generation else { return .stale }
            switch inner.checkEdge(mark.serial, viewport: captureSize?.height ?? 0) {
            case .reached(let new): return .reached(new: new)
            case .waiting: return .waiting
            case .stale: return .stale
            }
        }
    }

    /// 画面已经停了一阵时（自动滚动停在底部）直接核对这一端
    @discardableResult
    public func confirmEdge(atEnd: Bool) -> EdgeCheck {
        guard let mark = edgeMark(atEnd: atEnd) else { return .stale }
        _ = checkEdge(mark)
        return checkEdge(mark)
    }

    /// 长图开头、末尾各比只截选区多出（负数为少了）多少行；回放按它核对输出范围
    public var edgeRows: (top: Int, bottom: Int) { current.reachedRows }

    private func restart(axis: ScrollStitchAxis) {
        inner = BidirectionalScrollStitcher(axis: axis)
        generation += 1
        band = nil; settled = false; finished = false; captureSize = nil
        idleChange = nil; scrolled = false
        clearPending()
    }

    /// 决定了用哪几行，之后不再核对
    private func settle() {
        settled = true
        clearPending()
    }

    private func clearPending() {
        base = nil; buffered = []; steps = []; lastFrame = nil; narrowRef = nil; idleChange = nil
    }

    @discardableResult
    public func undoLastAppend() -> Bool {
        lock.withLock {
            guard inner.undoLastAppend() else { return false }
            settle() // 丢弃撤回前的候选帧，后来认出上下文也不能把这一步重放回来。
            return true
        }
    }
    public func finishAndRender() -> CGImage? {
        let target: BidirectionalScrollStitcher? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            settle() // 用户在首帧或上下文还待定时结束，也要释放候选帧。
            return inner
        }
        return target?.finishAndRender()
    }
    public func renderPreview(crossPx: Int, longPx: Int) -> ScrollStitchPreview? { current.renderPreview(crossPx: crossPx, longPx: longPx) }

    /// userScrolling 为 false 表示用户闲置（见 `ScrollInputActivity`）：首帧之后的变化不定位、不写入，
    /// 也不替换比较帧。还没滚动过时另留一份闲置画面：开始滚动后的新帧若能和它核准位移，
    /// 说明页面在闲置时改了样（广告撑开、图片加载），改从这份画面起拼；对不上就照旧和首帧比较。
    public func ingest(frame: CGImage, userScrolling: Bool = true) -> StepResult {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return .unchanged }
        if !userScrolling && inner.totalHeightPx > 0 {
            if !scrolled {
                // 画面变了才拷贝一份，不占住采集队列
                let live = ScrollFrameDigest.build(for: frame)
                if idleChange.map({ Self.changedRows(live, $0) >= 2 }) ?? true, let copy = live.detachedCopy() { idleChange = copy }
            }
            return .unchanged
        }
        if let idle = idleChange?.image, !scrolled {
            idleChange = nil
            let saved = (inner, band, settled, captureSize, base, buffered, steps, lastFrame, narrowRef)
            restart(axis: inner.axis)
            _ = route(idle)
            let trial = route(frame)
            if case .appended = trial { scrolled = true; return trial }
            (inner, band, settled, captureSize, base, buffered, steps, lastFrame, narrowRef) = saved
        }
        let result = route(frame)
        switch result {
        case .appended, .scrolledBackward, .reachedHeightLimit: scrolled = true
        default: break
        }
        return result
    }

    private static func changedRows(_ a: ScrollFrameDigest, _ b: ScrollFrameDigest) -> Int {
        guard a.rows.count == b.rows.count else { return .max }
        var changed = 0
        for y in a.rows.indices where a.rows[y].fullDiff(to: b.rows[y]) > 6 {
            changed += 1
            if changed == 2 { break }
        }
        return changed
    }

    private func route(_ frame: CGImage) -> StepResult {
        guard let sel = selection else { return inner.ingest(frame: frame) }
        // 裁剪后尺寸可能恰好相同。先核验采集流的原始尺寸，以免选区对上了错误的一块画面。
        let size = (width: frame.width, height: frame.height)
        guard !sel.isEmpty, sel.lowerBound >= 0, sel.upperBound <= size.height,
              captureSize.map({ $0 == size }) ?? true else { return inner.interruptedCapture() }
        captureSize = size
        if sel.count == size.height { return inner.ingest(frame: frame) }
        if inner.axis == .horizontal { return ingest(frame, rows: sel) }
        if settled { return ingest(frame, rows: band ?? sel) }

        let live = ScrollFrameDigest.build(for: frame)
        guard let previous = lastFrame else {
            let result = ingest(frame, rows: sel)
            guard let copy = live.detachedCopy() else { settle(); return result }
            base = copy.image; lastFrame = copy; narrowRef = copy
            return result
        }
        let core = ScrollContextGeometry.coreRows(height: frame.height, selection: sel)
        var changed = 0
        for y in core where live.rows[y].fullDiff(to: previous.rows[y]) > 6 {
            changed += 1
            if changed == 2 { break }
        }
        guard changed >= 2 else { return ingest(frame, rows: sel) }
        let observation = ScrollContextBand.classify(previous: previous, current: live, selection: sel, core: core)
        // 首步已经由上下两段正文独立证实，且滚过了整个选区。选区两端碰巧相同的一行按钮
        // 会给出较小的假位移。窄帧在此处失步，扩大取景后还须再次核对这个落点。
        let firstBridge = buffered.isEmpty && inner.totalHeightPx == sel.count ? observation?.bridgedDisplacement : nil
        let crossesSelection = firstBridge.map { abs($0) >= sel.count } ?? false
        // 选区里只剩不到一半重叠时，选区两端相似的行容易给出假位移，再用整帧核对
        let reference = narrowRef ?? previous
        let result = Self.feed(frame, rows: sel, into: inner, acrossVerifiedGap: crossesSelection) { dy in
            abs(dy) * 2 > sel.count && !ScrollContextBand.supports(previous: reference, current: live, selection: sel, dy: dy)
        } ?? .unchanged
        guard let copy = live.detachedCopy() else { settle(); return result }
        lastFrame = copy
        switch result {
        case .initialized, .appended, .scrolledBackward, .unchanged: narrowRef = copy
        default: break
        }
        if steps.isEmpty && buffered.isEmpty && observation == nil {
            // 光标闪烁或悬停：更新比较帧即可。重拼的首帧仍须代表开始截图的位置。
            if result == .unchanged && changed * 4 < core.count { return result }
        }
        let confirmedTop: Int?
        switch result {
        case .appended, .scrolledBackward: confirmedTop = inner.confirmedViewTop
        default: confirmedTop = crossesSelection ? firstBridge : nil
        }
        buffered.append((copy.image, confirmedTop))
        if let observation { steps.append(observation.kinds) }
        let found = ScrollContextBand.band(merging: steps, selection: sel)
        let worthIt = !steps.isEmpty && found.rows.count >= sel.count + 8
        // 还有只当作新内容、没核对过的行时，再看一两步
        let provenSingleStep = steps.count == 1 && buffered.count == 1 && firstBridge != nil
        if worthIt && (!found.unverified || provenSingleStep || steps.count >= 3 || buffered.count >= Self.maxBuffered) {
            let expectGrowth = observation?.bridgedDisplacement != nil && buffered.count < Self.maxBuffered
            if let accepted = switchToContext(found.rows, selection: sel, expectGrowth: expectGrowth) { return accepted }
        }
        if buffered.count >= Self.maxBuffered || (!worthIt && steps.count >= 3) { settle() }
        return result
    }

    /// 选区还没接上任何内容，或接上的部分都在这几帧里：改用上下文从起点那一帧重新拼
    private func switchToContext(_ rows: Range<Int>, selection sel: Range<Int>, expectGrowth: Bool) -> StepResult? {
        let fresh = BidirectionalScrollStitcher(axis: .vertical)
        fresh.setContextTrim(top: sel.lowerBound - rows.lowerBound, bottom: rows.upperBound - sel.upperBound)
        guard let base, var result = Self.feed(base, rows: rows, into: fresh) else { return nil }
        for entry in buffered {
            guard let step = Self.feed(entry.image, rows: rows, into: fresh) else { return nil }
            result = step
            if let pos = entry.confirmedTop, fresh.confirmedViewTop != pos { return nil }
        }
        // 第一跳的重叠可能只在取景边缘。候选带还没接上一行时保留首帧，等后续滚动核准边缘。
        guard !expectGrowth || fresh.totalHeightPx > sel.count,
              fresh.prependedLengthPx >= inner.prependedLengthPx,
              fresh.totalHeightPx - fresh.prependedLengthPx >= inner.totalHeightPx - inner.prependedLengthPx else { return nil }
        fresh.inheritReached(from: inner)
        inner = fresh; band = rows; generation += 1; settle()
        MSnipLog.info(.capture, "Long screenshot context: \(rows.count) rows around a \(sel.count)-row selection")
        return result
    }

    private func ingest(_ frame: CGImage, rows: Range<Int>, acrossVerifiedGap: Bool = false) -> StepResult {
        Self.feed(frame, rows: rows, into: inner, acrossVerifiedGap: acrossVerifiedGap) ?? .unchanged
    }

    private static func feed(_ frame: CGImage, rows: Range<Int>, into target: BidirectionalScrollStitcher,
                             acrossVerifiedGap: Bool = false, veto: ((Int) -> Bool)? = nil) -> StepResult? {
        guard let cropped = crop(frame, rows: rows) else { return nil }
        let panel = rows.count < frame.height && target.axis == .vertical ? ScrollInsetPanel.projected(from: frame, into: rows) : nil
        return target.ingest(frame: cropped, acrossVerifiedGap: acrossVerifiedGap, contextPanel: panel, veto: veto)
    }

    /// 裁出几行并拷贝成独立位图（裁剪出的子图和原图共用像素，按原图行宽读会错位）
    fileprivate static func crop(_ frame: CGImage, rows: Range<Int>) -> CGImage? {
        if rows.lowerBound == 0 && rows.upperBound == frame.height { return frame }
        return ScrollStripCanvas.detachCopy(frame, rect: CGRect(x: 0, y: rows.lowerBound, width: frame.width, height: rows.count))
    }
}

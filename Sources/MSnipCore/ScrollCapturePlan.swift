import CoreGraphics

/// 只沿滚动轴扩大取景。起步动画耗尽观察期时可重新核对同一窗口的备用边缘。
/// 横向先转成竖向坐标，selection、alignment 都是从采集起点算起的物理行（列）。
public struct ScrollCapturePlan: Sendable {
    public let axis: ScrollStitchAxis
    public let captureRect: CGRect
    public let length: Int
    public let selection: Range<Int>
    public fileprivate(set) var alignment: Range<Int>

    public init(selection rect: CGRect, within window: CGRect, scale: CGFloat, axis: ScrollStitchAxis = .vertical) {
        self.axis = axis
        func orient(_ r: CGRect) -> CGRect {
            axis == .vertical ? r : CGRect(x: r.minY, y: r.minX, width: r.height, height: r.width)
        }
        let scale = scale.isFinite && scale > 0 ? scale : 1
        let s = orient(rect), bounds = orient(window)
        let regular = ScrollContextGeometry.plan(selection: s, within: bounds, scale: scale).captureRect
        let y = Int((s.minY * scale).rounded()), h = Int((s.height * scale).rounded())
        var start = y, end = y + h
        if h >= 32, ScrollContextGeometry.fits(s, in: bounds) {
            start = min(start, Int(ceil(bounds.minY * scale)))
            end = max(end, Int(floor(bounds.maxY * scale)))
        }
        selection = (y - start)..<(y - start + h)
        length = end - start
        let first = Int((regular.minY * scale).rounded()) - start
        alignment = first..<(first + Int((regular.height * scale).rounded()))
        captureRect = orient(CGRect(x: s.minX, y: CGFloat(start) / scale, width: s.width, height: CGFloat(length) / scale))
    }

    func inCapture(_ rows: Range<Int>) -> Range<Int> {
        let start = alignment.lowerBound + rows.lowerBound
        return start..<(start + rows.count)
    }
}

/// 末帧只另存定位带以外的原图，上一位置只留行特征。不会持有采集缓冲。
/// 正文位置由拼接器独立确定，框外像素不能反过来改变这个位置。
final class ScrollEndCoverage {
    private(set) var plan: ScrollCapturePlan
    private var last: (top: Int, rows: [ScrollRowSig])?
    private var prior: (top: Int, rows: [ScrollRowSig])?
    private var before: CGImage?, after: CGImage?, initial: CGImage?
    private var band = 0..<0
    private var initialEnd: Bool?
    private var origin: ObjectIdentifier?

    init(_ plan: ScrollCapturePlan) { self.plan = plan }

    /// 窄框还没有确认过位移时可重新划定定位带。只改变后续观察范围，不改变画布、选区或页端。
    func retryWindow() -> ScrollFrameDigest? {
        guard let initial, plan.alignment.count < plan.length else { return nil }
        plan.alignment = 0..<plan.length
        return .build(for: initial, storage: .owned)
    }

    func observe(_ image: CGImage, position: ScrollContextStitcher.Position, aligned: Range<Int>, on inner: BidirectionalScrollStitcher) {
        if position.origin != origin {
            // 跨过缺口后局部坐标从头计数，不能拿两段的同名坐标核准框外内容。
            origin = position.origin
            last = nil; prior = nil; initialEnd = nil
        }
        let top = position.top
        let range = plan.inCapture(aligned)
        guard top != last?.top || range != band else { return }
        let rows = range == 0..<image.height ? [] : ScrollFrameDigest.rowSignatures(PixelSampler(cgImage: image), smooth: false)
        // 首帧已到头时，等第一次真正移动，再反向核实首帧的框外像素。
        if let end = initialEnd, top != 0 {
            initialEnd = nil
            if (top < 0) == end, !rows.isEmpty {
                prior = (top, rows)
                if let extra = supplement(atEnd: end, top: 0) { inner.completeFirstEdge(extra, atEnd: end) }
                prior = nil
            }
        }
        band = range
        initial = nil
        if range == 0..<image.height {
            last = nil; prior = nil; before = nil; after = nil
            return
        }
        if let last, last.top != top {
            // 极小位移或回弹结束前的最后一两行不够区分静止和随动。
            if abs(top - last.top) >= 12 || prior.map({ abs(top - $0.top) > image.height / 3 }) != false {
                prior = last
            }
        }
        last = (top, rows)
        // 第一次定位前用一份独立的整帧代替上下两截。只在有备用边缘的窄框使用，
        // 仍遵守常规定位的 1000 点上限；第一次移动后立刻换回两端的裁片。
        let length = plan.axis == .vertical ? plan.captureRect.height : plan.captureRect.width
        if prior == nil, top == 0, range == plan.selection, range != plan.alignment,
           plan.alignment.count < image.height, length <= 1000,
           let copy = ScrollStripCanvas.detachCopy(image, rect: CGRect(x: 0, y: 0, width: image.width, height: image.height)) {
            initial = copy; before = nil; after = nil
            return
        }
        before = range.lowerBound > 0 ? ScrollContextStitcher.crop(image, rows: 0..<range.lowerBound) : nil
        after = range.upperBound < image.height ? ScrollContextStitcher.crop(image, rows: range.upperBound..<image.height) : nil
    }

    func supplement(atEnd: Bool, top: Int) -> CGImage? {
        if prior == nil && top == 0 { initialEnd = atEnd }
        guard let last, last.top == top, let prior, let strip = initial ?? (atEnd ? after : before) else { return nil }
        let dy = top - prior.top, a = prior.rows, b = last.rows, h = b.count
        guard abs(dy) >= 3, abs(dy) < h / 2, a.count == h else { return nil }
        let moving = ScrollStaticMask.movingBands(a: a, b: b, rows: band)
        guard moving != 0 else { return nil }
        // 面板外的大块纯底色没有笔画。原位未变、按正文位移向内比较却有半数分区不符，
        // 就在这一行停止。只凭原位相同容易把周期图案误认成固定栏。
        let inward = atEnd ? -abs(dy) : abs(dy)
        let target = atEnd == (dy > 0) ? b : a
        var masks = [UInt16](repeating: moving, count: h)
        for y in a.indices where !band.contains(y) && target.indices.contains(y + inward) {
            if a[y].changedBands(to: b[y]) == 0 && a[y].changedBands(to: target[y + inward]).nonzeroBitCount >= 8 {
                masks[y] = 0
            }
        }
        guard let evidence = ScrollContextBand.classifyRows(a, b, selection: plan.selection, masks: masks, displacement: dy) else { return nil }
        // 不跨过静止笔画或独立滚动的面板。用相邻已定位的正文验证连续性，允许末端的行间留白。
        let anchor = atEnd ? band.upperBound : band.lowerBound
        var ink = 0, count = 0, witnessed = 0
        let extent = atEnd ? h - anchor : anchor
        for i in -min(64, band.count)..<extent {
            let y = atEnd ? anchor + i : anchor - 1 - i
            let k = evidence.kinds[y]
            if k == .contrary {
                // 分界线已经由原始行核准时保留前一整行。独立面板前的未知留白不补。
                if masks[y] != 0 { count = min(count, witnessed) }
                break
            }
            if k == .follows { ink += 1; witnessed = i + 1 }
            if i >= 0 && ink >= 4 { count = i + 1 }
        }
        // 选区内的笔画只能证明靠近边缘。框外全是无字的同色空区时，不把它当作正文。
        // 到实测边界或窗口边缘只剩一小段行间留白（取景的 1/64 以内）则保留，避免裁掉末行。
        guard count > 0, witnessed > 0 || count <= max(1, h / 64) else { return nil }
        let start = atEnd ? strip.height - extent : extent - count
        return ScrollContextStitcher.crop(strip, rows: start..<(start + count))
    }
}

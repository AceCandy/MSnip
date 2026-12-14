import CoreGraphics

/// 只用固定分栏确定正文匹配范围。输出始终取原始条带，不为侧栏保留图像或重画文字。
struct ScrollSidePanels {
    private var candidate: Gaps?
    private(set) var columns: Range<Int>?
    private(set) var ignoredBands: UInt16 = 0
    private(set) var coversScrollBar = false

    /// 连续两次看到相同的分栏，并且其中的笔画确实留在原位，才从后续的位移核对里排除。
    mutating func observe(anchor: ScrollFrameDigest, current: ScrollFrameDigest, dy: Int, body: Range<Int>) {
        let w = current.sampler.width
        coversScrollBar = false
        guard let found = Self.detect(anchor: anchor, current: current, dy: dy, workTop: body.lowerBound, workBottom: body.upperBound),
              let edges = found.boundaries(width: w) else {
            candidate = nil
            return
        }
        let zone = ScrollFrameDigest.scrollerZoneWidth(forWidth: w), end = w - zone
        let xs = Array(stride(from: 0, to: edges.left, by: 2)) + Array(stride(from: edges.rightStart, to: end, by: 2))
        guard Self.inkStaysPut(anchor, current, columns: xs, rows: body) else {
            candidate = nil
            return
        }
        // 只有整块修补范围（滚动条和向内同宽的按钮区）都落在固定分栏上时，才跳过右缘修补。
        coversScrollBar = (found.right?.upperBound ?? w) <= end - zone
        guard let both = candidate?.intersect(found), let confirmed = both.boundaries(width: w) else {
            candidate = found
            return
        }
        candidate = nil
        let previous = columns ?? 0..<w
        let left = max(previous.lowerBound, confirmed.left), right = min(previous.upperBound, confirmed.rightStart)
        guard right - left >= w * 3 / 10 else { return }
        columns = left..<right
        ignoredBands = ScrollStaticMask.sampledBands(width: w, in: 0..<left)
            | ScrollStaticMask.sampledBands(width: w, in: right..<w)
    }

    private static func inkStaysPut(_ a: ScrollFrameDigest, _ b: ScrollFrameDigest, columns: [Int], rows: Range<Int>) -> Bool {
        var textured = 0, same = 0
        for y in stride(from: rows.lowerBound, to: rows.upperBound - 1, by: 2) {
            for x in columns {
                let pa = samplePixel(a.sampler, x, y), pb = samplePixel(b.sampler, x, y)
                guard rgbDistance(pa, samplePixel(a.sampler, x, y + 1)) > 40
                        || rgbDistance(pb, samplePixel(b.sampler, x, y + 1)) > 40 else { continue }
                textured += 1
                if rgbDistance(pa, pb) <= 12 { same += 1 }
            }
        }
        return textured >= 12 && same * 100 >= textured * 85
    }

    /// 起步时跨过大半屏，页脚会把目录推到另一个位置。先从两侧分别提出候选，不能直接写。
    /// 确认有真实的侧栏边界，再仅排除完全落入该侧的列，正反两次都要核准同一位移。
    static func initialDisplacement(from old: ScrollViewTracker.Frame, first: ScrollViewTracker.Frame, to next: ScrollFrameDigest,
                                    marks: ScrollLandmarks, rows: Range<Int>) -> Int? {
        guard abs(old.top) * 3 < rows.count else { return nil }
        let w = next.image.width
        var step: Int?
        for left in [true, false] {
            let side: UInt16 = left ? 0x000f : 0xf000
            guard case .found(let dy) = marks.displacement(from: old.marks, body: rows, ignoring: side, tracking: true),
                  abs(dy) * 3 >= rows.count * 2, abs(dy) * 4 <= rows.count * 3,
                  old.top == 0 || dy.signum() == old.top.signum() else { continue }
            // 两帧的偶数步长可能刚好让目录纹理重合。若从首帧借边界，首帧本身也必须核准总位移。
            for ref in old.top == 0 ? [old] : [old, first] {
                let shift = old.top + dy - ref.top
                guard let gaps = detect(anchor: dy > 0 ? ref.digest : next, current: dy > 0 ? next : ref.digest,
                                        dy: abs(shift), workTop: rows.lowerBound, workBottom: rows.upperBound),
                      let b = gaps.boundaries(width: w) else { continue }
                let columns = left ? b.left..<w : 0..<b.rightStart
                let excluded = marks.excludedBands(outside: columns)
                guard columns.count * 4 >= w * 3, excluded != 0,
                      ref === old || marks.displacement(from: ref.marks, body: rows, ignoring: excluded, tracking: true) == .found(shift),
                      marks.displacement(from: old.marks, body: rows, ignoring: excluded, tracking: true) == .found(dy),
                      old.marks.displacement(from: marks, body: rows, ignoring: excluded, tracking: true) == .found(-dy) else { continue }
                if let step, step != dy { return nil }
                step = dy
                break
            }
        }
        return step
    }

    /// 首步目录也在移动。下一步整帧已能定位，才用这两帧实测的栏边反查上一步。
    /// 两次位移都要在同一片正文里核准。首尾仍有重叠时再直接核对总位移。
    static func firstSteps(from start: ScrollViewTracker.Frame, via middle: ScrollViewTracker.Pending,
                           to next: ScrollFrameDigest, marks: ScrollLandmarks) -> (first: Int, total: Int)? {
        let w = next.image.width, h = next.image.height
        let m = ScrollFrameDigest.detectStaticMargins(a: middle.digest.rows, b: next.rows, height: h)
        let rows = m.stickyTop..<(h - m.stickyBottom)
        guard case .found(let step) = marks.displacement(from: middle.marks, body: rows, ignoring: 0), step != 0,
              let gaps = detect(anchor: step > 0 ? middle.digest : next, current: step > 0 ? next : middle.digest,
                                dy: abs(step), workTop: rows.lowerBound, workBottom: rows.upperBound),
              let boundary = gaps.boundaries(width: w) else { return nil }
        let columns = boundary.left..<boundary.rightStart
        let side = marks.excludedBands(outside: columns)
        guard columns.count > w / 2, side != 0,
              case .found(let first) = middle.marks.displacement(from: start.marks, body: rows, ignoring: side),
              first.signum() == step.signum(),
              start.marks.confirms(dy: -first, against: middle.marks, body: rows, ignoring: side),
              marks.confirms(dy: step, against: middle.marks, body: rows, ignoring: side) else { return nil }
        let total = first + step
        guard abs(total) >= rows.count || marks.confirms(dy: total, against: start.marks, body: rows, ignoring: side) else { return nil }
        return (first, total)
    }

    /// 当前帧第 y 行就是锚点第 y + dy 行。逐分区看有字的行：错开 dy 对得上、原地对不上，是跟着正文走的行；
    /// 错开对不上，是不跟正文走的行（固定不动，或自己按别的步长滚）。两种都对得上的行（竖直的分隔线、
    /// 碰巧对齐的等距目录条目）说明不了什么，不计。正文分区多是前一种，侧栏分区几乎全是后一种。
    /// 从左右边缘往里找连续的侧栏分区（中间可夹说明不了什么的分区），碰到正文分区为止，再逐列找出两者之间留白的中线
    static func detect(anchor: ScrollFrameDigest, current: ScrollFrameDigest, dy: Int,
                       workTop: Int, workBottom: Int) -> Gaps? {
        let w = current.sampler.width, rowsEnd = workBottom - dy
        guard dy >= 2, rowsEnd - workTop >= 48, anchor.sampler.width == w, w >= 160 else { return nil }
        // 0 说明不了什么，1 正文，2 侧栏，-1 说不清（这时宁可不认）
        var kind = [Int](repeating: 0, count: 16)
        for b in 0..<16 {
            var moving = 0, fixed = 0, sampled = 0
            for y in stride(from: workTop, to: rowsEnd, by: 2) {
                sampled += 1
                let c = current.rows[y], a = anchor.rows[y + dy], same = anchor.rows[y]
                guard c.energy[b] >= 8 || a.energy[b] >= 8 else { continue }
                let shifted = abs(Int32(c.bands[b]) - Int32(a.bands[b])) + abs(Int32(c.chroma[b]) - Int32(a.chroma[b]))
                let still = abs(Int32(c.bands[b]) - Int32(same.bands[b])) + abs(Int32(c.chroma[b]) - Int32(same.chroma[b]))
                if shifted <= 4 { if still > 4 { moving += 1 } } else { fixed += 1 }
            }
            let informative = moving + fixed
            if informative * 25 < sampled { kind[b] = 0 }
            else if moving * 2 >= informative { kind[b] = 1 }
            else if fixed * 20 >= informative * 17 { kind[b] = 2 }
            else { kind[b] = -1 }
        }
        guard kind.contains(1) else { return nil }
        let x0 = min(4, w / 16), x1 = max(x0 + 16, w - ScrollFrameDigest.scrollerZoneWidth(forWidth: w))
        func bandStart(_ b: Int) -> Int { x0 + (x1 - x0) * b / 16 }

        func edgePanel(_ order: [Int]) -> (lastSide: Int, firstContent: Int)? {
            var lastSide: Int?
            for b in order {
                switch kind[b] {
                case 2: lastSide = b
                case 0: continue
                case 1: return lastSide.map { ($0, b) }
                default: return nil
                }
            }
            return nil
        }

        // 两帧都避开视口边缘：顶栏的几笔静止文字不能证明下面整列属于侧栏。
        // 重叠很小时每端最多让出四分之一。逐物理行看边缘，2× 图片相邻两行可能完全一样。
        let height = current.sampler.height
        let margin = min(height / 8, (rowsEnd - workTop) / 4)
        let samples = Array(max(workTop, margin)..<min(rowsEnd, height - dy - margin))
        /// 逐列判断，规则同分区：跟着正文走的行占一半以上为正文（1），不跟的占绝大多数为侧栏（2），否则 0
        func columnKind(_ x: Int) -> Int {
            let (moving, fixed) = motion(anchor: anchor, current: current, dy: dy, x: x, rows: samples)
            guard moving + fixed >= 3 else { return 0 }
            if moving * 2 >= moving + fixed { return 1 }
            return fixed * 20 >= (moving + fixed) * 17 ? 2 : 0
        }

        // 侧栏与正文之间的留白：边界取在其中任意一列都行，返回整段，由多次检测取交集
        var leftGap: ClosedRange<Int>?, rightGap: ClosedRange<Int>?
        if let p = edgePanel(Array(0..<16)) {
            // 侧栏最后一个分区起，到第一个正文分区结束，逐列找最右的侧栏列与其后第一个正文列
            let lo = bandStart(p.lastSide), hi = min(x1, bandStart(p.firstContent + 1))
            var lastSideX = lo - 1, firstContentX = bandStart(p.firstContent)
            for x in lo..<hi {
                let k = columnKind(x)
                if k == 1 { firstContentX = x; break }
                if k == 2 { lastSideX = x }
            }
            if lastSideX + 1 <= firstContentX { leftGap = (lastSideX + 1)...firstContentX }
        }
        if let p = edgePanel(Array((0..<16).reversed())) {
            let lo = bandStart(p.firstContent), hi = min(x1, bandStart(p.lastSide + 1))
            var firstSideX = hi, lastContentX = bandStart(p.firstContent + 1) - 1
            for x in stride(from: hi - 1, through: lo, by: -1) {
                let k = columnKind(x)
                if k == 1 { lastContentX = x; break }
                if k == 2 { firstSideX = x }
            }
            if lastContentX + 1 <= firstSideX { rightGap = (lastContentX + 1)...firstSideX }
        }
        guard leftGap != nil || rightGap != nil else { return nil }
        return Gaps(left: leftGap, right: rightGap)
    }

    /// 第 x 列在这些行里：错开 dy 对得上、原地对不上（跟着正文走）的行数，与错开对不上（不跟正文走）的行数。
    /// 只看上下有明显变化的像素（字的笔画、横线），竖线和大片底色两种对比都对得上，说明不了什么
    private static func motion(anchor: ScrollFrameDigest, current: ScrollFrameDigest, dy: Int, x: Int, rows: [Int]) -> (moving: Int, fixed: Int) {
        var moving = 0, fixed = 0
        for y in rows where y + 1 < current.sampler.height && y + dy < anchor.sampler.height {
            let c = samplePixel(current.sampler, x, y)
            guard rgbDistance(c, samplePixel(current.sampler, x, y + 1)) > 40 else { continue }
            if rgbDistance(c, samplePixel(anchor.sampler, x, y + dy)) <= 24 {
                if rgbDistance(c, samplePixel(anchor.sampler, x, y)) > 24 { moving += 1 }
            } else {
                fixed += 1
            }
        }
        return (moving, fixed)
    }

    /// 左右两侧栏与正文之间的留白（没有侧栏的一侧为 nil）
    struct Gaps {
        var left: ClosedRange<Int>?
        var right: ClosedRange<Int>?

        /// 两次检测的同一侧都有（或都没有）侧栏，且留白有重叠，才算同一组侧栏
        func intersect(_ o: Gaps) -> Gaps? {
            func meet(_ a: ClosedRange<Int>?, _ b: ClosedRange<Int>?) -> ClosedRange<Int>?? {
                switch (a, b) {
                case (nil, nil): return .some(nil)
                case let (a?, b?) where a.overlaps(b): return max(a.lowerBound, b.lowerBound)...min(a.upperBound, b.upperBound)
                default: return nil
                }
            }
            guard let l = meet(left, o.left), let r = meet(right, o.right) else { return nil }
            return Gaps(left: l, right: r)
        }

        /// 两个固定分栏可能都在同一侧。只要求中间留有足够的正文用于核对。
        func boundaries(width w: Int) -> (left: Int, rightStart: Int)? {
            let left = left.map { ($0.lowerBound + $0.upperBound) / 2 } ?? 0
            let right = right.map { ($0.lowerBound + $0.upperBound + 1) / 2 } ?? w
            guard left > 0 || right < w, right - left >= w * 3 / 10 else { return nil }
            return (left, right)
        }
    }
}

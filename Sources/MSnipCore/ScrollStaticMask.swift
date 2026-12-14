import CoreGraphics

/// 所有位置都用原始视口坐标。右缘滑块、固定栏和侧栏不提供正文位移，悬浮物覆盖的像素等干净帧补齐。
struct ScrollStaticMask {
    var top = 0, bottom = 0
    var panels = ScrollSidePanels()
    var overlays: [ScrollPixelRect] = []
    var ignoredBands: UInt16 { panels.ignoredBands }

    func columns(width: Int) -> Range<Int> { panels.columns ?? 0..<width }

    /// 严格核对正文时，侧栏和可能出现滚动条的右缘都不参与。
    func verificationColumns(width: Int) -> Range<Int> {
        let end = max(0, width - ScrollFrameDigest.scrollerZoneWidth(forWidth: width))
        return columns(width: width).clamped(to: 0..<end)
    }

    /// 找出视口顶部横跨正文的固定分隔线，供接缝和悬浮物补画选择干净的原帧行。
    /// 毛玻璃标题下仍能透出滚动的正文，两帧原位都有的底边比整行平均颜色可靠。
    func fixedSeparatorBottom(anchor: ScrollFrameDigest, current: ScrollFrameDigest, dy: Int, body: Range<Int>) -> Int {
        let w = current.image.width, h = current.image.height, sampleCount = 32
        let end = min(h / 5, body.upperBound - dy)
        guard dy > 0, end > body.lowerBound + 1, w >= sampleCount else { return body.lowerBound }
        let columns = verificationColumns(width: w)
        guard columns.count >= sampleCount else { return body.lowerBound }
        let xs = ScrollFrameDigest.sampleCenters(in: columns, count: sampleCount)
        func fixedEdge(x: Int, y: Int) -> Bool {
            let p = samplePixel(current.sampler, x, y), q = samplePixel(current.sampler, x, y + 1)
            guard rgbDistance(p, q) > 40 else { return false }
            func matches(at row: Int) -> Bool {
                rgbDistance(p, samplePixel(anchor.sampler, x, row)) <= 24 && rgbDistance(q, samplePixel(anchor.sampler, x, row + 1)) <= 24
            }
            // 等高表格滚过整项时分隔线也会原位重合。沿正文位移再核对边的两侧，能对上的列没有固定证据。
            return matches(at: y) && !matches(at: y + dy)
        }
        for y in stride(from: end - 2, through: body.lowerBound, by: -1) {
            var misses = 0
            for x in xs where !fixedEdge(x: x, y: y) {
                misses += 1
                if misses > sampleCount / 4 { break }
            }
            if misses <= sampleCount / 4 { return y + 1 }
        }
        return body.lowerBound
    }

    /// 底栏可能在开始滚动之后才出现。两帧的静止区给出候选，在四个横向分区核对同屏栏边，
    /// 同时要求这些列按已锁定的页面位移比对时并不吻合。横跨整行的周期表格不能提供这个证据。
    /// 半透明阴影下面仍有正文滚动，只把紧贴栏边、逐行也有这种证据的色阶算入横幅。
    static func confirmedFooterHeight(upper: ScrollFrameDigest, lower: ScrollFrameDigest, dy: Int,
                                      stickyBottom: Int, stickyTop: Int) -> Int {
        let height = upper.image.height, width = upper.image.width
        let span = width - ScrollFrameDigest.scrollerZoneWidth(forWidth: width)
        guard stickyBottom > 0, dy > 0, span >= 32 else { return 0 }
        let columns = ScrollFrameDigest.sampleCenters(in: 0..<span, count: 32)
        let a = upper.sampler, b = lower.sampler
        let first = max(stickyTop + dy + 1, height - stickyBottom - 2)
        guard first < height else { return 0 }
        func fixedStep(_ y: Int, contrast: Int) -> Bool {
            guard y - dy > stickyTop else { return false }
            var votes = 0
            for quarter in 0..<4 {
                var hits = 0
                for x in columns[(quarter * 8)..<(quarter * 8 + 8)] {
                    let p = samplePixel(a, x, y), q = samplePixel(a, x, y - 1)
                    if rgbDistance(p, q) >= contrast, p == samplePixel(b, x, y), q == samplePixel(b, x, y - 1),
                       rgbDistance(p, samplePixel(b, x, y - dy)) >= contrast { hits += 1 }
                }
                guard hits >= 2 else { return false }
                votes += hits
            }
            return votes >= 16
        }
        // 行特征在边界前后平滑。只在候选边界附近找明显的栏边，再沿连续的原位色阶向外量阴影。
        let end = min(height, height - stickyBottom + 5)
        guard first < end, var edge = (first..<end).first(where: { fixedStep($0, contrast: 40) }) else { return 0 }
        while edge > 1, fixedStep(edge - 1, contrast: 1) { edge -= 1 }
        return height - edge
    }

    /// 与 ScrollFrameDigest.build 的 64 个采样点一致，采到这些列的分区都避开，右缘滚动条本来就不采样。
    static func sampledBands(width w: Int, in columns: Range<Int>) -> UInt16 {
        guard !columns.isEmpty else { return 0 }
        let x0 = min(4, w / 16), span = max(16, w - ScrollFrameDigest.scrollerZoneWidth(forWidth: w) - x0)
        var mask: UInt16 = 0
        for i in 0..<64 where columns.contains(min(w - 1, x0 + span * (2 * i + 1) / 128)) { mask |= 1 << (i / 4) }
        return mask
    }

    /// 先在整段里找原地有字或纵向有纹理的静止列。选区正好落在目录条目之间时，单看选区会漏掉整个目录。
    static func movingBands(a: [ScrollRowSig], b: [ScrollRowSig], rows: Range<Int>) -> UInt16 {
        var mask = UInt16.max
        for i in 0..<16 {
            var textured = 0, changing = 0
            for y in rows {
                let prev = max(rows.lowerBound, y - 1)
                guard a[y].energy[i] >= 8 || b[y].energy[i] >= 8 || abs(a[y].bands[i] - a[prev].bands[i]) > 12 else { continue }
                textured += 1
                if abs(a[y].bands[i] - b[y].bands[i]) + abs(a[y].chroma[i] - b[y].chroma[i]) > 12 { changing += 1 }
            }
            if textured >= 8 && changing * 12 < textured { mask &= ~(1 << i) }
        }
        return mask
    }

    /// 内嵌演示能像正文一样逐行平移。若变化只占视口的一块，而且在它旁边和上下相同列都看到
    /// 留在原地的正文笔画，这一步只能说明演示在动。只看顶底栏以外，侧栏和空白均不能单独作证。
    func animationLanes(_ a: ScrollFrameDigest, _ b: ScrollFrameDigest, dy: Int) -> UInt16 {
        let h = a.rows.count, margin = h / 10
        let start = max(top, margin), end = min(h - bottom, h - margin)
        guard end - start >= 60, abs(dy) < (end - start) / 2 else { return 0 }
        let buckets = 12, count = end - start, ignored = ignoredBands
        var changedTiles = [UInt16](repeating: 0, count: buckets)
        var stillTiles = changedTiles
        func differs(_ p: ScrollRowSig, _ q: ScrollRowSig, lane: Int) -> Bool {
            abs(p.bands[lane] - q.bands[lane]) + abs(p.energy[lane] - q.energy[lane]) + abs(p.chroma[lane] - q.chroma[lane]) > 16
        }
        for row in 0..<buckets {
            let lo = start + row * count / buckets, hi = start + (row + 1) * count / buckets
            for lane in 0..<16 where ignored & (1 << lane) == 0 {
                var changes = 0, still = 0
                for y in stride(from: lo, to: hi - 1, by: max(1, (hi - lo) / 12)) {
                    let ref = a.rows[y], cur = b.rows[y]
                    if differs(ref, cur, lane: lane) { changes += 1; continue }
                    let oy = y + dy
                    guard oy >= start, oy < end, ref.energy[lane] >= 8,
                          differs(ref, a.rows[y + 1], lane: lane), differs(cur, a.rows[oy], lane: lane) else { continue }
                    still += 1
                }
                if changes >= 2 { changedTiles[row] |= 1 << lane }
                else if still >= 1 { stillTiles[row] |= 1 << lane }
            }
        }
        guard let first = changedTiles.firstIndex(where: { $0 != 0 }), let last = changedTiles.lastIndex(where: { $0 != 0 }),
              last - first + 1 <= buckets * 2 / 3 else { return 0 }
        let lanes = changedTiles.reduce(UInt16(0), |)
        var cross = 0, before = 0, after = 0
        for y in stillTiles.indices {
            if y < first { before += (stillTiles[y] & lanes).nonzeroBitCount }
            else if y > last { after += (stillTiles[y] & lanes).nonzeroBitCount }
            else { cross += (stillTiles[y] & ~lanes).nonzeroBitCount }
        }
        guard before + after >= 5, cross >= 4 || min(before, after) >= 3 else { return 0 }
        return lanes
    }

    /// 暂按地标提供的位移识别视口内的遮挡。只让跟随正文的区域提供位移证据。
    static func contextBands(previous: ScrollFrameDigest, current: ScrollFrameDigest, dy: Int, moving: UInt16) -> [UInt16] {
        let a = dy > 0 ? previous : current, b = dy > 0 ? current : previous
        let w = b.image.width, h = b.image.height
        let margins = ScrollFrameDigest.refineStaticMargins(ScrollFrameDigest.detectStaticMargins(a: a.rows, b: b.rows, height: h), a: a, b: b, height: h)
        let body = margins.stickyTop..<(h - margins.stickyBottom)
        let edges = ScrollSidePanels.detect(anchor: a, current: b, dy: abs(dy), workTop: body.lowerBound,
                                            workBottom: body.upperBound)?.boundaries(width: w)
        let left = edges?.left ?? 0, right = edges?.rightStart ?? w
        let active = moving & ~sampledBands(width: w, in: 0..<left) & ~sampledBands(width: w, in: right..<w)
        var masks = [UInt16](repeating: 0, count: h)
        // 固定浮窗只遮住一角时，同列的另一半仍会动。从已知固定的外侧往内，
        // 分别在上下两端查找连续不动的列。中间的静止内容不能单独缩小核验范围。
        func visible(_ rows: Range<Int>) -> UInt16 {
            guard moving & 0x8001 != 0x8001 else { return active }
            let local = movingBands(a: a.rows, b: b.rows, rows: rows)
            var mask = active
            if moving & 1 == 0 { mask &= UInt16.max << local.trailingZeroBitCount }
            if moving & 0x8000 == 0 { mask &= UInt16.max >> local.leadingZeroBitCount }
            return mask
        }
        let upper = visible(0..<(h / 4)), lower = visible((3 * h / 4)..<h)
        for y in body { masks[y] = y < h / 2 ? upper : lower }
        for rect in ScrollFloatingOverlays.detect(anchor: a, current: b, dy: abs(dy), rows: body, columns: left..<right) {
            let keep = ~sampledBands(width: w, in: rect.x)
            for y in rect.y { masks[y] &= keep }
        }
        return masks
    }
}

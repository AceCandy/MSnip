import CoreGraphics

/// 确认了侧栏的列，还要确认可以向哪几行补底色。两端和左右栏各自记在页面上实际见过的范围。
/// 每侧记住采样列的底色、覆盖端点与实测随页面移动的行，随 Edge 一起撤回。
struct ScrollPanelCoverage {
    /// 大步快滚时，定位已经成功，侧栏却可能要到折返后才确认。逐分区记住从首帧到哪里
    /// 一直原位相同，以及哪里还有「按正文位移却不同」的笔画。只记端点，不攒历史帧。
    struct Prefix {
        private var same = [Int](repeating: 0, count: 16), fixed = [Int](repeating: 0, count: 16)
        private(set) var rows: Range<Int>?
        private(set) var gapRules: [Int] = []

        /// 起步时侧栏尚未确认。两次选区之间的空档只能用上下文补，记下在两帧中都横贯整页、
        /// 随正文移动的细线。侧栏确认后，补底色时仍要保住这些行。
        private static func rule(in pixels: PixelSampler, at y: Int) -> Int {
            func brightness(_ x: Int, _ y: Int) -> Int {
                let (r, g, b) = samplePixel(pixels, x, y)
                return r + g + b
            }
            var polarity = 0, peaks = 0
            for x in 0..<pixels.width {
                let center = brightness(x, y)
                let above = center - brightness(x, y - 2), below = center - brightness(x, y + 2)
                if x == 0 { polarity = (above + below).signum() }
                guard (above + below) * polarity >= 36 else { return 0 }
                if above * polarity > 6, below * polarity > 6 { peaks += 1 }
            }
            // 多数列上下两边都要回到底色，排除大块异色背景的单侧边缘。
            return peaks * 4 >= pixels.width * 3 ? polarity : 0
        }

        mutating func observeContextGap(_ old: ScrollViewTracker.Frame, _ new: ScrollViewTracker.Frame,
                                        selection: Range<Int>, body: Range<Int>) {
            guard old.top == 0 else { return }
            let dy = new.top - old.top
            let lo = max(selection.upperBound + min(0, dy), body.lowerBound + 2 + max(0, dy))
            let hi = min(selection.lowerBound + max(0, dy), body.upperBound - 2 + min(0, dy))
            guard lo < hi else { return }
            let a = old.digest.sampler, b = new.digest.sampler
            for y in lo..<hi {
                let sign = Self.rule(in: a, at: y)
                if sign != 0, Self.rule(in: b, at: y - dy) == sign,
                   Self.rule(in: a, at: y - dy) != sign, Self.rule(in: b, at: y) != sign { gapRules.append(y) }
            }
        }

        mutating func observe(_ old: ScrollViewTracker.Frame, _ new: ScrollViewTracker.Frame, rows body: Range<Int>) {
            rows = rows?.clamped(to: body) ?? body
            let dy = new.top - old.top
            for lane in 0..<16 where same[lane] == old.top {
                var equal = true, witnesses = 0
                for y in body {
                    let ref = old.digest.rows[y], cur = new.digest.rows[y]
                    if cur.bands[lane] != ref.bands[lane] || cur.chroma[lane] != ref.chroma[lane] || cur.energy[lane] != ref.energy[lane] {
                        equal = false; break
                    }
                    if body.contains(y + dy), abs(Int(cur.bands[lane]) - Int(old.digest.rows[y + dy].bands[lane])) > 12 { witnesses += 1 }
                }
                if equal || Self.movedIndicator(old, new, lane: lane, rows: body) { same[lane] = new.top }
                if equal && fixed[lane] == old.top && witnesses >= 3 { fixed[lane] = new.top }
            }
        }

        /// 高亮窄条可能正好压在采样列上。只容许同色、同尺寸的小矩形在两帧同一列换位。
        /// 若它按正文位移移动，或还有别的像素变化，这个分区的连续证据就到此为止。
        private static func movedIndicator(_ old: ScrollViewTracker.Frame, _ new: ScrollViewTracker.Frame, lane: Int, rows: Range<Int>) -> Bool {
            let w = new.digest.image.width, x0 = min(4, w / 16)
            let span = max(16, w - ScrollFrameDigest.scrollerZoneWidth(forWidth: w) - x0)
            let columns = (x0 + lane * span / 16)..<min(w, x0 + (lane + 1) * span / 16)
            var colors: ((Int, Int, Int), (Int, Int, Int))?
            var lost = CGRect.null, gained = CGRect.null, count = 0, balance = 0
            for y in rows {
                for x in columns {
                    let a = samplePixel(old.digest.sampler, x, y), b = samplePixel(new.digest.sampler, x, y)
                    guard a != b else { continue }
                    let (p, q) = colors ?? (a, b)
                    let px = CGRect(x: x, y: y, width: 1, height: 1)
                    if a == p && b == q { lost = lost.union(px); balance += 1 }
                    else if a == q && b == p { gained = gained.union(px); balance -= 1 }
                    else { return false }
                    guard max(lost.isNull ? 0 : lost.width, gained.isNull ? 0 : gained.width) <= CGFloat(max(4, min(8, w / 80))) else { return false }
                    colors = (p, q); count += 1
                }
            }
            guard count > 0, balance == 0, lost.minX == gained.minX, lost.size == gained.size,
                  lost.width * lost.height == CGFloat(count / 2) else { return false }
            return abs(lost.minY - gained.minY) != CGFloat(abs(new.top - old.top))
        }

        func reach(width: Int, columns: Range<Int>) -> Int {
            let mask = ScrollStaticMask.sampledBands(width: width, in: columns)
            let outside = columns.lowerBound == 0 ? columns.upperBound..<width : 0..<columns.lowerBound
            let inside = mask & ~ScrollStaticMask.sampledBands(width: width, in: outside)
            var quiet = Int.max, ink = 0
            // 跨到正文的分区可以给反证，只有整个落在侧栏内的分区能给固定的正证。
            for lane in 0..<16 where mask & (1 << lane) != 0 {
                quiet = min(quiet, abs(same[lane]))
                if inside & (1 << lane) != 0 && abs(fixed[lane]) > abs(ink) { ink = fixed[lane] }
            }
            return ink.signum() * min(quiet, abs(ink))
        }
    }

    private struct Side {
        private let columns: Range<Int>, fill: PixelSampler
        // 混有笔画的四行块分列实测。只在原条带也与两次曝光完全相同时保留它。
        typealias Swatch = SIMD4<UInt32>
        private(set) var partial: [Int: [Int: Swatch]] = [:]
        // 每侧至多 4096 片。长页持续出现混合纹理时，已确认的局部样本仍随端点撤回。
        private var tileCount = 0
        private static let tileLimit = 4096

        static func swatch(_ sampler: PixelSampler, _ y: Int, _ columns: Range<Int>) -> Swatch {
            var pixels = Swatch.zero
            for (i, x) in columns.enumerated() {
                let (r, g, b) = samplePixel(sampler, x, y)
                pixels[i] = UInt32((r << 16) | (g << 8) | b)
            }
            return pixels
        }

        let samples: [(x: Int, background: (Int, Int, Int))]
        var page: Range<Int>
        // 每 64 行共用一个位图。向上滚过首帧后，页面行号和分组号都可以为负。
        private(set) var movingRows: [Int: UInt64] = [:]

        private enum ColumnEvidence { case fixedInk, unknown, aligned, moving }

        func followsPage(_ y: Int) -> Bool {
            (movingRows[y >> 6] ?? 0) & (UInt64(1) << (y & 63)) != 0
        }

        init?(columns: Range<Int>, fill: PixelSampler, page: Range<Int>) {
            let end = fill.width - ScrollFrameDigest.scrollerZoneWidth(forWidth: fill.width)
            let sampled = columns.clamped(to: 0..<end)
            guard !sampled.isEmpty else { return nil }
            self.columns = columns; self.fill = fill
            let count = min(64, sampled.count)
            samples = ScrollFrameDigest.sampleCenters(in: sampled, count: count).map { x in
                return (x, samplePixel(fill, x, 0))
            }
            self.page = page
        }

        mutating func includePrefix(_ prefix: Prefix, columns: Range<Int>, in first: ScrollViewTracker.Frame) {
            for y in prefix.gapRules { movingRows[y >> 6, default: 0] |= UInt64(1) << (y & 63) }
            let frame = first.digest, top = prefix.reach(width: frame.image.width, columns: columns)
            guard top != 0, let rows = prefix.rows else { return }
            // 端帧有整块异色卡片时，只补到实测的底色边界。
            func plain(_ y: Int) -> Bool {
                var ink = 0
                for sample in samples where samplePixel(frame.sampler, sample.x, y) != sample.background {
                    ink += 1
                    if ink * 8 > samples.count { return false }
                }
                return true
            }
            if top < 0, let y = rows.first(where: plain) { page = min(page.lowerBound, top + y)..<page.upperBound }
            if top > 0, let y = rows.last(where: plain) { page = page.lowerBound..<max(page.upperBound, top + y + 1) }
        }

        /// 同一侧的页脚纹理旁可能还有动画。逐列检验小块中每一行的页面对应像素，
        /// 同时用两帧各自的原位像素排除固定纹理。混有原位目录笔画时，只保护局部吻合的浅纹。
        private mutating func noteMovingTexture(_ rows: Range<Int>, in a: PixelSampler, and b: PixelSampler,
                                                top: Int, dy: Int, minimumColumns: Int) {
            guard let first = samples.first, let last = samples.last else { return }
            func evidence(_ x: Int, _ background: (Int, Int, Int)) -> ColumnEvidence {
                let firstPixel = samplePixel(b, x, rows.lowerBound)
                var aligned = true, varies = false, movedInOld = false, movedInNew = false
                for y in rows {
                    let p = samplePixel(b, x, y), oldHere = samplePixel(a, x, y), oldAtPage = samplePixel(a, x, y + dy)
                    let faint = p == background || rgbDistance(p, background) <= 6
                    if !faint && p == oldHere && p != oldAtPage { return .fixedInk }
                    guard aligned else { continue }
                    guard faint && p == oldAtPage else { aligned = false; continue }
                    if p != firstPixel { varies = true }
                    if p != oldHere { movedInNew = true }
                    if !movedInOld, p != samplePixel(b, x, y + dy) { movedInOld = true }
                }
                guard aligned else { return .unknown }
                return varies && movedInNew && movedInOld ? .moving : .aligned
            }
            var pinned = false, votes = 0, left = last.x, right = first.x
            for (x, bg) in samples {
                let kind = evidence(x, bg)
                if kind == .fixedInk { pinned = true }
                if kind == .moving { votes += 1; left = min(left, x); right = x }
            }
            guard votes >= minimumColumns, right - left >= (last.x - first.x) / 3 else { return }
            if !pinned {
                for y in rows {
                    let row = top + y
                    movingRows[row >> 6, default: 0] |= UInt64(1) << (row & 63)
                }
                return
            }
            // 每片所有像素按页位移一致，且至少三列能独立排除同屏解释。只记会被补色抹掉的行。
            for start in stride(from: columns.lowerBound, to: columns.upperBound, by: Swatch.scalarCount) {
                let tile = start..<min(start + Swatch.scalarCount, columns.upperBound)
                var count = 0
                guard tile.allSatisfy({ x in
                    let kind = evidence(x, samplePixel(fill, x, 0))
                    if kind == .moving { count += 1 }
                    return kind == .aligned || kind == .moving
                }), count >= 3 else { continue }
                let blank = Self.swatch(fill, 0, tile)
                for y in rows {
                    let pixels = Self.swatch(b, y, tile)
                    guard pixels != blank else { continue }
                    let row = top + y
                    if partial[row]?[start] == nil {
                        guard tileCount < Self.tileLimit else { continue }
                        tileCount += 1
                    }
                    partial[row, default: [:]][start] = pixels
                }
            }
        }

        /// 两帧在原位相同的笔画，按页面位移比却不同，才能证明这一段还是原地的侧栏。
        /// 已经跟着正文走、换成别的内容的行会切断这一段。段的两端只延伸到见过侧栏底色的行，
        /// 最后一帧底下整块不同底色的卡片即使一直静止，也没有依据把它换成目录的底色。
        mutating func observe(_ old: ScrollViewTracker.Frame, _ new: ScrollViewTracker.Frame, rows: Range<Int>) {
            let a = old.digest.sampler, b = new.digest.sampler, dy = new.top - old.top
            let firstOverlap = max(rows.lowerBound, rows.lowerBound - dy), blockHeight = 4
            let minimumColumns = max(3, samples.count / 8)
            var faintColumns: UInt64 = 0
            var firstPlain = rows.upperBound, lastPlain = rows.lowerBound - 1, witnessRows = 0
            func flush() {
                if firstPlain <= lastPlain, witnessRows >= 3 {
                    for top in [old.top, new.top] {
                        let lo = top + firstPlain, hi = top + lastPlain + 1
                        if lo <= page.upperBound && hi >= page.lowerBound {
                            page = min(page.lowerBound, lo)..<max(page.upperBound, hi)
                        }
                    }
                }
                firstPlain = rows.upperBound; lastPlain = rows.lowerBound - 1; witnessRows = 0
            }
            for y in rows {
                var ink = 0, changed = 0, fixed = 0, subtle = 0
                let hasOverlap = rows.contains(y + dy)
                for (index, sample) in samples.enumerated() {
                    let (x, background) = sample
                    let p = samplePixel(b, x, y), q = samplePixel(a, x, y)
                    guard p != background || q != background else { continue }
                    if hasOverlap, p != background, rgbDistance(p, background) <= 6 { faintColumns |= 1 << index }
                    ink += 1
                    if rgbDistance(p, q) > 6 { changed += 1 }
                    else {
                        if p != q { subtle += 1 }
                        if hasOverlap, p != background, rgbDistance(p, samplePixel(a, x, y + dy)) > 12 { fixed += 1 }
                    }
                }
                // 沿用本轮的样点，至少有足够多列露出浅纹时才核对这四行。
                if hasOverlap, (y + 1 - firstOverlap).isMultiple(of: blockHeight) {
                    let block = (y + 1 - blockHeight)..<(y + 1)
                    if faintColumns.nonzeroBitCount >= minimumColumns {
                        noteMovingTexture(block, in: a, and: b, top: new.top, dy: dy, minimumColumns: minimumColumns)
                    }
                    faintColumns = 0
                }
                // 页脚的细网纹可能只差一个色阶。在视口原位有成片微小变化、整行采样按正文位移
                // 却逐点相同，保留该页面行的原图。只保护这一行，旁边仍固定的目录照常去重。
                if hasOverlap, subtle >= minimumColumns, samples.allSatisfy({
                    samplePixel(b, $0.x, y) == samplePixel(a, $0.x, y + dy)
                }) {
                    let row = new.top + y
                    movingRows[row >> 6, default: 0] |= UInt64(1) << (row & 63)
                }
                // 目录高亮换行只改少数列。整行的字迹在原位对不上时连同留白断开，不能跨过去涂页头、页脚。
                if changed > max(1, samples.count / 32), changed * 4 > ink { flush(); continue }
                // 最后一行目录文字可能紧贴异色卡片。原位一致且仍露出大半底色时包括这行笔画。
                if ink * 8 <= samples.count || (changed == 0 && ink * 2 < samples.count) {
                    firstPlain = min(firstPlain, y); lastPlain = y
                }
                if fixed > 0 { witnessRows += 1 }
            }
            flush()
        }
    }

    private var left: Side?, right: Side?
    private let topInset: Int

    init?(panel: ScrollSidePanels, frame: ScrollViewTracker.Frame, rows: Range<Int>) {
        let w = panel.width
        guard let row = frame.digest.image.cropping(to: CGRect(x: 0, y: 0, width: w, height: 1)) else { return nil }
        // 从既有画法取实际会写出的那一行，保留每列本来的底色与分隔线。
        let fill = PixelSampler(cgImage: panel.paint(row, atY: panel.anchorTop + panel.anchorRows))
        topInset = rows.lowerBound
        guard topInset < panel.anchorRows else { return nil }
        let anchor = (panel.anchorTop + topInset)..<(panel.confirmedTop + panel.anchorRows)
        left = Side(columns: 0..<panel.left, fill: fill, page: anchor)
        right = Side(columns: panel.rightStart..<w, fill: fill, page: anchor)
    }

    mutating func observe(_ old: ScrollViewTracker.Frame, _ new: ScrollViewTracker.Frame, rows: Range<Int>) {
        let work = rows.clamped(to: topInset..<max(topInset, rows.upperBound))
        left?.observe(old, new, rows: work)
        right?.observe(old, new, rows: work)
    }

    mutating func includePrefix(_ prefix: Prefix, panel: ScrollSidePanels, first: ScrollViewTracker.Frame) {
        guard panel.anchorTop == first.top else { return }
        left?.includePrefix(prefix, columns: 0..<panel.left, in: first)
        right?.includePrefix(prefix, columns: panel.rightStart..<panel.width, in: first)
    }

    /// 实测为原地侧栏的页面区间，是否从 frameTop 这一帧的工作区顶部（固定顶栏、毛玻璃顶栏以下）起就开始。
    /// 左右两侧都有时两侧都要满足；slack 容许侧栏的第一行字迹略低于工作区顶部
    static func covers(fromTopOf frameTop: Int, low: Self?, high: Self?, slack: Int) -> Bool {
        guard let inset = (low ?? high)?.topInset else { return false }
        var reach: Int?
        for (a, b) in [(low?.left, high?.left), (low?.right, high?.right)] {
            guard let top = [a?.page.lowerBound, b?.page.lowerBound].compactMap({ $0 }).min() else { continue }
            reach = max(reach ?? top, top)
        }
        return reach.map { $0 <= frameTop + inset + slack } ?? false
    }

    /// 左右的实测区间都从同一锚点向外扩，只在本条带与该侧区间的交集里使用侧栏图像。
    static func paint(_ panel: ScrollSidePanels, image: CGImage, at y: Int, body: Range<Int>, topFixed: Int,
                      low: Self?, high: Self?, in ctx: CGContext, destination: CGRect) {
        let rows = (y..<(y + image.height)).clamped(to: body)
        guard !rows.isEmpty else { return }
        let sx = destination.width / CGFloat(image.width), sy = destination.height / CGFloat(image.height)
        var rects: [CGRect] = [], source: PixelSampler?
        func add(_ columns: Range<Int>, _ a: Side?, _ b: Side?) {
            guard let l = a ?? b, let h = b ?? a else { return }
            let r = rows.clamped(to: min(l.page.lowerBound, h.page.lowerBound)..<max(l.page.upperBound, h.page.upperBound))
            guard !r.isEmpty else { return }
            func append(_ band: Range<Int>, _ columns: Range<Int>) {
                guard !band.isEmpty, !columns.isEmpty else { return }
                rects.append(CGRect(x: destination.minX + CGFloat(columns.lowerBound) * sx,
                                    y: destination.maxY - CGFloat(band.upperBound - y) * sy,
                                    width: CGFloat(columns.count) * sx, height: CGFloat(band.count) * sy))
            }
            var start = r.lowerBound
            let hasPartial = !l.partial.isEmpty || !h.partial.isEmpty
            if !l.movingRows.isEmpty || !h.movingRows.isEmpty || hasPartial {
                for row in r {
                    if l.followsPage(row) || h.followsPage(row) {
                        append(start..<row, columns); start = row + 1
                    } else if hasPartial, !(panel.anchorTop..<(panel.anchorTop + panel.anchorRows)).contains(row),
                              l.partial[row] != nil || h.partial[row] != nil {
                        let raw = source ?? PixelSampler(cgImage: image)
                        source = raw
                        append(start..<row, columns); start = row + 1
                        let lowTiles = l.partial[row], highTiles = h.partial[row]
                        var x0 = columns.lowerBound
                        for x in stride(from: x0, to: columns.upperBound, by: Side.Swatch.scalarCount) {
                            let fromLow = lowTiles?[x], fromHigh = highTiles?[x]
                            guard fromLow != nil || fromHigh != nil else { continue }
                            let tile = x..<min(x + Side.Swatch.scalarCount, columns.upperBound)
                            let pixels = Side.swatch(raw, row - y, tile)
                            if fromLow == pixels || fromHigh == pixels {
                                append(row..<(row + 1), x0..<x); x0 = tile.upperBound
                            }
                        }
                        append(row..<(row + 1), x0..<columns.upperBound)
                    }
                }
            }
            append(start..<r.upperBound, columns)
        }
        add(0..<panel.left, low?.left, high?.left)
        add(panel.rightStart..<panel.width, low?.right, high?.right)
        guard !rects.isEmpty else { return }
        ctx.saveGState(); ctx.clip(to: rects)
        let inset = max(topFixed, low?.topInset ?? 0, high?.topInset ?? 0)
        ctx.draw(panel.paintPage(image, at: y, body: body, topFixed: inset), in: destination)
        ctx.restoreGState()
    }
}

extension ScrollPageCanvas {
    func notePanelCoverage(from old: Frame, to new: Frame, above: Bool, rows: Range<Int>) {
        guard mask.panels.locked != nil else {
            var prefix = above ? low.panelPrefix : high.panelPrefix
            prefix.observe(old, new, rows: rows)
            if let selectedRows { prefix.observeContextGap(old, new, selection: selectedRows, body: rows) }
            if above { low.panelPrefix = prefix } else { high.panelPrefix = prefix }
            return
        }
        let sides = mask.panels.sides
        var edge = above ? low : high
        edge.panelCoverage += Array(repeating: nil, count: max(0, sides.count - edge.panelCoverage.count))
        for (i, panel) in sides.enumerated() {
            var coverage = edge.panelCoverage[i] ?? panelCoverage(above ? high : low, i)
            if coverage == nil {
                coverage = ScrollPanelCoverage(panel: panel, frame: old, rows: rows)
                coverage?.includePrefix(low.panelPrefix, panel: panel, first: first)
                coverage?.includePrefix(high.panelPrefix, panel: panel, first: first)
            }
            coverage?.observe(old, new, rows: rows)
            edge.panelCoverage[i] = coverage
        }
        if above { low.panelCoverage = edge.panelCoverage } else { high.panelCoverage = edge.panelCoverage }
    }
}

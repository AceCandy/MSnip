import CoreGraphics

/// 条带写入前核对实际画布边缘的彩色笔画。两处内容滚了不同的距离时，
/// 点数多的一处可能只是密集的动画或重排的段落。各处同意的位移才用来纠正，冲突则留在原边缘。
package struct ScrollMotionEvidence {
    private final class Conflict {
        weak var edge: PixelSampler?
        let cells: UInt64
        /// 另一片比候选走得少、方向相同时，记下两者相对争议端的位移。
        /// 后来页面多滚了一段，那片却仍停在原位移，说明它滚到位就吸住了（侧栏、顶栏）。
        let stuck: (step: Int, rival: Int)?

        init(edge: PixelSampler, cells: UInt64, stuck: (step: Int, rival: Int)?) {
            self.edge = edge
            self.cells = cells
            self.stuck = stuck
        }
    }
    // 当前边缘和即将交给画布的新边缘各最多一项。后者即使没写成，也不会清除当前的争议位置。
    private var upperConflicts: [Conflict] = [], lowerConflicts: [Conflict] = []

    private mutating func remember(_ cells: UInt64, on frame: PixelSampler, keeping edge: PixelSampler, down: Bool,
                                   stuck: (step: Int, rival: Int)? = nil) {
        var kept = (down ? lowerConflicts : upperConflicts).filter { $0.edge === edge && $0.edge !== frame }
        kept.append(Conflict(edge: frame, cells: cells, stuck: stuck))
        if down { lowerConflicts = kept } else { upperConflicts = kept }
    }

    package init() {}

    func hasConflict(at frame: PixelSampler, down: Bool) -> Bool {
        (down ? lowerConflicts : upperConflicts).contains { $0.edge === frame }
    }

    mutating func checkedDisplacement(_ edge: ScrollFrameDigest, _ next: ScrollFrameDigest,
                                      dy: Int, mask: ScrollStaticMask, supportRow: Int? = nil) -> Int? {
        let h = edge.sampler.height, w = edge.sampler.width
        let rows = min(mask.top, h - mask.bottom)..<(h - mask.bottom), columns = mask.columns(width: w)
        return checkedDisplacement(from: edge.sampler, to: next.sampler, dy: dy,
                                   rows: rows, columns: columns, overlays: mask.overlays, supportRow: supportRow,
                                   recheckOcclusion: { shift in
            let a = shift > 0 ? edge : next, b = shift > 0 ? next : edge
            return ScrollFloatingOverlays.detect(anchor: a, current: b, dy: abs(shift), rows: rows, columns: columns)
        }) {
            ScrollOverlapVerifier.distinctRowDisplacement(anchor: edge, curr: next, mask: mask, direction: dy)
        }
    }

    private struct Stroke {
        typealias RGB = (Int, Int, Int)
        static let reach = 3
        let top, middle, bottom: RGB

        @inline(never) init(_ sampler: PixelSampler, x: Int, y: Int) {
            top = samplePixel(sampler, x, y - Self.reach)
            middle = samplePixel(sampler, x, y)
            bottom = samplePixel(sampler, x, y + Self.reach)
        }

        @inline(never) var textured: Bool { max(rgbDistance(top, middle), rgbDistance(middle, bottom)) >= 35 }

        @inline(never) func matches(_ sampler: PixelSampler, x: Int, y: Int) -> Bool {
            rgbDistance(middle, samplePixel(sampler, x, y)) <= 12 &&
            rgbDistance(top, samplePixel(sampler, x, y - Self.reach)) <= 12 &&
            rgbDistance(bottom, samplePixel(sampler, x, y + Self.reach)) <= 12
        }
    }

    // 重叠格和视口格都用整数票数，共用一次数组写入路径。
    @inline(never) private static func addHit(to counts: inout [Int], at index: Int) { counts[index] += 1 }

    /// 重叠区按 8×8 分格。只有格内至少一半的变化笔画对上，且压过同格另一位移时，才计入覆盖。
    private struct Coverage {
        var tiles = 0, samples = 0
        var rows = 0, columns = 0

        @inline(never) init(_ hits: [Int], totals: [Int], competing: [Int]? = nil) {
            for i in hits.indices where hits[i] >= 3 && hits[i] * 2 >= totals[i] && hits[i] >= 3 * (competing?[i] ?? 0) {
                tiles += 1; samples += hits[i]
                rows |= 1 << (i / 8); columns |= 1 << (i % 8)
            }
        }

        var broad: Bool { tiles >= 5 && samples >= 24 && rows.nonzeroBitCount >= 2 && columns.nonzeroBitCount >= 4 }

        /// 原候选的笔画横跨另一块内容的左右或上下，且在另一轴上有交集。比如从底部滑入的
        /// 横幅也有真实位移，但横幅以外的多处正文仍可核验页面滚动。
        func flanks(_ other: Coverage) -> Bool {
            func extendsOnBothSides(_ outer: Int, _ inner: Int) -> Bool {
                outer.trailingZeroBitCount < inner.trailingZeroBitCount && outer.leadingZeroBitCount < inner.leadingZeroBitCount
            }
            return broad && ((rows & other.rows != 0 && extendsOnBothSides(columns, other.columns)) ||
                             (columns & other.columns != 0 && extendsOnBothSides(rows, other.rows)))
        }

        /// 改写坐标需要横跨大部分正文，并且到达至少一侧。这样居中的一块演示不能凭笔画多纠正页面位移。
        var spansBodyWidth: Bool { columns.nonzeroBitCount >= 6 && columns & 0b10000001 != 0 }

        /// 不相连的行带或列带都对上，比只在连续的一块内对上更能区分局部动效。
        var separated: Bool {
            func hasGap(_ mask: Int) -> Bool {
                mask != 0 && mask.nonzeroBitCount < Int.bitWidth - mask.leadingZeroBitCount - mask.trailingZeroBitCount
            }
            return hasGap(rows) || hasGap(columns)
        }
    }

    /// 失步后的远距离写入可能只对上同一段入场文字。核对实际位移在正文中的覆盖，
    /// 两帧里被遮挡的地带既不提供笔画，也不能充当两组笔画之间的空隙。
    package static func permitsRemoteWrite(from edge: PixelSampler, to next: PixelSampler, dy: Int,
                                         rows: Range<Int>, columns: Range<Int>, overlays: [(x: Range<Int>, y: Range<Int>)]) -> Bool {
        let w = edge.width, h = edge.height
        guard next.width == w, next.height == h, dy > -h, dy < h, dy != 0 else { return false }
        let body = rows.clamped(to: 0..<h), step = abs(dy), reach = Stroke.reach
        let xs = columns.clamped(to: 0..<max(0, w - ScrollFrameDigest.scrollerZoneWidth(forWidth: w)))
        let low = body.lowerBound + reach, overlap = body.count - 2 * reach - step
        guard xs.count >= 8, overlap >= 8 else { return false }
        let earlier = dy > 0 ? edge : next, later = dy > 0 ? next : edge
        let centers = ScrollFrameDigest.sampleCenters(in: xs, count: min(64, xs.count))
        let strideY = max(1, (overlap + 95) / 96)
        var totals = [Int](repeating: 0, count: 64), hits = totals
        var colorVotes: [Int: Int] = [:], matched = 0
        var occupiedColumns = 0, occupiedRows = 0
        @inline(never) func vote(_ key: Int) { colorVotes[key, default: 0] += 1 }
        func colorKey(_ rgb: Stroke.RGB) -> Int { (rgb.0 >> 1) << 14 | (rgb.1 >> 1) << 7 | (rgb.2 >> 1) }
        for (col, x) in centers.enumerated() {
            let column = 8 * col / centers.count
            let hidden = overlays.compactMap { rect -> Range<Int>? in
                guard rect.x.contains(x), !rect.y.isEmpty else { return nil }
                return (rect.y.lowerBound - reach)..<(rect.y.upperBound + reach)
            }
            for y in stride(from: low + col % strideY, to: low + overlap, by: strideY) {
                let source = y + step, row = 8 * (y - low) / overlap
                let masked = hidden.contains { $0.contains(y) || $0.contains(source) }
                let stroke = Stroke(later, x: x, y: y)
                if masked || stroke.textured || Stroke(earlier, x: x, y: source).textured {
                    occupiedColumns |= 1 << column
                    occupiedRows |= 1 << row
                }
                guard !masked, stroke.textured, !stroke.matches(earlier, x: x, y: y) else { continue }
                let cell = 8 * row + column
                Self.addHit(to: &totals, at: cell)
                guard stroke.matches(earlier, x: x, y: source), !stroke.matches(later, x: x, y: source) else { continue }
                Self.addHit(to: &hits, at: cell)
                matched += 1
                let a = colorKey(stroke.top), b = colorKey(stroke.middle), c = colorKey(stroke.bottom)
                vote(a)
                if b != a { vote(b) }
                if c != a && c != b { vote(c) }
            }
        }
        let cover = Coverage(hits, totals: totals)
        guard cover.samples >= 24, cover.tiles >= 2 else { return false }
        // 至少三分之二的笔画共有一种墨色或底色才按单段排版核验。连续色调图像仍走原有核验。
        if (colorVotes.values.max() ?? 0) * 3 < matched * 2 { return true }
        // 可见空隙至少占正文宽的 1/4 或高的 1/8。纵向按整段正文计，短重叠不会被拉成整屏。
        func separated(_ supported: Int, by gap: Int, occupied: Int) -> Bool {
            guard gap <= 6 else { return false }
            for first in 1..<(8 - gap) {
                let empty = ((1 << gap) - 1) << first
                if occupied & empty == 0, supported & ((1 << first) - 1) != 0, supported >> (first + gap) != 0 { return true }
            }
            return false
        }
        let rowGap = (body.count + overlap - 1) / overlap
        if separated(cover.rows, by: rowGap, occupied: occupiedRows) || separated(cover.columns, by: 2, occupied: occupiedColumns) { return true }
        // 密集的整页正文可以没有空行。两端格不计入距离，核对实际覆盖的宽高。
        let between = max(0, Int.bitWidth - cover.rows.leadingZeroBitCount - cover.rows.trailingZeroBitCount - 2)
        if cover.spansBodyWidth && cover.rows.nonzeroBitCount >= 4 && between * overlap >= 2 * body.count { return true }
        guard overlays.isEmpty, (occupiedColumns & 255).nonzeroBitCount <= 4, overlap >= 24 else { return false }
        return confirmsBackground(earlier, later, step: step, body: body, columns: xs, overlap: low..<(low + overlap), occupied: occupiedColumns)
    }

    /// 窄字以外的浅色底纹也可能随正文滚动。整片重叠的采样先要逐色相等，再在没有笔画的
    /// 宽幅区域核对底纹在两帧中各只有一个落点。纯色、周期抖色和字幕自带的小块底纹不能补证。
    @inline(never) private static func confirmsBackground(_ earlier: PixelSampler, _ later: PixelSampler, step: Int, body: Range<Int>,
                                           columns: Range<Int>, overlap: Range<Int>, occupied: Int) -> Bool {
        let ys = ScrollFrameDigest.sampleCenters(in: overlap, count: min(48, overlap.count))
        for x in ScrollFrameDigest.sampleCenters(in: columns, count: min(64, columns.count)) {
            for y in ys where samplePixel(earlier, x, y + step) != samplePixel(later, x, y) { return false }
        }
        let offsets = ys.map { $0 - ys[0] }
        let start = ys[0] - body.lowerBound
        func packed(_ p: Stroke.RGB) -> Int { (p.0 << 16) | (p.1 << 8) | p.2 }
        @inline(never) func column(_ image: PixelSampler, at x: Int) -> [Int] {
            body.map { packed(samplePixel(image, x, $0)) }
        }
        @inline(never) func unique(_ values: [Int], at expected: Int, pattern: [Int]) -> Bool {
            let margin = max(3, pattern.count / 8)
            for pos in 0..<(values.count - offsets[offsets.count - 1]) where pos != expected {
                var different = 0
                for i in offsets.indices where values[pos + offsets[i]] != pattern[i] {
                    different += 1
                    if different >= margin { break }
                }
                if different < margin { return false }
            }
            return true
        }
        var witnesses = 0
        for (lane, x) in ScrollFrameDigest.sampleCenters(in: columns, count: 8).enumerated() where occupied & (1 << lane) == 0 {
            let first = samplePixel(later, x, ys[0])
            let colors = ys.map { samplePixel(later, x, $0) }
            guard colors.allSatisfy({ rgbDistance($0, first) <= 24 }) else { continue }
            let pattern = colors.map(packed)
            var changes = 0
            for i in 1..<pattern.count where pattern[i] != pattern[i - 1] { changes += 1 }
            guard changes >= pattern.count / 4 else { continue }
            let a = column(earlier, at: x)
            guard offsets.indices.allSatisfy({ a[start + step + offsets[$0]] == pattern[$0] }),
                  unique(a, at: start + step, pattern: pattern) else { continue }
            let b = column(later, at: x)
            guard unique(b, at: start, pattern: pattern) else { continue }
            witnesses |= 1 << lane
            if witnesses.nonzeroBitCount >= 4 && lane - witnesses.trailingZeroBitCount >= 4 { return true }
        }
        return false
    }

    private typealias Miss = (column: Int, y: Int, tile: Int, stroke: Stroke)

    /// 两个位移必须预测出不同颜色，而且两帧的原位置都确实有变化。
    /// 正文里的证据要足够分散，还要有一部分来自悬浮物范围之外。
    @inline(never) private static func confirmsDistantShift(earlier: PixelSampler, later: PixelSampler, proposed: Int, alternative: Int,
                                              rows: Range<Int>, centers: [Int], blocked: [[Range<Int>]]) -> Bool {
        let shared = rows.count - max(proposed, alternative)
        guard shared >= 24 else { return false }
        var tested = 0, matched = 0, outside = 0, stationary = 0, rowBits = 0, columnBits = 0
        for row in 0..<32 {
            let y = rows.lowerBound + (2 * row + 1) * shared / 64
            for (i, x) in centers.enumerated() {
                let exposed = !blocked[i].contains { $0.contains(y) || $0.contains(y + alternative) }
                if exposed {
                    // 遮罩外的正文若仍停在原位，局部动画就算横跨遮罩也不能决定页面位移。
                    let stroke = Stroke(later, x: x, y: y)
                    if stroke.textured && stroke.matches(earlier, x: x, y: y) && !stroke.matches(earlier, x: x, y: y + alternative) {
                        stationary += 1
                    }
                }
                let old = samplePixel(earlier, x, y + proposed), alt = samplePixel(earlier, x, y + alternative)
                guard rgbDistance(old, alt) > 24 else { continue }
                let current = samplePixel(later, x, y)
                guard rgbDistance(current, samplePixel(earlier, x, y)) > 12,
                      rgbDistance(alt, samplePixel(later, x, y + alternative)) > 12 else { continue }
                tested += 1
                if rgbDistance(current, alt) <= 3 {
                    if exposed { outside += 1 }
                    matched += 1
                    rowBits |= 1 << (row / 4); columnBits |= 1 << (8 * i / centers.count)
                }
            }
        }
        return outside >= 32 && stationary * 4 <= outside && matched >= 64 && matched * 100 >= tested * 97 && rowBits.nonzeroBitCount >= 4 && columnBits.nonzeroBitCount >= 6
    }

    /// `dy` 是下一帧顶减写入端帧顶，所有范围均为原视口物理像素。原候选已有定位证据，
    /// 稀疏的正文单独出现时沿用原判。刚发生过冲突的同一边缘则须有来自争议文字以外的像素。
    package mutating func checkedDisplacement(from edge: PixelSampler, to next: PixelSampler, dy: Int,
                                              rows: Range<Int>, columns: Range<Int>,
                                              overlays: [(x: Range<Int>, y: Range<Int>)] = [],
                                              supportRow: Int? = nil,
                                              recheckOcclusion: ((Int) -> [(x: Range<Int>, y: Range<Int>)])? = nil,
                                              fallback: (() -> Int?)? = nil) -> Int? {
        let w = edge.width, h = edge.height
        guard next.width == w, next.height == h, dy != 0, dy > -h, dy < h else { return nil }
        let down = dy > 0, step = abs(dy)
        let conflict = (down ? lowerConflicts : upperConflicts).first { $0.edge === edge }
        let disputed = conflict?.cells
        // 两个方向同用 later[y] == earlier[y+step]。记录争议位置时必须映回 edge 的视口坐标。
        let earlier = down ? edge : next, later = down ? next : edge
        let xs = columns.clamped(to: 0..<max(0, w - ScrollFrameDigest.scrollerZoneWidth(forWidth: w)))
        let body = rows.clamped(to: 0..<h)
        let low = body.lowerBound + Stroke.reach, high = body.upperBound - Stroke.reach
        let overlap = high - step - low
        guard xs.count >= 10, overlap >= 10 else { return disputed == nil ? dy : nil }
        let nx = min(80, xs.count), strideY = max(1, overlap / 160)
        let centers = ScrollFrameDigest.sampleCenters(in: xs, count: nx)
        // 笔画三点中任何一点碰到悬浮物就跳过，包括搜索邻近位移时落到悬浮物上的点。
        @inline(never) func blockedRows(_ rects: [(x: Range<Int>, y: Range<Int>)]) -> [[Range<Int>]] {
            centers.map { x in
                rects.compactMap { rect in
                    guard rect.x.contains(x) else { return nil }
                    let ys = rect.y.clamped(to: 0..<h)
                    return ys.isEmpty ? nil : (ys.lowerBound - Stroke.reach)..<(ys.upperBound + Stroke.reach)
                }
            }
        }
        let blocked = blockedRows(overlays)
        @inline(never) func visible(_ col: Int, _ y: Int) -> Bool { !blocked[col].contains { $0.contains(y) } }
        func edgeCell(_ x: Int, _ y: Int, _ shift: Int) -> Int {
            ((down ? y + shift : y) * 8 / h) * 8 + x * 8 / w
        }
        func independent(_ outside: Int, of matches: Int) -> Bool {
            disputed == nil || (outside >= 5 && outside * 10 >= matches)
        }
        let empty = [Int](repeating: 0, count: 64)
        var totals = empty, aligned = empty, edgeMatches = empty, edgeTotals = empty
        var misses = [Miss](), matched = 0, outside = 0
        for (col, x) in centers.enumerated() {
            for y in stride(from: low + col * 7 % strideY, to: low + overlap, by: strideY) {
                let stroke = Stroke(later, x: x, y: y)
                guard stroke.textured, !stroke.matches(earlier, x: x, y: y),
                      visible(col, y), visible(col, y + step) else { continue }
                let tile = ((y - low) * 8 / overlap) * 8 + col * 8 / nx
                let cell = edgeCell(x, y, step)
                Self.addHit(to: &totals, at: tile); Self.addHit(to: &edgeTotals, at: cell)
                if stroke.matches(earlier, x: x, y: y + step) {
                    Self.addHit(to: &aligned, at: tile); matched += 1; Self.addHit(to: &edgeMatches, at: cell)
                    if let disputed, disputed & (UInt64(1) << cell) == 0 { outside += 1 }
                } else {
                    misses.append(Miss(column: col, y: y, tile: tile, stroke: stroke))
                }
            }
        }

        // 标题曾独自移动时，它本身不能给下一步作证。独立核准的图框边或横移动画
        // 若完全处于争议行之外，可以像其他未受影响的正文一样复核原位移。
        let outsideConflict = supportRow.map { y in
            ((disputed ?? 0) >> edgeCell(0, y, step)) & 255 == 0
        } ?? false
        let original = independent(outside, of: matched) || outsideConflict ? dy : nil
        // 页面比争议那帧至少多滚了 16 px，没对上的笔画却大多仍按当初较小的位移对上，并且成片：
        // 那片滚到位就吸住了，是侧栏或顶栏，不是另一处正文。原位移本身也成片对上，才按它接上。
        if original == nil, let stuck = conflict?.stuck, step >= stuck.step + 16,
           Coverage(aligned, totals: totals).broad {
            var hits = empty, held = 0
            for p in misses {
                let y = p.y + stuck.rival
                guard y >= low, y < high, visible(p.column, y), p.stroke.matches(earlier, x: centers[p.column], y: y) else { continue }
                Self.addHit(to: &hits, at: p.tile); held += 1
            }
            if 2 * held >= misses.count, Coverage(hits, totals: totals).broad { return dy }
        }
        // 旧遮罩可能只露出一列周期图案。可见笔画多数不符时重测遮挡，
        // 仍须在重叠区分散的行列中用原色核准另一位移。
        let canRecheck = !overlays.isEmpty && recheckOcclusion != nil
        let obscured = canRecheck && matched == 0 && misses.isEmpty
        let weak = misses.count >= 48 && matched * (canRecheck ? 2 : 4) < misses.count
        if disputed == nil, obscured || weak, let other = fallback?(),
           other.signum() == dy.signum(), other > -h, other < h, abs(other - dy) > 32 {
            let excluded = canRecheck ? blockedRows(recheckOcclusion?(other) ?? overlays) : blocked
            if Self.confirmsDistantShift(earlier: earlier, later: later, proposed: step, alternative: abs(other),
                                         rows: low..<high, centers: centers, blocked: excluded) { return other }
            if obscured { return nil }
        }
        var unaligned = totals
        for i in unaligned.indices { unaligned[i] -= aligned[i] }
        guard Coverage(unaligned, totals: totals, competing: aligned).broad else { return original }
        // 搜索纠正位移和记录争议范围，都要在同一个未遮挡的原帧落点对上笔画。
        @inline(never) func confirmedY(_ p: Miss, x: Int, shift: Int) -> Int? {
            let y = p.y + shift
            guard y >= low, y < high, visible(p.column, y), p.stroke.matches(earlier, x: x, y: y) else { return nil }
            return y
        }
        let radius = min(32, overlap / 3), originalCoverage = Coverage(aligned, totals: totals)
        var bestStep = step, best = 0, runnerUp = 0, bestOutside = 0
        var bestCoverage: Coverage?
        // 只在原解没有解释的笔画里寻找反证。普通滚动在上面的覆盖检查已返回。
        for trial in max(1, step - radius)...(step + radius) where trial != step {
            var hits = empty, gained = 0, gainedOutside = 0
            for p in misses {
                let x = centers[p.column]
                guard confirmedY(p, x: x, shift: trial) != nil else { continue }
                Self.addHit(to: &hits, at: p.tile); gained += 1
                if let disputed, disputed & (UInt64(1) << edgeCell(x, p.y, trial)) == 0 { gainedOutside += 1 }
            }
            if gained > best {
                runnerUp = best; best = gained; bestStep = trial; bestOutside = gainedOutside
                bestCoverage = Coverage(hits, totals: totals, competing: aligned)
            } else {
                runnerUp = max(runnerUp, gained)
            }
        }
        guard let rival = bestCoverage, rival.broad else {
            if matched == 0, misses.count >= 24 {
                var incompatibleInk = 0
                for p in misses {
                    let x = centers[p.column], ay = p.y + step
                    if rgbDistance(p.stroke.top, samplePixel(earlier, x, ay - Stroke.reach)) <= 6,
                       rgbDistance(p.stroke.bottom, samplePixel(earlier, x, ay + Stroke.reach)) <= 6,
                       rgbDistance(p.stroke.middle, samplePixel(earlier, x, ay)) > 48 {
                        incompatibleInk += 1
                        if incompatibleInk >= 16 { return nil }
                    }
                }
            }
            return original
        }
        // 过半有效笔画明确支持同一新相位，原解只覆盖局部，且与第二峰拉开距离，才纠正写入坐标。
        if rival.spansBodyWidth, !originalCoverage.broad, best >= 2 * matched,
           2 * best >= matched + misses.count, 3 * best >= 4 * runnerUp {
            return independent(bestOutside, of: best) ? (down ? bestStep : -bestStep) : nil
        }
        guard best * 5 >= matched, best * 4 >= runnerUp * 5 else { return original }
        // 横向移动的图条和图框边已经按另一种方式确认了纵向位置。
        // 只允许它们在争议标题之外，给同一处未被遮挡的原色笔画补充证据。
        let separateStrip = supportRow.map { y in
            let row = (y - low) * 8 / overlap
            return matched >= 12 && rival.rows & (1 << row) == 0
        } ?? false
        // 分格会把动效和旁边的窄栏算到同一格。格子无法区分时，核对重叠区两侧的原始列。
        if originalCoverage.flanks(rival) || (!rival.separated && (originalCoverage.separated || separateStrip))
            || (!rival.spansBodyWidth && originalCoverage.broad && columns == 0..<w
                && ScrollOverlapVerifier.matchesColumns(edge, next, rows: body, dy: dy, overlays: overlays)) {
            // 页面在局部重排的同时仍有独立的正文可接。在新边缘记下按另一个速度走的笔画，
            // 下次若只剩这段文字可比，它单独不能给整页作证。记在采样器上，不保留原帧。
            if original != nil {
                var localHits = empty
                for p in misses where rival.rows & (1 << (p.tile / 8)) != 0 {
                    let x = centers[p.column]
                    guard let y = confirmedY(p, x: x, shift: bestStep) else { continue }
                    let nextY = down ? p.y : y
                    Self.addHit(to: &localHits, at: (nextY * 8 / h) * 8 + x * 8 / w)
                }
                var cells: UInt64 = 0
                for i in localHits.indices where localHits[i] >= 2 { cells |= UInt64(1) << i }
                remember(cells, on: next, keeping: edge, down: down)
            }
            return original
        }
        var cells = disputed ?? 0
        for i in edgeMatches.indices where edgeMatches[i] >= 2 && edgeMatches[i] * 2 >= edgeTotals[i] {
            cells |= UInt64(1) << i
        }
        // 同一片再次停在同一位移时，沿用它最早停住时的页面位移
        let held = conflict?.stuck.flatMap { $0.rival == bestStep ? min($0.step, step) : nil } ?? step
        remember(cells, on: edge, keeping: edge, down: down, stuck: bestStep < step ? (held, bestStep) : nil)
        return nil
    }
}

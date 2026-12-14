import CoreGraphics

/// 纯底色上隔开的段落各自核对。已锁定的写入端可用正文核对入场标题或同时横移的图条。
enum ScrollForegroundLayout {
    private static func color(_ pixels: PixelSampler, _ x: Int, _ y: Int) -> UInt64 {
        let (r, g, b) = samplePixel(pixels, x, y)
        return UInt64(r << 16 | g << 8 | b)
    }

    /// 找同色留白。浮窗或局部图片可能挡住半行，逐点统计，不能让两个同样大的色块决定底色。
    private static func background(_ pixels: PixelSampler, xs: [Int], rows: Range<Int>) -> UInt64? {
        var counts: [Int: Int] = [:]
        let ys = ScrollFrameDigest.sampleCenters(in: rows, count: 64)
        var peak = 0, best: UInt64?
        for y in ys {
            for x in xs {
                let p = color(pixels, x, y)
                let n = (counts[Int(p)] ?? 0) + 1
                counts[Int(p)] = n
                if n > peak { peak = n; best = p }
                else if n == peak { best = nil }
            }
        }
        return peak * 4 >= ys.count * xs.count ? best : nil
    }

    /// 一角的固定浮窗会在纵向形成连续不动的一大片前景。只排除实测相同的行，保留同列的其余正文。
    @inline(never) private static func maskFixed(_ a: PixelSampler, _ b: PixelSampler, xs: [Int], body: Range<Int>,
                                  background: UInt64, hidden: inout [UInt64]) {
        for (i, x) in xs.enumerated() {
            var start = body.lowerBound, ink = 0
            for y in body.lowerBound...body.upperBound {
                if y < body.upperBound {
                    let p = color(a, x, y)
                    if p == color(b, x, y) {
                        if p != background { ink += 1 }
                        continue
                    }
                }
                if y - start >= body.count / 4, ink >= body.count / 5 {
                    for row in start..<y { hidden[row] |= 1 << i }
                }
                start = y + 1
                ink = 0
            }
        }
    }

    private struct Profile {
        let colors: [UInt64], ink: [UInt64], hidden: [UInt64]
        let unique: [Int: Int]

        init(_ pixels: PixelSampler, xs: [Int], background: UInt64, body: Range<Int>, clear: UInt64, hidden: [UInt64]) {
            var colors = [UInt64](repeating: 0, count: pixels.height), ink = colors
            self.hidden = hidden
            for y in body {
                var signature: UInt64 = 0, foreground: UInt64 = 0
                for (index, x) in xs.enumerated() {
                    let p = color(pixels, x, y)
                    let bit: UInt64 = 1 << index
                    if clear & bit != 0, hidden[y] & bit == 0 { signature = (signature ^ p) &* 0x100000001b3 }
                    if p != background && hidden[y] & bit == 0 { foreground |= bit }
                }
                colors[y] = signature
                ink[y] = foreground
            }
            // 单行可能重复（圆角、双倍像素）。只用两帧各自唯一的多行颜色组合提议精确位移。
            var unique: [Int: Int] = [:]
            for y in body.dropLast(6) {
                let a = colors[y], b = colors[y + 1], c = colors[y + 3], d = colors[y + 6]
                guard a != b || b != c || c != d else { continue }
                let key = Int(truncatingIfNeeded: ((a &* 131 ^ b) &* 131 ^ c) &* 131 ^ d)
                unique[key] = unique[key] == nil ? y : -1
            }
            self.colors = colors
            self.ink = ink
            self.unique = unique
        }

        func blocks(in range: Range<Int>, gap: Int) -> [Range<Int>] {
            var blocks: [Range<Int>] = [], start = -1, last = -1
            for y in range where ink[y] != 0 {
                if start < 0 || y - last > gap {
                    if start >= 0 { blocks.append(start..<(last + 1)) }
                    start = y
                }
                last = y
            }
            if start >= 0 { blocks.append(start..<(last + 1)) }
            return blocks
        }
    }

    /// 可见的一端确定轮廓的偏移，再按行复核前景所在列。截在取景外的行不算反证。
    @inline(never) private static func shapeStep(_ a: Profile, _ before: Range<Int>, _ b: Profile, _ after: Range<Int>,
                                  overlap: Range<Int>, step: Int) -> Int? {
        let startsInside = after.lowerBound > overlap.lowerBound && before.lowerBound > overlap.lowerBound + step
        let endsInside = after.upperBound < overlap.upperBound && before.upperBound < overlap.upperBound + step
        let start = before.lowerBound - after.lowerBound, end = before.upperBound - after.upperBound
        guard startsInside || endsInside, !startsInside || !endsInside || abs(start - end) <= 1 else { return nil }
        let shift = startsInside ? start : end
        guard abs(shift - step) <= min(16, step / 8) else { return nil }
        var different = 0, total = 0, changes = 0, last: UInt64 = 0
        for y in after where before.contains(y + shift) {
            let visible = ~(a.hidden[y + shift] | b.hidden[y])
            let p = a.ink[y + shift] & visible, q = b.ink[y] & visible
            different += (p ^ q).nonzeroBitCount
            total += (p | q).nonzeroBitCount
            if q != last { changes += 1 }
            last = q
        }
        return changes >= 4 && total >= 16 && different * 32 <= total ? shift : nil
    }

    /// 两帧先在正文中找出精确的纵向位移。另一段若同时横移，用相邻列的纵向笔画核对。
    /// 纵坐标不搜索。若正文错开一行，两列的联合轮廓就会变，不能用跑马灯单独定位。
    @inline(never) private static func slides(_ a: PixelSampler, _ b: PixelSampler, rows: Range<Int>, step: Int,
                               columns: Range<Int>, clear: UInt64, bg: UInt64) -> Bool {
        let ys = ScrollFrameDigest.sampleCenters(in: rows, count: min(64, rows.count))
        func edges(_ pixels: PixelSampler, offset: Int) -> [Int: Int] {
            var positions: [Int: Int] = [:], last = 0
            for x in columns {
                let lane = (x - columns.lowerBound) * 64 / columns.count
                guard clear & (1 << lane) != 0 else { last = 0; continue }
                var bits = 0
                for y in ys {
                    bits = bits &<< 1
                    if color(pixels, x, y + offset) != bg { bits |= 1 }
                }
                defer { last = bits }
                guard bits != last, bits.nonzeroBitCount >= 4 else { continue }
                let key = (last &* 131) ^ bits
                positions[key] = positions[key] == nil ? x : -1
            }
            return positions
        }
        let old = edges(a, offset: step), new = edges(b, offset: 0)
        let zero = columns.count
        var votes = [Int](repeating: 0, count: 2 * zero)
        for (key, x) in new where x >= 0 {
            if let u = old[key], u >= 0 { votes[zero + (u - x)] += 1 }
        }
        // 亚像素横移会让同一条带里的边缘落到相邻两列。静止图案与零星巧合不足以核准。
        func uniqueCount(_ edges: [Int: Int]) -> Int { edges.values.reduce(0) { $0 + ($1 >= 0 ? 1 : 0) } }
        let unique = min(uniqueCount(old), uniqueCount(new))
        let needed = max(12, unique / 10, votes[zero] * 2)
        for i in votes.indices where votes[i] > 0 && abs(i - zero) <= zero / 3 && i != zero && i != zero - 1 {
            let hits = votes[i] + votes[i + 1]
            if hits >= needed, !votes.indices.contains(where: { abs($0 - i) > 1 && 2 * votes[$0] >= hits }) { return true }
        }
        return false
    }

    typealias Match = (step: Int, supportRow: Int?)

    /// 逐行核对段落和图框。候选位移必须来自原色笔画，辅助证据还须在相隔一段的另一处出现。
    private static func match(_ a: Profile, _ b: Profile, earlier: [Range<Int>], later: [Range<Int>],
                              overlap: Range<Int>, step: Int, matchedStep: [Int], clear: UInt64,
                              votes: ScrollLandmarks.Votes?, slides: (Range<Int>) -> Bool) -> Match? {
        guard (2...32).contains(earlier.count), (2...32).contains(later.count) else { return nil }
        var firstEnd = overlap.upperBound, lastStart = overlap.lowerBound, columns: UInt64 = 0
        var upper = firstEnd, lower = lastStart, drift = 0
        var slower = false, faster = false, follows = earlier.count == later.count
        for (before, after) in zip(earlier, later) {
            let offset = max(abs(before.lowerBound - after.lowerBound - step), abs(before.upperBound - after.upperBound - step))
            drift = max(drift, offset)
            if offset == 0 {
                var hits = 0, ink: UInt64 = 0
                for y in after.dropLast(6) where matchedStep[y] == step { hits += 1; ink |= b.ink[y] & clear }
                if hits >= 3, after.allSatisfy({ a.colors[$0 + step] == b.colors[$0] }) {
                    firstEnd = min(firstEnd, after.upperBound)
                    lastStart = max(lastStart, after.lowerBound)
                    for y in after { columns |= b.ink[y] & clear }
                }
                if hits >= 6, ink.nonzeroBitCount >= 4 {
                    upper = min(upper, after.upperBound)
                    lower = max(lower, after.lowerBound)
                }
            } else if follows, let shift = shapeStep(a, before, b, after, overlap: overlap, step: step) {
                slower = slower || shift < step
                faster = faster || shift > step
            } else { follows = false }
        }
        if follows, slower, faster, columns.nonzeroBitCount >= 32, lastStart - firstEnd >= max(12, overlap.count / 16),
           later.last!.upperBound - later.first!.lowerBound > overlap.count / 2 { return (step, nil) }

        let spacing = max(12, overlap.count / 12)
        if let votes {
            // 末段大图刚载入，或入场边缘轻微浮动。前面多段文字的实际位置仍须精确一致。
            if let block = later.last, block.count * 3 >= overlap.count {
                if drift == 0, earlier.count >= 3, later.count == earlier.count + 1,
                   votes.lanes.nonzeroBitCount >= 10, votes.count >= overlap.count / 2,
                   upper + overlap.count / 4 <= lower { return (step, nil) }
                if drift <= 2, earlier.count == later.count, firstEnd + spacing < lastStart,
                   votes.count >= 128, votes.lanes.nonzeroBitCount >= 6,
                   block.prefix(7).contains(where: { b.ink[$0].nonzeroBitCount >= 32 }) { return (step, block.lowerBound) }
            }
            if let row = sharedEdge(a, b, blocks: later, step: step, overlap: overlap, clear: clear, votes: votes) {
                return (step, row)
            }
            upper = min(upper, votes.low)
            lower = max(lower, votes.high)
            for block in later where block.upperBound < overlap.upperBound &&
                earlier.contains(where: { $0.upperBound == block.upperBound + step }) {
                let y = block.upperBound - 1, old = a.ink[y + step], new = b.ink[y]
                if (old & new & clear).nonzeroBitCount >= 4, (old ^ new).nonzeroBitCount <= 1 {
                    upper = min(upper, y)
                    lower = max(lower, y)
                }
            }
        }
        // 横移会使最外几行的细字离开采样列。只在两帧都看得见的范围精确核对纵向笔画。
        for rows in later where rows.count >= 12 && (rows.lowerBound - upper >= spacing || lower - rows.upperBound >= spacing) {
            guard let before = earlier.first(where: {
                abs($0.lowerBound - rows.lowerBound - step) <= 10 && abs($0.upperBound - rows.upperBound - step) <= 10
            }) else { continue }
            let common = rows.clamped(to: (before.lowerBound - step)..<(before.upperBound - step))
            // 竖向笔画重复会伪装成横移。整行原色已对上另一处落点时，以该行否决这次补证。
            if common.count >= 12, !common.contains(where: { matchedStep[$0] != 0 && matchedStep[$0] != step }),
               slides(common) { return (step, common.lowerBound + common.count / 2) }
        }
        return nil
    }

    /// 宽图和标题以不同速度入场时，核对宽图边缘每一列从留白变为前景的实际行。
    /// 圆角会把边缘分散到相邻几行。每列都须按候选位移正好对齐。
    @inline(never) private static func sharedEdge(_ a: Profile, _ b: Profile, blocks: [Range<Int>], step: Int,
                                   overlap: Range<Int>, clear: UInt64, votes: ScrollLandmarks.Votes) -> Int? {
        guard votes.count >= 64 || votes.lanes.nonzeroBitCount >= 6 else { return nil }
        let spacing = max(5, overlap.count / 12)
        // 完整落在重叠区内的图框和图内文字可能一起做入场动画，须另有图外的正文支持。
        // 跨出重叠区的大图只有一条边可见，仍须有与它隔开的独立地标。
        for block in blocks where block.count >= max(9, overlap.count / 5) {
            if block.lowerBound > overlap.lowerBound, block.upperBound < overlap.upperBound,
               votes.low + ScrollLandmarks.span >= block.lowerBound, votes.high < block.upperBound { continue }
            for y in [block.lowerBound, block.upperBound - 1] {
                let d = y == block.lowerBound ? -1 : 1
                guard overlap.contains(y + d), max(y - votes.low, votes.high - y) >= spacing else { continue }
                var border: UInt64 = 0
                for i in 0...4 {
                    let row = y - i * d, old = row + step
                    border |= a.ink[old] & b.ink[row] & clear & ~(a.ink[old + d] | b.ink[row + d])
                    if border.nonzeroBitCount >= 24 { return row }
                }
            }
        }
        return nil
    }

    /// 毛玻璃顶栏底边两侧颜色会变。未随滚动的顶部须紧邻同向的通栏明暗边，才裁掉该处及抗锯齿行。
    @inline(never) private static func contentTop(_ earlier: ScrollFrameDigest, _ later: ScrollFrameDigest, step: Int,
                                   body: Range<Int>, xs: [Int], clear: UInt64, mask: ScrollStaticMask) -> Int {
        let end = ScrollOverlapVerifier(earlier, later).unfollowedRows(dy: step, in: body, mask: ~mask.ignoredBands,
                                                                      sidePanelText: mask.ignoredBands != 0)
        guard end > body.lowerBound, end < earlier.image.height / 8 else { return body.lowerBound }
        func contrast(_ sampler: PixelSampler, _ x: Int, _ y: Int) -> Int {
            let p = samplePixel(sampler, x, y), q = samplePixel(sampler, x, y + 1)
            return q.0 + 2 * q.1 + q.2 - p.0 - 2 * p.1 - p.2
        }
        for y in max(body.lowerBound, end - 6)..<end {
            var agrees = 0
            for (i, x) in xs.enumerated() where clear & (1 << i) != 0 {
                let a = contrast(earlier.sampler, x, y), b = contrast(later.sampler, x, y)
                if min(abs(a), abs(b)) >= 48, a.signum() == b.signum(), abs(contrast(earlier.sampler, x, y + step)) < 24 { agrees += 1 }
            }
            if agrees * 4 >= clear.nonzeroBitCount * 3 { return end + 2 }
        }
        return body.lowerBound
    }

    static func displacement(earlier: ScrollFrameDigest, later: ScrollFrameDigest, mask: ScrollStaticMask,
                             from ref: ScrollLandmarks, to marks: ScrollLandmarks) -> Match? {
        let w = earlier.image.width, h = earlier.image.height
        let columns = mask.verificationColumns(width: w)
        guard columns.count >= 64 else { return nil }
        let margins = ScrollFrameDigest.detectStaticMargins(a: earlier.rows, b: later.rows, height: h)
        let low = max(mask.top, margins.stickyTop), high = h - max(mask.bottom, margins.stickyBottom)
        guard high - low >= 96 else { return nil }
        let body = low..<high
        let coarse = ScrollFrameDigest.sampleCenters(in: columns, count: 12)
        guard let bg = background(earlier.sampler, xs: coarse, rows: body),
              background(later.sampler, xs: coarse, rows: body) == bg else { return nil }
        let xs = ScrollFrameDigest.sampleCenters(in: columns, count: 64)
        // 颜色地标只采两帧里整列都无遮挡的位置。核对段落轮廓时，悬浮物上下仍有可见的字。
        var clear = UInt64.max, hidden = [UInt64](repeating: 0, count: h)
        for rect in mask.overlays {
            var bits: UInt64 = 0
            for (i, x) in xs.enumerated() where rect.x.contains(x) { bits |= 1 << i }
            clear &= ~bits
            for y in rect.y.clamped(to: body) { hidden[y] |= bits }
        }
        guard clear.nonzeroBitCount >= 32 else { return nil }
        maskFixed(earlier.sampler, later.sampler, xs: xs, body: body, background: bg, hidden: &hidden)
        let a = Profile(earlier.sampler, xs: xs, background: bg, body: body, clear: clear, hidden: hidden)
        let b = Profile(later.sampler, xs: xs, background: bg, body: body, clear: clear, hidden: hidden)
        var matchedStep = [Int](repeating: 0, count: h)
        var counts = [Int](repeating: 0, count: body.count / 3 + 1)
        var still = 0
        for (key, y) in b.unique where y >= low {
            guard let old = a.unique[key], old >= low else { continue }
            let step = old - y
            // 两处动画之间还有原位的多行正文时，拒绝用局部动画推断整页位移。
            if step == 0, y >= h / 8, y < h - h / 8, b.ink[y] & clear != 0 {
                still += 1
                if still >= 6 { return nil }
            }
            guard step >= 12, step < counts.count else { continue }
            matchedStep[y] = step
            counts[step] += 1
        }
        let votes = marks.foregroundVotes(from: ref, rows: body, ignoring: mask.ignoredBands)
        // 地标和逐行比对共用同一组位移。两个面板速度悬殊时，图框不能替另一侧决定坐标。
        var minStep = votes.count, candidates = 0
        var found: Match?
        for (step, vote) in votes.enumerated() {
            if vote.foreground {
                minStep = min(minStep, step)
                guard (step - minStep) * 3 <= minStep else { return nil }
            } else if counts[step] < 6 { continue }
            candidates += 1
            guard candidates <= 8 else { return nil }
            let top = contentTop(earlier, later, step: step, body: body, xs: xs, clear: clear, mask: mask)
            guard top + step < high else { continue }
            let overlap = top..<(high - step), gap = max(4, min(12, (high - top) / 128))
            let old = a.blocks(in: (top + step)..<high, gap: gap), new = b.blocks(in: overlap, gap: gap)
            let candidate = match(a, b, earlier: old, later: new, overlap: overlap, step: step,
                                  matchedStep: matchedStep, clear: clear, votes: vote.foreground ? vote : nil) {
                slides(earlier.sampler, later.sampler, rows: $0, step: step, columns: columns, clear: clear, bg: bg)
            }
            guard let candidate else { continue }
            guard found == nil else { return nil }
            found = candidate
        }
        return found
    }
}

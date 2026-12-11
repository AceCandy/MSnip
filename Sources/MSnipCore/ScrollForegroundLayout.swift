import CoreGraphics

/// 纯底色上隔开的段落各自核对。入场时标题的颜色和位置可以变化，页面坐标仍须来自
/// 两段互相隔开的、原色和多行地标同时对上的正文。只在已经锁定的写入端使用。
enum ScrollForegroundLayout {
    private static func color(_ pixels: PixelSampler, _ x: Int, _ y: Int) -> UInt64 {
        let (r, g, b) = samplePixel(pixels, x, y)
        return UInt64(r << 16 | g << 8 | b)
    }

    /// 两帧都要有大片同色留白。普通纹理、渐变和照片不用这条路径。
    private static func background(_ pixels: PixelSampler, xs: [Int], rows: Range<Int>) -> UInt64? {
        var counts: [UInt64: Int] = [:]
        let ys = ScrollFrameDigest.sampleCenters(in: rows, count: 64)
        for y in ys {
            let first = color(pixels, xs[0], y)
            if xs.dropFirst().allSatisfy({ color(pixels, $0, y) == first }) { counts[first, default: 0] += 1 }
        }
        return counts.first(where: { $0.value > ys.count / 2 })?.key
    }

    private struct Profile {
        let colors: [UInt64], ink: [UInt64], hidden: [UInt64]
        let unique: [UInt64: Int]

        init(_ pixels: PixelSampler, xs: [Int], background: UInt64, body: Range<Int>, clear: UInt64, hidden: [UInt64]) {
            var colors = [UInt64](repeating: 0, count: pixels.height), ink = colors
            self.hidden = hidden
            for y in body {
                var signature: UInt64 = 0, foreground: UInt64 = 0
                for (index, x) in xs.enumerated() {
                    let p = color(pixels, x, y)
                    let bit: UInt64 = 1 << index
                    if clear & bit != 0 { signature = (signature ^ p) &* 0x100000001b3 }
                    if p != background && hidden[y] & bit == 0 { foreground |= bit }
                }
                colors[y] = signature
                ink[y] = foreground
            }
            // 单行可能重复（圆角、双倍像素）。只用两帧各自唯一的多行颜色组合提议精确位移。
            var unique: [UInt64: Int] = [:]
            for y in body.dropLast(6) {
                let a = colors[y], b = colors[y + 1], c = colors[y + 3], d = colors[y + 6]
                guard a != b || b != c || c != d else { continue }
                let key = ((a &* 131 ^ b) &* 131 ^ c) &* 131 ^ d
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
    private static func shapeStep(_ a: Profile, _ before: Range<Int>, _ b: Profile, _ after: Range<Int>,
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

    private static func confirms(_ a: Profile, _ b: Profile, body: Range<Int>, step: Int, matchedStep: [Int], clear: UInt64) -> Bool {
        let overlap = body.lowerBound..<(body.upperBound - step), gap = max(4, min(12, body.count / 128))
        let earlier = a.blocks(in: (overlap.lowerBound + step)..<body.upperBound, gap: gap)
        let later = b.blocks(in: overlap, gap: gap)
        guard earlier.count == later.count, (4...32).contains(later.count),
              later.last!.upperBound - later.first!.lowerBound > overlap.count / 2 else { return false }
        var firstEnd: Int?, separated = false, columns: UInt64 = 0
        var slower = false, faster = false
        for (before, after) in zip(earlier, later) {
            if before.lowerBound == after.lowerBound + step, before.count == after.count,
               after.allSatisfy({ a.colors[$0 + step] == b.colors[$0] }) {
                var hits = 0
                for y in after.dropLast(6) where matchedStep[y] == step { hits += 1 }
                if hits >= 3 {
                    if let firstEnd, after.lowerBound - firstEnd >= max(12, overlap.count / 16) { separated = true }
                    if firstEnd == nil { firstEnd = after.upperBound }
                    for y in after { columns |= b.ink[y] & clear }
                }
            } else {
                guard let shift = shapeStep(a, before, b, after, overlap: overlap, step: step) else { return false }
                slower = slower || shift < step
                faster = faster || shift > step
            }
        }
        // 其他段落也都要跟着走。若独立轮廓只支持一个偏向，无法区分正文与单独滚动的面板。
        return separated && columns.nonzeroBitCount >= 32 && slower && faster
    }

    /// 毛玻璃顶栏底边两侧颜色会变。未随滚动的顶部须紧邻同向的通栏明暗边，才裁掉该处及抗锯齿行。
    private static func contentTop(_ earlier: ScrollFrameDigest, _ later: ScrollFrameDigest, step: Int,
                                   body: Range<Int>, xs: [Int], clear: UInt64, mask: ScrollStaticMask) -> Int {
        let end = ScrollOverlapVerifier.unfollowedTop(anchor: earlier, curr: later, dy: step, bottom: body.upperBound,
                                                      mask: ~mask.ignoredBands, sidePanelText: mask.ignoredBands != 0)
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

    static func displacement(earlier: ScrollFrameDigest, later: ScrollFrameDigest, mask: ScrollStaticMask) -> Int? {
        let w = earlier.image.width, h = earlier.image.height
        let columns = mask.columns(width: w).clamped(to: 0..<(w - ScrollFrameDigest.scrollerZoneWidth(forWidth: w)))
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
        let a = Profile(earlier.sampler, xs: xs, background: bg, body: body, clear: clear, hidden: hidden)
        let b = Profile(later.sampler, xs: xs, background: bg, body: body, clear: clear, hidden: hidden)
        var matchedStep = [Int](repeating: 0, count: h)
        var counts = [Int](repeating: 0, count: body.count / 3 + 1), candidates: [Int] = []
        for (key, y) in b.unique where y >= low {
            guard let old = a.unique[key], old >= low else { continue }
            let step = old - y
            guard step >= 12, step < counts.count else { continue }
            matchedStep[y] = step
            counts[step] += 1
            if counts[step] == 6 {
                candidates.append(step)
                if candidates.count > 8 { return nil }
            }
        }
        var found: Int?
        for step in candidates {
            let top = contentTop(earlier, later, step: step, body: body, xs: xs, clear: clear, mask: mask)
            if top + step < high, confirms(a, b, body: top..<high, step: step, matchedStep: matchedStep, clear: clear) {
                guard found == nil else { return nil }
                found = step
            }
        }
        return found
    }
}

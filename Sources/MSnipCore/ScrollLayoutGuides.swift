import CoreGraphics

/// 正文旁边的演示正在重绘时，用横贯页面的分隔线和分散的文字独立核对位置。
/// 起步或从已锁定的边缘向外接图时启用。三条不等距横线在两帧之间必须只有一种平移。
enum ScrollLayoutGuides {
    private static let probes = 32, quorum = 23

    private struct Rule {
        let y: Int
        let edge: UInt32
    }

    private static func rules(in frame: ScrollFrameDigest, rows: Range<Int>, xs: [Int]) -> [Rule] {
        let sampler = frame.sampler
        var result: [Rule] = [], last = xs.map { samplePixel(sampler, $0, rows.lowerBound) }
        for y in (rows.lowerBound + 1)..<rows.upperBound {
            var edge: UInt32 = 0
            for i in xs.indices {
                let color = samplePixel(sampler, xs[i], y)
                if rgbDistance(color, last[i]) >= 18 { edge |= 1 << i }
                last[i] = color
            }
            if edge.nonzeroBitCount >= quorum {
                guard result.count < 64 else { return [] }
                result.append(Rule(y: y, edge: edge))
            }
        }
        return result
    }

    private static func sameEdge(_ a: ScrollFrameDigest, _ b: ScrollFrameDigest, aY: Int, bY: Int, x: Int) -> Bool {
        for offset in -1...0 where rgbDistance(samplePixel(a.sampler, x, aY + offset), samplePixel(b.sampler, x, bY + offset)) > 6 { return false }
        return true
    }

    static func displacement(from ref: ScrollViewTracker.Frame, to frame: ScrollFrameDigest,
                             marks: ScrollLandmarks, mask: ScrollStaticMask, extending: Bool) -> Int? {
        let w = frame.image.width, h = frame.image.height
        let cols = mask.columns(width: w).clamped(to: 0..<max(0, w - ScrollFrameDigest.scrollerZoneWidth(forWidth: w)))
        let margins = ScrollFrameDigest.detectStaticMargins(a: ref.digest.rows, b: frame.rows, height: h)
        let low = max(mask.top, margins.stickyTop), high = h - max(mask.bottom, margins.stickyBottom)
        guard cols.count >= 64, high - low >= 96 else { return nil }
        let body = low..<high
        let xs = ScrollFrameDigest.sampleCenters(in: cols, count: probes)
        let before = rules(in: ref.digest, rows: body, xs: xs)
        guard before.count >= 3 else { return nil }
        let after = rules(in: frame, rows: body, xs: xs)
        guard after.count >= 3 else { return nil }
        // 每帧至多 64 条线。按位移记下匹配的是哪些线，同一条线只占一位。
        let zeroIndex = body.count - 1
        var votes = [UInt64](repeating: 0, count: 2 * zeroIndex + 1)
        for (index, b) in after.enumerated() {
            for a in before where abs(a.y - b.y) >= 12 {
                var matches = a.edge & b.edge
                if matches.nonzeroBitCount < quorum { continue }
                for i in xs.indices where matches & (1 << i) != 0 {
                    if !sameEdge(ref.digest, frame, aY: a.y, bY: b.y, x: xs[i]) || sameEdge(ref.digest, frame, aY: b.y, bY: b.y, x: xs[i]) {
                        matches &= ~(1 << i)
                        if matches.nonzeroBitCount < quorum { break }
                    }
                }
                // 继续接图时，每条横线在左到右四个分区都要有至少一半的采样点对齐。
                if extending && (0..<4).contains(where: { (matches >> (8 * $0) & 0xff).nonzeroBitCount < 4 }) { continue }
                if matches.nonzeroBitCount >= quorum { votes[zeroIndex + a.y - b.y] |= UInt64(1) << index }
            }
        }
        var candidate: Int?
        for (index, bits) in votes.enumerated() where bits.nonzeroBitCount >= 3 {
            var remaining = bits, count = 0, first = 0, last = -h, minGap = h, maxGap = 0
            while remaining != 0 {
                let y = after[remaining.trailingZeroBitCount].y
                remaining &= remaining - 1
                let gap = y - last
                guard gap >= 12 else { continue }
                if count == 0 { first = y }
                else { minGap = min(minGap, gap); maxGap = max(maxGap, gap) }
                count += 1; last = y
            }
            guard count >= 3 else { continue }
            guard candidate == nil, last - first >= body.count / 8, maxGap - minGap >= 12 else { return nil }
            candidate = index - zeroIndex
        }
        guard let dy = candidate else { return nil }
        // 等距表格、不同步的滚动面板、相邻的段落都可能给出另一组位置。不靠分隔线单独决定。
        var support = 0, rivals = 0
        for q in 0..<4 {
            let ignore = ~UInt16(0xF << (4 * q)) | marks.excludedBands(outside: cols)
            if case .found(let step) = marks.displacement(from: ref.marks, body: body, ignoring: ignore) {
                if step == dy { support |= 1 << q } else { rivals |= 1 << q }
            }
        }
        guard support.nonzeroBitCount >= 2 else { return nil }
        if rivals != 0 {
            // 画布已经锁定时，一个内侧分区可能有独立动画。两外侧及第三个分区都须支持横线，整行另行核验。
            let outerQuarters = (1 << 0) | (1 << 3)
            guard extending, support.nonzeroBitCount == 3, support & outerQuarters == outerQuarters else { return nil }
        }
        let rowStep = ScrollOverlapVerifier.distinctRowDisplacement(anchor: ref.digest, curr: frame, mask: mask, direction: dy)
        if let rowStep { return rowStep == dy ? dy : nil }
        // 整行受动画干扰时，至少两个分区的上半屏、下半屏要能各自核准，且没有分区指向别处。
        guard extending, rivals == 0 else { return nil }
        let middle = body.lowerBound + body.count / 2
        var both = 0
        for q in 0..<4 where support & (1 << q) != 0 {
            let ignore = ~UInt16(0xF << (4 * q)) | marks.excludedBands(outside: cols)
            if [body.lowerBound..<middle, middle..<body.upperBound].allSatisfy({ part in
                marks.confirms(dy: dy, against: ref.marks, body: part, ignoring: ignore)
            }) { both += 1 }
        }
        return both >= 2 ? dy : nil
    }
}

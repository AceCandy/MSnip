import CoreGraphics

/// 视口的正文地标和重叠核验样本。都只保留数字，历史记录不会占住采集缓冲区。
final class ScrollLandmarks {
    enum Location: Equatable { case found(Int), ambiguous, unverified, missing }

    private struct Sample: Equatable {
        var rgb: UInt64 = 0
        var edges: UInt64 = 0

        /// 水平边缘的方向不依赖每行的底色，半透明窗口里的字仍可核对。
        func matches(_ other: Self) -> Bool {
            rgb == other.rgb || (edges != 0 && edges == other.edges)
        }

        func changesShape(to next: Self) -> Bool {
            edges != next.edges || (edges != 0 && rgb != next.rgb)
        }
    }

    private static let lanes = 16
    private static let span = 6
    private static let repeated = -1
    let height: Int
    private let width: Int
    private let unique: [UInt64: Int]
    private let samples: [Sample]

    init(_ digest: ScrollFrameDigest) {
        height = digest.rows.count
        width = digest.image.width
        var unique: [UInt64: Int] = [:]
        var samples = Array(repeating: Sample(), count: Self.lanes * height)
        let end = width - ScrollFrameDigest.scrollerZoneWidth(forWidth: width)
        guard height > Self.span, end >= Self.lanes else {
            self.unique = unique; self.samples = samples
            return
        }
        unique.reserveCapacity(height * 4)
        for lane in 0..<Self.lanes {
            let start = lane * end / Self.lanes, stop = (lane + 1) * end / Self.lanes
            let n = min(24, stop - start)
            let xs = ScrollFrameDigest.sampleCenters(in: start..<stop, count: n)
            let base = lane * height
            for y in 0..<height {
                var rgb: UInt64 = 5381, edges: UInt64 = 0, previous = -1
                for x in xs {
                    let (r, g, b) = samplePixel(digest.sampler, x, y)
                    rgb = (rgb ^ UInt64(r << 16 | g << 8 | b)) &* 0x100000001b3
                    let level = r + g * 2 + b
                    let sign = previous < 0 ? 0 : level > previous + 64 ? 1 : level < previous - 64 ? 2 : 0
                    edges = (edges << 2) | UInt64(sign)
                    previous = level
                }
                samples[base + y] = Sample(rgb: rgb, edges: edges)
            }
            for y in 0..<(height - Self.span) {
                let i = base + y
                // 同时取奇偶行。在 2× 位图中相邻两行可完全相同，只取偶数间距会把每个地标都判作重复。
                let a = samples[i], b = samples[i + 1], c = samples[i + 3], d = samples[i + Self.span]
                Self.insert(&unique, a.rgb, b.rgb, c.rgb, d.rgb, lane: lane, row: y)
                Self.insert(&unique, a.edges, b.edges, c.edges, d.edges, lane: lane + Self.lanes, row: y)
            }
        }
        self.unique = unique
        self.samples = samples
    }

    private static func insert(_ unique: inout [UInt64: Int], _ a: UInt64, _ b: UInt64, _ c: UInt64, _ d: UInt64, lane: Int, row: Int) {
        guard a != b || b != c || c != d else { return }
        let key = (Self.hash(a, b, c, d) << 5) | UInt64(lane)
        unique[key] = unique[key] == nil ? row : Self.repeated
    }

    private static func hash(_ a: UInt64, _ b: UInt64, _ c: UInt64, _ d: UInt64) -> UInt64 {
        ((a &* 131 ^ b) &* 131 ^ c) &* 131 ^ d
    }

    /// 分区跨过侧栏边界时，保留可能属于正文的那部分；逐行核对仍会排除在原地没动的字。
    func excludedBands(outside columns: Range<Int>) -> UInt16 {
        let end = width - ScrollFrameDigest.scrollerZoneWidth(forWidth: width)
        var mask: UInt16 = 0
        for lane in 0..<Self.lanes {
            let strip = (lane * end / Self.lanes)..<((lane + 1) * end / Self.lanes)
            if !strip.overlaps(columns) { mask |= 1 << lane }
        }
        return mask
    }

    /// 大卡片内的图文可自行滚动。用两帧各自唯一的原色笔画，在侧面或相隔的卡外正文里核准写入位移。
    func confirmsOutsidePanel(from ref: ScrollLandmarks, dy: Int, body: Range<Int>, columns: Range<Int>,
                              previous: ScrollPixelRect?, current: ScrollPixelRect?, overlays: [ScrollPixelRect]) -> Bool {
        let end = width - ScrollFrameDigest.scrollerZoneWidth(forWidth: width)
        func strip(_ lane: Int) -> Range<Int> {
            (lane * end / Self.lanes)..<((lane + 1) * end / Self.lanes)
        }
        // 标题、卡片和下方说明可以同在一个内层面板。左右若看得见完整分区，
        // 至少一个这样的分区也要对上，光凭同一列里相隔很远的段落仍不能判作整页滚动。
        var flanks: UInt16 = 0
        for lane in 0..<Self.lanes {
            let x = strip(lane)
            if x.lowerBound >= columns.lowerBound, x.upperBound <= columns.upperBound,
               previous?.x.overlaps(x) != true, current?.x.overlaps(x) != true { flanks |= 1 << lane }
        }
        var first = height, last = -1, lanes: UInt16 = 0
        var rules = [UInt16](repeating: 0, count: height), text = rules
        for (key, y) in unique {
            let lane = Int(key & 31), oldY = y + dy
            guard lane < Self.lanes, y >= body.lowerBound, oldY >= body.lowerBound,
                  max(y, oldY) + Self.span < body.upperBound, ref.unique[key] == oldY else { continue }
            let x = strip(lane)
            guard columns.lowerBound <= x.lowerBound, x.upperBound <= columns.upperBound else { continue }
            let rows = y..<(y + Self.span + 1), oldRows = oldY..<(oldY + Self.span + 1)
            func covers(_ rect: ScrollPixelRect?, _ span: Range<Int>) -> Bool {
                guard let rect else { return false }
                return rect.x.overlaps(x) && rect.y.overlaps(span)
            }
            guard !covers(previous, oldRows), !covers(current, rows),
                  !overlays.contains(where: { covers($0, rows) || covers($0, oldRows) }) else { continue }
            let i = lane * height + y, j = lane * height + oldY
            // 地标生成时跳过的行也要对齐。平底上的水平色阶不能给卡外字迹作证。
            var edges: UInt64 = 0, same = true
            for k in 0...Self.span {
                if samples[i + k].rgb != ref.samples[j + k].rgb { same = false; break }
                edges |= samples[i + k].edges
            }
            guard same else { continue }
            if edges == 0 { rules[y] |= 1 << lane; continue }
            guard edges.nonzeroBitCount >= 2 else { continue }
            text[y] |= 1 << lane
            first = min(first, y); last = max(last, y); lanes |= 1 << lane
            let sideInk = lanes & flanks
            if sideInk.nonzeroBitCount >= 2 { return true }
            if flanks == 0 || sideInk != 0, lanes.nonzeroBitCount >= 2, last - first >= max(16, body.count / 8) { return true }
        }
        // 视口可能只剩下一节的边线和标题。边线在至少半幅正文中各自唯一，
        // 并与另一处可辨的字迹分开，两者都须按同一位移在卡外重合。
        guard lanes.nonzeroBitCount >= 2 else { return false }
        let wide = max(3, (~excludedBands(outside: columns)).nonzeroBitCount / 2)
        func separateRule(_ row: UInt16) -> Bool {
            row.nonzeroBitCount >= wide && (flanks == 0 || (row | lanes) & flanks != 0)
        }
        guard let firstRule = rules.firstIndex(where: separateRule),
              let lastRule = rules.lastIndex(where: separateRule) else { return false }
        let gap = max(2 * Self.span, body.count / 40)
        return (first...last).contains { y in
            text[y].nonzeroBitCount >= 2 && max(y - firstRule, lastRule - y) >= gap
        }
    }

    private struct Votes {
        var count = 0, center = 0, low = Int.max, high = Int.min
        var lanes: UInt16 = 0
        mutating func add(_ y: Int, lane: Int, central: Bool) {
            count += 1
            if central { center += 1 }
            low = min(low, y); high = max(high, y); lanes |= 1 << lane
        }
        var distinctive: Bool { count >= 5 && (high - low >= 8 || high - low >= 3 && lanes.nonzeroBitCount >= 2) }
    }

    private struct Coverage {
        var agree = 0, contrary = 0
        var centerAgree = 0, centerContrary = 0
        var firstCenterMatch = Int.max, lastCenterMatch = 0
        var supportedLanes: UInt16 = 0

        var verified: Bool {
            // 快滚时中央的可比区可能只剩几行。整段文字的大量反证不能被恰好相同的几个编号压过。
            guard agree >= 4, agree * 4 >= contrary else { return false }
            if centerAgree + centerContrary >= 12 {
                return centerAgree >= 4 && centerAgree * 3 >= centerContrary * 2
            }
            return agree * 3 >= contrary * 2
        }
    }

    /// 在整个有效重叠区检查笔画。原地不动的纹理（侧栏、盖在正文上的按钮）在任一帧挡住
    /// 对应位置时都不能作证。留白也不作证，字对空白或不相符的字都记为反证。
    private func coverage(at dy: Int, from ref: ScrollLandmarks, body: Range<Int>, ignoring bands: UInt16) -> Coverage {
        var result = Coverage()
        let top = max(body.lowerBound, body.lowerBound - dy)
        let bottom = min(body.upperBound, body.upperBound - dy) - 1
        guard top < bottom else { return result }
        for lane in 0..<Self.lanes where bands & (1 << lane) == 0 {
            let mid = (4..<12).contains(lane), base = lane * height
            let priorAgree = result.centerAgree, priorContrary = result.centerContrary
            for y in top..<bottom {
                let i = base + y, j = i + dy
                let a = ref.samples[j], b = samples[i], an = ref.samples[j + 1], bn = samples[i + 1]
                let variedA = a.changesShape(to: an), variedB = b.changesShape(to: bn)
                guard variedA || variedB else { continue }
                if dy != 0 {
                    if variedA && a.matches(samples[j]) && an.matches(samples[j + 1]) { continue }
                    if variedB && b.matches(ref.samples[i]) && bn.matches(ref.samples[i + 1]) { continue }
                }
                let central = mid && y >= height / 8 && y + dy >= height / 8 && max(y, y + dy) < height * 7 / 8
                let sameColors = a.rgb == b.rgb && an.rgb == bn.rgb
                let sameEdges = a.edges == b.edges && an.edges == bn.edges
                // 两行笔画都一样、只有底色不同，无法分辨竖直相位（尤其是 2× 的双行）。
                if !sameColors && sameEdges && a.edges == an.edges { continue }
                if sameColors || sameEdges {
                    result.agree += 1
                    if central {
                        result.centerAgree += 1
                        result.firstCenterMatch = min(result.firstCenterMatch, y)
                        result.lastCenterMatch = max(result.lastCenterMatch, y)
                    }
                } else {
                    result.contrary += 1
                    if central { result.centerContrary += 1 }
                }
            }
            let agree = result.centerAgree - priorAgree, contrary = result.centerContrary - priorContrary
            if agree >= 6 && agree >= 2 * contrary { result.supportedLanes |= 1 << lane }
        }
        return result
    }

    /// 地标之间的空档也可能是一张纹理图。两帧的采样列都要有连续平坦的背景行。
    private func hasBlankGap(_ rows: Range<Int>, from ref: ScrollLandmarks, ignoring bands: UInt16, minimum: Int) -> Bool {
        var run = 0
        for y in rows {
            var blank = true
            for lane in 0..<Self.lanes where bands & (1 << lane) == 0 {
                let i = lane * height + y, p = samples[i]
                if p.edges != 0 || p.rgb != ref.samples[i].rgb || p.rgb != samples[i - 1].rgb {
                    blank = false
                    break
                }
            }
            run = blank ? run + 1 : 0
            if run >= minimum { return true }
        }
        return false
    }

    /// 演示能让几段图文一起滚动。演示外同一批列中若有两段隔着留白的正文原地不动，
    /// 每段的颜色地标在两帧都唯一，整行也没动，就留下已确认的位置。
    private func stationaryParagraphs(beside moving: Votes, dy: Int, zero: Votes, from ref: ScrollLandmarks,
                                      body: Range<Int>, ignoring bands: UInt16) -> Bool {
        guard zero.distinctive, abs(dy) >= 12, abs(dy) <= body.count / 3, (~bands).nonzeroBitCount >= 12 else { return false }
        let margin = max(10, height / 32)
        let upper = min(moving.low, moving.low + dy) - margin, lower = max(moving.high, moving.high + dy) + Self.span + margin
        let inside = (height / 8)..<(height - height / 8)
        for side in [body.lowerBound..<max(body.lowerBound, upper), min(lower, body.upperBound)..<body.upperBound] {
            guard side.count >= height / 8, side.overlaps(inside), zero.low < side.upperBound, zero.high >= side.lowerBound else { continue }
            var first = Votes(), current = Votes()
            for y in side.dropLast(Self.span) {
                var lanes: UInt16 = 0
                for lane in 0..<Self.lanes where bands & (1 << lane) == 0 {
                    let i = lane * height + y, a = samples[i].rgb, b = samples[i + 1].rgb
                    guard a == ref.samples[i].rgb, b == ref.samples[i + 1].rgb else { lanes = 0; break }
                    guard moving.lanes & (1 << lane) != 0 && a != b else { continue }
                    let key = Self.hash(a, b, samples[i + 3].rgb, samples[i + Self.span].rgb) << 5 | UInt64(lane)
                    if unique[key] == y, ref.unique[key] == y { lanes |= 1 << lane }
                }
                guard lanes != 0 else { continue }
                if current.count > 0, y - current.high >= margin {
                    if current.distinctive, current.lanes.nonzeroBitCount >= 2 { first = current }
                    if first.count > 0, !hasBlankGap((current.high + 1)..<y, from: ref, ignoring: bands, minimum: margin / 2) {
                        first = Votes()
                    }
                    current = Votes()
                }
                current.add(y, lane: lanes.trailingZeroBitCount, central: inside.contains(y))
                current.lanes |= lanes
                if first.count > 0, current.distinctive, current.lanes.nonzeroBitCount >= 2,
                   current.high - first.low >= height / 8, first.center + current.center >= 5 { return true }
            }
        }
        return false
    }

    private func sameRowPair(at i: Int, in ref: ScrollLandmarks, at j: Int) -> Bool {
        samples[i].matches(ref.samples[j]) && samples[i + 1].matches(ref.samples[j + 1])
    }

    /// 上下两块有各自的地标时，只比两种位移给出不同预测的行。稀疏文字看有墨 / 留白轮廓，
    /// 每行都有图案的区域核对实际笔画。两种证据都只用于否决冲突。
    private func conflictsVertically(_ dy: Int, votes: Votes, evidence: Coverage, with other: Int, votes rival: Votes,
                                     from ref: ScrollLandmarks, body: Range<Int>) -> Bool {
        guard rival.high - rival.low >= 2 * Self.span,
              rival.high < votes.low || votes.high < rival.low else { return false }
        // 顶栏收起、底栏露出时也有独立位移。仅当正文中央跨一段高度的笔画已核准，
        // 且对手的整段地标在任一帧完全局限于视口边缘，才把它当作边栏。倒放同理。
        if evidence.centerAgree >= 12 && evidence.centerAgree >= 4 * evidence.centerContrary,
           evidence.lastCenterMatch - evidence.firstCenterMatch >= height / 8 {
            let interior = (height / 8)..<(height * 7 / 8)
            let current = rival.low..<(rival.high + Self.span + 1)
            let previous = (current.lowerBound + other)..<(current.upperBound + other)
            if !interior.overlaps(current) || !interior.overlaps(previous) { return false }
        }
        let top = max(rival.low, body.lowerBound - min(dy, other))
        let end = min(rival.high + Self.span + 1, body.upperBound - max(dy, other))
        guard end > top else { return false }
        var ink = 0, blank = 0, contrary = 0
        var rivalDetail = Votes(), selectedDetail = 0
        for lane in 0..<Self.lanes where rival.lanes & (1 << lane) != 0 {
            let base = lane * height
            for y in top..<end {
                let i = base + y
                if y + 1 < end, samples[i].changesShape(to: samples[i + 1]), !sameRowPair(at: i, in: ref, at: i) {
                    func follows(_ shift: Int) -> Bool {
                        let j = i + shift
                        return sameRowPair(at: i, in: ref, at: j) && !sameRowPair(at: j, in: ref, at: j)
                    }
                    let followsRival = follows(other), followsSelected = follows(dy)
                    if followsRival && !followsSelected { rivalDetail.add(y, lane: lane, central: false) }
                    if followsSelected && !followsRival { selectedDetail += 1 }
                }
                let alternate = ref.samples[i + other].edges != 0
                guard (ref.samples[i + dy].edges != 0) != alternate else { continue }
                if (samples[i].edges != 0) != alternate { contrary += 1 }
                else if alternate { ink += 1 } else { blank += 1 }
            }
        }
        // 地标的跨度给出整块区域的高度。两种位移在块内的重复图案上可能预测相同，
        // 能分辨它们的两行笔画只须在独立的行和列上重复出现。
        if rival.high - rival.low >= height / 8, rivalDetail.distinctive, rivalDetail.lanes.nonzeroBitCount >= 2,
           rivalDetail.high - rivalDetail.low >= 2 * Self.span && rivalDetail.count >= 4 * selectedDetail { return true }
        return min(ink, blank) >= Self.span && ink + blank >= 4 * contrary
    }

    /// 同一分区可能左半是固定目录、右半是周期正文，合起来每一行都「唯一」。
    /// 用失步帧找出曾经变化的笔画，再看单凭这些笔画能否认出返回的视口。
    private func hasReturningDetail(comparedTo gap: ScrollLandmarks, rows: Range<Int>, lanes: UInt16) -> Bool {
        guard height == gap.height, width == gap.width else { return false }
        var votes = Votes()
        for lane in 0..<Self.lanes where lanes & (1 << lane) != 0 {
            let base = lane * height
            var movingBits: UInt64 = 0
            for y in rows { movingBits |= samples[base + y].edges ^ gap.samples[base + y].edges }
            guard movingBits != 0 else { continue }
            func key(_ frame: ScrollLandmarks, at y: Int) -> UInt64? {
                let i = base + y
                let a = frame.samples[i].edges & movingBits, b = frame.samples[i + 1].edges & movingBits
                let c = frame.samples[i + 3].edges & movingBits, d = frame.samples[i + Self.span].edges & movingBits
                return a != b || b != c || c != d ? Self.hash(a, b, c, d) : nil
            }
            var positions: [UInt64: Int] = [:]
            for y in 0..<(height - Self.span) {
                if let k = key(self, at: y) { positions[k] = positions[k] == nil ? y : Self.repeated }
            }
            for (k, y) in positions where y >= rows.lowerBound && y + Self.span < rows.upperBound && key(gap, at: y) != k {
                votes.add(y, lane: lane, central: false)
            }
            if votes.distinctive { return true }
        }
        return false
    }

    /// 正负位移对称。每个候选先要有两帧里都唯一的多行地标，再核验其余正文。
    /// 空白、周期纹理和互相冲突的正文位移都不能靠惯性选一个。
    func displacement(from ref: ScrollLandmarks, body: Range<Int>, ignoring bands: UInt16, stationaryIn gap: ScrollLandmarks? = nil) -> Location {
        guard height == ref.height, width == ref.width else { return .missing }
        let rows = body.clamped(to: 0..<height)
        guard rows.count > Self.span else { return .missing }
        // 位移只落在重叠区域的正负行数内。直接按位移计数，避免为每个地标查一遍散列表。
        let zeroIndex = rows.count - 1
        var votes = [Votes](repeating: Votes(), count: 2 * zeroIndex + 1)
        for (key, y) in unique where y >= rows.lowerBound && y + Self.span < rows.upperBound {
            let lane = Int(key & 15)
            guard bands & (1 << lane) == 0, let ay = ref.unique[key], ay >= rows.lowerBound,
                  ay + Self.span < rows.upperBound else { continue }
            let mid = (4..<12).contains(lane) && min(ay, y) >= height / 8 && max(ay, y) < height * 7 / 8
            votes[zeroIndex + ay - y].add(y, lane: lane, central: mid)
        }
        var centralPeak = 0, overallPeak = 0
        for (index, v) in votes.enumerated() where index != zeroIndex && v.distinctive {
            centralPeak = max(centralPeak, v.center)
            overallPeak = max(overallPeak, v.count)
        }
        // 两侧目录与中央正文可以各以自己的步长滚动。只有中部确有足够证据才用它划分两者。
        var found: (dy: Int, votes: Votes, evidence: Coverage)?
        var supported: [UInt16] = []
        let peak = centralPeak >= 12 ? centralPeak : overallPeak
        for (index, v) in votes.enumerated() where index != zeroIndex && v.distinctive {
            let dy = index - zeroIndex
            let weight = centralPeak >= 12 ? v.center : v.count
            guard weight * 4 >= peak, weight >= 3 else { continue }
            let evidence = coverage(at: dy, from: ref, body: rows, ignoring: bands)
            // 两片宽度相当的正文各自能逐列核验时，全局票数较多的一片也不能代表页面。
            let lanes = evidence.supportedLanes & v.lanes
            if lanes.nonzeroBitCount >= 2 {
                for other in supported {
                    let a = (lanes & ~other).nonzeroBitCount, b = (other & ~lanes).nonzeroBitCount
                    if min(a, b) >= 2 && min(a, b) * 2 >= max(a, b) { return .ambiguous }
                }
                supported.append(lanes)
            }
            guard evidence.verified else { continue }
            if found != nil { return .ambiguous }
            found = (dy, v, evidence)
        }
        if let found {
            if stationaryParagraphs(beside: found.votes, dy: found.dy, zero: votes[zeroIndex], from: ref, body: rows, ignoring: bands) {
                return .ambiguous
            }
            for (index, rival) in votes.enumerated() where index != zeroIndex && rival.distinctive {
                let other = index - zeroIndex
                if other == found.dy { continue }
                if conflictsVertically(found.dy, votes: found.votes, evidence: found.evidence,
                                       with: other, votes: rival, from: ref, body: rows) { return .ambiguous }
            }
            return .found(found.dy)
        }
        // 重获同一位置时要连正文一起相同。固定侧栏和标题提供再多零位移地标也不能弥补不同的正文。
        let zero = votes[zeroIndex]
        if zero.distinctive, identicalSamples(to: ref) {
            if let gap {
                return hasReturningDetail(comparedTo: gap, rows: rows, lanes: zero.lanes) ? .found(0) : .missing
            }
            if zero.center >= 12 && zero.high - zero.low >= rows.count / 4 { return .found(0) }
        }
        return overallPeak == 0 ? .missing : .unverified
    }

    /// 裁窄上下文后，居中的动效可能盖住大部分轮廓。只在已锁定的写入端另查原色地标。
    /// 一个地标包含同一列区的多行采样，且在两帧里各只出现一次。留白和等距离重复的笔画没有票。
    func colorDisplacement(from ref: ScrollLandmarks, body: Range<Int>, ignoring bands: UInt16) -> Int? {
        guard height == ref.height, width == ref.width else { return nil }
        let rows = body.clamped(to: 0..<height)
        guard rows.count >= 64 else { return nil }
        var votes = [Int: Votes]()
        for (key, y) in unique where key & 16 == 0 && y >= rows.lowerBound && y + Self.span < rows.upperBound {
            let lane = Int(key & 15)
            guard bands & (1 << lane) == 0, let old = ref.unique[key], old >= rows.lowerBound,
                  old + Self.span < rows.upperBound else { continue }
            votes[old - y, default: Votes()].add(y, lane: lane, central: false)
        }
        guard let (dy, best) = votes.max(by: { $0.value.count < $1.value.count }), dy != 0,
              best.count >= 32, best.high - best.low >= (rows.count - abs(dy)) / 2 else { return nil }
        for (other, rival) in votes where other != dy {
            if rival.count * 4 >= best.count { return nil }
            // 一片停住的正文或另一块独立平移的内容，即使总票少，也不能让它替整张页面作证。
            if rival.lanes.nonzeroBitCount >= 2, rival.high - rival.low >= rows.count / 8,
               rival.count >= max(24, best.count / 16) { return nil }
        }
        // 四个横向分区各自须有分开的彩色细节。核对地标之间未用于生成键的第 2、4、5 行。
        var quarters = [Votes](repeating: Votes(), count: 4)
        for (key, y) in unique where key & 16 == 0 && y >= rows.lowerBound && y + Self.span < rows.upperBound {
            let lane = Int(key & 15), old = y + dy
            guard bands & (1 << lane) == 0, ref.unique[key] == old,
                  old >= rows.lowerBound, old + Self.span < rows.upperBound else { continue }
            let i = lane * height + y, j = lane * height + old
            if samples[i + 2].rgb == ref.samples[j + 2].rgb && samples[i + 4].rgb == ref.samples[j + 4].rgb &&
                samples[i + 5].rgb == ref.samples[j + 5].rgb {
                quarters[lane / 4].add(y, lane: lane, central: false)
            }
        }
        return quarters.allSatisfy { $0.count >= 8 && $0.lanes.nonzeroBitCount >= 2 && $0.high - $0.low >= 4 * Self.span } ? dy : nil
    }

    func confirms(dy: Int, against ref: ScrollLandmarks, body: Range<Int>, ignoring bands: UInt16) -> Bool {
        displacement(from: ref, body: body, ignoring: bands) == .found(dy)
    }

    func identicalSamples(to other: ScrollLandmarks) -> Bool {
        width == other.width && height == other.height && samples == other.samples
    }

    var storageBytes: Int { samples.count * MemoryLayout<Sample>.stride + unique.capacity * 24 }
}

/// 页面坐标只来自已锁定的视口。失步期间的相对位移仅用于挑选连接帧。
struct ScrollViewTracker {
    /// 帧锁定后坐标、像素和地标均不再改变。画布两端及撤回记录可共用同一份。
    final class Frame {
        let top: Int, digest: ScrollFrameDigest, marks: ScrollLandmarks
        init(top: Int, digest: ScrollFrameDigest, marks: ScrollLandmarks) {
            self.top = top; self.digest = digest; self.marks = marks
        }
    }
    enum State { case locked, uncertain, lost }
    private(set) var state = State.locked
    private(set) var last: Frame?

    private struct Checkpoint {
        let top: Int, body: Range<Int>, bands: UInt16
        let marks: ScrollLandmarks
    }
    private var history: [Checkpoint] = []
    private var body = 0..<0
    private var bands: UInt16 = 0

    mutating func lock(_ digest: ScrollFrameDigest, marks: ScrollLandmarks, at top: Int,
                       body: Range<Int>, ignoring bands: UInt16) {
        last = Frame(top: top, digest: digest, marks: marks)
        state = .locked
        self.body = body; self.bands = bands
        // 隔半屏保留一组用于回看的证据。只存数值签名，历史再长也不会留下整页位图。
        guard !history.contains(where: { abs($0.top - top) < max(1, body.count / 2) }) else { return }
        let budget = 8 * 1024 * 1024
        guard marks.storageBytes <= budget else { return }
        history.append(Checkpoint(top: top, body: body, bands: bands, marks: marks))
        while history.reduce(0, { $0 + $1.marks.storageBytes }) > budget { history.removeFirst() }
    }

    func displacement(of marks: ScrollLandmarks, from ref: ScrollLandmarks, body: Range<Int>, ignoring bands: UInt16) -> ScrollLandmarks.Location {
        let gap = state == .locked ? nil : (waiting.last?.marks ?? ref)
        return marks.displacement(from: ref, body: body, ignoring: bands, stationaryIn: gap)
    }

    /// 回看必须像相邻帧一样能复核整段重叠。多个历史位置给出不同答案时保持失步。
    func revisit(_ marks: ScrollLandmarks, body: Range<Int>, ignoring bands: UInt16,
                 within known: ClosedRange<Int>, skipping tested: Set<Int>) -> ScrollLandmarks.Location {
        var found: Int?
        for key in history where !tested.contains(key.top) {
            let overlap = body.clamped(to: key.body)
            guard case .found(let dy) = displacement(of: marks, from: key.marks, body: overlap, ignoring: bands | key.bands) else { continue }
            let pos = key.top + dy
            guard known.contains(pos) else { continue }
            if let found, found != pos { return .ambiguous }
            found = pos
        }
        return found.map { .found($0) } ?? .missing
    }

    private struct Pending {
        let top: Int, marks: ScrollLandmarks, digest: ScrollFrameDigest
        var bytes: Int { digest.image.bytesPerRow * digest.image.height + marks.storageBytes + digest.rows.count * MemoryLayout<ScrollRowSig>.stride }
    }
    private var waiting: [Pending] = []

    /// 尺寸不同的帧没有共同的视口坐标，不能放进待补队列。
    mutating func interrupt() -> ScrollStitcher.StepResult {
        waiting.removeAll()
        state = .lost
        return .mismatchLostOverlap
    }

    mutating func miss(_ digest: ScrollFrameDigest, marks: ScrollLandmarks, ambiguous: Bool) {
        state = ambiguous ? .uncertain : .lost
        var pos = 0
        if let tail = waiting.last {
            // 停在页顶或手势间歇会连续送来同一帧。无需给它定绝对位置，也不能把已有的连接帧丢掉。
            if marks.identicalSamples(to: tail.marks) { return }
            if case .found(let dy) = marks.displacement(from: tail.marks, body: body, ignoring: bands) {
                pos = tail.top + dy
                if dy == 0 { return }
                if waiting.count >= 2 {
                    let previous = waiting[waiting.count - 2]
                    // 缓行时略掉中间帧，前一张必须仍能直接对上。折返的最远点需要留到恢复时补写。
                    if (tail.top - previous.top).signum() == dy.signum(),
                       marks.confirms(dy: pos - previous.top, against: previous.marks, body: body, ignoring: bands) {
                        waiting.removeLast()
                    }
                }
            } else { waiting.removeAll() }
        }
        let budget = 32 * 1024 * 1024
        let pending = Pending(top: pos, marks: marks, digest: digest)
        guard pending.bytes <= budget else { waiting.removeAll(); return }
        while !waiting.isEmpty && (waiting.count >= 12 || waiting.reduce(pending.bytes, { $0 + $1.bytes }) > budget) {
            waiting.removeFirst()
        }
        guard let copy = digest.detachedCopy() else { return }
        waiting.append(Pending(top: pos, marks: marks, digest: copy))
    }

    mutating func takeWaiting() -> [ScrollFrameDigest] {
        let frames = waiting.map(\.digest)
        waiting.removeAll()
        return frames
    }
}

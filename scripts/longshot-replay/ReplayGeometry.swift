import Foundation

/// 这里的闭区间两端都是视口顶边的真实位置，单帧为 [y, y]。单位统一为物理像素。
struct ReplayGeometry {
    let feedHeight: Int
    let selectionHeight: Int
    let first: Int
    private(set) var positions = Set<Int>()
    private var lostOutside = Set<Int>()
    private(set) var lostCount = 0
    private(set) var maxJump = 0
    private var previous: Int?
    private(set) var firstViolation: String?
    private(set) var violationFrames = 0

    init(first: Int, feedHeight: Int, selectionHeight: Int) {
        self.first = first
        self.feedHeight = feedHeight
        self.selectionHeight = selectionHeight
    }

    /// 两帧恰好首尾相接时重叠为零。按位置分组，允许回滚搭桥和缓存帧重放。
    var components: [ClosedRange<Int>] {
        var result: [ClosedRange<Int>] = []
        for pos in positions.sorted() {
            if let last = result.last, pos - last.upperBound < feedHeight {
                result[result.count - 1] = last.lowerBound...pos
            } else {
                result.append(pos...pos)
            }
        }
        return result
    }

    mutating func observe(index: Int, offset: Int, prepend: Int, height: Int, lost: Bool) {
        if let previous { maxJump = max(maxJump, abs(offset - previous)) }
        previous = offset
        positions.insert(offset)
        guard let reachable = components.first(where: { $0.contains(first) }) else { return }
        if lost {
            lostCount += 1
            if !reachable.contains(offset) { lostOutside.insert(offset) }
        }
        // 取每次 ingest 之后真实暴露给用户的画布，不依赖 .appended 返回值。
        // 以后到来的中间帧不能作为本次扩展的证据。边界既要可达，也要确实收到过该位置。
        let top = first - prepend, end = top + height - selectionHeight
        if height < selectionHeight || top > first || end < first || !reachable.contains(top) || !reachable.contains(end)
            || !positions.contains(top) || !positions.contains(end) {
            violationFrames += 1
            if firstViolation == nil {
                firstViolation = "f\(index) offset=\(offset) output=\(top)…\(end) reachable=\(reachable.lowerBound)…\(reachable.upperBound)"
            }
        }
    }

    struct Result: Encodable {
        let status: String
        let components: [ClosedRange<Int>]
        let top, end, expectedHeight, maxJump, lost, violationFrames: Int
        let firstViolation: String?
    }

    func evaluate(prepend: Int, outputHeight: Int) -> Result {
        let parts = components
        let anchor = parts.first { $0.contains(first) }!
        let expected = parts.last!.upperBound - parts.first!.lowerBound + selectionHeight
        let top = first - prepend, end = top + outputHeight - selectionHeight
        let status: String
        if violationFrames > 0 { status = "unsupported-extension" }
        else if top != anchor.lowerBound || end != anchor.upperBound { status = "reachable-range-mismatch" }
        else if parts.count == 1 { status = "complete" }
        else if parts.filter({ !$0.contains(first) }).allSatisfy({ part in lostOutside.contains(where: part.contains) }) {
            status = "reported-gap"
        } else { status = "unreported-gap" }
        return Result(status: status, components: parts, top: top, end: end, expectedHeight: expected,
                      maxJump: maxJump, lost: lostCount, violationFrames: violationFrames, firstViolation: firstViolation)
    }
}

/// 录制时读出的 scrollY 与取到的图像可能不同步，页面也可能刚好重排。
/// 仅凭相邻原帧核对这类冲突，不依赖拼接坐标，也不据此豁免任何错行。
struct ReplaySourceMotion {
    struct Conflict: Encodable {
        let index, recorded, observed, bands: Int
    }

    private var previous: (image: Raster, offset: Int)?

    mutating func observe(_ image: Raster, offset: Int, index: Int, rows: Range<Int>) -> Conflict? {
        defer { previous = (image, offset) }
        guard let last = previous, image.w == last.image.w, image.h == last.image.h,
              image.w >= 64, rows.count >= 48, rows.lowerBound >= 0, rows.upperBound <= image.h else { return nil }
        let recorded = offset - last.offset
        var support = [Int: Int]()
        for band in 0..<8 {
            let start = image.w * band / 8, end = image.w * (band + 1) / 8
            let before = uniqueRows(last.image, columns: start..<end, rows: rows)
            let after = uniqueRows(image, columns: start..<end, rows: rows)
            var votes = [Int: (count: Int, first: Int, last: Int)]()
            for (key, y) in after where y >= 0 {
                guard let prior = before[key], prior >= 0 else { continue }
                let dy = prior - y, tally = votes[dy] ?? (0, y, y)
                votes[dy] = (tally.0 + 1, min(y, tally.1), max(y, tally.2))
            }
            // 每一列要有足够多的独特行，且纵向分布在至少一半重叠区里。
            let strong = votes.filter { dy, tally in
                let overlap = rows.count - abs(dy)
                return overlap >= rows.count / 4 && tally.count >= max(16, overlap / 8)
                    && tally.last - tally.first >= overlap / 2
            }
            if strong.count == 1, let dy = strong.keys.first { support[dy, default: 0] += 1 }
        }
        guard let result = support.first(where: { $0.value >= 5 }),
              abs(result.key - recorded) > 1,
              !support.contains(where: { $0.key != result.key && $0.value >= 2 }) else { return nil }
        return Conflict(index: index, recorded: recorded, observed: result.key, bands: result.value)
    }

    /// 在每帧内排除重复的行，整列留白、等距表格不能证明移动距离。
    private func uniqueRows(_ image: Raster, columns: Range<Int>, rows: Range<Int>) -> [Int: Int] {
        var positions = [Int: Int]()
        image.px.withUnsafeBytes { bytes in
            for y in rows {
                let start = bytes.baseAddress! + 4 * (y * image.w + columns.lowerBound)
                var hash = Hasher()
                hash.combine(bytes: UnsafeRawBufferPointer(start: start, count: columns.count * 4))
                let key = hash.finalize()
                positions[key] = positions[key] == nil ? y : -1
            }
        }
        return positions
    }
}

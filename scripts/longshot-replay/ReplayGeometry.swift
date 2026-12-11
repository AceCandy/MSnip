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

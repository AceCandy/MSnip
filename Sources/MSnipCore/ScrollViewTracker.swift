/// 页面坐标只来自已锁定的视口。失步期间的相对位移仅用于挑选连接帧。
struct ScrollViewTracker {
    /// 帧锁定后坐标、像素和地标均不再改变。画布两端及撤回记录可共用同一份。
    final class Frame {
        let top: Int, digest: ScrollFrameDigest, marks: ScrollLandmarks
        init(top: Int, digest: ScrollFrameDigest, marks: ScrollLandmarks) {
            self.top = top; self.digest = digest; self.marks = marks
        }
    }
    private(set) var isLocked = true
    private(set) var last: Frame?
    /// 被整帧否决或超出缓存预算时，只留地标判断正文是否重新出现。
    private var uncached: ScrollLandmarks?

    private typealias Checkpoint = (top: Int, body: Range<Int>, bands: UInt16, marks: ScrollLandmarks)
    private var history: [Checkpoint] = []
    private var body = 0..<0
    private var bands: UInt16 = 0

    mutating func trimHistory(to bounds: ClosedRange<Int>) {
        history.removeAll { !bounds.contains($0.top) }
    }

    mutating func lock(_ frame: Frame, mask: ScrollStaticMask) {
        last = frame
        uncached = nil
        isLocked = true
        body = mask.top..<(frame.digest.image.height - mask.bottom)
        bands = mask.ignoredBands
        // 隔半屏保留一组用于回看的证据。只存数值签名，历史再长也不会留下整页位图。
        let top = frame.top, marks = frame.marks
        guard !history.contains(where: { abs($0.top - top) < max(1, body.count / 2) }) else { return }
        let budget = 8 * 1024 * 1024
        guard marks.storageBytes <= budget else { return }
        history.append(Checkpoint(top: top, body: body, bands: bands, marks: marks))
        while history.reduce(0, { $0 + $1.marks.storageBytes }) > budget { history.removeFirst() }
    }

    /// 只有相邻帧和已定位后要跨过的写入端点可以用历史画面排除另一个落点。
    /// 回看和失步时停留在原判，不能用最后一次锁定的坐标代替历史帧的坐标。
    func displacement(of marks: ScrollLandmarks, from ref: ScrollLandmarks, body: Range<Int>, ignoring bands: UInt16,
                      verifyingEdgeAt edge: Int? = nil, repaint: Bool = false,
                      pair: ScrollOverlapVerifier? = nil) -> ScrollLandmarks.Location {
        let gap = isLocked ? nil : (waiting.last?.marks ?? uncached ?? ref)
        let tracking = isLocked && (last?.marks === ref || edge != nil)
        let prior = tracking && edge == nil ? history.last { $0.top != last?.top }?.marks : nil
        return marks.displacement(from: ref, body: body, ignoring: bands, stationaryIn: gap, tracking: tracking, repaint: repaint, prior: prior, pair: pair) { dy in
            guard tracking, let last else { return false }
            let origin = edge ?? last.top, top = origin + dy
            if origin != last.top, marks.contradicts(last.marks, dy: top - last.top, body: body, ignoring: bands) { return true }
            return contradicts(marks, at: top, excluding: origin, body: body, bands: bands)
        }
    }

    /// 直接比较端点和新帧时，演示的自滚会叠加到正文位移上。用停顿中的缓存帧核对，
    /// 由后两帧的重叠提出落点，再用三帧共享的静止地标复核。
    func afterRepaint(_ marks: ScrollLandmarks, rows: Range<Int>, ignoring bands: UInt16)
        -> (top: Int, reference: ScrollFrameDigest)? {
        guard !isLocked, let last, let middle = waiting.last,
              case .found(let dy) = marks.displacement(from: middle.marks, body: rows, ignoring: bands, repaint: true),
              dy != 0, abs(dy) * 3 <= rows.count,
              marks.confirmsRepaint(from: last.marks, via: middle.marks, dy: dy, rows: rows, ignoring: bands, sameBounds: {
                  ScrollOverlapVerifier(last.digest, middle.digest).matchesBoundaries(0, rows: rows)
              }) else { return nil }
        return (last.top + dy, middle.digest)
    }

    func contradicts(_ marks: ScrollLandmarks, at top: Int, excluding origin: Int, body: Range<Int>, bands: UInt16) -> Bool {
        history.contains { key in
            key.top != origin && marks.contradicts(key.marks, dy: top - key.top,
                                                    body: body.clamped(to: key.body), ignoring: bands | key.bands)
        }
    }

    /// 回看必须像相邻帧一样能复核整段重叠。多个历史位置给出不同答案时保持失步。
    func revisit(_ marks: ScrollLandmarks, body: Range<Int>, ignoring bands: UInt16,
                 within known: ClosedRange<Int>, skipping tested: Set<Int>) -> ScrollLandmarks.Location {
        var found: Int?
        var verified = isLocked
        for key in history where !tested.contains(key.top) {
            let overlap = body.clamped(to: key.body)
            guard case .found(let dy) = displacement(of: marks, from: key.marks, body: overlap, ignoring: bands | key.bands) else { continue }
            let pos = key.top + dy
            guard known.contains(pos) else { continue }
            if let found, found != pos { return .ambiguous }
            // 失步后孤立的旧卡片可能只有说明相同。需另一处也同意，或整个重叠区的笔画足够一致。
            if !verified {
                verified = found != nil || dy == 0 || marks.coherentMotion(from: key.marks, dy: dy, rows: overlap, ignoring: bands | key.bands)
            }
            found = pos
        }
        guard verified else { return .missing }
        return found.map { .found($0) } ?? .missing
    }

    /// relativeTop 以这一串待核准帧的首帧为零点，不能直接用于画布。
    typealias Pending = (relativeTop: Int, digest: ScrollFrameDigest, marks: ScrollLandmarks)
    private var waiting: [Pending] = []
    var lastPending: Pending? { waiting.last }

    /// 尺寸不符或整帧核验已否决：中断待补链，回滚后也不能仅凭选区地标重新接入。
    mutating func interrupt(rejected: ScrollLandmarks? = nil) -> ScrollStitchStepResult {
        waiting.removeAll()
        uncached = rejected
        isLocked = false
        return .mismatchLostOverlap
    }

    /// 返回值可借用本次输入，只供本次同步核对。跨帧回补队列里只放独立副本。
    @discardableResult mutating func miss(_ digest: ScrollFrameDigest, marks: ScrollLandmarks) -> Pending? {
        isLocked = false
        var pos = 0
        if let tail = waiting.last {
            // 停在页顶或手势间歇会连续送来同一帧。无需给它定绝对位置，也不能把已有的连接帧丢掉。
            if marks.identicalSamples(to: tail.marks) { return tail }
            if case .found(let dy) = marks.displacement(from: tail.marks, body: body, ignoring: bands) {
                pos = tail.relativeTop + dy
                if dy == 0 { return tail }
                if waiting.count >= 2 {
                    let previous = waiting[waiting.count - 2]
                    // 缓行时略掉中间帧，前一张必须仍能直接对上。折返的最远点需要留到恢复时补写。
                    if (tail.relativeTop - previous.relativeTop).signum() == dy.signum(),
                       marks.confirms(dy: pos - previous.relativeTop, against: previous.marks, body: body, ignoring: bands) {
                        waiting.removeLast()
                    }
                }
            } else { waiting.removeAll() }
        }
        let budget = 32 * 1024 * 1024
        let bytes = digest.storageBytes + marks.storageBytes
        // 4K 单帧加上地标就可能超限。无法留到下一帧，不影响当前帧核准断点。
        if bytes > budget {
            waiting.removeAll()
            uncached = marks
            return (pos, digest, marks)
        }
        while !waiting.isEmpty && (waiting.count >= 12 || waiting.reduce(bytes, { $0 + $1.digest.storageBytes + $1.marks.storageBytes }) > budget) {
            waiting.removeFirst()
        }
        guard let copy = digest.detachedCopy() else { return nil }
        uncached = nil
        waiting.append((pos, copy, marks))
        return waiting.last
    }

    mutating func takeWaiting() -> [Pending] {
        defer { waiting = [] }
        return waiting
    }
}

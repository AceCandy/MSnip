/// 起步时正文和侧栏同时滚动，下一步侧栏又反向。三帧共有的同一批地标能标出侧栏，
/// 两段正文位移仍分别核验。这个列掩码只用于这次定位。
enum ScrollSidebarBridge {
    typealias Frame = (marks: ScrollLandmarks, keys: [UInt64: Int])

    private struct Motion: Hashable {
        let first: Int, second: Int
    }

    private struct Extent {
        var lanes: UInt16 = 0
        var low = Int.max, high = 0
        mutating func add(_ lane: UInt16, row: Int) {
            lanes |= lane; low = min(low, row); high = max(high, row)
        }
        var span: Int { lanes == 0 ? 0 : high - low }
    }

    // 只把三帧都唯一、连续两次位移都相同的地标归在一起。相邻两对各自看到不同的卡片不算。
    private static func reversingEdge(_ a: Frame, _ b: Frame, _ c: Frame, direction: Int) -> (Motion, UInt16)? {
        var tracks: [Motion: Extent] = [:]
        for (key, y) in b.keys where y >= 0 {
            guard let first = a.keys[key], first >= 0, let last = c.keys[key], last >= 0 else { continue }
            let motion = Motion(first: first - y, second: y - last)
            guard motion.first.signum() == direction, motion.second.signum() == -direction else { continue }
            tracks[motion, default: Extent()].add(1 << Int(key & 15), row: y)
            if tracks.count > 32 { return nil }
        }
        var edge: (Motion, UInt16)?
        for (motion, marks) in tracks where marks.lanes.nonzeroBitCount >= 2 && marks.span >= max(12, b.marks.height / 8) {
            // 保留中央四列。两块并排的等宽正文不能互相充当侧栏。
            let lanes = marks.lanes
            let mask: UInt16
            if lanes & ~0xfc00 == 0 { mask = UInt16.max << lanes.trailingZeroBitCount }
            else if lanes & ~0x003f == 0 { mask = UInt16.max >> lanes.leadingZeroBitCount }
            else { return nil }
            guard edge == nil else { return nil }
            edge = (motion, mask)
        }
        return edge
    }

    // 两步都要在中央和远离侧栏的另一边看见同一段平移，局部图标不能代表整页。
    private static func spansBody(_ a: Frame, _ b: Frame, dy: Int, side: UInt16) -> Bool {
        let far: UInt16 = side & 1 == 0 ? 0x000f : 0xf000
        let margin = b.marks.height / 8, interior = margin..<(b.marks.height - margin)
        var center = Extent(), outer = Extent()
        for (key, y) in b.keys where interior.contains(y) {
            let lane: UInt16 = 1 << Int(key & 15)
            guard lane & (far | 0x03c0) != 0, let old = a.keys[key], interior.contains(old), old - y == dy else { continue }
            if lane & far != 0 { outer.add(lane, row: y) } else { center.add(lane, row: y) }
            if center.span >= 12 && outer.span >= 12 { return true }
        }
        return false
    }

    static func steps(from a: Frame, through b: Frame, to c: Frame) -> (first: Int, second: Int)? {
        let rows = 0..<a.marks.height
        guard case .found(let second) = c.marks.displacement(from: b.marks, body: rows, ignoring: 0), second != 0,
              b.marks.displacement(from: a.marks, body: rows, ignoring: 0) == .ambiguous,
              let (sidebar, side) = reversingEdge(a, b, c, direction: second.signum()),
              b.marks.confirms(dy: sidebar.first, against: a.marks, body: rows, ignoring: ~side),
              c.marks.confirms(dy: sidebar.second, against: b.marks, body: rows, ignoring: ~side),
              case .found(let first) = b.marks.displacement(from: a.marks, body: rows, ignoring: side),
              first != sidebar.first, first.signum() == second.signum(), abs(first + second) >= rows.count,
              c.marks.confirms(dy: second, against: b.marks, body: rows, ignoring: side),
              spansBody(a, b, dy: first, side: side), spansBody(b, c, dy: second, side: side) else { return nil }
        return (first, second)
    }
}

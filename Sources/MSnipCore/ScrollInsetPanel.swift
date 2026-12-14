import CoreGraphics

/// 居中演示的内容和标题可以一起滚动。先从原图里量卡片的侧边和横边，
/// 再让定位器单独检查卡片外的地标。纯底色上的居中文章没有这圈边。
enum ScrollInsetPanel {
    /// 选区和上下文带都可能裁掉卡片横边。保留裁剪后的矩形坐标，采集缓冲可以照常释放。
    static func projected(from image: CGImage, into crop: Range<Int>, source: Range<Int>? = nil) -> ScrollPixelRect? {
        let columns = 0..<max(0, image.width - ScrollFrameDigest.scrollerZoneWidth(forWidth: image.width))
        guard let panel = visible(in: PixelSampler(cgImage: image), rows: source ?? 0..<image.height, columns: columns),
              panel.y.overlaps(crop) else { return nil }
        let rows = panel.y.clamped(to: crop)
        return ScrollPixelRect(x: panel.x, y: (rows.lowerBound - crop.lowerBound)..<(rows.upperBound - crop.lowerBound))
    }

    static func permitsWrite(from edge: ScrollViewTracker.Frame, to next: ScrollFrameDigest, marks: ScrollLandmarks,
                             dy: Int, mask: ScrollStaticMask) -> Bool {
        let width = next.image.width, body = mask.top..<(next.image.height - mask.bottom)
        // 和 projected 一样按原取景判断内嵌区域。确认侧栏后再缩窄取景，会把正文中的普通卡片误判成独立窗口。
        let viewport = 0..<(width - ScrollFrameDigest.scrollerZoneWidth(forWidth: width))
        let columns = mask.columns(width: width).clamped(to: viewport)
        func overlappingPanel(_ frame: ScrollFrameDigest, shift: Int) -> ScrollPixelRect? {
            guard let panel = frame.contextPanel ?? visible(in: frame.sampler, rows: body, columns: viewport),
                  panel.x.overlaps(columns), panel.y.overlaps(body.clamped(to: (body.lowerBound + shift)..<(body.upperBound + shift))) else { return nil }
            return panel
        }
        let previous = overlappingPanel(edge.digest, shift: dy), current = overlappingPanel(next, shift: -dy)
        if previous == nil && current == nil { return true }
        return marks.confirmsOutsidePanel(from: edge.marks, dy: dy, body: body, columns: columns,
                                          previous: previous, current: current, overlays: mask.overlays)
    }

    private static func visible(in sampler: PixelSampler, rows: Range<Int>, columns: Range<Int>) -> ScrollPixelRect? {
        guard rows.count >= 64, columns.count >= 64 else { return nil }
        let xs = ScrollFrameDigest.sampleCenters(in: columns, count: 48)
        for y in ScrollFrameDigest.sampleCenters(in: rows, count: 24) {
            let paper = samplePixel(sampler, xs[0], y)
            guard samplePixel(sampler, xs[47], y) == paper,
                  let left = (1...16).first(where: { samplePixel(sampler, xs[$0], y) != paper }),
                  let right = (31...46).reversed().first(where: { samplePixel(sampler, xs[$0], y) != paper }) else { continue }
            let fill = samplePixel(sampler, xs[left], y)
            guard rgbDistance(fill, paper) >= 18, samplePixel(sampler, xs[right], y) == fill else { continue }
            func matches(_ row: Int, _ inner: Int, _ outer: Int) -> Bool {
                samplePixel(sampler, xs[inner], row) == fill && samplePixel(sampler, xs[outer], row) == paper
            }
            func side(_ inner: Int, _ outer: Int) -> Range<Int> {
                var lo = y, hi = y + 1
                while lo > rows.lowerBound && matches(lo - 1, inner, outer) { lo -= 1 }
                while hi < rows.upperBound && matches(hi, inner, outer) { hi += 1 }
                return lo..<hi
            }
            let l = side(left, left - 1), r = side(right, right + 1)
            let lo = min(l.lowerBound, r.lowerBound), hi = max(l.upperBound, r.upperBound)
            guard min(l.count, r.count) >= rows.count / 8, hi - lo >= rows.count / 3 else { continue }
            // 一侧边缘可能被浮窗遮住，另一侧仍可量到卡片的末端。跨列核对至少一条真正的横边。
            func cap(_ inside: Int, _ outside: Int) -> Bool {
                guard rows.contains(outside) else { return false }
                var hits = 0
                for i in left...right where samplePixel(sampler, xs[i], inside) == fill && samplePixel(sampler, xs[i], outside) == paper { hits += 1 }
                guard hits * 4 >= (right - left + 1) * 3 else { return false }
                // 两张同色占位图之间的白缝会从横边一直伸进图内。单张卡片贴边的字迹不会形成这条缝。
                let inset = (xs[right] - xs[left]) / 8, depth = (hi - lo) / 4, direction = inside - outside
                for col in stride(from: xs[left] + inset, through: xs[right] - inset, by: max(1, columns.count / 512)) {
                    if samplePixel(sampler, col, inside) == paper && (1...8).allSatisfy({
                        samplePixel(sampler, col, inside + direction * ($0 * depth / 8)) == paper
                    }) { return false }
                }
                return true
            }
            if cap(lo, lo - 1) || cap(hi - 1, hi) {
                // 上下还有另一段同色、同宽的两条侧边时，这是一列卡片，不能拿其中一项否决列表滚动。
                var run = 0
                for row in rows {
                    if (row < lo || row >= hi) && matches(row, left, left - 1) && matches(row, right, right + 1) {
                        run += 1
                        if run >= rows.count / 8 { return nil }
                    } else { run = 0 }
                }
                return ScrollPixelRect(x: xs[left - 1]..<(xs[right + 1] + 1), y: lo..<hi)
            }
        }
        return nil
    }
}

import CoreGraphics
import Foundation

/// 帧里或长图里的一块像素矩形（左上角原点）
struct ScrollPixelRect: Equatable {
    var x: Range<Int>
    var y: Range<Int>
}

/// 盖在正文上、原地不动的悬浮物：回到顶部按钮、翻译悬浮球、客服气泡、停在画面中部的提示卡片。
/// 它在接缝附近时，每接一段都会把它一起接进长图，同一个按钮在长图里出现好几次。
/// 认法：两帧同一位置的像素一样、又有边（不是纯底色或平滑渐变），而按位移对应的正文位置上像素不同——正文滚走了，它没走。
/// 侧栏、固定背景这类又高又大的静止区域另有处理（ScrollSidePanels、对齐时去掉每行的底色），这里只认小块
enum ScrollFloatingOverlays {
    /// anchor 第 y + dy 行就是 current 第 y 行。rows 是正文行（不含固定顶栏、底栏），columns 是正文列（不含侧栏）
    static func detect(anchor: ScrollFrameDigest, current: ScrollFrameDigest, dy: Int, rows: Range<Int>, columns: Range<Int>) -> [ScrollPixelRect] {
        let w = current.image.width, h = min(current.sampler.height, anchor.sampler.height, current.rows.count, anchor.rows.count)
        let x0 = max(0, columns.lowerBound), x1 = min(columns.upperBound, w - ScrollFrameDigest.scrollerZoneWidth(forWidth: w))
        let top = max(0, rows.lowerBound), bottom = min(h, rows.upperBound)
        guard dy != 0, anchor.image.width == w, x1 - x0 >= 32, bottom - top >= 32 else { return [] }
        let cell = max(4, w / 128), cols = (x1 - x0 + cell - 1) / cell, cellRows = (h + cell - 1) / cell
        var seeds = [UInt8](repeating: 0, count: cols * cellRows)
        var found = false
        // 行特征的 16 个分区在横向上的位置（与 ScrollFrameDigest 采样一致）
        let sx0 = min(4, w / 16), span = max(16, max(sx0 + 16, w - ScrollFrameDigest.scrollerZoneWidth(forWidth: w)) - sx0)
        func bandOf(_ x: Int) -> Int { min(15, max(0, (x - sx0) * 16 / span)) }
        func changedBands(_ a: ScrollRowSig, _ b: ScrollRowSig) -> UInt32 {
            var m: UInt32 = 0
            for i in 0..<16 where abs(Int32(a.bands[i]) - Int32(b.bands[i])) > 6 || abs(Int32(a.chroma[i]) - Int32(b.chroma[i])) > 6 { m |= 1 << i }
            return m
        }
        for y in top..<bottom {
            let down = y + dy >= top && y + dy < bottom, up = y - dy >= top && y - dy < bottom
            guard down || up else { continue }
            // 绝大多数行整行都跟着正文走，不用逐像素看；有变化的行也只看变了的分区（左右各多看一个分区）
            var changed: UInt32 = 0
            if down { changed |= changedBands(current.rows[y], anchor.rows[y + dy]) }
            if up { changed |= changedBands(anchor.rows[y], current.rows[y - dy]) }
            guard changed != 0 else { continue }
            changed |= (changed << 1) | (changed >> 1)
            for x in stride(from: x0 + 2, to: x1 - 2, by: 2) where changed & (1 << bandOf(x)) != 0 {
                let c = samplePixel(current.sampler, x, y)
                guard rgbDistance(c, samplePixel(anchor.sampler, x, y)) <= 12 else { continue }
                // 有边：和上下左右隔一个像素的地方明显不同（悬浮按钮里面常是纯色，只有轮廓和图标算数）
                let edge = rgbDistance(c, samplePixel(current.sampler, x + 2, y)) > 60 || rgbDistance(c, samplePixel(current.sampler, x - 2, y)) > 60
                    || (y + 2 < h && rgbDistance(c, samplePixel(current.sampler, x, y + 2)) > 60)
                    || (y >= 2 && rgbDistance(c, samplePixel(current.sampler, x, y - 2)) > 60)
                guard edge else { continue }
                if down && rgbDistance(c, samplePixel(anchor.sampler, x, y + dy)) <= 36 { continue }
                if up && rgbDistance(c, samplePixel(current.sampler, x, y - dy)) <= 36 { continue }
                let i = (y / cell) * cols + (x - x0) / cell
                if seeds[i] < 255 { seeds[i] += 1 }
                found = true
            }
        }
        guard found else { return [] }

        // 相隔不超过一格的标记格连成一块
        var visited = [Bool](repeating: false, count: seeds.count)
        var parts: [(c0: Int, c1: Int, r0: Int, r1: Int, cells: Int)] = []
        for start in seeds.indices where seeds[start] >= 2 && !visited[start] {
            var part = (c0: Int.max, c1: -1, r0: Int.max, r1: -1, cells: 0)
            var stack = [start]
            visited[start] = true
            while let i = stack.popLast() {
                let r = i / cols, c = i % cols
                part.c0 = min(part.c0, c); part.c1 = max(part.c1, c); part.r0 = min(part.r0, r); part.r1 = max(part.r1, r); part.cells += 1
                for nr in max(0, r - 2)...min(cellRows - 1, r + 2) {
                    for nc in max(0, c - 2)...min(cols - 1, c + 2) where seeds[nr * cols + nc] >= 2 && !visited[nr * cols + nc] {
                        visited[nr * cols + nc] = true
                        stack.append(nr * cols + nc)
                    }
                }
            }
            parts.append(part)
        }
        let maxH = (bottom - top) * 35 / 100, maxW = (x1 - x0) / 2
        let margin = max(4, w / 64)
        return parts.compactMap { p in
            // 顶部五分之一里单独的字往往属于毛玻璃顶栏。按钮可以跨着这条线：最上面的格允许跨一格，
            // 但框的中心必须落在可信区域。认出后按整块轮廓补，避免反过来把按钮上沿当成干净正文。
            let trusted = trustedTop(top: top, height: h)
            guard p.cells >= 3, (p.r0 + 1) * cell >= trusted, (p.r0 + p.r1 + 1) * cell >= 2 * trusted,
                  (p.r1 - p.r0 + 1) * cell <= maxH, (p.c1 - p.c0 + 1) * cell <= maxW else { return nil }
            // 同几列里一块块静止的内容加起来很高时是侧栏（一条条目录）或固定背景，不是悬浮物。零星几格（被悬浮物挡住的正文
            // 碰巧和别处一样）不算
            var stacked = 0
            for other in parts where other.cells >= 3 && other.c0 <= p.c1 && other.c1 >= p.c0 {
                stacked += (other.r1 - other.r0 + 1) * cell
            }
            guard stacked <= maxH else { return nil }
            // 贴着右缘滚动条区的一直补到右边缘（检测时避开了滑块，悬浮按钮可能有一截伸进去）
            let right = x0 + (p.c1 + 1) * cell + margin
            let rx = max(x0, x0 + p.c0 * cell - margin)..<(right >= x1 ? min(w, columns.upperBound) : right)
            let ry = max(top, p.r0 * cell - margin)..<min(bottom, (p.r1 + 1) * cell + margin)
            return rx.isEmpty || ry.isEmpty ? nil : ScrollPixelRect(x: rx, y: ry)
        }
    }

    /// 之前认出的悬浮物是否还在原地：框里有足够多的轮廓像素在两帧同一位置一模一样。步长小于悬浮物高度时，
    /// 它里面的纯色按位移也对得上，detect 只认得出一部分，仍在原地的就沿用之前认出的完整位置
    static func stillInPlace(_ r: ScrollPixelRect, anchor: ScrollFrameDigest, current: ScrollFrameDigest) -> Bool {
        let h = min(current.sampler.height, anchor.sampler.height), w = min(current.sampler.width, anchor.sampler.width)
        var hits = 0
        for y in stride(from: max(2, r.y.lowerBound), to: min(h - 2, r.y.upperBound), by: 2) {
            for x in stride(from: max(2, r.x.lowerBound), to: min(w - 2, r.x.upperBound), by: 2) {
                let c = samplePixel(current.sampler, x, y)
                guard rgbDistance(c, samplePixel(anchor.sampler, x, y)) <= 12 else { continue }
                if rgbDistance(c, samplePixel(current.sampler, x + 2, y)) > 60 || rgbDistance(c, samplePixel(current.sampler, x - 2, y)) > 60
                    || rgbDistance(c, samplePixel(current.sampler, x, y + 2)) > 60 || rgbDistance(c, samplePixel(current.sampler, x, y - 2)) > 60 {
                    hits += 1
                    if hits >= 8 { return true }
                }
            }
        }
        return false
    }

    /// 合并相交的框
    static func merged(_ rects: [ScrollPixelRect]) -> [ScrollPixelRect] {
        var out: [ScrollPixelRect] = []
        for var r in rects {
            while let i = out.firstIndex(where: { $0.x.overlaps(r.x) && $0.y.overlaps(r.y) }) {
                let o = out.remove(at: i)
                r = ScrollPixelRect(x: min(o.x.lowerBound, r.x.lowerBound)..<max(o.x.upperBound, r.x.upperBound),
                                    y: min(o.y.lowerBound, r.y.lowerBound)..<max(o.y.upperBound, r.y.upperBound))
            }
            out.append(r)
        }
        return out
    }

    /// 帧里从这一行往下才可能有悬浮物、才能不经核对拿来补：再往上是顶栏，没锁定的毛玻璃顶栏认不全
    static func trustedTop(top: Int, height h: Int) -> Int { max(top, h / 5) }
}

extension ScrollStripCanvas {
    /// 记下长图里被悬浮物盖住的地方：悬浮物在帧里的位置，加上那一帧第 0 行在长图里的行号。最近几段条带取自哪一帧不必细分，
    /// 每一帧对应的位置都记：本来干净的地方补上去的是核对过的同一段正文，结果不变。尾段每帧都会换掉，不用记
    mutating func noteFloatingHoles(_ overlays: [ScrollPixelRect], frameTops: [Int]) {
        // 刚出现时步长小、只认出一部分，之后认全了：之前按窄框记下的地方一起放宽
        for i in floatingHoles.indices {
            for r in overlays where r.x.overlaps(floatingHoles[i].x) {
                floatingHoles[i].x = min(r.x.lowerBound, floatingHoles[i].x.lowerBound)..<max(r.x.upperBound, floatingHoles[i].x.upperBound)
            }
        }
        for r in overlays {
            for top in frameTops {
                let y0 = max(0, r.y.lowerBound + top), y1 = min(bodyHeightPx, r.y.upperBound + top)
                guard y0 < y1 else { continue }
                let y = y0..<y1
                guard !floatingHoles.contains(where: {
                    $0.x.lowerBound <= r.x.lowerBound && $0.x.upperBound >= r.x.upperBound
                        && $0.y.lowerBound <= y.lowerBound && $0.y.upperBound >= y.upperBound
                }) else { continue }
                floatingHoles.append(ScrollPixelRect(x: r.x, y: y))
            }
        }
        // 相邻几帧记下的位置大多重叠，合并后逐行判断只做一遍
        floatingHoles = ScrollFloatingOverlays.merged(floatingHoles)
    }

    /// 用一帧里干净的同一处补上被悬浮物盖住的地方。这一帧第 0 行在长图第 top 行，它的第 y 行就是 other 的第 y + otherShift 行；
    /// usableRows 是帧里能用的行（不含顶栏、底栏）；overlays 是悬浮物的位置，补的时候避开。
    /// 只用在两帧里按位移对得上的行（确实是跟着正文走的内容，不是毛玻璃顶栏这类认不全的静止区域）。补不上的留到之后的帧
    mutating func patchFloatingHoles(from source: ScrollFrameDigest, top: Int, other: ScrollFrameDigest, otherShift: Int,
                                     usableRows: Range<Int>, overlays: [ScrollPixelRect], columns: Range<Int>) {
        guard !floatingHoles.isEmpty else { return }
        let frame = source.image
        let trusted = ScrollFloatingOverlays.trustedTop(top: usableRows.lowerBound, height: source.sampler.height)
        let textRight = min(columns.upperBound, frame.width - ScrollFrameDigest.scrollerZoneWidth(forWidth: frame.width))
        var stripStarts: [Int] = [], samplers: [Int: PixelSampler] = [:]
        var acc = 0
        for strip in strips { stripStarts.append(acc); acc += strip.height }
        // 这一行悬浮物以外的部分和长图里已接好的同一行一样、而且有字：确实是这段正文，不是顶栏。
        // 空白行还要用框外的底色核对框内像素。毛玻璃顶栏会把窄列字迹模糊成逐像素缓变的灰带。
        func matchesCanvas(_ cy: Int, _ sy: Int, excluding hx: Range<Int>) -> Bool {
            var lo = 0, hi = stripStarts.count - 1
            while lo < hi { let mid = (lo + hi + 1) / 2; if stripStarts[mid] <= cy { lo = mid } else { hi = mid - 1 } }
            guard lo < strips.count, cy - stripStarts[lo] < strips[lo].height else { return false }
            let sampler = samplers[lo] ?? PixelSampler(cgImage: strips[lo])
            samplers[lo] = sampler
            let ly = cy - stripStarts[lo]
            var samples = 0, off = 0, edges = 0
            var previous: (Int, Int, Int)?
            // 每行最多抽五百来个点，宽屏上也不慢
            let step = max(2, (textRight - columns.lowerBound) / 512)
            for x in stride(from: max(0, columns.lowerBound), to: textRight, by: step) where !hx.contains(x) {
                let a = samplePixel(sampler, x, ly)
                samples += 1
                if rgbDistance(a, samplePixel(source.sampler, x, sy)) > 24 { off += 1 }
                if let p = previous, rgbDistance(p, a) > 60 { edges += 1 }
                previous = a
            }
            guard samples >= 16, off * 50 <= samples else { return false }
            if edges >= 2 { return true }
            let outside = [hx.lowerBound - 1, hx.upperBound].filter { (columns.lowerBound..<textRight).contains($0) }
            guard let left = outside.first, let right = outside.last else { return false }
            let a = samplePixel(source.sampler, left, sy), b = samplePixel(source.sampler, right, sy)
            var last = a
            for x in hx {
                let p = samplePixel(source.sampler, x, sy)
                guard rgbDistance(p, last) <= 60, min(rgbDistance(p, a), rgbDistance(p, b)) <= 12 else { return false }
                last = p
            }
            return true
        }
        var remaining: [ScrollPixelRect] = [], pieces: [(dest: ScrollPixelRect, srcY: Int)] = []
        for var hole in floatingHoles {
            hole.x = hole.x.clamped(to: columns.lowerBound..<min(columns.upperBound, frame.width))
            let y = hole.y.clamped(to: 0..<bodyHeightPx)
            // 已经滚出画面上方的不会再出现（往回滚时由回看接管，不再补）
            guard !y.isEmpty, !hole.x.isEmpty, y.upperBound > top + usableRows.lowerBound else { continue }
            func clean(_ cy: Int) -> Bool {
                let sy = cy - top, oy = sy + otherShift
                guard usableRows.contains(sy), sy < source.sampler.height,
                      !overlays.contains(where: { $0.y.contains(sy) && $0.x.overlaps(hole.x) }) else { return false }
                // 另一帧里这段正文正好被悬浮物挡住（或已滚出画面）时没法按位移核对：不在画面顶部那一段（顶栏）就直接用，
                // 在的话和长图里已接好的同一行比
                guard usableRows.contains(oy), oy < other.sampler.height,
                      !overlays.contains(where: { $0.y.contains(oy) && $0.x.overlaps(hole.x) }) else {
                    return sy >= trusted || matchesCanvas(cy, sy, excluding: hole.x)
                }
                var samples = 0, off = 0
                for x in stride(from: hole.x.lowerBound, to: hole.x.upperBound, by: 2) {
                    samples += 1
                    if rgbDistance(samplePixel(source.sampler, x, sy), samplePixel(other.sampler, x, oy)) > 24 { off += 1 }
                }
                return off * 50 <= samples
            }
            var start = y.lowerBound
            while start < y.upperBound {
                let ok = clean(start)
                var end = start + 1
                while end < y.upperBound && clean(end) == ok { end += 1 }
                let piece = ScrollPixelRect(x: hole.x, y: start..<end)
                if ok { pieces.append((piece, start - top)) } else { remaining.append(piece) }
                start = end
            }
        }
        floatingHoles = remaining
        guard !pieces.isEmpty else { return }
        var stripTop = 0
        for i in strips.indices {
            let strip = strips[i], sh = strip.height, range = stripTop..<(stripTop + sh)
            defer { stripTop += sh }
            let mine = pieces.filter { $0.dest.y.overlaps(range) }
            guard !mine.isEmpty, let ctx = CGContext(
                data: nil, width: strip.width, height: sh, bitsPerComponent: 8, bytesPerRow: 0,
                space: Self.resolvedColorSpace(for: strip), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { continue }
            ctx.interpolationQuality = .none
            ctx.draw(strip, in: CGRect(x: 0, y: 0, width: strip.width, height: sh))
            for p in mine {
                let ys = p.dest.y.clamped(to: range)
                let srcY = p.srcY + (ys.lowerBound - p.dest.y.lowerBound)
                guard let src = frame.cropping(to: CGRect(x: p.dest.x.lowerBound, y: srcY, width: p.dest.x.count, height: ys.count)) else { continue }
                // CGContext 原点在左下角
                ctx.draw(src, in: CGRect(x: p.dest.x.lowerBound, y: stripTop + sh - ys.upperBound, width: p.dest.x.count, height: ys.count))
            }
            if let painted = ctx.makeImage() {
                strips[i] = painted
                previewStrips[i] = Self.makePreviewSlice(painted)
            }
        }
    }
}

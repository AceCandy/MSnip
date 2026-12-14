import CoreGraphics
import Foundation

/// 帧里或长图里的一块像素矩形（左上角原点）
typealias ScrollPixelRect = (x: Range<Int>, y: Range<Int>)

/// 盖在正文上、原地不动的悬浮物：回到顶部按钮、翻译悬浮球、客服气泡、停在画面中部的提示卡片。
/// 它在接缝附近时，每接一段都会把它一起接进长图，同一个按钮在长图里出现好几次。
/// 认法：两帧同一位置的像素一样、又有边（不是纯底色或平滑渐变），而按位移对应的正文位置上像素不同——正文滚走了，它没走。
/// 侧栏、固定背景这类又高又大的静止区域另有处理（ScrollSidePanels、对齐时去掉每行的底色），这里只认小块
enum ScrollFloatingOverlays {
    /// anchor 第 y + dy 行就是 current 第 y 行。rows 是正文行（不含固定顶栏、底栏），columns 是正文列（不含侧栏）
    static func detect(anchor: ScrollFrameDigest, current: ScrollFrameDigest, dy: Int, rows: Range<Int>, columns: Range<Int>,
                       forSeam: Bool = false) -> [ScrollPixelRect] {
        let w = current.image.width, h = min(current.sampler.height, anchor.sampler.height, current.rows.count, anchor.rows.count)
        let x0 = max(0, columns.lowerBound), x1 = min(columns.upperBound, w - ScrollFrameDigest.scrollerZoneWidth(forWidth: w))
        let top = max(0, rows.lowerBound), bottom = min(h, rows.upperBound)
        guard dy != 0, anchor.image.width == w, x1 - x0 >= 32, bottom - top >= 32 else { return [] }
        let cell = max(4, w / 128), cols = (x1 - x0 + cell - 1) / cell, cellRows = (h + cell - 1) / cell
        var seeds = [UInt8](repeating: 0, count: cols * cellRows)
        var found = false
        // 行特征的 16 个分区在横向上的位置（与 ScrollFrameDigest 采样一致）
        let sx0 = min(4, w / 16), span = max(16, max(sx0 + 16, w - ScrollFrameDigest.scrollerZoneWidth(forWidth: w)) - sx0)
        var probes = [[(x: Int, col: Int)]](repeating: [], count: 16)
        for x in stride(from: x0 + 2, to: x1 - 2, by: 2) {
            probes[min(15, max(0, (x - sx0) * 16 / span))].append((x, (x - x0) / cell))
        }
        for y in top..<bottom {
            let down = y + dy >= top && y + dy < bottom, up = y - dy >= top && y - dy < bottom
            guard down || up else { continue }
            // 绝大多数行整行都跟着正文走，不用逐像素看；有变化的行也只看变了的分区（左右各多看一个分区）
            var changed: UInt16 = 0
            if down { changed |= current.rows[y].changedBands(to: anchor.rows[y + dy], threshold: 6) }
            if up { changed |= anchor.rows[y].changedBands(to: current.rows[y - dy], threshold: 6) }
            guard changed != 0 else { continue }
            changed |= (changed << 1) | (changed >> 1)
            let base = (y / cell) * cols
            for band in 0..<16 where changed & (1 << band) != 0 {
                for (x, column) in probes[band] where seeds[base + column] < 2 {
                    let c = samplePixel(current.sampler, x, y)
                    guard rgbDistance(c, samplePixel(anchor.sampler, x, y)) <= 12 else { continue }
                    if down && rgbDistance(c, samplePixel(anchor.sampler, x, y + dy)) <= 36 { continue }
                    if up && rgbDistance(c, samplePixel(current.sampler, x, y - dy)) <= 36 { continue }
                    // 换用另一帧的整行前，旧帧相同位置也须有边，按钮外的正文可变色。
                    func edge(_ x: Int, _ y: Int) -> Bool {
                        let neighbor = samplePixel(current.sampler, x, y)
                        return rgbDistance(c, neighbor) > 60 && (!forSeam || rgbDistance(c, samplePixel(anchor.sampler, x, y)) > 60)
                    }
                    guard edge(x + 2, y) || edge(x - 2, y) || (y + 2 < h && edge(x, y + 2)) || (y >= 2 && edge(x, y - 2)) else { continue }
                    // 定位时排除可疑遮挡，换行还须有相邻行在原位，防止动画中偶然同色的点切开整行。
                    if forSeam {
                        func still(_ row: Int) -> Bool {
                            (top..<bottom).contains(row) && rgbDistance(samplePixel(current.sampler, x, row), samplePixel(anchor.sampler, x, row)) <= 12
                        }
                        if !still(y - 1) && !still(y + 1) { continue }
                    }
                    seeds[base + column] += 1
                    found = true
                }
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
        return parts.compactMap { p in
            // 顶部五分之一里单独的字往往属于毛玻璃顶栏。按钮可以跨着这条线：最上面的格允许跨一格，
            // 但框的中心必须落在可信区域。认出后避开整块轮廓，以免把按钮上沿当成干净正文。
            let trusted = max(top, h / 5)
            guard p.cells >= 3, (p.r0 + 1) * cell >= trusted, (p.r0 + p.r1 + 1) * cell >= 2 * trusted,
                  (p.r1 - p.r0 + 1) * cell <= maxH, (p.c1 - p.c0 + 1) * cell <= maxW else { return nil }
            // 同几列里一块块静止的内容加起来很高时是侧栏（一条条目录）或固定背景，不是悬浮物。零星几格（被悬浮物挡住的正文
            // 碰巧和别处一样）不算
            var stacked = 0
            for other in parts where other.cells >= 3 && other.c0 <= p.c1 && other.c1 >= p.c0 {
                stacked += (other.r1 - other.r0 + 1) * cell
            }
            guard stacked <= maxH else { return nil }
            // 图标在边缘被截断时，强轮廓只剩一小块。留足阴影的位置，仍由另一帧的正文逐行核准。
            let clipped = p.c0 == 0 || p.c1 == cols - 1
            let margin = clipped ? cell * 3 : max(4, w / 64)
            // 贴着右缘滚动条区的一直补到右边缘（检测时避开了滑块，悬浮按钮可能有一截伸进去）
            let right = x0 + (p.c1 + 1) * cell + margin
            let rx = max(x0, x0 + p.c0 * cell - margin)..<(right >= x1 ? min(w, columns.upperBound) : right)
            let ry = max(top, p.r0 * cell - margin)..<min(bottom, (p.r1 + 1) * cell + margin)
            return rx.isEmpty || ry.isEmpty ? nil : ScrollPixelRect(x: rx, y: ry)
        }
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
}

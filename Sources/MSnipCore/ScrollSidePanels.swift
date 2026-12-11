import CoreGraphics
import Foundation

/// 不随正文滚动的左右侧栏：固定的目录栏，或自己滚动、高亮当前章节的目录（GitHub Releases 页的「On this page」）。
/// 拼接时每接一段新内容都会复制整行宽度，侧栏照搬的话，同一截侧栏会被一次次接上、错位叠字。
/// 认出侧栏后，长图里只保留发现它时那一帧里的样子，再往下按这几列各自最多的颜色（侧栏底色、分隔线）补齐
struct ScrollSidePanels {
    /// 左侧栏占 `0..<left`；右侧栏占 `rightStart..<width`（含右缘滚动条区），没有时为 width
    private(set) var left: Int
    private(set) var rightStart: Int
    let width: Int
    /// 发现侧栏时的锚点帧：它的第 0 行对应长图第 anchorTop 行，前 anchorRows 行（不含底栏）沿用原样。
    /// 长图从 paintTop 起按侧栏规则绘制；再往上的行在侧栏出现前就接好了（那时它可能还跟着正文走），不动。
    /// 锚点帧不是首帧时，它最上面的固定顶栏盖着的是早先接好的正文，跳过这几行，免得把顶栏画进正文
    private(set) var anchorTop: Int
    private(set) var anchorRows: Int
    private(set) var paintTop: Int
    /// 确认侧栏的那一帧在长图里的第 0 行。按首帧对齐时锚点挪到吸顶前的位置，
    /// 从吸顶到确认这几帧侧栏原地不动，可补画的范围一直延到这一帧
    let confirmedTop: Int
    /// 尾段最下面这几行是固定底栏，不动
    let bottomFixed: Int
    /// 侧栏几列重新跟着正文走（到了页尾，侧栏被全宽的页脚顶上去）后接上的行照常保留，不再补画
    var endY = Int.max
    /// 行特征里落在侧栏上的分区。之后对齐位移只看正文分区：侧栏被页脚顶走、或自己滚动跟随当前章节时，
    /// 它的位移和正文不同，混在一起会对出错误的位移
    private(set) var bandMask: UInt16
    private var leftImage: CGImage?, rightImage: CGImage?
    private var leftFill: CGImage?, rightFill: CGImage?

    /// 用锚点帧建出侧栏：截下两侧原样，再按每列最多的颜色做一行补齐用的颜色
    init?(left: Int, rightStart: Int, anchor: ScrollFrameDigest, anchorTop: Int, topFixed: Int, bottomFixed: Int,
          beforeSticking: ScrollFrameDigest? = nil, firstBottom: Int? = nil, confirmedTop: Int? = nil) {
        let img = anchor.image, w = img.width, h = img.height
        guard left > 0 || rightStart < w else { return nil }
        self.left = left; self.rightStart = rightStart; self.width = w
        self.anchorTop = anchorTop; self.anchorRows = max(0, h - bottomFixed)
        self.confirmedTop = max(anchorTop, confirmedTop ?? anchorTop)
        paintTop = self.anchorTop == 0 ? 0 : self.anchorTop + min(topFixed, anchorRows)
        self.bottomFixed = bottomFixed
        bandMask = ScrollStaticMask.sampledBands(width: w, in: 0..<left) | ScrollStaticMask.sampledBands(width: w, in: rightStart..<w)
        let rows = 0..<max(1, h - bottomFixed)
        leftFill = left > 0 ? Self.columnFill(anchor, columns: 0..<left, rows: rows) : nil
        rightFill = rightStart < w ? Self.columnFill(anchor, columns: rightStart..<w, rows: rows) : nil
        // 吸顶时浏览器可能把侧栏移到半像素位置，细分隔线或文字抗锯齿也会改变。
        // 首帧已拍到的页头和侧栏交界沿用首帧的原像素，只从吸顶后的帧取当时还没露出来的行。
        func sideImage(x: Int, width: Int, fill: CGImage?) -> CGImage? {
            guard width > 0 else { return nil }
            let rect = CGRect(x: x, y: 0, width: width, height: h)
            let originalEnd = min(h - bottomFixed, h - (firstBottom ?? bottomFixed) - anchorTop)
            guard let first = beforeSticking, anchorTop > 0, originalEnd > topFixed,
                  let base = img.cropping(to: rect),
                  let ctx = CGContext(data: nil, width: width, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: ScrollStripCanvas.resolvedColorSpace(for: img), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return ScrollStripCanvas.detachCopy(img, rect: rect) }
            let count = originalEnd - topFixed
            ctx.interpolationQuality = .none
            ctx.draw(base, in: CGRect(x: 0, y: 0, width: width, height: h))
            if let original = first.image.cropping(to: CGRect(x: x, y: anchorTop + topFixed, width: width, height: count)) {
                ctx.draw(original, in: CGRect(x: 0, y: h - topFixed - count, width: width, height: count))
            }
            // 首帧没拍到的这截随侧栏挪到吸顶处。其中和首帧同一视口位置相同的（右下角的悬浮按钮、固定的提示框）
            // 不属于侧栏，首帧那一屏已经留了一份，按列补底色
            if let fill {
                let rects = Self.overlay(anchor, first, fill: fill, x: x, width: width, rows: originalEnd..<(h - bottomFixed), shift: anchorTop)
                if !rects.isEmpty {
                    ctx.saveGState(); ctx.clip(to: rects)
                    ctx.draw(fill, in: CGRect(x: 0, y: 0, width: width, height: h))
                    ctx.restoreGState()
                }
            }
            return ctx.makeImage()
        }
        leftImage = sideImage(x: 0, width: left, fill: leftFill)
        rightImage = sideImage(x: rightStart, width: w - rightStart, fill: rightFill)
    }

    /// 两帧同一视口位置成片相同、颜色又不同于这一列底色的笔画，连同外围 2 像素，按侧栏图的坐标给出。
    /// 首帧这里若正是吸顶前的侧栏（等于锚点帧上移 shift 行处），是等距的目录项碰巧对上，不算；
    /// 文字抗锯齿碰巧相同的零星像素和大片底色也不算
    private static func overlay(_ anchor: ScrollFrameDigest, _ first: ScrollFrameDigest, fill: CGImage,
                                x: Int, width: Int, rows: Range<Int>, shift: Int) -> [CGRect] {
        let n = rows.count, h = anchor.sampler.height, fills = PixelSampler(cgImage: fill)
        guard width > 2, n > 2 else { return [] }
        func morph(_ m: [Bool], radius: Int, erode: Bool) -> [Bool] {
            var across = m, out = m
            for r in 0..<n {
                for c in 0..<width {
                    let ks = max(0, c - radius)...min(width - 1, c + radius)
                    across[r * width + c] = erode ? ks.allSatisfy { m[r * width + $0] } : ks.contains { m[r * width + $0] }
                }
            }
            for r in 0..<n {
                let ks = max(0, r - radius)...min(n - 1, r + radius)
                for c in 0..<width { out[r * width + c] = erode ? ks.allSatisfy { across[$0 * width + c] } : ks.contains { across[$0 * width + c] } }
            }
            return out
        }
        var same = [Bool](repeating: false, count: n * width)
        for r in 0..<n {
            let y = rows.lowerBound + r, aligned = y - shift
            for c in 0..<width {
                let p = samplePixel(first.sampler, x + c, y)
                same[r * width + c] = samplePixel(anchor.sampler, x + c, y) == p && !(aligned >= 0 && samplePixel(anchor.sampler, x + c, aligned) == p)
            }
        }
        let solid = morph(morph(same, radius: 1, erode: true), radius: 1, erode: false)
        var ink = solid
        for i in ink.indices where solid[i] {
            let (r, g, b) = samplePixel(anchor.sampler, x + i % width, rows.lowerBound + i / width), (fr, fg, fb) = samplePixel(fills, i % width, 0)
            ink[i] = abs(r - fr) + abs(g - fg) + abs(b - fb) > 24
        }
        let mask = zip(morph(ink, radius: 2, erode: false), solid).map { $0 && $1 }
        var rects: [CGRect] = [], open: [Range<Int>] = [], openTop = 0
        func close(_ end: Int) {
            rects += open.map { CGRect(x: $0.lowerBound, y: h - rows.lowerBound - end, width: $0.count, height: end - openTop) }
        }
        for r in 0...n {
            var runs: [Range<Int>] = [], start: Int?
            for c in 0...width where r < n {
                let hit = c < width && mask[r * width + c]
                if hit, start == nil { start = c }
                if !hit, let s = start { runs.append(s..<c); start = nil }
            }
            if runs != open { close(r); open = runs; openTop = r }
        }
        return rects
    }

    /// 每列取出现最多的颜色，从锚点帧复制原像素。平票优先沿用相邻列的底色，再取最先出现的众数。
    private static func columnFill(_ frame: ScrollFrameDigest, columns: Range<Int>, rows: Range<Int>) -> CGImage? {
        let s = frame.sampler
        guard let ctx = CGContext(data: nil, width: columns.count, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: ScrollStripCanvas.resolvedColorSpace(for: frame.image),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        var counts: [Int: Int] = [:], adjacentColor = -1
        func color(_ x: Int, _ y: Int) -> Int {
            let (r, g, b) = samplePixel(s, x, y)
            return (r << 16) | (g << 8) | b
        }
        func fillRow(_ x: Int) -> Int {
            counts.removeAll(keepingCapacity: true)
            var most = 0
            for y in rows {
                let key = color(x, y), n = counts[key, default: 0] + 1
                counts[key] = n
                if n > rows.count / 2 { adjacentColor = key; return y }
                most = max(most, n)
            }
            // 笔画、底色和卡片可能都不过半。只从实际出现次数最多的颜色中选取。
            let preferAdjacent = counts[adjacentColor] == most
            for y in rows {
                let key = color(x, y)
                if preferAdjacent ? key == adjacentColor : counts[key] == most { adjacentColor = key; return y }
            }
            return rows.lowerBound
        }
        for x in columns {
            if let px = frame.image.cropping(to: CGRect(x: x, y: fillRow(x), width: 1, height: 1)) {
                ctx.draw(px, in: CGRect(x: x - columns.lowerBound, y: 0, width: 1, height: 1))
            }
        }
        return ctx.makeImage()
    }

    /// 往上滚过锚点帧以后，长图最上面一屏改用最上面那一帧的侧栏原样：从页面中间开始截、先滚到页顶再往下，
    /// 和从页顶开始截得到同一张图。补齐用的每列颜色沿用原锚点帧。只在渲染副本上换，检测与定位仍用原锚点
    func relocated(to frame: ScrollFrameDigest, anchorTop top: Int, topFixed: Int) -> ScrollSidePanels? {
        let img = frame.image, h = img.height
        guard img.width == width, top != 0 else { return nil }
        var moved = self
        moved.anchorTop = top
        moved.anchorRows = max(0, h - bottomFixed)
        moved.paintTop = top + min(topFixed, moved.anchorRows)
        moved.leftImage = left > 0 ? img.cropping(to: CGRect(x: 0, y: 0, width: left, height: h)) : nil
        moved.rightImage = rightStart < width ? img.cropping(to: CGRect(x: rightStart, y: 0, width: width - rightStart, height: h)) : nil
        return moved
    }

    /// 只留左侧或右侧的副本，没有这一侧时为 nil
    func only(left keepLeft: Bool) -> ScrollSidePanels? {
        guard keepLeft ? left > 0 : rightStart < width else { return nil }
        var side = self
        if keepLeft { side.rightStart = width; side.rightImage = nil; side.rightFill = nil }
        else { side.left = 0; side.leftImage = nil; side.leftFill = nil }
        side.bandMask = ScrollStaticMask.sampledBands(width: width, in: 0..<side.left) | ScrollStaticMask.sampledBands(width: width, in: side.rightStart..<width)
        return side
    }

    /// 只在渲染副本上裁固定侧栏。选区外跟着正文走的行仍能用于跨帧定位。
    mutating func limitToSelection(_ rows: Range<Int>) {
        anchorRows = min(anchorRows, rows.upperBound)
        paintTop = max(paintTop, anchorTop + rows.lowerBound)
    }

    /// 把条带两侧画成侧栏：长图第 y0 行起的 rows 行（默认整条）里，锚点帧范围内沿用锚点帧，往下用每列的颜色补齐
    func paint(_ strip: CGImage, atY y0: Int, rows: Int? = nil) -> CGImage {
        let w = strip.width, h = strip.height
        let end = min(y0 + min(h, max(0, rows ?? h)), endY)
        let from = max(y0, paintTop)
        guard w == width, from < end,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: ScrollStripCanvas.resolvedColorSpace(for: strip),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return strip }
        ctx.interpolationQuality = .none
        ctx.draw(strip, in: CGRect(x: 0, y: 0, width: w, height: h))
        let copyEnd = min(end, anchorTop + anchorRows)
        // 条带第 r 行（自上而下）在位图坐标里是 h - r - 1
        func place(_ image: CGImage?, fill: CGImage?, x: Int, width pw: Int) {
            guard pw > 0 else { return }
            if from < copyEnd, let image,
               let piece = image.cropping(to: CGRect(x: 0, y: from - anchorTop, width: pw, height: copyEnd - from)) {
                ctx.draw(piece, in: CGRect(x: x, y: h - (copyEnd - y0), width: pw, height: copyEnd - from))
            }
            let fillFrom = max(from, copyEnd)
            if fillFrom < end, let fill {
                ctx.draw(fill, in: CGRect(x: x, y: h - (end - y0), width: pw, height: end - fillFrom))
            }
        }
        place(leftImage, fill: leftFill, x: 0, width: left)
        place(rightImage, fill: rightFill, x: rightStart, width: width - rightStart)
        return ctx.makeImage() ?? strip
    }

    /// 首帧位于页面第 0 行。向上扩出的正文也能补底色，整张图只留下首帧那一份固定侧栏。
    func paintPage(_ strip: CGImage, at y: Int, body: Range<Int>, topFixed: Int) -> CGImage {
        let rows = (y..<(y + strip.height)).clamped(to: body)
        guard !rows.isEmpty else { return strip }
        let cut = anchorTop == 0 ? max(paintTop, topFixed) : paintTop
        let copyStart = max(rows.lowerBound, cut), copyEnd = min(rows.upperBound, endY)
        let fillEnd = anchorTop == 0 ? min(rows.upperBound, cut) : rows.lowerBound
        if y >= cut && rows.lowerBound == y { return paint(strip, atY: y, rows: rows.count) }
        guard fillEnd > rows.lowerBound || copyEnd > copyStart,
              let ctx = CGContext(data: nil, width: width, height: strip.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: ScrollStripCanvas.resolvedColorSpace(for: strip), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return strip }
        ctx.interpolationQuality = .none
        ctx.draw(strip, in: CGRect(x: 0, y: 0, width: width, height: strip.height))
        if copyEnd > copyStart, let cropped = strip.cropping(to: CGRect(x: 0, y: copyStart - y, width: width, height: copyEnd - copyStart)) {
            ctx.draw(paint(cropped, atY: copyStart), in: CGRect(x: 0, y: y + strip.height - copyEnd, width: width, height: copyEnd - copyStart))
        }
        if fillEnd > rows.lowerBound {
            for (x, fill) in [(0, leftFill), (rightStart, rightFill)] {
                if let fill { ctx.draw(fill, in: CGRect(x: x, y: y + strip.height - fillEnd, width: fill.width, height: fillEnd - rows.lowerBound)) }
            }
        }
        return ctx.makeImage() ?? strip
    }

    // MARK: - 检测

    /// 当前帧第 y 行就是锚点第 y + dy 行。逐分区看有字的行：错开 dy 对得上、原地对不上，是跟着正文走的行；
    /// 错开对不上，是不跟正文走的行（固定不动，或自己按别的步长滚）。两种都对得上的行（竖直的分隔线、
    /// 碰巧对齐的等距目录条目）说明不了什么，不计。正文分区多是前一种，侧栏分区几乎全是后一种。
    /// 从左右边缘往里找连续的侧栏分区（中间可夹说明不了什么的分区），碰到正文分区为止，再逐列找出两者之间留白的中线
    static func detect(anchor: ScrollFrameDigest, current: ScrollFrameDigest, dy: Int,
                       workTop: Int, workBottom: Int) -> Gaps? {
        let w = current.sampler.width, rowsEnd = workBottom - dy
        guard dy >= 2, rowsEnd - workTop >= 48, anchor.sampler.width == w, w >= 160 else { return nil }
        // 0 说明不了什么，1 正文，2 侧栏，-1 说不清（这时宁可不认）
        var kind = [Int](repeating: 0, count: 16)
        for b in 0..<16 {
            var moving = 0, fixed = 0, sampled = 0
            for y in stride(from: workTop, to: rowsEnd, by: 2) {
                sampled += 1
                let c = current.rows[y], a = anchor.rows[y + dy], same = anchor.rows[y]
                guard c.energy[b] >= 8 || a.energy[b] >= 8 else { continue }
                let shifted = abs(Int32(c.bands[b]) - Int32(a.bands[b])) + abs(Int32(c.chroma[b]) - Int32(a.chroma[b]))
                let still = abs(Int32(c.bands[b]) - Int32(same.bands[b])) + abs(Int32(c.chroma[b]) - Int32(same.chroma[b]))
                if shifted <= 4 { if still > 4 { moving += 1 } } else { fixed += 1 }
            }
            let informative = moving + fixed
            if informative * 25 < sampled { kind[b] = 0 }
            else if moving * 2 >= informative { kind[b] = 1 }
            else if fixed * 20 >= informative * 17 { kind[b] = 2 }
            else { kind[b] = -1 }
        }
        guard kind.contains(1) else { return nil }
        let x0 = min(4, w / 16), x1 = max(x0 + 16, w - ScrollFrameDigest.scrollerZoneWidth(forWidth: w))
        func bandStart(_ b: Int) -> Int { x0 + (x1 - x0) * b / 16 }

        func edgePanel(_ order: [Int]) -> (lastSide: Int, firstContent: Int)? {
            var lastSide: Int?
            for b in order {
                switch kind[b] {
                case 2: lastSide = b
                case 0: continue
                case 1: return lastSide.map { ($0, b) }
                default: return nil
                }
            }
            return nil
        }

        // 两帧都避开视口边缘：顶栏的几笔静止文字不能证明下面整列属于侧栏。
        // 重叠很小时每端最多让出四分之一。逐物理行看边缘，2× 图片相邻两行可能完全一样。
        let height = current.sampler.height
        let margin = min(height / 8, (rowsEnd - workTop) / 4)
        let samples = Array(max(workTop, margin)..<min(rowsEnd, height - dy - margin))
        /// 逐列判断，规则同分区：跟着正文走的行占一半以上为正文（1），不跟的占绝大多数为侧栏（2），否则 0
        func columnKind(_ x: Int) -> Int {
            let (moving, fixed) = motion(anchor: anchor, current: current, dy: dy, x: x, rows: samples)
            guard moving + fixed >= 3 else { return 0 }
            if moving * 2 >= moving + fixed { return 1 }
            return fixed * 20 >= (moving + fixed) * 17 ? 2 : 0
        }

        // 侧栏与正文之间的留白：边界取在其中任意一列都行，返回整段，由多次检测取交集
        var leftGap: ClosedRange<Int>?, rightGap: ClosedRange<Int>?
        if let p = edgePanel(Array(0..<16)) {
            // 侧栏最后一个分区起，到第一个正文分区结束，逐列找最右的侧栏列与其后第一个正文列
            let lo = bandStart(p.lastSide), hi = min(x1, bandStart(p.firstContent + 1))
            var lastSideX = lo - 1, firstContentX = bandStart(p.firstContent)
            for x in lo..<hi {
                let k = columnKind(x)
                if k == 1 { firstContentX = x; break }
                if k == 2 { lastSideX = x }
            }
            if lastSideX + 1 <= firstContentX { leftGap = (lastSideX + 1)...firstContentX }
        }
        if let p = edgePanel(Array((0..<16).reversed())) {
            let lo = bandStart(p.firstContent), hi = min(x1, bandStart(p.lastSide + 1))
            var firstSideX = hi, lastContentX = bandStart(p.firstContent + 1) - 1
            for x in stride(from: hi - 1, through: lo, by: -1) {
                let k = columnKind(x)
                if k == 1 { lastContentX = x; break }
                if k == 2 { firstSideX = x }
            }
            if lastContentX + 1 <= firstSideX { rightGap = (lastContentX + 1)...firstSideX }
        }
        guard leftGap != nil || rightGap != nil else { return nil }
        return Gaps(left: leftGap, right: rightGap)
    }

    /// 第 x 列在这些行里：错开 dy 对得上、原地对不上（跟着正文走）的行数，与错开对不上（不跟正文走）的行数。
    /// 只看上下有明显变化的像素（字的笔画、横线），竖线和大片底色两种对比都对得上，说明不了什么
    static func motion(anchor: ScrollFrameDigest, current: ScrollFrameDigest, dy: Int, x: Int, rows: [Int]) -> (moving: Int, fixed: Int) {
        var moving = 0, fixed = 0
        for y in rows where y + 1 < current.sampler.height && y + dy < anchor.sampler.height {
            let c = samplePixel(current.sampler, x, y)
            guard rgbDistance(c, samplePixel(current.sampler, x, y + 1)) > 40 else { continue }
            if rgbDistance(c, samplePixel(anchor.sampler, x, y + dy)) <= 24 {
                if rgbDistance(c, samplePixel(anchor.sampler, x, y)) > 24 { moving += 1 }
            } else {
                fixed += 1
            }
        }
        return (moving, fixed)
    }

    /// 侧栏几列这一步是否明显跟着正文走：固定侧栏到了容器底部被页脚顶上去，或者滚出了吸顶范围
    func followsContent(anchor: ScrollFrameDigest, current: ScrollFrameDigest, dy: Int, workTop: Int, workBottom: Int) -> Bool {
        guard dy >= 2, workBottom - dy - workTop >= 48 else { return false }
        let rows = Array(stride(from: workTop, to: workBottom - dy, by: 2))
        var moving = 0, fixed = 0
        let columns = Array(stride(from: 0, to: left, by: 2)) + Array(stride(from: rightStart, to: width - ScrollFrameDigest.scrollerZoneWidth(forWidth: width), by: 2))
        for x in columns {
            let m = Self.motion(anchor: anchor, current: current, dy: dy, x: x, rows: rows)
            moving += m.moving; fixed += m.fixed
        }
        return moving >= 24 && moving * 10 >= (moving + fixed) * 8
    }

    /// 左右两侧栏与正文之间的留白（没有侧栏的一侧为 nil）
    struct Gaps {
        var left: ClosedRange<Int>?
        var right: ClosedRange<Int>?

        /// 两次检测的同一侧都有（或都没有）侧栏，且留白有重叠，才算同一组侧栏
        func intersect(_ o: Gaps) -> Gaps? {
            func meet(_ a: ClosedRange<Int>?, _ b: ClosedRange<Int>?) -> ClosedRange<Int>?? {
                switch (a, b) {
                case (nil, nil): return .some(nil)
                case let (a?, b?) where a.overlaps(b): return max(a.lowerBound, b.lowerBound)...min(a.upperBound, b.upperBound)
                default: return nil
                }
            }
            guard let l = meet(left, o.left), let r = meet(right, o.right) else { return nil }
            return Gaps(left: l, right: r)
        }

        /// 边界取留白的中线；侧栏不会比正文还宽：任何一侧超过四成、或两侧之间不足三成就不认
        func boundaries(width w: Int, protecting columns: Set<Int> = []) -> (left: Int, rightStart: Int)? {
            // 只在共同的留白内收紧边界。目录内部等距排列的笔画也可能碰巧对齐，不能拿来切开已确认的目录。
            var left = self.left.map { ($0.lowerBound + $0.upperBound) / 2 } ?? 0
            var rightStart = right.map { ($0.lowerBound + $0.upperBound + 1) / 2 } ?? w
            for x in columns {
                if let gap = self.left, gap.contains(x) { left = min(left, x) }
                if let gap = right, gap.contains(x), x < gap.upperBound { rightStart = max(rightStart, x + 1) }
            }
            guard left > 0 || rightStart < w, left <= w * 2 / 5, w - rightStart <= w * 2 / 5,
                  rightStart - left >= w * 3 / 10 else { return nil }
            return (left, rightStart)
        }
    }
}

/// 侧栏要连续两次检测到同一位置才确认；确认时沿用第一次的锚点帧，并把这期间接上的条带补画。
/// 候选只记留白和那一帧，确认时才截图、算补齐颜色，检测结果来回变时不做重活
struct ScrollSidePanelTracker {
    private(set) var locked: ScrollSidePanels?
    /// 页面画布按侧使用的侧栏，每个只有一侧，按确认先后排列，后确认的画在上面。首次确认时可能只认出一侧
    /// （另一侧的目录还在页头下面，或高亮正在换行），也可能把右缘的悬浮按钮认成一条窄侧栏。
    /// 之后确认到新的一侧、或同侧更宽的侧栏，追加一个用它自己锚点帧的侧栏；先前的照旧补画已经核实的行
    private(set) var sides: [ScrollSidePanels] = []
    /// 各侧确认时侧栏与正文之间的留白。边界取留白中线，同一侧栏随可见正文的行宽会落在留白内不同位置
    private var sideGaps = ScrollSidePanels.Gaps()
    private typealias Candidate = (gaps: ScrollSidePanels.Gaps, phase: PhaseEvidence, anchor: ScrollFrameDigest,
                                   anchorTop: Int, topFixed: Int, bottomFixed: Int, visibleBottom: Int)
    private var candidate: Candidate?

    /// 目录旁的点线可能在连续几个偶数步长里既原地对齐，也按正文位移对齐。即使只有一列，
    /// 把它按列众数覆盖也会抹掉正文。逐列保留这种歧义，和已明确跟着正文走的列分开。
    private struct PhaseEvidence {
        let odd: Bool
        var alias: Set<Int> = [], moving: Set<Int> = []

        init(_ a: ScrollFrameDigest, _ b: ScrollFrameDigest, dy: Int, rows: Range<Int>, gaps: ScrollSidePanels.Gaps) {
            odd = !dy.isMultiple(of: 2)
            for gap in [gaps.left, gaps.right].compactMap({ $0 }) {
                for x in gap.lowerBound..<gap.upperBound {
                    var edges = 0, shifted = 0, still = 0
                    for y in rows.dropLast() {
                        let p = samplePixel(b.sampler, x, y), q = samplePixel(b.sampler, x, y + 1)
                        guard rgbDistance(p, q) > 40 else { continue }
                        edges += 1
                        // 边的两个像素都得相符。只比较一侧会把笔画边缘和一片同色底误判为同相位。
                        func matches(at r: Int) -> Bool {
                            rgbDistance(p, samplePixel(a.sampler, x, r)) <= 12 && rgbDistance(q, samplePixel(a.sampler, x, r + 1)) <= 12
                        }
                        if matches(at: y + dy) { shifted += 1 }
                        if matches(at: y) { still += 1 }
                    }
                    guard edges >= 4, shifted * 100 >= edges * 96 else { continue }
                    if still * 100 >= edges * 96 { alias.insert(x) } else { moving.insert(x) }
                }
            }
        }

        func protectedColumns(with other: Self) -> Set<Int> {
            // 同奇偶的两次观测不能给周期列解围。换了奇偶，仍两种解释都成立的列也继续留给正文。
            let uncertain = odd == other.odd ? alias.union(other.alias) : alias.intersection(other.alias)
            return uncertain.union(moving).union(other.moving)
        }
    }

    mutating func reset() { locked = nil; sides = []; sideGaps = .init(); candidate = nil }

    /// 已确认侧栏后，侧栏几列明显跟着正文走时，从长图第 y 行起不再补画
    mutating func noteFollowing(anchor: ScrollFrameDigest, current: ScrollFrameDigest, dy: Int, workTop: Int, workBottom: Int, at y: Int) {
        guard let p = locked, p.endY == .max,
              p.followsContent(anchor: anchor, current: current, dy: dy, workTop: workTop, workBottom: workBottom) else { return }
        locked?.endY = y
    }

    private static func panelColumns(width: Int, left: Int, rightStart: Int, step: Int) -> [Int] {
        let end = width - ScrollFrameDigest.scrollerZoneWidth(forWidth: width)
        return Array(stride(from: 0, to: left, by: step)) + Array(stride(from: rightStart, to: end, by: step))
    }

    /// 两帧侧栏几列在这些行里原地没动：有笔画的像素八成五以上在同一位置不变。
    private static func panelUnchanged(_ a: ScrollFrameDigest, _ b: ScrollFrameDigest, left: Int, rightStart: Int, rows: Range<Int>, visibleTop: Int = 0) -> Bool {
        inkStaysPut(a, b, columns: panelColumns(width: a.sampler.width, left: left, rightStart: rightStart, step: 2), rows: rows, visibleTop: visibleTop)
    }

    private static func inkStaysPut(_ a: ScrollFrameDigest, _ b: ScrollFrameDigest, columns: [Int], rows: Range<Int>, visibleTop: Int = 0, minimumInk: Int = 12) -> Bool {
        let w = a.sampler.width, h = a.sampler.height
        guard b.sampler.width == w, b.sampler.height == h, rows.count >= 16 else { return false }
        var textured = 0, same = 0, bodySame = 0
        for y in stride(from: rows.lowerBound, to: min(rows.upperBound, h - 1), by: 2) {
            for x in columns {
                let pa = samplePixel(a.sampler, x, y), pb = samplePixel(b.sampler, x, y)
                guard rgbDistance(pa, samplePixel(a.sampler, x, y + 1)) > 40
                        || rgbDistance(pb, samplePixel(b.sampler, x, y + 1)) > 40 else { continue }
                textured += 1
                if rgbDistance(pa, pb) <= 12 {
                    same += 1
                    if y >= visibleTop { bodySame += 1 }
                }
            }
        }
        return textured >= minimumInk && same * 100 >= textured * 85 && (visibleTop <= rows.lowerBound || bodySame >= 12)
    }

    /// 每个置位对应一处有垂直边缘的采样点。首帧的同一行会和很多候选位置相比，只需判断一次纹理。
    private static func edgeBits(_ s: PixelSampler, rows: Range<Int>, step: Int, columns: [Int], words: Int) -> [UInt64] {
        var bits = [UInt64](repeating: 0, count: words * s.height)
        for y in stride(from: rows.lowerBound, to: rows.upperBound, by: step) {
            for (col, x) in columns.enumerated() where rgbDistance(samplePixel(s, x, y), samplePixel(s, x, y + 1)) > 40 {
                bits[y * words + col / 64] |= UInt64(1) << (col % 64)
            }
        }
        return bits
    }

    /// 吸顶前后的侧栏都可能露出不同的字。每个位移只比较两帧笔画的并集，仍按原来的采样间距和像素阈值计数。
    private static func firstFrameShift(first: ScrollFrameDigest, anchor: ScrollFrameDigest, spans: [Range<Int>],
                                        rows: Range<Int>, firstEnd: Int, maxShift: Int) -> Int? {
        let a = first.sampler, b = anchor.sampler, w = a.width, h = a.height
        guard w == b.width, h == b.height else { return nil }
        let start = rows.lowerBound, stop = min(firstEnd, rows.upperBound)
        guard stop >= start + 32 else { return nil }
        let end = w - ScrollFrameDigest.scrollerZoneWidth(forWidth: w)
        func sampled(_ step: Int) -> [Int] { spans.flatMap { stride(from: $0.lowerBound, to: min($0.upperBound, end), by: step) } }
        if inkStaysPut(first, anchor, columns: sampled(2), rows: start..<stop) { return 0 }
        let limit = min(maxShift, firstEnd - start - 32)
        guard limit > 0 else { return nil }
        let step = 4, columns = sampled(4)
        let words = (columns.count + 63) / 64
        let before = edgeBits(a, rows: start..<min(firstEnd, h - 1), step: 1, columns: columns, words: words)
        let after = edgeBits(b, rows: start..<min(rows.upperBound, h - 1), step: step, columns: columns, words: words)
        // 两帧同一视口位置相同的笔画是盖在侧栏上的悬浮按钮或提示框，不跟着侧栏吸顶，不算证据
        var stay = [UInt64](repeating: 0, count: words * h)
        for y in start..<min(firstEnd, h - 1) {
            for (col, x) in columns.enumerated() where rgbDistance(samplePixel(a, x, y), samplePixel(b, x, y)) <= 12
                && rgbDistance(samplePixel(a, x, y + 1), samplePixel(b, x, y + 1)) <= 12 {
                stay[y * words + col / 64] |= UInt64(1) << (col % 64)
            }
        }
        var best: (shift: Int, ratio: Double)?, byRows: (shift: Int, rows: Int, ambiguous: Bool)?
        for shift in 1...limit {
            var textured = 0, same = 0, inkRows = 0, matchedRows = 0
            let end = min(rows.upperBound, min(firstEnd, h - 1) - shift)
            for y in stride(from: start, to: end, by: step) {
                var rowInk = 0, rowSame = 0
                for word in 0..<words {
                    var ink = (before[(y + shift) * words + word] | after[y * words + word])
                        & ~(stay[y * words + word] | stay[(y + shift) * words + word])
                    rowInk += ink.nonzeroBitCount
                    while ink != 0 {
                        let x = columns[word * 64 + ink.trailingZeroBitCount]
                        // 两帧只有边缘一侧的底色相同，不能证明笔画一起移动。
                        if rgbDistance(samplePixel(a, x, y + shift), samplePixel(b, x, y)) <= 12,
                           rgbDistance(samplePixel(a, x, y + shift + 1), samplePixel(b, x, y + 1)) <= 12 {
                            rowSame += 1
                        }
                        ink &= ink - 1
                    }
                }
                textured += rowInk; same += rowSame
                if rowInk >= 4 { inkRows += 1; if rowSame * 100 >= rowInk * 85 { matchedRows += 1 } }
            }
            // 吸顶后顶栏可能多出一条下沿，首帧里侧栏上方也可能有横贯的分隔线。一条线就占上百个采样点，
            // 按点数比会盖过整段侧栏的字。点数比不过时逐行表决，每行一票；相隔几行的另一个位移也过就说不清
            if inkRows >= 8, matchedRows * 100 >= inkRows * 85 {
                if let r = byRows, abs(r.shift - shift) > 4 { byRows?.ambiguous = true }
                if matchedRows > byRows?.rows ?? 0 { byRows = (shift, matchedRows, byRows?.ambiguous ?? false) }
            }
            guard textured >= 12, same * 100 >= textured * 85 else { continue }
            if same == textured { return shift }
            let ratio = Double(same) / Double(textured)
            if ratio > best?.ratio ?? 0 { best = (shift, ratio) }
        }
        return best?.shift ?? byRows.flatMap { $0.ambiguous ? nil : $0.shift }
    }

    /// 撤回到长图第 y 行：退到侧栏锚点帧之前就重新检测，退到停止补画之前就恢复补画
    mutating func rewind(to y: Int) {
        candidate = nil
        guard let p = locked else { return }
        if y <= p.anchorTop { locked = nil; sides = [] } else if p.endY > y { locked?.endY = .max }
    }

    /// 返回新确认的侧栏（只在确认的那一次返回）。`first` 是开始截图的那一帧，在长图里从第 0 行起
    mutating func observe(anchor: ScrollFrameDigest, current: ScrollFrameDigest, first: ScrollFrameDigest?, dy: Int,
                          workTop: Int, workBottom: Int, anchorTop: Int, bottomFixed: Int, visibleTop: Int = 0, visibleBottom: Int? = nil) -> ScrollSidePanels? {
        guard locked == nil,
              let (b, gaps, c) = confirm(anchor: anchor, current: current, dy: dy, workTop: workTop, workBottom: workBottom, anchorTop: anchorTop,
                                         bottomFixed: bottomFixed, visibleTop: visibleTop, visibleBottom: visibleBottom) else { return nil }
        // 侧栏从开始截图起就没动过时，直接用首帧，从长图开头补画：否则首帧那一段和锚点帧之间会重复一截侧栏。
        // 侧栏在页头下面、滚过页头才吸顶时，按它在首帧里的位置对齐锚点帧，和开头已接好的那截侧栏无缝接上
        // 锚点帧可能比首帧多出贴底的提示条。分别裁两帧的可见行，避免把提示条贴到侧栏中段。
        let h = c.anchor.sampler.height
        let rows = c.topFixed..<max(c.topFixed, h - c.visibleBottom)
        // 向上扩展时锚点可以在第 0 行之前。仍在原位的目录取首帧的样子（包括当时高亮的章节）。
        // 只有向下越过页头才搜索正向偏移；负坐标的目录若与首帧不同，就留在它真正出现的位置。
        let shift = c.anchorTop != 0 ? first.flatMap {
            Self.firstFrameShift(first: $0, anchor: c.anchor, spans: [0..<b.left, b.rightStart..<c.anchor.sampler.width], rows: rows,
                                 firstEnd: h - c.bottomFixed, maxShift: max(0, c.anchorTop))
        } : nil
        if shift == 0, let first {
            locked = ScrollSidePanels(left: b.left, rightStart: b.rightStart, anchor: first, anchorTop: 0,
                                      topFixed: c.topFixed, bottomFixed: c.bottomFixed)
        } else {
            locked = ScrollSidePanels(left: b.left, rightStart: b.rightStart, anchor: c.anchor, anchorTop: shift ?? c.anchorTop,
                                      topFixed: c.topFixed, bottomFixed: c.visibleBottom, beforeSticking: shift == nil ? nil : first,
                                      firstBottom: c.bottomFixed, confirmedTop: c.anchorTop)
        }
        sides = [true, false].compactMap { locked?.only(left: $0) }
        sideGaps = gaps
        return locked
    }

    /// 已确认侧栏后继续检测，确认到新的一侧或同侧更宽的侧栏时追加。这一侧多半在首帧的页头下面跟着正文走过一段，
    /// 同样按它在首帧里的位置对齐锚点帧；对不上时从这次的锚点帧起补画
    mutating func widen(anchor: ScrollFrameDigest, current: ScrollFrameDigest, first: ScrollFrameDigest?, dy: Int, workTop: Int, workBottom: Int,
                        anchorTop: Int, bottomFixed: Int, visibleTop: Int = 0, visibleBottom: Int? = nil) {
        guard locked != nil,
              let (b, gaps, c) = confirm(anchor: anchor, current: current, dy: dy, workTop: workTop, workBottom: workBottom, anchorTop: anchorTop,
                                         bottomFixed: bottomFixed, visibleTop: visibleTop, visibleBottom: visibleBottom) else { return }
        // 新的留白要整段落在原留白靠正文一侧，多出来的列里还要有原地不动的笔画：
        // 留白随可见正文的行宽变化，只是估到了正文和侧栏之间空白的另一头，不算更宽
        let w = c.anchor.sampler.width, end = w - ScrollFrameDigest.scrollerZoneWidth(forWidth: w)
        let left = sides.map(\.left).max() ?? 0, rightStart = min(end, sides.map(\.rightStart).min() ?? w)
        // 中途出现的通栏底部横幅也原地不动，不能给侧栏作证
        let rows = workTop..<min(workBottom, anchor.sampler.height - (visibleBottom ?? 0))
        func gained(_ columns: Range<Int>) -> Bool {
            !columns.isEmpty && Self.inkStaysPut(anchor, current, columns: Array(stride(from: columns.lowerBound, to: columns.upperBound, by: 2)),
                                                 rows: rows, visibleTop: visibleTop, minimumInk: 96)
        }
        let wider = (left: b.left > 0 && gaps.left.map { new in sideGaps.left.map { new.lowerBound > $0.upperBound } ?? true } == true
                        && gained(left..<b.left),
                     right: b.rightStart < w && gaps.right.map { new in sideGaps.right.map { new.upperBound < $0.lowerBound } ?? true } == true
                        && gained(b.rightStart..<rightStart))
        let h = c.anchor.sampler.height
        for onLeft in [true, false] where onLeft ? wider.left : wider.right {
            // 两侧分开对齐，各自吸顶的时机不同，中途弹出的提示也只盖住一侧。
            // 只比新加的列：先前认出的窄列（例如右缘的悬浮按钮）一直原地不动，混进来就对不上
            let shift = c.anchorTop > 0 ? first.flatMap {
                Self.firstFrameShift(first: $0, anchor: c.anchor, spans: [onLeft ? left..<b.left : b.rightStart..<rightStart],
                                     rows: c.topFixed..<max(c.topFixed, h - c.visibleBottom), firstEnd: h - c.bottomFixed, maxShift: c.anchorTop)
            }.flatMap { $0 > 0 ? $0 : nil } : nil
            guard let panel = ScrollSidePanels(left: onLeft ? b.left : 0, rightStart: onLeft ? w : b.rightStart, anchor: c.anchor,
                                               anchorTop: shift ?? c.anchorTop, topFixed: c.topFixed, bottomFixed: c.visibleBottom,
                                               beforeSticking: shift == nil ? nil : first, firstBottom: c.bottomFixed, confirmedTop: c.anchorTop) else { continue }
            sides.append(panel)
            if onLeft { sideGaps.left = gaps.left } else { sideGaps.right = gaps.right }
        }
    }

    /// 侧栏要连续两次检测到同一位置才确认，返回确认的边界、两次共同的留白与第一次的那一帧
    private mutating func confirm(anchor: ScrollFrameDigest, current: ScrollFrameDigest, dy: Int, workTop: Int, workBottom: Int, anchorTop: Int,
                                  bottomFixed: Int, visibleTop: Int, visibleBottom: Int?) -> ((left: Int, rightStart: Int), ScrollSidePanels.Gaps, Candidate)? {
        let w = anchor.sampler.width
        // 侧栏那几列还得在两帧里原地不动：刚滚到吸顶位置、或目录自己滚了一下的那一步，侧栏既不跟正文走也不是固定的，
        // 这时认出的边界和锚点帧里侧栏的位置都不可靠，跳过这一步
        guard let found = ScrollSidePanels.detect(anchor: anchor, current: current, dy: dy, workTop: workTop, workBottom: workBottom),
              let edges = found.boundaries(width: w),
              // 中途露出的顶栏按钮不能给下面整列作证。目录的取景边界仍按原来的会话范围。
              Self.panelUnchanged(anchor, current, left: edges.left, rightStart: edges.rightStart, rows: workTop..<workBottom, visibleTop: visibleTop) else {
            candidate = nil
            return nil
        }
        // 留白随当前可见正文的行宽变化，取两次的交集，边界落在交集中线
        let phase = PhaseEvidence(anchor, current, dy: dy, rows: workTop..<(workBottom - dy), gaps: found)
        if let c = candidate, let both = c.gaps.intersect(found),
           let b = both.boundaries(width: w, protecting: c.phase.protectedColumns(with: phase)) {
            candidate = nil
            return (b, both, c)
        }
        let observed = max(bottomFixed, visibleBottom ?? bottomFixed)
        candidate = (found, phase, anchor, anchorTop, workTop, bottomFixed, observed)
        return nil
    }
}

extension ScrollStripCanvas {
    /// 看这一步里有没有不随正文滚动的侧栏。锚点第 seamY 行正好接在长图末尾（bodyHeightPx）。
    /// 刚确认时，把锚点帧以下已接上的条带和尾段按侧栏规则补画：确认前这一两步接上的侧栏是错位的，
    /// 锚点帧那一段的右缘也可能被「去掉滚动条滑块」换成了别帧的同一行，对固定侧栏来说那是别的条目
    mutating func noteSidePanels(anchor: ScrollFrameDigest, current: ScrollFrameDigest, first: ScrollFrameDigest?, dy: Int,
                                 workTop: Int, workBottom: Int, seamY: Int, bottomFixed: Int) {
        guard !strips.isEmpty else { return }
        if sidePanels.locked != nil {
            sidePanels.noteFollowing(anchor: anchor, current: current, dy: dy, workTop: workTop, workBottom: workBottom, at: bodyHeightPx)
            return
        }
        guard let p = sidePanels.observe(anchor: anchor, current: current, first: first, dy: dy, workTop: workTop,
                                         workBottom: workBottom, anchorTop: bodyHeightPx - seamY, bottomFixed: bottomFixed)
        else { return }
        var y = 0
        for i in strips.indices {
            let h = strips[i].height
            if y + h > p.paintTop {
                strips[i] = p.paint(strips[i], atY: y)
                previewStrips[i] = Self.makePreviewSlice(strips[i])
            }
            y += h
        }
        if let t = liveTailStrip {
            let painted = p.paint(t, atY: bodyHeightPx, rows: t.height - p.bottomFixed)
            liveTailStrip = painted; previewTailStrip = Self.makePreviewSlice(painted)
        }
    }
}

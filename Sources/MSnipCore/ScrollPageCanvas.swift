import CoreGraphics

/// 所有条带共用首帧顶为 0 的页面坐标。中间存已经提交的窄条带，两端各保留一张关键帧与可替换的边缘。
/// 向上扩展只在数组前端插入原图条带，任何像素都不用倒置。回看的帧不占新的页面行。
final class ScrollPageCanvas {
    typealias Frame = ScrollViewTracker.Frame
    struct Edge {
        var key: Frame
        var view: Frame
        var cap: CGImage?
        var preview: CGImage?
        // 此端最后一对曝光核准的迟到底栏高度，只随端点保存和撤回。
        var panelFooter = 0
        var panelPrefix = ScrollPanelCoverage.Prefix()
        /// 与 mask.panels.sides 一一对应，各自从自己的锚点帧起量
        var panelCoverage: [ScrollPanelCoverage?] = []
    }
    struct Change {
        let above: Bool
        let edge: Edge
        let middle: ScrollStripCanvas
        let mask: ScrollStaticMask
        let recent: [Int]
        let polarity: Int, thumbHeight: Int
    }
    /// 采集帧中用户真正选中的行。用于定位的额外取景不应变成导出图里的固定目录。
    var selectedRows: Range<Int>?
    let first: Frame
    var low: Edge, high: Edge
    var mask = ScrollStaticMask()
    var seam: Int
    private var started = false
    private var middle = ScrollStripCanvas()
    private var changes: [Change] = []
    private var scrollbarPolarity = 0, thumbHeight = 0
    private var recent: [Int] = []
    let undoCapacity: Int
    var width: Int { first.digest.image.width }
    var height: Int { first.digest.image.height }
    private var clippedHead = 0, clippedTail = 0
    var length: Int { range.count }
    var canUndo: Bool { !changes.isEmpty }
    var range: Range<Int> { (low.view.top + clippedHead)..<(high.view.top + height - clippedTail) }

    init(first: Frame, undoBudget: Int) {
        self.first = first
        low = Edge(key: first, view: first); high = low
        seam = first.digest.image.height / 2
        let bytes = first.digest.image.bytesPerRow * first.digest.image.height + first.digest.rows.count * MemoryLayout<ScrollRowSig>.stride
        undoCapacity = max(1, min(12, undoBudget / max(1, 2 * bytes)))
    }

    func extend(to new: Frame, above: Bool, margins: (matchTop: Int, matchBottom: Int, stickyTop: Int, stickyBottom: Int)) -> Bool {
        let oldEdge = above ? low : high
        let other = oldEdge.view
        // 条带图像共享；悬浮物补画会替换旧条带，撤回也须恢复补画前的像素。
        let prior = Change(above: above, edge: oldEdge, middle: middle, mask: mask, recent: recent,
                           polarity: scrollbarPolarity, thumbHeight: thumbHeight)
        if !started {
            mask.top = margins.stickyTop; mask.bottom = margins.stickyBottom
            let a = above ? new : other, b = above ? other : new
            seam = ScrollFrameDigest.pickCleanSeamY(anchor: a.digest.rows, curr: b.digest.rows, dy: b.top - a.top,
                                                     workTop: mask.top, workBottom: height - mask.bottom)
        } else if margins.matchTop < mask.top { mask.top = margins.stickyTop }
        let bodyEnd = height - mask.bottom
        let bodyTop = mask.top
        guard bodyTop < bodyEnd else { restore(prior); return false }
        let step = abs(new.top - other.top)
        guard step > 0, step <= bodyEnd - bodyTop else { restore(prior); return false }
        let key = oldEdge.key
        let threshold = max(24, min((bodyEnd - mask.top) * 22 / 100, 160), min(thumbHeight + 8, (bodyEnd - mask.top) / 2))
        var edge = oldEdge
        let oldCount = middle.strips.count
        // 一串微滚可以共用关键帧。若新帧已经越过切缝，先把仍靠近切缝的上一帧写入，
        // 避免绕过已经看到的干净正文，回头从更早一帧的底栏或浮层下面取字。
        let keySpan = abs(new.top - key.top)
        let crossesSeam = above ? seam + keySpan > bodyEnd : seam - keySpan < bodyTop
        if crossesSeam && other.top != key.top {
            guard commit(from: key, to: other, above: above) else { restore(prior); return false }
            edge.key = other
        }
        let advance = abs(new.top - edge.key.top)
        if advance >= threshold || (above ? seam + advance > bodyEnd : seam - advance < bodyTop) {
            guard commit(from: edge.key, to: new, above: above) else {
                restore(prior); return false
            }
            edge.key = new
        }
        edge.view = new
        let capRows = above ? 0..<(edge.key.top + seam - new.top) : (edge.key.top + seam - new.top)..<height
        let earlier = above ? new : other, later = above ? other : new
        let headerEnd = mask.fixedSeparatorBottom(anchor: earlier.digest, current: later.digest, dy: step, body: bodyTop..<bodyEnd)
        if above || !started { mask.headDecoration = headerEnd }
        let usable = usableRows(earlier, later, headerEnd: headerEnd)
        guard !capRows.isEmpty, capRows.lowerBound >= 0, capRows.upperBound <= height,
              let cap = strip(new, rows: capRows, other: other, usable: usable) else {
            restore(prior); return false
        }
        let footer = margins.stickyBottom > mask.bottom
            ? ScrollStaticMask.confirmedFooterHeight(upper: earlier.digest, lower: later.digest, dy: step,
                                                     stickyBottom: margins.stickyBottom, stickyTop: margins.stickyTop) : 0
        edge.panelFooter = footer
        edge.cap = cap; edge.preview = ScrollStripCanvas.makePreviewSlice(cap)
        if above { low = edge } else { high = edge }
        started = true
        changes.append(prior)
        if changes.count > undoCapacity { changes.removeFirst() }
        let a = earlier, b = later
        let work = mask.top..<bodyEnd
        let visibleBottom = max(margins.stickyBottom, footer)
        if mask.panels.locked == nil {
            _ = mask.panels.observe(anchor: a.digest, current: b.digest, first: first.digest, dy: step, workTop: work.lowerBound,
                                    workBottom: work.upperBound, anchorTop: a.top, bottomFixed: mask.bottom, visibleTop: margins.stickyTop, visibleBottom: visibleBottom)
        } else {
            mask.panels.widen(anchor: a.digest, current: b.digest, first: first.digest, dy: step, workTop: work.lowerBound, workBottom: work.upperBound,
                              anchorTop: a.top, bottomFixed: mask.bottom, visibleTop: margins.stickyTop, visibleBottom: visibleBottom)
        }
        notePanelCoverage(from: other, to: new, above: above, rows: work)
        if middle.strips.count > oldCount, other.top != key.top {
            let left = above ? new : key, right = above ? key : new
            patchOverlays(a: left, b: right, rows: usableRows(left, right))
        }
        patchOverlays(a: a, b: b, rows: usableRows(a, b))
        return true
    }

    /// 上、下两帧（按页面位置排序）的切缝之间是要提交的条带。重叠不足以全取下帧时，先取上帧的正文。
    private func commit(from old: Frame, to new: Frame, above: Bool) -> Bool {
        let a = above ? new : old, b = above ? old : new
        let start = a.top + seam, end = b.top + seam, bodyEnd = height - mask.bottom
        let usable = usableRows(a, b)
        let padding = bodyEnd - mask.top >= 220 ? min(48, (bodyEnd - mask.top) / 12) : 0
        let safeTop = min(seam - 8, usable.lowerBound + padding)
        // 上下文用来定位和补齐两次选区之间的空缺。页面位置靠上的帧已经在选区里拍到的正文，
        // 优先于另一帧在选区外拍到的同一行（那里可能盖着吸顶目录）。
        var preferred = b.top + safeTop
        if let rows = selectedRows {
            let visibleEnd = min(a.top + rows.upperBound, b.top + rows.lowerBound)
            if max(start, a.top + rows.lowerBound) < min(end, visibleEnd) { preferred = max(preferred, visibleEnd) }
        }
        let join = min(end, max(start, min(a.top + bodyEnd, preferred)))
        var parts: [CGImage] = []
        for (frame, other, r) in [(a, b, start..<join), (b, a, join..<end)] where !r.isEmpty {
            let rows = (r.lowerBound - frame.top)..<(r.upperBound - frame.top)
            guard rows.lowerBound >= 0, rows.upperBound <= height,
                  let image = strip(frame, rows: rows, other: other, usable: usable) else { return false }
            parts.append(image)
        }
        let previews = parts.map { ScrollStripCanvas.makePreviewSlice($0) }
        if above {
            middle.strips.insert(contentsOf: parts, at: 0); middle.previewStrips.insert(contentsOf: previews, at: 0)
            for i in middle.floatingHoles.indices {
                let y = middle.floatingHoles[i].y
                middle.floatingHoles[i].y = (y.lowerBound + end - start)..<(y.upperBound + end - start)
            }
        } else { middle.strips += parts; middle.previewStrips += previews }
        middle.bodyHeightPx += end - start
        return true
    }

    /// 毛玻璃顶栏在同一位置也会变色，不能用作修补悬浮物或滚动条的备用正文。
    private func usableRows(_ a: Frame, _ b: Frame, headerEnd: Int? = nil) -> Range<Int> {
        let bodyEnd = height - mask.bottom
        let bands = ScrollFrameDigest.detectActiveBands(a: a.digest.rows, b: b.digest.rows, workTop: mask.top, workBottom: bodyEnd).mask & ~mask.ignoredBands
        let unfollowed = ScrollOverlapVerifier.unfollowedTop(anchor: a.digest, curr: b.digest, dy: b.top - a.top,
                                                            bottom: bodyEnd, mask: bands, sidePanelText: mask.ignoredBands != 0)
        let start = min(max(mask.top, unfollowed), bodyEnd)
        let separator = headerEnd ?? mask.fixedSeparatorBottom(anchor: a.digest, current: b.digest, dy: b.top - a.top, body: start..<bodyEnd)
        return max(separator, start)..<bodyEnd
    }

    private func strip(_ frame: Frame, rows: Range<Int>, other: Frame, usable: Range<Int>) -> CGImage? {
        ScrollStripCanvas.detachStrip(frame.digest, y: rows.lowerBound, height: rows.count, width: width, alternate: other.digest,
                                      shift: frame.top - other.top, alternateBody: usable, polarity: &scrollbarPolarity, thumbHeight: &thumbHeight)
    }

    private func patchOverlays(a: Frame, b: Frame, rows: Range<Int>) {
        let dy = b.top - a.top, columns = mask.columns(width: width)
        let detected = ScrollFloatingOverlays.detect(anchor: a.digest, current: b.digest, dy: dy, rows: rows, columns: columns)
        mask.overlays = ScrollFloatingOverlays.merged(detected + mask.overlays.filter { ScrollFloatingOverlays.stillInPlace($0, anchor: a.digest, current: b.digest) })
        let origin = low.key.top + seam
        recent = Array((recent + [a.top, b.top]).suffix(12))
        if !mask.overlays.isEmpty { middle.noteFloatingHoles(mask.overlays, frameTops: recent.map { $0 - origin }) }
        middle.patchFloatingHoles(from: a.digest, top: a.top - origin, other: b.digest, otherShift: -dy,
                                  usableRows: rows, overlays: mask.overlays, columns: columns)
        middle.patchFloatingHoles(from: b.digest, top: b.top - origin, other: a.digest, otherShift: dy,
                                  usableRows: rows, overlays: mask.overlays, columns: columns)
    }

    func refresh(_ frame: Frame) {
        for above in [true, false] {
            var e = above ? low : high
            guard frame.top == e.view.top, ScrollFrameDigest.scrollerZoneDiffers(frame.digest, e.view.digest) else { continue }
            let cut = e.key.top + seam - frame.top, rows = above ? 0..<cut : cut..<height
            guard let image = frame.digest.image.cropping(to: CGRect(x: 0, y: rows.lowerBound, width: width, height: rows.count)) else { continue }
            e.view = frame; e.cap = image; e.preview = ScrollStripCanvas.makePreviewSlice(image)
            if above { low = e } else { high = e }
        }
    }

    private func restore(_ change: Change) {
        middle = change.middle; mask = change.mask; recent = change.recent
        scrollbarPolarity = change.polarity; thumbHeight = change.thumbHeight
        if change.above { low = change.edge } else { high = change.edge }
        started = low.view.top != high.view.top
    }

    /// 最后一跳越过像素上限时只舍去越界一端的正文。固定栏移到保留的边缘，撤回仍以整次扩展为单位。
    func clipAtLimit(_ excess: Int, above: Bool) {
        if above { clippedHead = excess } else { clippedTail = excess }
    }

    func releaseHistory() {
        changes.removeAll(); middle.previewStrips.removeAll()
        low.preview = nil; high.preview = nil
    }

    /// 撤回最近一次扩展，返回撤回后这一端的画面，以及撤回的是不是开头一端
    func undo() -> (Frame, above: Bool)? {
        guard let c = changes.popLast() else { return nil }
        clippedHead = 0; clippedTail = 0
        restore(c)
        return (c.edge.view, c.above)
    }

    /// 往上滚过发现侧栏的那一帧后，固定侧栏放在长图最上面一屏，取最上面一帧的样子：从页面中间开始截、
    /// 先滚到页顶再往下，和从页顶开始截得到同一张图。两侧都要从这一帧的工作区顶部起就实测为原地侧栏：
    /// 页顶的侧栏若被不固定的页头往下推，最上面一帧只拍到它的上半截，挪过去侧栏会被截短，这时仍留在原处
    private func shownSides() -> [ScrollSidePanels] {
        let sides = mask.panels.sides, top = low.view.top
        guard !sides.isEmpty, sides.indices.allSatisfy({ i in
            top < min(0, sides[i].anchorTop) && ScrollPanelCoverage.covers(fromTopOf: top, low: panelCoverage(low, i), high: panelCoverage(high, i), slack: height / 10)
        }) else { return sides }
        return sides.map { $0.relocated(to: low.view.digest, anchorTop: top, topFixed: mask.top) ?? $0 }
    }

    func panelCoverage(_ edge: Edge, _ side: Int) -> ScrollPanelCoverage? {
        side < edge.panelCoverage.count ? edge.panelCoverage[side] : nil
    }

    /// 保留端帽、条带的页面坐标；输出与预览共用裁剪。预览只画可见片段。
    func render(rows: Range<Int>, scale: CGFloat, axis: ScrollStitchAxis, preview: Bool) -> CGImage? {
        guard !rows.isEmpty else { return nil }
        let w = max(1, Int((CGFloat(width) * scale).rounded())), h = max(1, Int((CGFloat(rows.count) * scale).rounded()))
        let horizontal = axis == .horizontal
        guard let ctx = CGContext(data: nil, width: horizontal ? h : w, height: horizontal ? w : h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: ScrollStripCanvas.resolvedColorSpace(for: first.digest.image), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if horizontal { ctx.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(h), ty: 0)) }
        ctx.interpolationQuality = preview ? .medium : .none
        let footer = max(mask.bottom, high.panelFooter)
        let sides = shownSides()
        @inline(never) func draw(_ image: CGImage, preview tex: CGImage?, at y: Int, count: Int) {
            guard y < rows.upperBound, y + count > rows.lowerBound else { return }
            let dest = CGRect(x: 0, y: CGFloat(rows.upperBound - y - count) * scale, width: CGFloat(w), height: CGFloat(count) * scale)
            ctx.draw(preview ? tex ?? image : image, in: dest)
            for (i, side) in sides.enumerated() {
                var p = side
                if let selectedRows { p.limitToSelection(selectedRows) }
                ScrollPanelCoverage.paint(p, image: image, at: y, body: (low.view.top + max(mask.top, mask.headDecoration))..<(high.view.top + height - footer),
                                          topFixed: mask.top, low: panelCoverage(low, i), high: panelCoverage(high, i), in: ctx, destination: dest)
            }
        }
        if !started { draw(first.digest.image, preview: nil, at: 0, count: height) }
        else {
            let a = low.key.top + seam - low.view.top, b = high.key.top + seam - high.view.top
            if let head = low.cap ?? low.view.digest.image.cropping(to: CGRect(x: 0, y: 0, width: width, height: a)) {
                draw(head, preview: low.preview, at: low.view.top, count: a)
            }
            var y = low.key.top + seam
            for i in middle.strips.indices {
                let strip = middle.strips[i]; draw(strip, preview: preview ? middle.previewStrips[i] : nil, at: y, count: strip.height); y += strip.height
            }
            if let tail = high.cap ?? high.view.digest.image.cropping(to: CGRect(x: 0, y: b, width: width, height: height - b)) {
                draw(tail, preview: high.preview, at: high.key.top + seam, count: height - b)
            }
        }
        // 裁剪区域使用页面坐标，固定栏从实际最远的视口取，放在输出的首尾。上下文裁掉的部分由 CGContext 自然裁去。
        func fixed(_ frame: Frame, from y: Int, count: Int, at destination: Int) {
            guard count > 0, rows.overlaps(destination..<(destination + count)),
                  let img = frame.digest.image.cropping(to: CGRect(x: 0, y: y, width: width, height: count)) else { return }
            ctx.draw(img, in: CGRect(x: 0, y: CGFloat(rows.upperBound - destination - count) * scale, width: CGFloat(w), height: CGFloat(count) * scale))
        }
        if clippedHead > 0 { fixed(low.view, from: 0, count: mask.top, at: range.lowerBound) }
        // 横幅也盖住右缘滑块。即使端帽的右缘曾借别帧修补，横幅仍取最终视口的原像素。
        if clippedTail > 0 || high.panelFooter > 0 {
            fixed(high.view, from: height - footer, count: footer, at: range.upperBound - footer)
        }
        return ctx.makeImage()
    }
}

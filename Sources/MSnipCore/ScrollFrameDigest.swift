import CoreGraphics
import Foundation

/// 读一个像素。不内联：PixelSampler.sampleRGB 是强制内联的，核对与滚动条处理里十几处调用各展开一份会多出 1KB 以上；
/// 这些地方每帧最多几万次调用，多一次函数调用可以忽略（逐行特征提取仍直接调用 sampleRGB）
@inline(never)
func samplePixel(_ sampler: PixelSampler, _ x: Int, _ y: Int) -> (Int, Int, Int) {
    sampler.sampleRGB(px: x, py: y)
}

/// 两个像素逐通道差的绝对值之和。不内联：长截图的核对代码里有十几处，各展开一份会多出 1KB 以上
@inline(never)
func rgbDistance(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Int {
    abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2)
}

/// 单行 16 分区抗亚像素抖动特征签名：
/// - 每行横跨有效正文区采样 64 像素聚合成 16 个 SIMD 分区，大幅提升暗色模式细字体与表格分辨力；
/// - 纵向经 `[1, 2, 1]/4` 平滑抑制 `@1x` 屏幕亚像素闪烁，配合截断 Huber 差值天然免疫局部悬浮按钮（如 `↓` 置底键）。
struct ScrollRowSig {
    var luma: Int32
    var grad: Int32
    var bands: SIMD16<Int16>   // 16 个水平分区的平滑亮度 (0..1020)
    var chroma: SIMD16<Int16>  // 16 个水平分区的平滑色度差
    var energy: SIMD16<Int16>  // 16 个水平分区内部水平边缘能量

    // 冷路径共用整行比较，带掩码的核对直接走同一套分区循环。
    @inline(never)
    func fullDiff(to other: ScrollRowSig) -> Int32 {
        maskedDiff(to: other, activeMask: 0xFFFF, activeCount: 16, huberClamp: false)
    }

    /// `wholeRowGrad` 为 false 时不比整行边缘强度：它按整行算，屏蔽不掉不随正文滚动、但有字的分区（固定侧栏）
    @inline(never) func maskedDiff(to other: ScrollRowSig, activeMask: UInt16, activeCount: Int32, huberClamp: Bool = true,
                    wholeRowGrad: Bool = true) -> Int32 {
        var sum: Int32 = 0
        for i in 0..<16 where (activeMask & (1 << i)) != 0 {
            let db = Int32(abs(bands[i] - other.bands[i]))
            let dc = Int32(abs(chroma[i] - other.chroma[i]))
            let bandErr = (db + dc) / 3
            sum += huberClamp ? min(bandErr, 48) : bandErr
        }
        let denom = max(1, activeCount)
        let dg = wholeRowGrad ? min(abs(grad - other.grad) >> 1, huberClamp ? 24 : 255) : 0
        return (sum / denom) + dg
    }

    /// 这些分区里有没有字或边（分区内亮度起伏）
    @inline(never) func hasTexture(in mask: UInt16) -> Bool {
        for i in 0..<16 where (mask & (1 << i)) != 0 && energy[i] >= 8 { return true }
        return false
    }

    func changedBandCount(to other: ScrollRowSig, threshold: Int32 = 10) -> Int {
        var changed = 0
        for i in 0..<16 {
            let db = abs(Int32(bands[i] - other.bands[i]))
            let dc = abs(Int32(chroma[i] - other.chroma[i]))
            if db > threshold || dc > threshold { changed += 1 }
        }
        return changed
    }
}

/// 图像、采样器与行特征在构造后只读。视口、画布和暂存队列共享同一份摘要。
final class ScrollFrameDigest {
    let image: CGImage
    let sampler: PixelSampler
    let rows: [ScrollRowSig]
    let contextPanel: ScrollPixelRect?

    init(image: CGImage, sampler: PixelSampler, rows: [ScrollRowSig], contextPanel: ScrollPixelRect? = nil) {
        self.image = image
        self.sampler = sampler
        self.rows = rows
        self.contextPanel = contextPanel
    }

    /// 将当前未分离的帧拷贝为独立拥有的位图摘要（复用已算好的行特征，零重复计算）
    func detachedCopy() -> ScrollFrameDigest? {
        guard let det = ScrollStripCanvas.detachCopy(
            image, rect: CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ) else { return nil }
        return ScrollFrameDigest(image: det, sampler: PixelSampler(cgImage: det), rows: rows, contextPanel: contextPanel)
    }

    /// 等宽分区的中心像素。各路核对共用一套取整和采样位置。
    @inline(never)
    static func sampleCenters(in columns: Range<Int>, count: Int) -> [Int] {
        (0..<count).map { columns.lowerBound + (2 * $0 + 1) * columns.count / (2 * count) }
    }

    /// 右缘滚动条区域宽度：行特征与像素核对都避开它，拼接时在这里去掉浮层滑块
    static func scrollerZoneWidth(forWidth w: Int) -> Int { min(max(10, w / 18), 42) }

    /// 两帧右缘滚动条区域是否有像素不同（行特征不覆盖这一条）
    static func scrollerZoneDiffers(_ a: ScrollFrameDigest, _ b: ScrollFrameDigest) -> Bool {
        let w = min(a.sampler.width, b.sampler.width), h = min(a.sampler.height, b.sampler.height)
        let x0 = w - scrollerZoneWidth(forWidth: w)
        for y in stride(from: 0, to: h, by: 2) {
            for x in stride(from: x0, to: w, by: 2) {
                let p = samplePixel(a.sampler, x, y), q = samplePixel(b.sampler, x, y)
                if rgbDistance(p, q) > 12 { return true }
            }
        }
        return false
    }

    static func build(for image: CGImage, detach: Bool = false, contextPanel: ScrollPixelRect? = nil) -> ScrollFrameDigest {
        let owned = detach
            ? (ScrollStripCanvas.detachCopy(image, rect: CGRect(x: 0, y: 0, width: image.width, height: image.height)) ?? image)
            : image
        let sampler = PixelSampler(cgImage: owned)
        let w = sampler.width, h = sampler.height
        let rightMargin = scrollerZoneWidth(forWidth: w)
        let x0 = min(4, w / 16)
        let x1 = max(x0 + 16, w - rightMargin)
        let span = max(16, x1 - x0)

        var sampleX = [Int](repeating: 0, count: 64)
        for idx in 0..<64 {
            sampleX[idx] = min(w - 1, x0 + (span * (idx * 2 + 1)) / 128)
        }

        var rawBands = [SIMD16<Int16>](repeating: .zero, count: h)
        var rawChroma = [SIMD16<Int16>](repeating: .zero, count: h)
        var rawEnergy = [SIMD16<Int16>](repeating: .zero, count: h)
        var rawGrad = [Int32](repeating: 0, count: h)
        var rawLuma = [Int32](repeating: 0, count: h)

        for y in 0..<h {
            var bVec = SIMD16<Int16>()
            var cVec = SIMD16<Int16>()
            var eVec = SIMD16<Int16>()
            var gradSum: Int32 = 0
            var lumaSum: Int32 = 0
            var prevL: Int32 = -1

            for b in 0..<16 {
                var bSum: Int32 = 0
                var cSum: Int32 = 0
                var bMin: Int32 = 1024
                var bMax: Int32 = 0
                let base = b << 2
                for s in 0..<4 {
                    let (r, g, bl) = sampler.sampleRGB(px: sampleX[base + s], py: y)
                    let l = Int32(r + (g << 1) + bl)
                    bSum += l
                    cSum += Int32(r - bl) + Int32(g - bl)
                    lumaSum += l
                    if l < bMin { bMin = l }
                    if l > bMax { bMax = l }
                    if prevL >= 0 { gradSum += abs(l - prevL) }
                    prevL = l
                }
                bVec[b] = Int16(clamping: bSum >> 2)
                cVec[b] = Int16(clamping: cSum >> 2)
                eVec[b] = Int16(clamping: (bMax - bMin) >> 2)
            }
            rawBands[y] = bVec
            rawChroma[y] = cVec
            rawEnergy[y] = eVec
            rawLuma[y] = lumaSum >> 6
            rawGrad[y] = gradSum / 63
        }

        var sigs: [ScrollRowSig] = []
        sigs.reserveCapacity(h)
        for y in 0..<h {
            let ym = max(0, y - 1), yp = min(h - 1, y + 1)
            var sb = SIMD16<Int16>()
            var sc = SIMD16<Int16>()
            var se = SIMD16<Int16>()
            for k in 0..<16 {
                let bm = Int32(rawBands[ym][k]), bc = Int32(rawBands[y][k]), bp = Int32(rawBands[yp][k])
                sb[k] = Int16(clamping: (bm + (bc << 1) + bp) >> 2)
                let cm = Int32(rawChroma[ym][k]), cc = Int32(rawChroma[y][k]), cp = Int32(rawChroma[yp][k])
                sc[k] = Int16(clamping: (cm + (cc << 1) + cp) >> 2)
                se[k] = max(rawEnergy[y][k], max(rawEnergy[ym][k], rawEnergy[yp][k]))
            }
            let sl = (rawLuma[ym] + (rawLuma[y] << 1) + rawLuma[yp]) >> 2
            let sg = (rawGrad[ym] + (rawGrad[y] << 1) + rawGrad[yp]) >> 2
            sigs.append(ScrollRowSig(luma: sl, grad: sg, bands: sb, chroma: sc, energy: se))
        }
        return ScrollFrameDigest(image: owned, sampler: sampler, rows: sigs, contextPanel: contextPanel)
    }

    /// 识别在两帧之间发生实际滚动变化的 16 水平分区掩码（自动排除左/右固定侧边栏、Minimap 与纯空白边栏）
    static func detectActiveBands(
        a: [ScrollRowSig],
        b: [ScrollRowSig],
        workTop: Int,
        workBottom: Int
    ) -> (mask: UInt16, count: Int32) {
        let spanH = max(1, workBottom - workTop)
        let minChanged = max(4, spanH * 4 / 100)
        var mask: UInt16 = 0
        var count: Int32 = 0
        for i in 0..<16 {
            var changedRows = 0
            for y in workTop..<workBottom {
                let db = abs(Int32(a[y].bands[i] - b[y].bands[i]))
                let dc = abs(Int32(a[y].chroma[i] - b[y].chroma[i]))
                if db > 9 || dc > 9 { changedRows += 1 }
            }
            if changedRows >= minChanged {
                mask |= (1 << i)
                count += 1
            }
        }
        if count == 0 { return (0xFFFF, 16) }
        return (mask, count)
    }

    /// 识别顶/底连续未变化区（允许输入框内闪烁光标等单分区微抖动，同时严防纯色段落留白被误锁为 Sticky 栏）
    static func detectStaticMargins(
        a: [ScrollRowSig],
        b: [ScrollRowSig],
        height: Int
    ) -> (matchTop: Int, matchBottom: Int, stickyTop: Int, stickyBottom: Int) {
        let limit = height * 30 / 100

        @inline(never) func scanEdge(fromBottom: Bool) -> (span: Int, sticky: Int) {
            var strictSpan = 0
            var strictTextured = 0
            var totalTextured = 0
            var flickerRun = 0
            // 只有一个分区变化的行可能是固定栏里闪烁的光标，也可能是滚走的一小段短文字（终端里常见）。
            // 跨过这种行之后，要再遇到两帧同一位置都有的文字或边，才算仍在固定栏里；否则退回跨过之前
            var unconfirmed = false
            for offset in 0..<limit {
                let y = fromBottom ? (height - 1 - offset) : offset
                let changed = a[y].changedBandCount(to: b[y], threshold: 10)
                let isTex = a[y].grad >= 3
                if changed == 0 && a[y].fullDiff(to: b[y]) <= 6 {
                    flickerRun = 0
                    if isTex { totalTextured += 1 }
                    if unconfirmed {
                        let next = fromBottom ? y - 1 : y + 1
                        let fixedEdge = next >= 0 && next < height && a[y].fullDiff(to: a[next]) > 6 && b[y].fullDiff(to: b[next]) > 6
                        guard isTex || fixedEdge else { continue }
                        unconfirmed = false
                    }
                    strictSpan = offset + 1
                    strictTextured = totalTextured
                } else if changed <= 1 && flickerRun < 36 {
                    flickerRun += 1
                    if isTex { totalTextured += 1 }
                    unconfirmed = true
                } else {
                    break
                }
            }
            // 固定栏只算到最后一行有内容的地方（文字，或两帧同一位置都有的栏边、分隔线）：栏下面连着的空白正文
            // 两帧里也一模一样，算进来会把正文锁成固定区，留白多的页面上唯一一行文字落在里面就再也对不上。
            // 正文里的边会随滚动移位，不会在两帧的同一行同时出现
            var stickySpan = 0, stickyTextured = 0, textured = 0
            for offset in 0..<strictSpan {
                let y = fromBottom ? (height - 1 - offset) : offset
                let next = fromBottom ? y - 1 : y + 1
                let isTex = a[y].grad >= 3
                if isTex { textured += 1 }
                let fixedEdge = next >= 0 && next < height && a[y].fullDiff(to: a[next]) > 6 && b[y].fullDiff(to: b[next]) > 6
                if isTex || fixedEdge { stickySpan = offset + 1; stickyTextured = textured }
            }
            // 裁掉的那段空白须与静止区外的正文同色才是正文留白；颜色不同是固定栏自己的底色（栏边很淡时认不出边），保留
            if stickySpan + 1 < strictSpan {
                let mid = (stickySpan + strictSpan) / 2, ref = strictSpan + 2
                let midY = fromBottom ? height - 1 - mid : mid, refY = fromBottom ? height - 1 - ref : ref
                let blankIsContent = refY >= 0 && refY < height
                    && (a[midY].fullDiff(to: a[refY]) <= 3 || b[midY].fullDiff(to: b[refY]) <= 3)
                if !blankIsContent { stickySpan = strictSpan; stickyTextured = strictTextured }
            } else {
                stickySpan = strictSpan; stickyTextured = strictTextured
            }
            let isSticky = stickySpan >= 10 && stickyTextured >= max(3, stickySpan / 14)
            return (strictSpan, isSticky ? stickySpan : 0)
        }

        let top = scanEdge(fromBottom: false)
        let bot = scanEdge(fromBottom: true)
        return (matchTop: top.span, matchBottom: bot.span, stickyTop: top.sticky, stickyBottom: bot.sticky)
    }

    /// 行特征经过上下 `[1, 2, 1]` 平滑，固定栏紧贴正文的那一行会被旁边滚动的内容带动而判为变化，
    /// 静止区因此少算一行（深色正文贴浅色栏时最明显），漏下的栏边参与比对会让位移偏一像素。
    /// 这里用原始像素逐行确认，把真正没变的边界行补回静止区。
    @inline(never)  // 两处调用，展开两份不划算
    static func refineStaticMargins(
        _ m: (matchTop: Int, matchBottom: Int, stickyTop: Int, stickyBottom: Int),
        a: ScrollFrameDigest,
        b: ScrollFrameDigest,
        height: Int
    ) -> (matchTop: Int, matchBottom: Int, stickyTop: Int, stickyBottom: Int) {
        let w = min(a.sampler.width, b.sampler.width)
        func rowUnchanged(_ y: Int) -> Bool {
            guard y >= 0, y < height, w > 0 else { return false }
            for x in stride(from: 0, to: w, by: 2) {
                let p = samplePixel(a.sampler, x, y), q = samplePixel(b.sampler, x, y)
                if rgbDistance(p, q) > 3 { return false }
            }
            return true
        }
        func extend(_ span: Int, fromBottom: Bool) -> Int {
            guard span > 0 else { return 0 }
            var s = span
            while s < span + 2, s < height / 2, rowUnchanged(fromBottom ? height - 1 - s : s) { s += 1 }
            return s
        }
        let top = extend(m.matchTop, fromBottom: false), bottom = extend(m.matchBottom, fromBottom: true)
        // 固定栏一直连到静止区边界时，才随静止区补回那一行
        return (top, bottom, m.stickyTop > 0 && m.stickyTop == m.matchTop ? top : m.stickyTop,
                m.stickyBottom > 0 && m.stickyBottom == m.matchBottom ? bottom : m.stickyBottom)
    }

    /// 根据已知位移 `dy > 0` 探测视口内的局部悬浮静态障碍行（如 ChatGPT 的悬浮 `↓` 置底键、角落 FAB），
    /// 并优先在视口中上部无悬浮障碍的洁净带内选定内部切割缝 `seamY`。
    static func pickCleanSeamY(
        anchor: [ScrollRowSig],
        curr: [ScrollRowSig],
        dy: Int,
        workTop: Int,
        workBottom: Int
    ) -> Int {
        let workH = workBottom - workTop
        let preferred = workTop + (workH * 43 / 100)
        guard workH >= 96, dy > 0 else { return preferred }

        var blocked = [Bool](repeating: false, count: workH)
        for relY in 0..<workH {
            let y = workTop + relY
            let ay = y + dy
            guard ay < workBottom else { continue }
            for b in 0..<16 {
                let staticDiff = abs(Int32(anchor[y].bands[b] - curr[y].bands[b]))
                    + abs(Int32(anchor[y].chroma[b] - curr[y].chroma[b]))
                guard staticDiff <= 10 else { continue }
                let hasDetail = curr[y].energy[b] >= 8 || anchor[y].energy[b] >= 8
                guard hasDetail else { continue }
                let scrollDiff = abs(Int32(anchor[ay].bands[b] - curr[y].bands[b]))
                    + abs(Int32(anchor[ay].chroma[b] - curr[y].chroma[b]))
                if scrollDiff >= 36 {
                    blocked[relY] = true
                    break
                }
            }
        }

        // 上下各膨胀 10px 安全缓冲
        var padded = blocked
        for i in 0..<workH where blocked[i] {
            let lo = max(0, i - 10), hi = min(workH - 1, i + 10)
            for j in lo...hi { padded[j] = true }
        }

        let minRel = max(20, workH * 24 / 100)
        let maxRel = min(workH - 24, workH * 58 / 100)
        guard minRel <= maxRel else { return preferred }
        let prefRel = min(max(preferred - workTop, minRel), maxRel)

        func isBandClean(at rel: Int) -> Bool {
            let lo = max(0, rel - 20), hi = min(workH - 1, rel + 8)
            for j in lo...hi where padded[j] { return false }
            return true
        }

        for delta in 0...(maxRel - minRel) {
            if prefRel - delta >= minRel && isBandClean(at: prefRel - delta) { return workTop + prefRel - delta }
            if delta > 0 && prefRel + delta <= maxRel && isBandClean(at: prefRel + delta) { return workTop + prefRel + delta }
        }
        return workTop + prefRel
    }

    /// 检测可滚区最底端 `depth` 像素是否为几乎无纹理的纯色空白带（用于精准识别 macOS 触控板触底橡皮筋回弹空白）
    static func isBlankRubberBand(rows: [ScrollRowSig], workBottom: Int, depth: Int) -> Bool {
        guard depth >= 4, workBottom > depth, workBottom <= rows.count else { return false }
        let startY = workBottom - depth
        var uniformRows = 0
        for y in startY..<workBottom {
            let r = rows[y]
            var maxEnergy: Int16 = 0
            for b in 0..<16 { if r.energy[b] > maxEnergy { maxEnergy = r.energy[b] } }
            let flatRow = r.grad <= 2 && maxEnergy <= 4
            let smoothNext = (y + 1 >= workBottom) || (r.fullDiff(to: rows[y + 1]) <= 3)
            if flatRow && smoothNext { uniformRows += 1 }
        }
        return uniformRows * 100 >= depth * 90
    }
}

// MARK: - 长截图动态拼接画布缓冲

/// 撤回上一段关键帧所需的完整画布与锚点快照
struct ScrollUndoSnapshot {
    let stripCount: Int
    let bodyHeightPx: Int
    let seamY: Int
    let lockedTopFixed: Int
    let lockedBottomFixed: Int
    // 撤回时才重建像素采样器和尾部切片，滚动过程中只持有一张锚点图。
    let anchorImage: CGImage
    let rows: [ScrollRowSig]
}

/// 滚动长截图无损切片画布存储（维护已提交洁净条带 + 动态可替换尾段，全程保留源帧 Display P3 / ICC 色域）
struct ScrollStripCanvas {
    private(set) var revisitIndex = ScrollRevisitIndex()
    /// 浮层滑块让下面的内容变亮（深色页面上的浅色滑块）记正，变暗记负。从右缘是纯底色的行里学到，
    /// 用来判断文字一直写到右边缘、压在滑块下面的行
    private var scrollerPolarity = 0
    /// 量到的滑块高度。拼接步长小于它时，两帧的滑块会盖住同一批正文行，哪一份都不干净
    private(set) var scrollerThumbHeight = 0
    var strips: [CGImage] = []
    var previewStrips: [CGImage] = []
    var bodyHeightPx: Int = 0
    var liveTailStrip: CGImage?
    var previewTailStrip: CGImage?
    /// 不随正文滚动的左右侧栏：确认后新接的条带两侧按侧栏规则绘制（见 ScrollSidePanels.swift）
    var sidePanels = ScrollSidePanelTracker()
    /// 长图里还被悬浮物盖着、等后面的帧补上的地方（见 ScrollFloatingOverlays.swift）
    var floatingHoles: [ScrollPixelRect] = []

    var isEmpty: Bool { strips.isEmpty }
    var totalHeightPx: Int { bodyHeightPx + (liveTailStrip?.height ?? 0) }

    mutating func removeAll() {
        revisitIndex = ScrollRevisitIndex()
        scrollerPolarity = 0
        scrollerThumbHeight = 0
        strips.removeAll()
        previewStrips.removeAll()
        bodyHeightPx = 0
        liveTailStrip = nil
        previewTailStrip = nil
        sidePanels.reset()
        floatingHoles.removeAll()
    }

    /// `alternate` 是同一段正文在另一帧里的样子：本帧第 y 行对应它的第 `y + alternateShift` 行，只取 `alternateBody` 范围内的行。
    /// 滚动时浮层滚动条的滑块盖在右缘内容上，两帧里滑块位置不同，逐行改用没被盖住的那一份
    mutating func appendBodyStrip(from frame: ScrollFrameDigest, y: Int, height: Int, width: Int,
                                  alternate: ScrollFrameDigest? = nil, alternateShift: Int = 0, alternateBody: Range<Int> = 0..<0) {
        guard height > 0, let s = Self.detachStrip(frame, y: y, height: height, width: width, alternate: alternate,
                                                   shift: alternateShift, alternateBody: alternateBody,
                                                   polarity: &scrollerPolarity, thumbHeight: &scrollerThumbHeight) else { return }
        revisitIndex.append(frame.rows[y..<(y + s.height)])
        let painted = sidePanels.locked?.paint(s, atY: bodyHeightPx) ?? s
        strips.append(painted)
        previewStrips.append(Self.makePreviewSlice(s))
        bodyHeightPx += s.height
    }

    mutating func updateLiveTail(from frame: CGImage, topY: Int, width: Int, frameHeight: Int) {
        let clampedY = min(max(0, topY), frameHeight - 1)
        let tailH = frameHeight - clampedY
        var tail = Self.detachCopy(frame, rect: CGRect(x: 0, y: clampedY, width: width, height: tailH))
        if let p = sidePanels.locked, let t = tail { tail = p.paint(t, atY: bodyHeightPx, rows: t.height - p.bottomFixed) }
        liveTailStrip = tail
        previewTailStrip = tail.map { Self.makePreviewSlice($0) }
    }

    mutating func restore(_ snapshot: ScrollUndoSnapshot) {
        let stripCount = snapshot.stripCount
        if strips.count > stripCount {
            strips.removeLast(strips.count - stripCount)
            previewStrips.removeLast(previewStrips.count - stripCount)
        }
        bodyHeightPx = snapshot.bodyHeightPx
        revisitIndex.truncate(to: bodyHeightPx)
        sidePanels.rewind(to: bodyHeightPx)
        floatingHoles.removeAll { $0.y.lowerBound >= bodyHeightPx }
        liveTailStrip = nil
        previewTailStrip = nil
        if stripCount > 0 {
            let image = snapshot.anchorImage
            updateLiveTail(from: image, topY: snapshot.seamY, width: image.width, frameHeight: image.height)
        }
    }

    /// 裁剪正文尾部指定像素（保留底栏不动，优先从动态尾段裁剪，再从已提交条带裁剪）
    mutating func trimTail(pixels: Int, width: Int, frameHeight: Int, lockedBottomFixed: Int) -> Bool {
        guard pixels > 0, !strips.isEmpty else { return false }
        let minKeep = max(32, frameHeight / 2)
        var remaining = min(pixels, max(0, totalHeightPx - lockedBottomFixed - minKeep))
        guard remaining > 0 else { return false }

        if let tail = liveTailStrip {
            let tailBodyH = max(0, tail.height - lockedBottomFixed)
            let cutTail = min(remaining, tailBodyH)
            if cutTail > 0 {
                let keepBody = tailBodyH - cutTail
                if lockedBottomFixed == 0 {
                    if keepBody > 0, let cropped = Self.detachCopy(tail, rect: CGRect(x: 0, y: 0, width: width, height: keepBody)) {
                        liveTailStrip = cropped; previewTailStrip = Self.makePreviewSlice(cropped)
                    } else {
                        liveTailStrip = nil; previewTailStrip = nil
                    }
                } else {
                    let topPart = keepBody > 0 ? Self.detachCopy(tail, rect: CGRect(x: 0, y: 0, width: width, height: keepBody)) : nil
                    let footPart = Self.detachCopy(tail, rect: CGRect(x: 0, y: tailBodyH, width: width, height: lockedBottomFixed))
                    let merged = Self.composeStrips(
                        widthPx: width, totalHeightPx: keepBody + lockedBottomFixed,
                        strips: topPart.map { [$0] } ?? [], previewStrips: [],
                        tail: footPart, previewTail: nil, scaleDownToMaxSide: nil, usePreviewSlices: false
                    )
                    liveTailStrip = merged; previewTailStrip = merged.map { Self.makePreviewSlice($0) }
                }
                remaining -= cutTail
            }
        }
        while remaining > 0, let last = strips.last {
            if last.height <= remaining, strips.count > 1 {
                strips.removeLast(); previewStrips.removeLast()
                bodyHeightPx -= last.height; remaining -= last.height
            } else {
                let keepH = max(16, last.height - remaining)
                if let cropped = Self.detachCopy(last, rect: CGRect(x: 0, y: 0, width: last.width, height: keepH)) {
                    strips[strips.count - 1] = cropped
                    previewStrips[previewStrips.count - 1] = Self.makePreviewSlice(cropped)
                    bodyHeightPx -= (last.height - keepH)
                }
                break
            }
        }
        revisitIndex.truncate(to: bodyHeightPx)
        return true
    }

    func compose(widthPx: Int, scaleDownToMaxSide: Int?, usePreviewSlices: Bool) -> CGImage? {
        Self.composeStrips(
            widthPx: widthPx, totalHeightPx: totalHeightPx,
            strips: strips, previewStrips: previewStrips,
            tail: liveTailStrip, previewTail: previewTailStrip,
            scaleDownToMaxSide: scaleDownToMaxSide, usePreviewSlices: usePreviewSlices
        )
    }

    /// 面向实时预览栏的智能尾部跟随合成：
    /// 当长图高宽比超过 `maxAspectRatio`（默认 2.8×）时，仅以 O(1) 开销合成最新底部视窗，避免预览缩成不可读细线。
    func composeTailPreview(widthPx: Int, maxSidePx: Int, maxAspectRatio: CGFloat = 2.8) -> CGImage? {
        let fullH = totalHeightPx
        guard widthPx > 0, fullH > 0 else { return nil }
        let maxWindowH = max(widthPx, Int((CGFloat(widthPx) * maxAspectRatio).rounded()))
        guard fullH > maxWindowH else {
            return compose(widthPx: widthPx, scaleDownToMaxSide: maxSidePx, usePreviewSlices: true)
        }

        let targetW = min(widthPx, min(320, maxSidePx))
        let scale = CGFloat(targetW) / CGFloat(widthPx)
        let outH = max(1, Int((CGFloat(maxWindowH) * scale).rounded()))
        guard let ctx = CGContext(
            data: nil, width: targetW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
            space: Self.resolvedColorSpace(for: liveTailStrip ?? strips.last),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.interpolationQuality = .medium
        let windowTopPx = fullH - maxWindowH
        var cursorTopPx = 0

        func drawSlice(fullSliceH: Int, tex: CGImage) {
            let sliceBotPx = cursorTopPx + fullSliceH
            defer { cursorTopPx = sliceBotPx }
            guard sliceBotPx > windowTopPx else { return }
            let localTop = cursorTopPx - windowTopPx
            let dstY = CGFloat(maxWindowH - localTop - fullSliceH) * scale
            ctx.draw(tex, in: CGRect(x: 0, y: dstY, width: CGFloat(targetW), height: CGFloat(fullSliceH) * scale))
        }

        for i in strips.indices {
            let tex = previewStrips.indices.contains(i) ? previewStrips[i] : strips[i]
            drawSlice(fullSliceH: strips[i].height, tex: tex)
        }
        if let tail = liveTailStrip {
            drawSlice(fullSliceH: tail.height, tex: previewTailStrip ?? tail)
        }
        return ctx.makeImage()
    }

    // MARK: - Lossless Pixel Helpers

    /// 条带按从上到下排列。自底向上取出并绘制，输出缓冲逐行写入的同时释放已用条带。
    static func consumeStrips(_ strips: inout [CGImage], width: Int, height: Int, axis: ScrollStitchAxis) -> CGImage? {
        guard !strips.isEmpty, width > 0, height > 0 else { return nil }
        let horizontal = axis == .horizontal
        guard let ctx = CGContext(data: nil, width: horizontal ? height : width, height: horizontal ? width : height,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: resolvedColorSpace(for: strips.first),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .none
        if horizontal {
            // 直接画到最终横向画布，避免先合成整张纵图、再分配一整张旋转副本。
            ctx.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0))
        }
        var bottom = 0
        while let strip = strips.popLast() {
            ctx.draw(strip, in: CGRect(x: 0, y: bottom, width: width, height: strip.height))
            bottom += strip.height
        }
        return ctx.makeImage()
    }

    static func resolvedColorSpace(for image: CGImage?) -> CGColorSpace {
        if let cs = image?.colorSpace, cs.model == .rgb { return cs }
        return ColorSpaces.sRGB
    }

    static func detachCopy(_ src: CGImage, rect: CGRect) -> CGImage? {
        guard let cropped = src.cropping(to: rect), cropped.width > 0, cropped.height > 0 else { return nil }
        let w = cropped.width, h = cropped.height
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: resolvedColorSpace(for: src), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// 复制正文条带，并把右缘滚动条区域里被浮层滑块盖住的行换成另一帧里干净的同一行
    static func detachStrip(_ frame: ScrollFrameDigest, y: Int, height: Int, width: Int,
                            alternate: ScrollFrameDigest?, shift: Int, alternateBody: Range<Int>,
                            polarity: inout Int, thumbHeight: inout Int) -> CGImage? {
        guard let alt = alternate, alt.image.width == frame.image.width, !alternateBody.isEmpty else {
            return detachCopy(frame.image, rect: CGRect(x: 0, y: y, width: width, height: height))
        }
        guard let cropped = frame.image.cropping(to: CGRect(x: 0, y: y, width: width, height: height)),
              cropped.width > 0, cropped.height > 0 else { return nil }
        let w = cropped.width, h = cropped.height
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: resolvedColorSpace(for: frame.image), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))

        let zoneW = ScrollFrameDigest.scrollerZoneWidth(forWidth: w), x0 = w - zoneW
        var checks = [ScrollerRowCheck?](repeating: nil, count: h)
        for r in 0..<h {
            let ay = y + r + shift
            guard alternateBody.contains(ay), ay < alt.sampler.height else { continue }
            let c = ScrollerRowCheck(frame.sampler, row: y + r, other: alt.sampler, row: ay, x0: x0, width: w)
            if c.differs { checks[r] = c }
        }
        // 一份是纯底色的行能确定谁盖着滑块，顺便学滑块的明暗方向
        var covered = [Bool?](repeating: nil, count: h)
        for r in 0..<h {
            guard let c = checks[r], let sure = c.confidentFrameCovered else { continue }
            covered[r] = sure
            polarity += (c.frameBrighter > 0) == sure ? 1 : -1
        }
        polarity = max(-64, min(64, polarity))
        // 压着文字的行分不出谁干净：同一个滑块在一帧里是连续的一段，沿用这段不同行里最近的确定结论；
        // 整段都没有底色行时才看明暗方向
        func nearestConfident(_ r: Int) -> Bool? {
            var d = 1, upOpen = true, downOpen = true
            while upOpen || downOpen {
                if upOpen {
                    if r - d < 0 || checks[r - d] == nil { upOpen = false } else if let v = checks[r - d]?.confidentFrameCovered { return v }
                }
                if downOpen {
                    if r + d >= h || checks[r + d] == nil { downOpen = false } else if let v = checks[r + d]?.confidentFrameCovered { return v }
                }
                d += 1
            }
            return nil
        }
        for r in 0..<h where checks[r] != nil && covered[r] == nil {
            covered[r] = nearestConfident(r) ?? checks[r]?.frameCovered(polarity: polarity)
        }
        // 连续被同一帧滑块盖住的行数就是滑块高度（条带比滑块短时只量到条带高，之后的条带会逐步变长）
        var run = 0, previous: Bool?
        for r in 0..<h {
            if let v = covered[r] { run = v == previous ? run + 1 : 1; previous = v; thumbHeight = max(thumbHeight, min(run, frame.sampler.height / 2)) }
            else { run = 0; previous = nil }
        }
        var runStart = -1
        func flush(until r: Int) {
            guard runStart >= 0 else { return }
            let n = r - runStart
            if let piece = alt.image.cropping(to: CGRect(x: x0, y: y + runStart + shift, width: zoneW, height: n)) {
                ctx.draw(piece, in: CGRect(x: x0, y: h - r, width: zoneW, height: n))
            }
            runStart = -1
        }
        for r in 0..<h {
            if covered[r] == true {
                if runStart < 0 { runStart = r }
            } else {
                flush(until: r)
            }
        }
        flush(until: h)
        return ctx.makeImage()
    }

    static func makePreviewSlice(_ src: CGImage, maxWidthPx: Int = 480) -> CGImage {
        guard src.width > maxWidthPx else { return src }
        let ratio = CGFloat(maxWidthPx) / CGFloat(src.width)
        let ph = max(1, Int((CGFloat(src.height) * ratio).rounded()))
        guard let ctx = CGContext(
            data: nil, width: maxWidthPx, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
            space: resolvedColorSpace(for: src), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return src }
        ctx.interpolationQuality = .medium
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: maxWidthPx, height: ph))
        return ctx.makeImage() ?? src
    }

    static func composeStrips(
        widthPx fullW: Int,
        totalHeightPx fullH: Int,
        strips: [CGImage],
        previewStrips: [CGImage],
        tail: CGImage?,
        previewTail: CGImage?,
        scaleDownToMaxSide: Int?,
        usePreviewSlices: Bool
    ) -> CGImage? {
        guard fullW > 0, fullH > 0 else { return nil }
        var scale: CGFloat = 1.0
        if let maxSide = scaleDownToMaxSide, max(fullW, fullH) > maxSide {
            scale = CGFloat(maxSide) / CGFloat(max(fullW, fullH))
        }
        let outW = max(1, Int((CGFloat(fullW) * scale).rounded()))
        let outH = max(1, Int((CGFloat(fullH) * scale).rounded()))
        guard let ctx = CGContext(
            data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
            space: resolvedColorSpace(for: strips.first ?? tail), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.interpolationQuality = scale < 1.0 ? .medium : .none
        var cursorTopPx = 0
        for i in strips.indices {
            let ph = strips[i].height
            let tex = (usePreviewSlices && previewStrips.indices.contains(i)) ? previewStrips[i] : strips[i]
            let dstY = CGFloat(fullH - cursorTopPx - ph) * scale
            ctx.draw(tex, in: CGRect(x: 0, y: dstY, width: CGFloat(outW), height: CGFloat(ph) * scale))
            cursorTopPx += ph
        }
        if let tail {
            let ph = tail.height
            let tex = (usePreviewSlices ? previewTail : nil) ?? tail
            let dstY = CGFloat(fullH - cursorTopPx - ph) * scale
            ctx.draw(tex, in: CGRect(x: 0, y: dstY, width: CGFloat(outW), height: CGFloat(ph) * scale))
        }
        return ctx.makeImage()
    }
}

/// 同一行正文在两帧里右缘区域的比较：哪一份被浮层滚动条的滑块盖住
struct ScrollerRowCheck {
    let differs: Bool
    /// 横向相邻像素差之和：滑块会多出左右两条边
    let frameEdges: Int
    let otherEdges: Int
    /// 不一样的像素上，本帧比另一帧亮多少（各通道差之和）
    let frameBrighter: Int

    init(_ a: PixelSampler, row ay: Int, other b: PixelSampler, row by: Int, x0: Int, width: Int) {
        var pa = samplePixel(a, max(0, x0 - 2), ay), pb = samplePixel(b, max(0, x0 - 2), by)
        var differs = false, edgesA = 0, edgesB = 0, brighter = 0
        for x in x0..<width {
            let qa = samplePixel(a, x, ay), qb = samplePixel(b, x, by)
            let d = (qa.0 - qb.0) + (qa.1 - qb.1) + (qa.2 - qb.2)
            if rgbDistance(qa, qb) > 12 { differs = true; brighter += d }
            edgesA += rgbDistance(qa, pa)
            edgesB += rgbDistance(qb, pb)
            pa = qa; pb = qb
        }
        self.differs = differs; frameEdges = edgesA; otherEdges = edgesB; frameBrighter = brighter
    }

    /// 一份是纯底色、另一份多出明显的边时能确定谁盖着滑块；都有文字时为 nil
    var confidentFrameCovered: Bool? {
        if otherEdges <= 24, frameEdges > otherEdges + 48 { return true }
        if frameEdges <= 24, otherEdges > frameEdges + 48 { return false }
        return nil
    }

    func frameCovered(polarity: Int) -> Bool {
        if let sure = confidentFrameCovered { return sure }
        if polarity != 0 { return (frameBrighter > 0) == (polarity > 0) }
        return otherEdges + 24 < frameEdges
    }
}

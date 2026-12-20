import CoreGraphics
import Foundation

/// 原位翻译的译文底色块排版与字号自适应（纯函数，可单测）。
/// - 译文按舒适字号放不下时，依次尝试向右、向下（仍不够时再向左、向上）扩进原图上的纯底色空白处，不压住其他段落、图片或控件；
/// - 单段译文处于宽敞选区时向四周纯底色空白舒展，空间充沛时放大至最佳易读字号，空间局促时平滑缩小并收紧行距，避免截断或字小难读。
/// 坐标统一为左上角原点的像素坐标。
public enum TranslationPatchLayout {
    private nonisolated(unsafe) static var growImpl: (CGRect, CGRect, [CGRect], CGFloat, (CGRect) -> Bool, (CGFloat) -> CGFloat) -> CGRect = runGrow
    private nonisolated(unsafe) static var expandImpl: (CGRect, CGRect, CGFloat, (CGRect) -> Bool) -> CGRect = runExpandIntoBlankCanvas

    /// - Parameters:
    ///   - rect: 原文段落的底色块
    ///   - bounds: 可用范围（选区图像，已留边）
    ///   - obstacles: 不能压住的区域（其他段落的底色块）
    ///   - step: 每次向外看的一条有多宽（像素），也是与旁边内容保留的间距
    ///   - isBlank: 这一条在原图上是否只有底色
    ///   - heightNeeded: 底色块宽度为给定值时，译文按目标字号排版需要的高度
    @inline(never)
    public static func grow(
        _ rect: CGRect,
        within bounds: CGRect,
        avoiding obstacles: [CGRect],
        step: CGFloat,
        isBlank: (CGRect) -> Bool,
        heightNeeded: (CGFloat) -> CGFloat
    ) -> CGRect {
        growImpl(rect, bounds, obstacles, step, isBlank, heightNeeded)
    }

    @inline(never)
    private static func runGrow(
        _ rect: CGRect,
        within bounds: CGRect,
        avoiding obstacles: [CGRect],
        step: CGFloat,
        isBlank: (CGRect) -> Bool,
        heightNeeded: (CGFloat) -> CGFloat
    ) -> CGRect {
        guard step > 0, heightNeeded(rect.width) > rect.height + 0.5 else { return rect }
        func isFree(_ strip: CGRect) -> Bool {
            bounds.insetBy(dx: -0.5, dy: -0.5).contains(strip)
                && !obstacles.contains { $0.intersection(strip).width > 0.5 && $0.intersection(strip).height > 0.5 }
                && isBlank(strip)
        }

        // 1) 向右一条一条地看，遇到内容、其他段落或边缘就停；碰到的是内容时退回一条，留出间距
        var right = rect.maxX
        while isFree(CGRect(x: right, y: rect.minY, width: step, height: rect.height)) { right += step }
        if right + step <= bounds.maxX + 0.5 { right = max(rect.maxX, right - step) }
        let maxWidthRight = right - rect.minX

        // 2) 只向右扩就能放下时，取刚好放下的最窄宽度，尽量保持原段落的形状
        if heightNeeded(maxWidthRight) <= rect.height + 0.5 {
            var lo = rect.width, hi = maxWidthRight
            for _ in 0..<12 {
                let mid = (lo + hi) * 0.5
                if heightNeeded(mid) <= rect.height + 0.5 { hi = mid } else { lo = mid }
            }
            return CGRect(x: rect.minX, y: rect.minY, width: min(maxWidthRight, ceil(hi)), height: rect.height)
        }

        // 3) 向右放不下：用最宽，再向下扩到放得下为止
        let needAfterRight = heightNeeded(maxWidthRight)
        var bottom = rect.maxY
        while bottom - rect.minY < needAfterRight,
              isFree(CGRect(x: rect.minX, y: bottom, width: maxWidthRight, height: step)) {
            bottom += step
        }
        if bottom - rect.minY < needAfterRight, bottom + step <= bounds.maxY + 0.5 {
            bottom = max(rect.maxY, bottom - step)
        }
        var current = CGRect(
            x: rect.minX,
            y: rect.minY,
            width: maxWidthRight,
            height: max(rect.height, min(needAfterRight, bottom - rect.minY))
        )
        if heightNeeded(current.width) <= current.height + 0.5 { return current }

        // 4) 靠右下角导致右+下仍放不下时，再向左、向上借用纯底色空白处，尽量少压缩字号
        var left = current.minX
        while heightNeeded(current.maxX - left) > current.height + 0.5,
              isFree(CGRect(x: left - step, y: current.minY, width: step, height: current.height)) {
            left -= step
        }
        if heightNeeded(current.maxX - left) > current.height + 0.5, left - step >= bounds.minX - 0.5 {
            left = min(current.minX, left + step)
        }
        current = CGRect(x: left, y: current.minY, width: current.maxX - left, height: current.height)
        let needAfterLeft = heightNeeded(current.width)
        if needAfterLeft <= current.height + 0.5 { return current }

        var top = current.minY
        while current.maxY - top < needAfterLeft,
              isFree(CGRect(x: current.minX, y: top - step, width: current.width, height: step)) {
            top -= step
        }
        if current.maxY - top < needAfterLeft, top - step >= bounds.minY - 0.5 {
            top = min(current.minY, top + step)
        }
        return CGRect(
            x: current.minX,
            y: top,
            width: current.width,
            height: max(current.height, min(needAfterLeft, current.maxY - top))
        )
    }

    /// 单段译文位于宽敞选区内时，向四周纯底色区域舒展底色块，供自适应字号在空间充沛时放大阅读
    @inline(never)
    public static func expandIntoBlankCanvas(
        _ rect: CGRect,
        within bounds: CGRect,
        step: CGFloat,
        isBlank: (CGRect) -> Bool
    ) -> CGRect {
        expandImpl(rect, bounds, step, isBlank)
    }

    @inline(never)
    private static func runExpandIntoBlankCanvas(
        _ rect: CGRect,
        within bounds: CGRect,
        step: CGFloat,
        isBlank: (CGRect) -> Bool
    ) -> CGRect {
        guard step > 0 else { return rect }
        func isFree(_ strip: CGRect) -> Bool {
            bounds.insetBy(dx: -0.5, dy: -0.5).contains(strip) && isBlank(strip)
        }

        var right = rect.maxX
        while isFree(CGRect(x: right, y: rect.minY, width: step, height: rect.height)) { right += step }
        if right + step <= bounds.maxX + 0.5 { right = max(rect.maxX, right - step) }

        var left = rect.minX
        while isFree(CGRect(x: left - step, y: rect.minY, width: step, height: rect.height)) { left -= step }
        if left - step >= bounds.minX - 0.5 { left = min(rect.minX, left + step) }

        let w = max(rect.width, right - left)
        var bottom = rect.maxY
        while isFree(CGRect(x: left, y: bottom, width: w, height: step)) { bottom += step }
        if bottom + step <= bounds.maxY + 0.5 { bottom = max(rect.maxY, bottom - step) }

        var top = rect.minY
        while isFree(CGRect(x: left, y: top - step, width: w, height: step)) { top -= step }
        if top - step >= bounds.minY - 0.5 { top = min(rect.minY, top + step) }

        return CGRect(x: left, y: top, width: w, height: max(rect.height, bottom - top))
    }

    /// 消除紧邻原文底色块因内边距或 Vision 边界框外扩导致的竖向互叠（左上角原点像素坐标）：
    /// 若两块在水平方向有重叠且加垫后纵向互压，按原始框中缝切分并保留 1px 清晰间隙，杜绝下一段涂抹盖掉上一段半行字。
    public static func resolveVerticalOverlaps(
        _ paddedRects: [CGRect],
        rawBoxes: [CGRect],
        gap: CGFloat = 1.0
    ) -> [CGRect] {
        guard paddedRects.count == rawBoxes.count, paddedRects.count > 1 else { return paddedRects }
        var rects = paddedRects
        let halfGap = max(0, gap * 0.5)
        for i in 0..<rects.count {
            for j in (i + 1)..<rects.count {
                let hOverlap = min(rects[i].maxX, rects[j].maxX) - max(rects[i].minX, rects[j].minX)
                guard hOverlap > 2.0 else { continue }
                let (topIdx, botIdx) = rawBoxes[i].midY <= rawBoxes[j].midY ? (i, j) : (j, i)
                guard rects[topIdx].maxY > rects[botIdx].minY - gap else { continue }
                // 仅当两块原始框不是嵌套包含关系时按中缝切开
                let rawTop = rawBoxes[topIdx], rawBot = rawBoxes[botIdx]
                guard rawBot.midY > rawTop.midY + 2.0 else { continue }
                let rawMid = (rawTop.maxY + rawBot.minY) * 0.5
                let minSplit = rects[topIdx].minY + min(8.0, rects[topIdx].height * 0.5)
                let maxSplit = rects[botIdx].maxY - min(8.0, rects[botIdx].height * 0.5)
                guard maxSplit >= minSplit else { continue }
                let splitY = min(maxSplit, max(minSplit, rawMid))
                let newTopMaxY = max(rects[topIdx].minY + 6.0, min(rects[topIdx].maxY, splitY - halfGap))
                let newBotMinY = min(rects[botIdx].maxY - 6.0, max(rects[botIdx].minY, splitY + halfGap))
                rects[topIdx] = CGRect(x: rects[topIdx].minX, y: rects[topIdx].minY, width: rects[topIdx].width, height: max(6.0, newTopMaxY - rects[topIdx].minY))
                rects[botIdx] = CGRect(x: rects[botIdx].minX, y: newBotMinY, width: rects[botIdx].width, height: max(6.0, rects[botIdx].maxY - newBotMinY))
            }
        }
        return rects
    }

    /// 计算自适应字号上下界（像素单位）：
    /// - 单段选区空间充沛时允许大幅放大易读；
    /// - 多段整页严格锚定原始行高（最多微幅放大 ~12%），避免状态栏/空旷段落爆成 24pt 巨字、保持全页字号自然协调。
    public static func adaptiveFontRange(
        boxSize: CGSize,
        baseLineHeight: CGFloat,
        scale sc: CGFloat,
        isSingleBlock: Bool
    ) -> (minPt: CGFloat, maxPt: CGFloat, preferredPt: CGFloat) {
        let s = max(1.0, sc)
        let origPt = max(9.0 * s, baseLineHeight * 0.80)
        let minPt = min(origPt, 6.0 * s)
        let hardMax: CGFloat = isSingleBlock
            ? min(max(origPt * 3.0, 44.0 * s), 56.0 * s)
            : min(max(origPt * 1.12, origPt + 1.5 * s), 34.0 * s)
        let maxPt = max(minPt, min(hardMax, boxSize.height))
        let preferredPt = isSingleBlock
            ? min(hardMax, max(13.5 * s, origPt * 1.15))
            : min(hardMax, origPt * 1.02)
        return (minPt, maxPt, preferredPt)
    }

    /// 随底色块尺寸自适应计算内边距：极窄/极矮小框紧凑留白（不贴边且把空间留给字形），宽敞大框给出舒展呼吸边距
    public static func adaptiveTextInsets(for rectSize: CGSize, scale sc: CGFloat, isSingleBlock: Bool) -> (dx: CGFloat, dy: CGFloat) {
        let s = max(1.0, sc)
        let dx: CGFloat
        let dy: CGFloat
        if isSingleBlock {
            dx = rectSize.width < 90 * s ? min(4 * s, max(2.0 * s, rectSize.width * 0.045)) : min(14 * s, max(4 * s, rectSize.width * 0.045))
            dy = rectSize.height < 36 * s ? min(3 * s, max(1.5 * s, rectSize.height * 0.07)) : min(10 * s, max(2.5 * s, rectSize.height * 0.055))
        } else {
            dx = rectSize.width < 70 * s ? min(3.5 * s, max(2.0 * s, rectSize.width * 0.045)) : (4 * s)
            dy = rectSize.height < 32 * s ? min(2.5 * s, max(1.2 * s, rectSize.height * 0.06)) : (2 * s)
        }
        return (dx, dy)
    }

    /// 在 `[minPt, maxPt]` 区间内二分求解可完整容纳译文的最大字号
    public static func bestFittingFontSize(
        minPt: CGFloat,
        maxPt: CGFloat,
        iterations: Int = 12,
        fits: (CGFloat) -> Bool
    ) -> CGFloat {
        guard maxPt > minPt + 0.05 else { return minPt }
        if fits(maxPt) { return maxPt }
        var lo = minPt, hi = maxPt, best = minPt
        for _ in 0..<max(1, iterations) {
            let mid = (lo + hi) * 0.5
            if fits(mid) {
                best = mid
                lo = mid
            } else {
                hi = mid
            }
        }
        return best
    }

    /// 随字号松紧自适应调整多行行距：空间充沛时舒展易读，被迫缩小时收紧行距把空间留给字形本身
    public static func adaptiveLineSpacing(pointSize pt: CGFloat, baseLineHeight: CGFloat, scale sc: CGFloat) -> CGFloat {
        let s = max(1.0, sc)
        let origPt = max(10.0 * s, baseLineHeight * 0.82)
        let ratio = min(1.0, max(0.0, pt / max(1.0, origPt)))
        let factor = 0.05 + 0.13 * ratio // 紧缩时 ~0.06×pt，正常/放大时 ~0.18×pt
        return max(0.6 * s, pt * factor)
    }
}

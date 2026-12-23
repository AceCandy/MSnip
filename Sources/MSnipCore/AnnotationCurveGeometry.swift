import CoreGraphics
import Foundation

/// 直线与箭头平滑曲线几何引擎：
/// - 基于向心 Catmull-Rom（α = 0.5）转精确三次贝塞尔，保证曲线严格穿过用户拖动的每一个锚点且无自交尖点；
/// - 提供 De Casteljau 弧长裁切（防粗箭杆穿出箭尖）、沿曲线切向对齐箭头以及渐宽燕尾/V 形开放箭尖矢量路径构建。
public struct CubicSegment: Equatable, Sendable {
    public let p0: CGPoint
    public let c1: CGPoint
    public let c2: CGPoint
    public let p3: CGPoint

    public init(p0: CGPoint, c1: CGPoint, c2: CGPoint, p3: CGPoint) {
        self.p0 = p0
        self.c1 = c1
        self.c2 = c2
        self.p3 = p3
    }
}

public enum AnnotationCurve {
    public static let maxAnchors = 8
    public static let minInsertSegmentLength: CGFloat = 24.0

    public static func controlPoints(from: CGPoint, to: CGPoint, anchors: [CGPoint]) -> [CGPoint] {
        var pts: [CGPoint] = []
        pts.reserveCapacity(anchors.count + 2)
        pts.append(from)
        pts.append(contentsOf: anchors)
        pts.append(to)
        return pts
    }

    /// 将 `[from] + anchors + [to]` 转换为连续平滑的三次贝塞尔段序列
    public static func segments(from: CGPoint, to: CGPoint, anchors: [CGPoint]) -> [CubicSegment] {
        if anchors.isEmpty {
            let c1 = CGPoint(x: from.x + (to.x - from.x) / 3.0, y: from.y + (to.y - from.y) / 3.0)
            let c2 = CGPoint(x: from.x + (to.x - from.x) * (2.0 / 3.0), y: from.y + (to.y - from.y) * (2.0 / 3.0))
            return [CubicSegment(p0: from, c1: c1, c2: c2, p3: to)]
        }
        let pts = controlPoints(from: from, to: to, anchors: anchors)
        let n = pts.count
        var out: [CubicSegment] = []
        out.reserveCapacity(n - 1)
        for i in 0..<(n - 1) {
            let q1 = pts[i]
            let q2 = pts[i + 1]
            let q0 = (i > 0) ? pts[i - 1] : CGPoint(x: 2 * q1.x - q2.x, y: 2 * q1.y - q2.y)
            let q3 = (i + 2 < n) ? pts[i + 2] : CGPoint(x: 2 * q2.x - q1.x, y: 2 * q2.y - q1.y)

            let dt0 = max(1e-3, sqrt(hypot(q1.x - q0.x, q1.y - q0.y)))
            let dt1 = max(1e-3, sqrt(hypot(q2.x - q1.x, q2.y - q1.y)))
            let dt2 = max(1e-3, sqrt(hypot(q3.x - q2.x, q3.y - q2.y)))

            let m1x = dt1 * ((q1.x - q0.x) / dt0 - (q2.x - q0.x) / (dt0 + dt1) + (q2.x - q1.x) / dt1)
            let m1y = dt1 * ((q1.y - q0.y) / dt0 - (q2.y - q0.y) / (dt0 + dt1) + (q2.y - q1.y) / dt1)
            let m2x = dt1 * ((q2.x - q1.x) / dt1 - (q3.x - q1.x) / (dt1 + dt2) + (q3.x - q2.x) / dt2)
            let m2y = dt1 * ((q2.y - q1.y) / dt1 - (q3.y - q1.y) / (dt1 + dt2) + (q3.y - q2.y) / dt2)

            let c1 = CGPoint(x: q1.x + m1x / 3.0, y: q1.y + m1y / 3.0)
            let c2 = CGPoint(x: q2.x - m2x / 3.0, y: q2.y - m2y / 3.0)
            out.append(CubicSegment(p0: q1, c1: c1, c2: c2, p3: q2))
        }
        return out
    }

    public static func evaluate(_ seg: CubicSegment, t: CGFloat) -> CGPoint {
        let u = 1.0 - t
        let uu = u * u
        let tt = t * t
        let x = uu * u * seg.p0.x + 3 * uu * t * seg.c1.x + 3 * u * tt * seg.c2.x + tt * t * seg.p3.x
        let y = uu * u * seg.p0.y + 3 * uu * t * seg.c1.y + 3 * u * tt * seg.c2.y + tt * t * seg.p3.y
        return CGPoint(x: x, y: y)
    }

    public static func midpoint(of seg: CubicSegment) -> CGPoint {
        evaluate(seg, t: 0.5)
    }

    public static func sample(segments: [CubicSegment], stepsPerSegment: Int = 16) -> [CGPoint] {
        guard let first = segments.first else { return [] }
        let steps = max(2, stepsPerSegment)
        var out: [CGPoint] = [first.p0]
        out.reserveCapacity(segments.count * steps + 1)
        for seg in segments {
            for s in 1...steps {
                out.append(evaluate(seg, t: CGFloat(s) / CGFloat(steps)))
            }
        }
        return out
    }

    public static func polyline(from: CGPoint, to: CGPoint, anchors: [CGPoint], stepsPerSegment: Int = 16) -> [CGPoint] {
        if anchors.isEmpty { return [from, to] }
        return sample(segments: segments(from: from, to: to, anchors: anchors), stepsPerSegment: stepsPerSegment)
    }

    public static func arcLength(of polyline: [CGPoint]) -> CGFloat {
        guard polyline.count >= 2 else { return 0 }
        var total: CGFloat = 0
        for i in 0..<(polyline.count - 1) {
            total += hypot(polyline[i + 1].x - polyline[i].x, polyline[i + 1].y - polyline[i].y)
        }
        return total
    }

    /// 沿折线从末端回退 `dist` 弧长处的点（供曲线箭头按割线对齐箭尖，确保任何曲率下箭底都精准居中于箭杆）
    public static func pointFromEnd(_ dist: CGFloat, along polyline: [CGPoint]) -> CGPoint {
        guard let last = polyline.last else { return .zero }
        guard polyline.count >= 2, dist > 0 else { return last }
        var rem = dist
        for i in stride(from: polyline.count - 1, through: 1, by: -1) {
            let b = polyline[i], a = polyline[i - 1]
            let d = hypot(b.x - a.x, b.y - a.y)
            if d >= rem && d > 1e-5 {
                let ratio = rem / d
                return CGPoint(x: b.x + (a.x - b.x) * ratio, y: b.y + (a.y - b.y) * ratio)
            }
            rem -= d
        }
        return polyline[0]
    }

    /// 沿折线从起点前进 `dist` 弧长处的点（供双向箭头起点箭尖对齐）
    public static func pointFromStart(_ dist: CGFloat, along polyline: [CGPoint]) -> CGPoint {
        guard let first = polyline.first else { return .zero }
        guard polyline.count >= 2, dist > 0 else { return first }
        var rem = dist
        for i in 0..<(polyline.count - 1) {
            let a = polyline[i], b = polyline[i + 1]
            let d = hypot(b.x - a.x, b.y - a.y)
            if d >= rem && d > 1e-5 {
                let ratio = rem / d
                return CGPoint(x: a.x + (b.x - a.x) * ratio, y: a.y + (b.y - a.y) * ratio)
            }
            rem -= d
        }
        return polyline[polyline.count - 1]
    }

    private static func splitCubic(_ seg: CubicSegment, at t: CGFloat) -> (left: CubicSegment, right: CubicSegment) {
        func lerp(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
        let p01 = lerp(seg.p0, seg.c1)
        let p12 = lerp(seg.c1, seg.c2)
        let p23 = lerp(seg.c2, seg.p3)
        let p012 = lerp(p01, p12)
        let p123 = lerp(p12, p23)
        let mid = lerp(p012, p123)
        return (
            CubicSegment(p0: seg.p0, c1: p01, c2: p012, p3: mid),
            CubicSegment(p0: mid, c1: p123, c2: p23, p3: seg.p3)
        )
    }

    private static func segmentLength(_ seg: CubicSegment, steps: Int = 16) -> CGFloat {
        var prev = seg.p0
        var total: CGFloat = 0
        for s in 1...steps {
            let cur = evaluate(seg, t: CGFloat(s) / CGFloat(steps))
            total += hypot(cur.x - prev.x, cur.y - prev.y)
            prev = cur
        }
        return total
    }

    private static func paramAtArcLength(_ target: CGFloat, in seg: CubicSegment, steps: Int = 16) -> CGFloat {
        guard target > 0 else { return 0 }
        var prev = seg.p0
        var acc: CGFloat = 0
        for s in 1...steps {
            let t1 = CGFloat(s) / CGFloat(steps)
            let cur = evaluate(seg, t: t1)
            let d = hypot(cur.x - prev.x, cur.y - prev.y)
            if acc + d >= target && d > 1e-5 {
                let t0 = CGFloat(s - 1) / CGFloat(steps)
                return t0 + (t1 - t0) * ((target - acc) / d)
            }
            acc += d
            prev = cur
        }
        return 1.0
    }

    /// 按首尾弧长精确裁切贝塞尔段序列，供实线/虚线曲线箭杆渲染
    public static func trimmedBezierPath(segments: [CubicSegment], trimStart: CGFloat, trimEnd: CGFloat) -> CGPath? {
        guard !segments.isEmpty else { return nil }
        let lengths = segments.map { segmentLength($0) }
        let total = lengths.reduce(0, +)
        let startDist = max(0, trimStart)
        let endDist = total - max(0, trimEnd)
        guard endDist > startDist + 0.5 else { return nil }

        let path = CGMutablePath()
        var started = false
        var acc: CGFloat = 0
        for (seg, len) in zip(segments, lengths) {
            let segStart = acc
            let segEnd = acc + len
            acc = segEnd
            guard segEnd > startDist && segStart < endDist && len > 1e-4 else { continue }

            let localStart = max(0, startDist - segStart)
            let localEnd = min(len, endDist - segStart)
            var active = seg
            var tStart: CGFloat = 0
            if localStart > 0.01 {
                tStart = paramAtArcLength(localStart, in: active)
                active = splitCubic(active, at: tStart).right
            }
            if localEnd < len - 0.01 {
                let remLen = max(0.01, localEnd - localStart)
                let tEnd = paramAtArcLength(remLen, in: active)
                active = splitCubic(active, at: tEnd).left
            }
            if !started {
                path.move(to: active.p0)
                started = true
            }
            path.addCurve(to: active.p3, control1: active.c1, control2: active.c2)
        }
        return started ? path : nil
    }

    /// 构造渐宽燕尾实心箭头闭合路径（直箭头与多锚点曲线箭头共用同一几何算法）
    public static func taperedArrowPath(polyline: [CGPoint], lineWidth: CGFloat) -> CGPath? {
        guard polyline.count >= 2 else { return nil }
        let totalLen = arcLength(of: polyline)
        guard totalLen >= 2.0, let tip = polyline.last else { return nil }

        let headLen = min(totalLen * 0.88, max(13.0, lineWidth * 4.4))
        let halfWing = headLen * 0.44
        let notchBack = headLen * 0.72
        let tailHalfW = max(0.85, lineWidth * 0.24)
        let neckHalfW = min(halfWing * 0.58, max(1.9, lineWidth * 0.62))

        let axisAnchor = pointFromEnd(headLen, along: polyline)
        let dx = tip.x - axisAnchor.x, dy = tip.y - axisAnchor.y
        let axisLen = hypot(dx, dy)
        guard axisLen > 1e-4 else { return nil }
        let ux = dx / axisLen, uy = dy / axisLen
        let px = -uy, py = ux

        let wingBase = CGPoint(x: tip.x - ux * headLen, y: tip.y - uy * headLen)
        let leftWing = CGPoint(x: wingBase.x + px * halfWing, y: wingBase.y + py * halfWing)
        let rightWing = CGPoint(x: wingBase.x - px * halfWing, y: wingBase.y - py * halfWing)

        let shaftLen = max(0, totalLen - notchBack)
        if shaftLen < 1.5 {
            let notch = CGPoint(x: tip.x - ux * notchBack, y: tip.y - uy * notchBack)
            let p = CGMutablePath()
            p.move(to: tip); p.addLine(to: leftWing); p.addLine(to: notch); p.addLine(to: rightWing); p.closeSubpath()
            return p
        }

        // 截取 0...shaftLen 的箭杆折线
        var shaft: [CGPoint] = [polyline[0]]
        var acc: CGFloat = 0
        for i in 0..<(polyline.count - 1) {
            let a = polyline[i], b = polyline[i + 1]
            let d = hypot(b.x - a.x, b.y - a.y)
            guard d > 1e-5 else { continue }
            if acc + d >= shaftLen {
                let ratio = (shaftLen - acc) / d
                shaft.append(CGPoint(x: a.x + (b.x - a.x) * ratio, y: a.y + (b.y - a.y) * ratio))
                break
            }
            shaft.append(b)
            acc += d
        }
        guard shaft.count >= 2 else { return nil }

        var leftRail: [CGPoint] = []
        var rightRail: [CGPoint] = []
        leftRail.reserveCapacity(shaft.count)
        rightRail.reserveCapacity(shaft.count)

        var distAcc: CGFloat = 0
        for i in 0..<shaft.count {
            if i > 0 { distAcc += hypot(shaft[i].x - shaft[i - 1].x, shaft[i].y - shaft[i - 1].y) }
            let t = min(1.0, max(0.0, distAcc / max(1.0, shaftLen)))
            let hw = tailHalfW + (neckHalfW - tailHalfW) * pow(t, 0.85)
            let prev = shaft[max(0, i - 1)]
            let next = shaft[min(shaft.count - 1, i + 1)]
            let tx = next.x - prev.x, ty = next.y - prev.y
            let tl = hypot(tx, ty)
            let nx = tl > 1e-5 ? -ty / tl : px
            let ny = tl > 1e-5 ? tx / tl : py
            leftRail.append(CGPoint(x: shaft[i].x + nx * hw, y: shaft[i].y + ny * hw))
            rightRail.append(CGPoint(x: shaft[i].x - nx * hw, y: shaft[i].y - ny * hw))
        }

        let path = CGMutablePath()
        path.move(to: leftRail[0])
        for pt in leftRail.dropFirst() { path.addLine(to: pt) }
        path.addLine(to: leftWing)
        path.addLine(to: tip)
        path.addLine(to: rightWing)
        for pt in rightRail.reversed() { path.addLine(to: pt) }
        // 尾端柔和圆头封口
        let tailDirX = shaft[0].x - shaft[1].x, tailDirY = shaft[0].y - shaft[1].y
        let tailLen = max(1e-4, hypot(tailDirX, tailDirY))
        let capCtrl = CGPoint(
            x: shaft[0].x + (tailDirX / tailLen) * tailHalfW * 1.15,
            y: shaft[0].y + (tailDirY / tailLen) * tailHalfW * 1.15
        )
        path.addQuadCurve(to: leftRail[0], control: capCtrl)
        path.closeSubpath()
        return path
    }

    // MARK: - 矢量渲染辅助（虚线、柔光阴影、曲线直线与 4 种箭头形态）

    public static func dashLengths(for lineWidth: CGFloat) -> [CGFloat] {
        // 圆头线帽会在每段虚线两端各延伸 0.5 * lineWidth，留足间距保证任意线宽下虚线间隙清晰利落
        [max(5.5, lineWidth * 2.1), max(7.5, lineWidth * 2.6)]
    }

    public static func applyAnnotationShadow(in ctx: CGContext) {
        ctx.setShadow(
            offset: CGSize(width: 0, height: -1.0),
            blur: 2.2,
            color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.24)
        )
    }

    public static func drawLine(from: CGPoint, to: CGPoint, anchors: [CGPoint], style: AnnotationStyle, in ctx: CGContext) {
        ctx.saveGState()
        applyAnnotationShadow(in: ctx)
        if style.dashed { ctx.setLineDash(phase: 0, lengths: dashLengths(for: style.lineWidth)) }
        if anchors.isEmpty {
            ctx.move(to: from)
            ctx.addLine(to: to)
        } else {
            let segs = segments(from: from, to: to, anchors: anchors)
            if let first = segs.first {
                ctx.move(to: first.p0)
                for s in segs { ctx.addCurve(to: s.p3, control1: s.c1, control2: s.c2) }
            }
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    public static func drawArrow(from: CGPoint, to: CGPoint, anchors: [CGPoint], style: AnnotationStyle, in ctx: CGContext) {
        let segs = segments(from: from, to: to, anchors: anchors)
        let poly = anchors.isEmpty ? [from, to] : sample(segments: segs, stepsPerSegment: 16)
        let totalLen = arcLength(of: poly)
        guard totalLen >= 1.0 else { return }

        ctx.saveGState()
        applyAnnotationShadow(in: ctx)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        defer {
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }

        let lw = style.lineWidth
        let dash = style.dashed ? dashLengths(for: lw) : []

        func strokeShaft(trimStart: CGFloat, trimEnd: CGFloat, cap: CGLineCap) {
            guard let shaft = trimmedBezierPath(segments: segs, trimStart: trimStart, trimEnd: trimEnd) else { return }
            ctx.saveGState()
            ctx.setLineCap(cap)
            if !dash.isEmpty { ctx.setLineDash(phase: 0, lengths: dash) }
            ctx.addPath(shaft)
            ctx.strokePath()
            ctx.restoreGState()
        }

        func fillHead(tip: CGPoint, anchorBack: CGPoint, headLen: CGFloat, swallowtail: Bool) {
            let dx = tip.x - anchorBack.x, dy = tip.y - anchorBack.y
            let d = hypot(dx, dy)
            guard d > 1e-4 else { return }
            let ux = dx / d, uy = dy / d
            let px = -uy, py = ux
            let halfWing = headLen * (swallowtail ? 0.44 : 0.46)
            let base = CGPoint(x: tip.x - ux * headLen, y: tip.y - uy * headLen)
            let leftWing = CGPoint(x: base.x + px * halfWing, y: base.y + py * halfWing)
            let rightWing = CGPoint(x: base.x - px * halfWing, y: base.y - py * halfWing)
            ctx.beginPath()
            ctx.move(to: tip)
            ctx.addLine(to: leftWing)
            if swallowtail {
                ctx.addLine(to: CGPoint(x: tip.x - ux * headLen * 0.72, y: tip.y - uy * headLen * 0.72))
            }
            ctx.addLine(to: rightWing)
            ctx.closePath()
            ctx.fillPath()
        }

        func strokeOpenVHead(tip: CGPoint, anchorBack: CGPoint, headLen: CGFloat) {
            let dx = tip.x - anchorBack.x, dy = tip.y - anchorBack.y
            let d = hypot(dx, dy)
            guard d > 1e-4 else { return }
            let ux = dx / d, uy = dy / d
            let px = -uy, py = ux
            let halfWing = headLen * 0.56
            let base = CGPoint(x: tip.x - ux * headLen, y: tip.y - uy * headLen)
            let leftWing = CGPoint(x: base.x + px * halfWing, y: base.y + py * halfWing)
            let rightWing = CGPoint(x: base.x - px * halfWing, y: base.y - py * halfWing)
            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.move(to: leftWing)
            ctx.addLine(to: tip)
            ctx.addLine(to: rightWing)
            ctx.strokePath()
            ctx.restoreGState()
        }

        switch style.arrowStyle {
        case .tapered:
            if !style.dashed, let path = taperedArrowPath(polyline: poly, lineWidth: lw) {
                ctx.addPath(path)
                ctx.fillPath()
            } else {
                let headLen = min(totalLen * 0.88, max(13.0, lw * 4.4))
                strokeShaft(trimStart: 0, trimEnd: headLen * 0.65, cap: .round)
                fillHead(tip: to, anchorBack: pointFromEnd(headLen, along: poly), headLen: headLen, swallowtail: true)
            }

        case .classic:
            let headLen = min(totalLen, max(12.0, lw * 4.2))
            let depth = min(headLen * 0.5, max(1.0, lw * 0.4))
            strokeShaft(trimStart: 0, trimEnd: max(0, headLen - depth), cap: .butt)
            fillHead(tip: to, anchorBack: pointFromEnd(headLen, along: poly), headLen: headLen, swallowtail: false)

        case .openV:
            let headLen = min(totalLen * 0.85, max(11.0, lw * 3.8))
            strokeShaft(trimStart: 0, trimEnd: min(totalLen * 0.25, lw * 0.35), cap: .round)
            strokeOpenVHead(tip: to, anchorBack: pointFromEnd(headLen, along: poly), headLen: headLen)

        case .double:
            let headLen = min(totalLen * 0.44, max(12.0, lw * 4.0))
            let depth = min(headLen * 0.5, max(1.0, lw * 0.4))
            let trim = max(0, headLen - depth)
            strokeShaft(trimStart: trim, trimEnd: trim, cap: .butt)
            fillHead(tip: to, anchorBack: pointFromEnd(headLen, along: poly), headLen: headLen, swallowtail: false)
            fillHead(tip: from, anchorBack: pointFromStart(headLen, along: poly), headLen: headLen, swallowtail: false)
        }
    }
}

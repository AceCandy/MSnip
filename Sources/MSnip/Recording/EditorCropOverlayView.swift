import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 剪映式画面空间裁剪覆盖层：
/// - 在带有 14pt 安全边距的画布中绘制四角粗白 L 型手柄 + 四边短杠 + 三分辅助线（手柄绝不贴边难抓）
/// - 全图态下直接在画面中拖拉即可像截图一样框选；已有裁剪框时支持 8 向拖拽（兼容比例锁定）与框内平移
/// - 退出裁剪态后自动隐藏，由舞台直接展示放大后的裁切成品（所见即所得）
final class EditorCropOverlayView: NSView {
    static let editStageInset: CGFloat = 14

    var mediaPixelSize: CGSize = .zero { didSet { needsDisplay = true } }
    var normalizedCropRect: CGRect? { didSet { needsDisplay = true } }
    var aspectPreset: CropAspectPreset = .free { didSet { needsDisplay = true } }
    var isEditingCrop: Bool = false { didSet { isHidden = !isEditingCrop; needsDisplay = true } }
    var onCropChanged: ((CGRect?) -> Void)?

    private enum DragMode {
        case drawNew(originNorm: CGPoint)
        case move
        case handle(ResizeHandle)
    }

    private var activeDrag: DragMode?
    private var dragStartPoint: CGPoint = .zero
    private var dragStartNormRect = CGRect(x: 0, y: 0, width: 1, height: 1)

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isEditingCrop else { return nil }
        return super.hitTest(point)
    }

    /// 裁剪编辑态下的视频显示区（留出 14pt 黑底呼吸边距，让四角 L 手柄清晰悬空）
    var fittedMediaRect: CGRect {
        let padded = bounds.insetBy(dx: Self.editStageInset, dy: Self.editStageInset)
        guard mediaPixelSize.width >= 2, mediaPixelSize.height >= 2, padded.width >= 8, padded.height >= 8 else {
            return padded
        }
        let unit = Geometry.aspectFitUnitRect(content: mediaPixelSize, container: padded.size)
        return CGRect(
            x: padded.minX + unit.minX * padded.width,
            y: padded.minY + unit.minY * padded.height,
            width: unit.width * padded.width,
            height: unit.height * padded.height
        )
    }

    private func currentCropRectInSelf() -> CGRect {
        let mr = fittedMediaRect
        let n = normalizedCropRect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        return CGRect(
            x: mr.minX + n.minX * mr.width,
            y: mr.minY + n.minY * mr.height,
            width: n.width * mr.width,
            height: n.height * mr.height
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    private func hitMode(at p: CGPoint) -> DragMode? {
        let r = currentCropRectInSelf()
        for h in ResizeHandle.allCases {
            let c = h.point(in: r)
            if hypot(p.x - c.x, p.y - c.y) <= 14 {
                return .handle(h)
            }
        }
        let mr = fittedMediaRect
        if normalizedCropRect == nil, mr.contains(p) {
            let nx = min(1, max(0, (p.x - mr.minX) / max(1, mr.width)))
            let ny = min(1, max(0, (p.y - mr.minY) / max(1, mr.height)))
            return .drawNew(originNorm: CGPoint(x: nx, y: ny))
        }
        if r.contains(p) { return .move }
        if mr.contains(p) {
            let nx = min(1, max(0, (p.x - mr.minX) / max(1, mr.width)))
            let ny = min(1, max(0, (p.y - mr.minY) / max(1, mr.height)))
            return .drawNew(originNorm: CGPoint(x: nx, y: ny))
        }
        return nil
    }

    private func cursor(for mode: DragMode?) -> NSCursor {
        guard let mode else { return .arrow }
        switch mode {
        case .drawNew: return .crosshair
        case .move:    return .openHand
        case .handle(let h):
            switch h {
            case .left, .right: return .resizeLeftRight
            case .top, .bottom: return .resizeUpDown
            default:            return .crosshair
            }
        }
    }

    override func mouseMoved(with event: NSEvent) {
        guard isEditingCrop else { return }
        cursor(for: hitMode(at: convert(event.locationInWindow, from: nil))).set()
    }

    override func mouseExited(with event: NSEvent) {
        if activeDrag == nil { NSCursor.arrow.set() }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEditingCrop else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard let mode = hitMode(at: p) else { return }
        activeDrag = mode
        dragStartPoint = p
        dragStartNormRect = normalizedCropRect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        if case .move = mode { NSCursor.closedHand.set() } else { cursor(for: mode).set() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEditingCrop, let mode = activeDrag else { return }
        let mr = fittedMediaRect
        guard mr.width >= 8, mr.height >= 8 else { return }
        let p = convert(event.locationInWindow, from: nil)

        let next: CGRect
        switch mode {
        case .drawNew(let origin):
            let curX = min(1, max(0, (p.x - mr.minX) / mr.width))
            let curY = min(1, max(0, (p.y - mr.minY) / mr.height))
            var raw = Geometry.normalizedRect(from: origin, to: CGPoint(x: curX, y: curY))
            if let ratio = aspectPreset.ratio, mediaPixelSize.width >= 2, mediaPixelSize.height >= 2 {
                raw = enforceAspect(raw, anchor: origin, targetRatio: ratio, mediaSize: mediaPixelSize)
            }
            guard raw.width >= 0.04 || raw.height >= 0.04 else { return }
            next = raw
        case .move:
            let dnX = (p.x - dragStartPoint.x) / mr.width
            let dnY = (p.y - dragStartPoint.y) / mr.height
            let nx = min(max(0, dragStartNormRect.minX + dnX), 1 - dragStartNormRect.width)
            let ny = min(max(0, dragStartNormRect.minY + dnY), 1 - dragStartNormRect.height)
            next = CGRect(x: nx, y: ny, width: dragStartNormRect.width, height: dragStartNormRect.height)
        case .handle(let h):
            let dnX = (p.x - dragStartPoint.x) / mr.width
            let dnY = (p.y - dragStartPoint.y) / mr.height
            let lockAspect = (aspectPreset.ratio != nil)
            let resized = h.resizedRect(from: dragStartNormRect, delta: CGPoint(x: dnX, y: dnY), minSize: 0.08, preserveAspect: lockAspect)
            let x0 = min(max(0, resized.minX), 0.92)
            let y0 = min(max(0, resized.minY), 0.92)
            let x1 = max(x0 + 0.08, min(1, resized.maxX))
            let y1 = max(y0 + 0.08, min(1, resized.maxY))
            var cand = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
            if let ratio = aspectPreset.ratio, mediaPixelSize.width >= 2, mediaPixelSize.height >= 2 {
                cand = clampRectToAspect(cand, targetRatio: ratio, mediaSize: mediaPixelSize)
            }
            next = cand
        }
        let clean = MediaClipEditPlan.sanitizedCropRect(next)
        normalizedCropRect = clean
        onCropChanged?(clean)
    }

    override func mouseUp(with event: NSEvent) {
        activeDrag = nil
        if isEditingCrop {
            cursor(for: hitMode(at: convert(event.locationInWindow, from: nil))).set()
        } else {
            NSCursor.arrow.set()
        }
    }

    private func enforceAspect(_ r: CGRect, anchor: CGPoint, targetRatio: CGFloat, mediaSize: CGSize) -> CGRect {
        let normRatio = targetRatio / max(0.01, mediaSize.width / mediaSize.height)
        var w = r.width, h = r.height
        if w / max(0.001, h) > normRatio { w = h * normRatio } else { h = w / max(0.001, normRatio) }
        let x = (r.minX < anchor.x) ? max(0, anchor.x - w) : anchor.x
        let y = (r.minY < anchor.y) ? max(0, anchor.y - h) : anchor.y
        return CGRect(x: x, y: y, width: min(1 - x, w), height: min(1 - y, h))
    }

    private func clampRectToAspect(_ r: CGRect, targetRatio: CGFloat, mediaSize: CGSize) -> CGRect {
        let normRatio = targetRatio / max(0.01, mediaSize.width / mediaSize.height)
        var w = r.width, h = r.height
        if w / max(0.001, h) > normRatio { w = h * normRatio } else { h = w / max(0.001, normRatio) }
        let cx = r.midX, cy = r.midY
        let x = min(max(0, cx - w * 0.5), 1 - w)
        let y = min(max(0, cy - h * 0.5), 1 - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isEditingCrop, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let mr = fittedMediaRect
        let cr = currentCropRectInSelf()
        guard mr.width > 4, mr.height > 4, cr.width > 4, cr.height > 4 else { return }

        // 1) 裁剪框外暗化遮罩
        ctx.saveGState()
        let maskPath = CGMutablePath()
        maskPath.addRect(mr)
        maskPath.addRect(cr)
        ctx.addPath(maskPath)
        ctx.setFillColor(MSnipUITheme.rgba(0x00000099).cgColor)
        ctx.fillPath(using: .evenOdd)

        // 2) 三分辅助线
        ctx.setStrokeColor(MSnipUITheme.rgba(0xFFFFFF47).cgColor)
        ctx.setLineWidth(0.75)
        for i in 1...2 {
            let gx = cr.minX + cr.width * CGFloat(i) / 3.0
            let gy = cr.minY + cr.height * CGFloat(i) / 3.0
            ctx.move(to: CGPoint(x: gx, y: cr.minY)); ctx.addLine(to: CGPoint(x: gx, y: cr.maxY))
            ctx.move(to: CGPoint(x: cr.minX, y: gy)); ctx.addLine(to: CGPoint(x: cr.maxX, y: gy))
        }
        ctx.strokePath()

        // 3) 细白主框线
        ctx.setStrokeColor(MSnipUITheme.rgba(0xFFFFFFE0).cgColor)
        ctx.setLineWidth(1.2)
        ctx.stroke(cr.insetBy(dx: 0.5, dy: 0.5))

        // 4) 剪映式四角粗白 L 型直角手柄 + 四边居中白色短杠
        ctx.setShadow(offset: .zero, blur: 3, color: MSnipUITheme.rgba(0x0000008C).cgColor)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(3.2)
        ctx.setLineCap(.round)
        let arm: CGFloat = min(14, min(cr.width, cr.height) * 0.25)
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: cr.minX, y: cr.minY), 1, 1),
            (CGPoint(x: cr.maxX, y: cr.minY), -1, 1),
            (CGPoint(x: cr.minX, y: cr.maxY), 1, -1),
            (CGPoint(x: cr.maxX, y: cr.maxY), -1, -1)
        ]
        for (pt, sx, sy) in corners {
            ctx.move(to: CGPoint(x: pt.x + sx * arm, y: pt.y))
            ctx.addLine(to: pt)
            ctx.addLine(to: CGPoint(x: pt.x, y: pt.y + sy * arm))
        }
        let barHalf: CGFloat = min(9, min(cr.width, cr.height) * 0.16)
        ctx.move(to: CGPoint(x: cr.midX - barHalf, y: cr.minY)); ctx.addLine(to: CGPoint(x: cr.midX + barHalf, y: cr.minY))
        ctx.move(to: CGPoint(x: cr.midX - barHalf, y: cr.maxY)); ctx.addLine(to: CGPoint(x: cr.midX + barHalf, y: cr.maxY))
        ctx.move(to: CGPoint(x: cr.minX, y: cr.midY - barHalf)); ctx.addLine(to: CGPoint(x: cr.minX, y: cr.midY + barHalf))
        ctx.move(to: CGPoint(x: cr.maxX, y: cr.midY - barHalf)); ctx.addLine(to: CGPoint(x: cr.maxX, y: cr.midY + barHalf))
        ctx.strokePath()
        ctx.restoreGState()

        // 5) 左下角实时输出像素徽标
        if mediaPixelSize.width >= 2, mediaPixelSize.height >= 2 {
            let n = normalizedCropRect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
            let pw = max(2, Int((n.width * mediaPixelSize.width).rounded()) & ~1)
            let ph = max(2, Int((n.height * mediaPixelSize.height).rounded()) & ~1)
            let txt = "\(pw) × \(ph)"
            let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
            let bw = ceil(GeekTheme.measureTextWidth(txt, font: font)) + 14
            if cr.width > bw + 14 && cr.height > 28 {
                let badge = CGRect(x: cr.minX + 8, y: cr.maxY - 26, width: bw, height: 18)
                let bp = CGPath(roundedRect: badge, cornerWidth: 5, cornerHeight: 5, transform: nil)
                ctx.setFillColor(MSnipUITheme.rgba(0x141A26D6).cgColor)
                ctx.addPath(bp); ctx.fillPath()
                GeekTheme.drawText(txt, in: badge, font: font, color: .white, align: .center)
            }
        }
    }
}

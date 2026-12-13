import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 采集线程轻量节流闸门：保证 60Hz 高帧率拼接不被缩略图重绘阻塞导致 SCStream 丢帧
final class PreviewThrottleGate: @unchecked Sendable {
    private let minInterval: TimeInterval
    private var lastRenderUptime: TimeInterval = -.infinity
    private var hadLostOverlap = false

    init(minInterval: TimeInterval) { self.minInterval = minInterval }

    func shouldRender(_ step: ScrollStitcher.StepResult, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        // 暂停那帧后可能再也没有新画面。马上隐藏旧定位框，恢复时也马上显示新位置。
        let lost = step == .mismatchLostOverlap || step == .lostWhileScrollingBack
        let changed = lost != hadLostOverlap
        hadLostOverlap = lost
        if changed || step == .reachedHeightLimit || now - lastRenderUptime >= minInterval {
            lastRenderUptime = now
            return true
        }
        return false
    }
}

/// 长截图镂空穿透取景框视图（完全鼠标穿透 `ignoresMouseEvents = true`，不遮挡下方窗口滚轮）
final class LongShotBorderView: NSView, SurfaceRefreshable {
    enum StatusStyle {
        case ready
        case stitching
        case recording
        case warning
        case finishedBottom
    }

    /// 跟丢暂停时，箭头指向已截的内容：用户在往下接就提示往上滚回去，依此类推
    enum PauseArrow { case up, down, left, right }

    static let sidePad: CGFloat = 6
    static let topBadgeSpace: CGFloat = 32

    private let statusBackdrop = MSnipGlassBackdropView(frame: .zero, role: .floatingPanel, cornerRadius: 6.5, isInteractiveGlass: false)
    private let statusOverlay = LongShotStatusPillOverlayView()

    var statusText: String = L("长截图 · 请在框内向下滚动滚轮") { didSet { syncStatusPill(); needsDisplay = true } }
    var statusStyle: StatusStyle = .ready { didSet { syncStatusPill(); needsDisplay = true } }
    var countdownNumber: Int? { didSet { needsDisplay = true } }
    var countdownProgress: CGFloat = 1.0 { didSet { needsDisplay = true } }
    var countdownFormatBadge: String = "GIF"
    var pinPillInsideTop: Bool = false { didSet { syncStatusPill(); needsDisplay = true } }
    var pauseArrow: PauseArrow? { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(statusBackdrop)
        addSubview(statusOverlay)
        syncStatusPill()
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        syncStatusPill()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncStatusPill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncStatusPill()
        needsDisplay = true
    }

    func refreshSurfaceAppearance() {
        statusBackdrop.syncStyle()
        syncStatusPill()
        needsDisplay = true
    }

    private func resolvedStatusPillRect() -> CGRect {
        let captureRect = CGRect(
            x: Self.sidePad,
            y: Self.topBadgeSpace,
            width: bounds.width - Self.sidePad * 2,
            height: bounds.height - Self.topBadgeSpace - Self.sidePad
        )
        guard captureRect.width > 8, captureRect.height > 8 else { return .zero }
        let frameRect = captureRect.insetBy(dx: -1.5, dy: -1.5)
        let statusFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        let tW = GeekTheme.measureTextWidth(statusText, font: statusFont)
        let pillW = min(bounds.width - 8, ceil(tW) + 32)
        let pillH: CGFloat = 24
        let pillY = pinPillInsideTop ? round(frameRect.minY + 8) : max(2, frameRect.minY - pillH - 5)
        let pillX = pinPillInsideTop ? round(frameRect.minX + 8) : frameRect.minX
        return CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
    }

    private func syncStatusPill() {
        let r = resolvedStatusPillRect()
        let empty = r.width <= 4 || r.height <= 4
        statusBackdrop.isHidden = empty || !GeekTheme.usesGlassSurface
        statusOverlay.isHidden = empty
        guard !empty else { return }
        if statusBackdrop.frame != r { statusBackdrop.frame = r }
        if statusOverlay.frame != r { statusOverlay.frame = r }
        statusBackdrop.syncStyle()
        statusOverlay.statusText = statusText
        statusOverlay.accent = Self.accent(for: statusStyle)
        statusOverlay.needsDisplay = true
    }

    static func accent(for style: StatusStyle) -> NSColor {
        switch style {
        case .ready, .finishedBottom: return MSnipUITheme.accent
        case .stitching:              return MSnipUITheme.success
        case .recording:              return MSnipUITheme.danger
        case .warning:                return MSnipUITheme.warning
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let captureRect = CGRect(
            x: Self.sidePad,
            y: Self.topBadgeSpace,
            width: bounds.width - Self.sidePad * 2,
            height: bounds.height - Self.topBadgeSpace - Self.sidePad
        )
        guard captureRect.width > 8, captureRect.height > 8 else { return }

        let accent = Self.accent(for: statusStyle)

        // 1) 外侧镂空高光边框（严丝合缝贴在采集区外沿，不污染内部像素）
        let frameRect = captureRect.insetBy(dx: -1.5, dy: -1.5)
        ctx.saveGState()
        ctx.setStrokeColor(accent.withAlphaComponent(0.95).cgColor)
        ctx.setLineWidth(2.0)
        ctx.setLineDash(phase: 0, lengths: statusStyle == .warning ? [6, 4] : [])
        ctx.stroke(frameRect)

        let arm: CGFloat = min(14, min(frameRect.width, frameRect.height) * 0.2)
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.setLineWidth(3.2)
        ctx.setLineCap(.round)
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: frameRect.minX, y: frameRect.minY), 1, 1),
            (CGPoint(x: frameRect.maxX, y: frameRect.minY), -1, 1),
            (CGPoint(x: frameRect.minX, y: frameRect.maxY), 1, -1),
            (CGPoint(x: frameRect.maxX, y: frameRect.maxY), -1, -1)
        ]
        for (pt, sx, sy) in corners {
            ctx.move(to: CGPoint(x: pt.x + sx * arm, y: pt.y))
            ctx.addLine(to: pt)
            ctx.addLine(to: CGPoint(x: pt.x, y: pt.y + sy * arm))
        }
        ctx.strokePath()
        ctx.restoreGState()

        // 2) 顶部状态胶囊由子视图 `statusBackdrop` + `statusOverlay` 承载，随经典/磨砂/液态玻璃实时切换

        // 3) 跟丢暂停：取景框中央提示往哪边滚回已截的内容（采集流排除 MSnip 自己的窗口，不会截进长图）
        if let arrow = pauseArrow, countdownNumber == nil { drawPauseHint(arrow, in: captureRect, accent: accent, ctx: ctx) }

        // 4) 录屏开始前 3-2-1 居中商业级毛玻璃进度圆环倒计时徽章
        if let n = countdownNumber {
            let rawSide = min(94, max(54, min(captureRect.width, captureRect.height) * 0.45))
            let side = floor(rawSide / 2.0) * 2.0
            let badgeRect = CGRect(
                x: round(captureRect.midX - side * 0.5),
                y: round(captureRect.midY - side * 0.5),
                width: side,
                height: side
            )
            let coral = NSColor(srgbRed: 0.96, green: 0.25, blue: 0.37, alpha: 1.0)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -5), blur: 16, color: NSColor.black.withAlphaComponent(0.32).cgColor)
            ctx.setFillColor(NSColor(srgbRed: 0.08, green: 0.10, blue: 0.15, alpha: 0.90).cgColor)
            ctx.fillEllipse(in: badgeRect)
            ctx.restoreGState()

            ctx.saveGState()
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.14).cgColor)
            ctx.setLineWidth(1.0)
            ctx.strokeEllipse(in: badgeRect.insetBy(dx: 0.5, dy: 0.5))

            let ringInset: CGFloat = max(4.5, round(side * 0.068))
            let ringW: CGFloat = side >= 76 ? 3.5 : 2.8
            let ringR = (side - ringInset * 2) * 0.5
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.14).cgColor)
            ctx.setLineWidth(ringW)
            ctx.strokeEllipse(in: badgeRect.insetBy(dx: ringInset, dy: ringInset))

            let startA: CGFloat = -.pi * 0.5
            let endA = startA + (.pi * 2.0) * max(0.02, min(1.0, countdownProgress))
            ctx.setStrokeColor(coral.cgColor)
            ctx.setLineWidth(ringW)
            ctx.setLineCap(.round)
            ctx.addArc(center: CGPoint(x: badgeRect.midX, y: badgeRect.midY), radius: ringR, startAngle: startA, endAngle: endA, clockwise: false)
            ctx.strokePath()

            let numSize = round(side * 0.44)
            let baseFont = NSFont.systemFont(ofSize: numSize, weight: .bold)
            let roundedFont = baseFont.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: numSize) } ?? baseFont
            let numStr = "\(n)" as NSString
            let numAttrs: [NSAttributedString.Key: Any] = [.font: roundedFont, .foregroundColor: NSColor.white]
            let nSz = numStr.size(withAttributes: numAttrs)
            let yOffset: CGFloat = side >= 78 ? -5.0 : 0.0
            numStr.draw(
                at: CGPoint(x: round(badgeRect.midX - nSz.width * 0.5), y: round(badgeRect.midY - nSz.height * 0.5 + yOffset)),
                withAttributes: numAttrs
            )
            if side >= 78 {
                let capAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .bold),
                    .foregroundColor: NSColor.white.withAlphaComponent(0.62)
                ]
                let cNs = countdownFormatBadge as NSString
                let cSz = cNs.size(withAttributes: capAttrs)
                cNs.draw(
                    at: CGPoint(x: round(badgeRect.midX - cSz.width * 0.5), y: round(badgeRect.maxY - 26)),
                    withAttributes: capAttrs
                )
            }
            ctx.restoreGState()
        }
    }

    /// 放得下时画「箭头 + 往回滚一点」，矮或窄的取景框只画箭头，再小就只靠顶部胶囊
    private func drawPauseHint(_ arrow: PauseArrow, in area: CGRect, accent: NSColor, ctx: CGContext) {
        let text = L("往回滚一点"), font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let h: CGFloat = 34, icon: CGFloat = 16
        let full = ceil(GeekTheme.measureTextWidth(text, font: font)) + icon + 34
        let w: CGFloat
        if area.width >= full + 16 && area.height >= h + 12 { w = full }
        else if area.width >= h + 12 && area.height >= h + 12 { w = h }
        else { return }
        let badge = CGRect(x: round(area.midX - w / 2), y: round(area.midY - h / 2), width: w, height: h)
        let path = CGPath(roundedRect: badge, cornerWidth: h / 2, cornerHeight: h / 2, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 8, color: NSColor.black.withAlphaComponent(0.22).cgColor)
        ctx.setFillColor(MSnipUITheme.cardBg.withAlphaComponent(0.95).cgColor)
        ctx.addPath(path); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.setStrokeColor(accent.cgColor); ctx.setLineWidth(1.5)
        ctx.addPath(path); ctx.strokePath()

        // 箭头先按「向上」画，再绕图标中心转到目标方向
        let c = CGPoint(x: w == h ? badge.midX : badge.minX + 13 + icon / 2, y: badge.midY)
        let angle: CGFloat = switch arrow { case .up: 0; case .down: .pi; case .left: -.pi / 2; case .right: .pi / 2 }
        ctx.translateBy(x: c.x, y: c.y); ctx.rotate(by: angle)
        ctx.setStrokeColor(accent.cgColor); ctx.setLineWidth(2.4); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        ctx.move(to: CGPoint(x: 0, y: icon / 2)); ctx.addLine(to: CGPoint(x: 0, y: -icon / 2))
        ctx.move(to: CGPoint(x: -icon * 0.38, y: -icon * 0.1)); ctx.addLine(to: CGPoint(x: 0, y: -icon / 2))
        ctx.addLine(to: CGPoint(x: icon * 0.38, y: -icon * 0.1))
        ctx.strokePath()
        ctx.restoreGState()
        guard w > h else { return }
        GeekTheme.drawText(text, in: CGRect(x: badge.minX + 13 + icon + 8, y: badge.minY, width: w - icon - 34, height: h),
                           font: font, color: MSnipUITheme.inkPrimary)
    }
}

/// 长截图 / 录屏取景框顶部状态胶囊前景层（玻璃模式下跳过不透明白底，由下方 `MSnipGlassBackdropView` 承接磨砂/液态玻璃）
private final class LongShotStatusPillOverlayView: NSView {
    var statusText: String = ""
    var accent: NSColor = MSnipUITheme.accent
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, bounds.width > 8, bounds.height > 8 else { return }
        let pillRect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 6.5, cornerHeight: 6.5, transform: nil)
        let glass = GeekTheme.usesGlassSurface
        if !glass {
            ctx.setFillColor(MSnipUITheme.cardBg.cgColor)
            ctx.addPath(pillPath)
            ctx.fillPath()
        }
        if !MSnipGlassBackdropView.usesNativeLiquidGlass() {
            ctx.setStrokeColor(accent.withAlphaComponent(glass ? 0.35 : 0.45).cgColor)
            ctx.setLineWidth(1.0)
            ctx.addPath(pillPath)
            ctx.strokePath()
        }
        MSnipUITheme.drawStatusDot(ctx: ctx, center: CGPoint(x: 11.5, y: bounds.midY), color: accent, halo: true)
        GeekTheme.drawText(
            statusText,
            in: CGRect(x: 21, y: 0, width: max(20, bounds.width - 29), height: bounds.height),
            font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
            color: MSnipUITheme.inkPrimary
        )
    }
}

/// 预览面板尺寸在主线程决定，采集线程按它渲染预览窗口
final class LongShotPreviewSpec: @unchecked Sendable {
    private let lock = NSLock()
    private var cross = 0, long = 0

    func update(crossPx: Int, longPx: Int) { lock.lock(); cross = crossPx; long = longPx; lock.unlock() }
    var dims: (crossPx: Int, longPx: Int) { lock.lock(); defer { lock.unlock() }; return (cross, long) }
}

/// 实时拼接预览卡片：长图按固定宽度显示（不随长图变长而缩窄），自动跟随当前画面，
/// 用与取景框同色的框标出这一帧截到了长图的哪里，侧边细条显示所见部分在整张长图中的位置
final class LongShotPreviewView: NSView {
    var preview: ScrollStitchPreview? { didSet { needsDisplay = true } }
    /// 还没拼出预览时显示开始那一帧
    var placeholderImage: CGImage? { didSet { needsDisplay = true } }
    var accent: NSColor = MSnipUITheme.accent { didSet { needsDisplay = true } }
    var axis: ScrollStitchAxis = .vertical { didSet { needsDisplay = true } }
    var pixelSize: (width: Int, height: Int) = (0, 0) { didSet { needsDisplay = true } }
    /// 跟丢暂停时停在长图的哪一端：开头（往上、往左接时）或末尾
    enum PausedEdge { case start, end }
    var pausedEdge: PausedEdge? { didSet { needsDisplay = true } }
    var isHostedOverGlassBackdrop = false

    static let headerH: CGFloat = 27
    static let footerH: CGFloat = 22
    static let inset: CGFloat = 9

    override var isFlipped: Bool { true }

    /// 图片区（视图坐标）：纵向时宽度固定，横向时高度固定
    var imageArea: CGRect {
        CGRect(x: Self.inset, y: Self.headerH, width: max(10, bounds.width - Self.inset * 2),
               height: max(10, bounds.height - Self.headerH - Self.footerH))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if !(isHostedOverGlassBackdrop && GeekTheme.usesGlassSurface) {
            MSnipUITheme.drawPorcelainBar(ctx: ctx, bounds: bounds, radius: 10)
        }

        (L("长图预览") as NSString).draw(at: CGPoint(x: 10, y: 7), withAttributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: MSnipUITheme.inkPrimary
        ])
        if let p = preview, p.viewLengthPx > 0 {
            let badge = String(format: "%.1f×", Double(p.totalLengthPx) / Double(p.viewLengthPx)) as NSString
            let bAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold), .foregroundColor: MSnipUITheme.success
            ]
            let bSz = badge.size(withAttributes: bAttrs)
            badge.draw(at: CGPoint(x: round(bounds.width - bSz.width - 10), y: 7.5), withAttributes: bAttrs)
        }

        let area = imageArea
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: area, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.setFillColor(MSnipUITheme.subtleFill.cgColor)
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: area, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.clip()
        if let p = preview { drawPreview(p, in: area, ctx: ctx) } else if let img = placeholderImage { drawPlaceholder(img, in: area) }
        ctx.restoreGState()

        let dimStr = (pixelSize.width > 0 ? "\(pixelSize.width) × \(pixelSize.height)" : L("等待画面…")) as NSString
        let dAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold), .foregroundColor: MSnipUITheme.inkSecondary
        ]
        let dSz = dimStr.size(withAttributes: dAttrs)
        dimStr.draw(at: CGPoint(x: round((bounds.width - dSz.width) * 0.5), y: bounds.height - 18), withAttributes: dAttrs)
    }

    private func drawPreview(_ p: ScrollStitchPreview, in area: CGRect, ctx: CGContext) {
        let backing = max(1, window?.backingScaleFactor ?? 2)
        let vertical = p.axis == .vertical
        // 预览按图片区的像素尺寸渲染，1:1 画出才清晰
        let imgW = CGFloat(p.image.width) / backing, imgH = CGFloat(p.image.height) / backing
        let dst = CGRect(x: area.minX, y: area.minY, width: min(area.width, imgW), height: min(area.height, imgH))
        NSImage(cgImage: p.image, size: NSSize(width: imgW, height: imgH))
            .draw(in: CGRect(x: area.minX, y: area.minY, width: imgW, height: imgH), from: .zero, operation: .copy,
                  fraction: 1.0, respectFlipped: true, hints: nil)

        let ptPerPx = p.scale / backing
        // 当前画面框：与取景框同色，半透明填充便于在深色内容上辨认
        if let v = p.viewStartPx {
            let a = CGFloat(v - p.windowStartPx) * ptPerPx, len = CGFloat(p.viewLengthPx) * ptPerPx
            var box = vertical
                ? CGRect(x: dst.minX, y: dst.minY + a, width: dst.width, height: len)
                : CGRect(x: dst.minX + a, y: dst.minY, width: len, height: dst.height)
            box = box.intersection(dst).insetBy(dx: 1, dy: 1)
            if !box.isNull, box.width > 2, box.height > 2 {
                ctx.setFillColor(accent.withAlphaComponent(0.12).cgColor)
                ctx.fill(box)
                ctx.setStrokeColor(accent.cgColor)
                ctx.setLineWidth(2)
                ctx.addPath(CGPath(roundedRect: box, cornerWidth: 3, cornerHeight: 3, transform: nil))
                ctx.strokePath()
            }
        }
        if let edge = pausedEdge { drawPausedEdge(edge, p, in: dst, ptPerPx: ptPerPx, ctx: ctx) }
        // 长图超出预览时，侧边细条显示所见部分（与当前画面）在整张长图中的位置
        guard p.totalLengthPx > p.windowLengthPx else { return }
        let total = CGFloat(p.totalLengthPx)
        let track = vertical
            ? CGRect(x: area.maxX - 5, y: area.minY + 3, width: 3, height: area.height - 6)
            : CGRect(x: area.minX + 3, y: area.maxY - 5, width: area.width - 6, height: 3)
        let span = vertical ? track.height : track.width
        func seg(_ start: Int, _ length: Int) -> CGRect {
            let a = CGFloat(start) / total * span, l = max(6, CGFloat(length) / total * span)
            return vertical ? CGRect(x: track.minX, y: track.minY + min(a, span - l), width: track.width, height: l)
                            : CGRect(x: track.minX + min(a, span - l), y: track.minY, width: l, height: track.height)
        }
        ctx.setFillColor(MSnipUITheme.inkSecondary.withAlphaComponent(0.18).cgColor)
        ctx.addPath(CGPath(roundedRect: track, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)); ctx.fillPath()
        ctx.setFillColor(MSnipUITheme.inkSecondary.withAlphaComponent(0.45).cgColor)
        ctx.addPath(CGPath(roundedRect: seg(p.windowStartPx, p.windowLengthPx), cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)); ctx.fillPath()
        if let v = p.viewStartPx {
            ctx.setFillColor(accent.cgColor)
            ctx.addPath(CGPath(roundedRect: seg(v, p.viewLengthPx), cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)); ctx.fillPath()
        }
    }

    /// 暂停的那一端画一条与取景框同色的线，旁边标「停在这里」：往回滚到线附近就能接上
    private func drawPausedEdge(_ edge: PausedEdge, _ p: ScrollStitchPreview, in dst: CGRect, ptPerPx: CGFloat, ctx: CGContext) {
        let vertical = p.axis == .vertical
        let length = vertical ? dst.height : dst.width
        let at = CGFloat((edge == .start ? 0 : p.totalLengthPx) - p.windowStartPx) * ptPerPx
        guard at >= -1, at <= length + 1 else { return }
        let pos = min(max(at, 1), length - 1)
        ctx.saveGState()
        ctx.setStrokeColor(accent.cgColor); ctx.setLineWidth(2)
        ctx.setLineDash(phase: 0, lengths: [5, 3])
        if vertical {
            ctx.move(to: CGPoint(x: dst.minX, y: dst.minY + pos)); ctx.addLine(to: CGPoint(x: dst.maxX, y: dst.minY + pos))
        } else {
            ctx.move(to: CGPoint(x: dst.minX + pos, y: dst.minY)); ctx.addLine(to: CGPoint(x: dst.minX + pos, y: dst.maxY))
        }
        ctx.strokePath()
        ctx.restoreGState()

        let text = L("停在这里"), font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        let w = ceil(GeekTheme.measureTextWidth(text, font: font)) + 12, h: CGFloat = 16
        // 标签放在线朝已截内容的一侧，不盖住还没截到的方向
        var tag: CGRect
        if vertical {
            let y = edge == .end ? dst.minY + pos - h - 3 : dst.minY + pos + 3
            tag = CGRect(x: dst.minX + 6, y: min(max(y, dst.minY + 2), dst.maxY - h - 2), width: w, height: h)
        } else {
            let x = edge == .end ? dst.minX + pos - w - 3 : dst.minX + pos + 3
            tag = CGRect(x: min(max(x, dst.minX + 2), dst.maxX - w - 2), y: dst.minY + 6, width: w, height: h)
        }
        guard tag.width <= dst.width - 4 else { return }
        tag = tag.integral
        ctx.saveGState()
        ctx.setFillColor(accent.cgColor)
        ctx.addPath(CGPath(roundedRect: tag, cornerWidth: 4, cornerHeight: 4, transform: nil)); ctx.fillPath()
        GeekTheme.drawText(text, in: tag.insetBy(dx: 6, dy: 0), font: font, color: .white)
        ctx.restoreGState()
    }

    private func drawPlaceholder(_ img: CGImage, in area: CGRect) {
        guard img.width > 0, img.height > 0 else { return }
        let s = min(area.width / CGFloat(img.width), area.height / CGFloat(img.height))
        let w = CGFloat(img.width) * s, h = CGFloat(img.height) * s
        let dst = CGRect(x: area.minX + (area.width - w) * 0.5, y: area.minY, width: w, height: h)
        NSImage(cgImage: img, size: dst.size).draw(in: dst, from: .zero, operation: .copy, fraction: 1.0, respectFlipped: true, hints: nil)
    }

    #if DEBUG
    /// 跟丢暂停、停在长图末端时的预览，页面内容用合成的灰色文字行代替
    static func debugMakePaused() -> LongShotPreviewView {
        let pv = LongShotPreviewView(frame: NSRect(x: 0, y: 0, width: 200, height: 260))
        let area = pv.imageArea, w = Int(area.width * 2), h = Int(area.height * 2)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return pv }
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(gray: 0.72, alpha: 1)
        for (i, y) in stride(from: 16, to: h - 10, by: 14).enumerated() {
            ctx.fill(CGRect(x: 18, y: y, width: i % 5 == 4 ? w / 3 : w - 44, height: 6))
        }
        guard let image = ctx.makeImage() else { return pv }
        let total = 5200, scale = CGFloat(w) / 1440, shown = Int((CGFloat(h) / scale).rounded())
        pv.pixelSize = (1440, total)
        pv.accent = LongShotBorderView.accent(for: .warning)
        pv.preview = ScrollStitchPreview(image: image, axis: .vertical, scale: scale, totalLengthPx: total,
                                         windowStartPx: total - shown, windowLengthPx: shown, viewStartPx: nil, viewLengthPx: 1600)
        pv.pausedEdge = .end
        return pv
    }
    #endif
}

// MARK: - 长截图底部悬浮控制栏

/// 长截图底部非抢焦悬浮操作栏（清爽浅色磨砂白底风 + 纵横切换/撤回上段/直达标注 + 蓝色主完成胶囊）
final class LongShotControlBarView: NSView {
    enum Action {
        case toggleAutoScroll
        case toggleAxis
        case undoLast
        case annotate
        case extractText
        case translateText
        case pin
        case save
        case saveAs
        case cancel
        case finishCopy
    }

    var onAction: ((Action) -> Void)?
    var isAutoScrolling = false { didSet { needsDisplay = true } }
    var isHostedOverGlassBackdrop = false
    var axis: ScrollStitchAxis = .vertical { didSet { needsDisplay = true } }
    var canUndoLast = false { didSet { needsDisplay = true } }
    var pinHint: String = "⌘2"

    private struct ButtonSlot {
        let rect: CGRect
        let tip: String
        let action: Action
        let render: (CGContext, CGRect, Bool) -> Void
    }

    private var slots: [ButtonSlot] = []
    private var hoveredIdx: Int?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static let barSize = NSSize(width: 447, height: 40)

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.barSize))
        rebuildSlots()
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let idx = slots.firstIndex(where: { $0.rect.contains(p) })
        if idx != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        if idx != hoveredIdx {
            hoveredIdx = idx
            if let i = idx, slots.indices.contains(i) {
                FloatingTooltipHUD.show(slots[i].tip, anchorRectInView: slots[i].rect, of: self)
            } else {
                FloatingTooltipHUD.hide(for: self)
            }
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoveredIdx = nil
        FloatingTooltipHUD.hide(for: self)
        needsDisplay = true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { FloatingTooltipHUD.hide(for: self) }
    }

    override func mouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        let p = convert(event.locationInWindow, from: nil)
        if let slot = slots.first(where: { $0.rect.contains(p) }) {
            if slot.action == .save && event.modifierFlags.contains(.option) {
                onAction?(.saveAs)
            } else {
                onAction?(slot.action)
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        rebuildSlots()
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if !(isHostedOverGlassBackdrop && GeekTheme.usesGlassSurface) {
            MSnipUITheme.drawPorcelainBar(ctx: ctx, bounds: bounds, radius: 9.5)
        }
        for (i, s) in slots.enumerated() {
            s.render(ctx, s.rect, hoveredIdx == i)
        }
    }

    private func rebuildSlots() {
        var list: [ButtonSlot] = []
        let y: CGFloat = 5, h: CGFloat = 30
        var x: CGFloat = 7

        let autoW: CGFloat = 96
        let autoRect = CGRect(x: x, y: y, width: autoW, height: h)
        let running = isAutoScrolling
        list.append(ButtonSlot(
            rect: autoRect,
            tip: running ? L("停止自动滚动") : L("平滑自动向下滚动（需辅助功能权限）"),
            action: .toggleAutoScroll,
            render: { ctx, r, hov in
                ToolbarView.drawButtonBg(ctx: ctx, rect: r, active: running, hovered: hov)
                let sym = running ? "pause.fill" : "play.fill"
                let fg = running ? MSnipUITheme.accent : MSnipUITheme.inkPrimary
                let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
                let label = running ? L("停止滚动") : L("自动滚动")
                let symW = GeekTheme.symbolEntry(sym, pointSize: 11.0, weight: .semibold)?.pointSize.width ?? 10
                let textW = GeekTheme.measureTextWidth(label, font: font)
                let gap: CGFloat = 5.5
                let sx = GeekTheme.snap(r.midX - (symW + gap + textW) * 0.5)
                GeekTheme.drawSymbol(sym, pointSize: 11.0, weight: .semibold, in: CGRect(x: sx, y: r.minY, width: symW, height: r.height), alpha: 0.95, tint: fg)
                GeekTheme.drawText(label, in: CGRect(x: sx + symW + gap, y: r.minY, width: textW + 2, height: r.height), font: font, color: fg)
            }
        ))
        x += autoW + 8

        let axisSym = (axis == .vertical) ? "arrow.up.and.down" : "arrow.left.and.right"
        let axisTip = (axis == .vertical) ? L("当前纵向长截图 · 点击切换为横向长截图") : L("当前横向长截图 · 点击切换为纵向长截图")
        let undoTint = canUndoLast ? MSnipUITheme.inkPrimary : MSnipUITheme.inkSecondary.withAlphaComponent(0.35)
        let iconDefs: [(String, String, NSColor, Bool, Action)] = [
            (axisSym, axisTip, axis == .horizontal ? MSnipUITheme.accent : MSnipUITheme.inkPrimary, axis == .horizontal, .toggleAxis),
            ("arrow.uturn.backward", L("撤回上一段拼接 (⌘Z)"), undoTint, false, .undoLast),
            ("pencil.tip", L("完成并直接进入标注编辑"), MSnipUITheme.inkPrimary, false, .annotate),
            ("text.viewfinder", L("长图识字 (OCR)"), MSnipUITheme.inkPrimary, false, .extractText),
            ("character.bubble", L("长图翻译"), MSnipUITheme.inkPrimary, false, .translateText),
            ("pin", L("长图贴到屏幕 (%@)", pinHint), MSnipUITheme.inkPrimary, false, .pin),
            ("square.and.arrow.down", L("保存长图到默认目录（按住 ⌥ 点击另存为）"), MSnipUITheme.inkPrimary, false, .save),
            ("xmark", L("取消长截图 (Esc)"), MSnipUITheme.danger, false, .cancel)
        ]
        for (sym, tip, tint, active, act) in iconDefs {
            let r = CGRect(x: x, y: y, width: 28, height: h)
            x += 31
            list.append(ButtonSlot(rect: r, tip: tip, action: act) { ctx, rect, hov in
                ToolbarView.drawButtonBg(ctx: ctx, rect: rect, active: active, hovered: hov)
                ToolbarView.drawToolbarIcon(sym, in: rect, baseSize: 13.5, alpha: 0.96, tint: tint)
            })
        }

        let okRect = CGRect(x: x + 2, y: y, width: 76, height: h)
        list.append(ButtonSlot(rect: okRect, tip: L("完成并复制长图到剪贴板 (⌘↩ / ↩)"), action: .finishCopy) { ctx, r, hov in
            MSnipUITheme.drawPrimaryCTA(ctx: ctx, rect: r, radius: 6.5, hovered: hov)
            let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            let txt = L("完成")
            let symW = GeekTheme.symbolEntry("checkmark", pointSize: 11.5, weight: .bold)?.pointSize.width ?? 11
            let textW = GeekTheme.measureTextWidth(txt, font: font)
            let gap: CGFloat = 5.0
            let sx = GeekTheme.snap(r.midX - (symW + gap + textW) * 0.5)
            GeekTheme.drawSymbol("checkmark", pointSize: 11.5, weight: .bold, in: CGRect(x: sx, y: r.minY, width: symW, height: r.height), alpha: 1.0, tint: .white)
            GeekTheme.drawText(txt, in: CGRect(x: sx + symW + gap, y: r.minY, width: textW + 2, height: r.height), font: font, color: .white)
        })
        slots = list
    }
}

// MARK: - LongShotSession Panel Construction & Layout

extension LongShotSession {
    func setupPanels(screen: NSScreen, localRect: CGRect, pinHint: String) {
        let appKitSel = NSRect(
            x: screen.frame.minX + localRect.minX,
            y: screen.frame.maxY - localRect.maxY,
            width: localRect.width,
            height: localRect.height
        )

        let pad = LongShotBorderView.sidePad
        let topSpace = LongShotBorderView.topBadgeSpace
        let borderFrame = NSRect(
            x: appKitSel.minX - pad,
            y: appKitSel.minY - pad,
            width: appKitSel.width + pad * 2,
            height: appKitSel.height + pad + topSpace
        )
        let bp = makeLongShotPanel(frame: borderFrame, ignoresMouse: true)
        let bv = LongShotBorderView(frame: NSRect(origin: .zero, size: borderFrame.size))
        bp.contentView = bv
        self.borderPanel = bp
        self.borderView = bv

        let pp = makeLongShotPanel(frame: NSRect(x: 0, y: 0, width: 200, height: 260), ignoresMouse: true)
        pp.hasShadow = true
        let pv = LongShotPreviewView(frame: NSRect(x: 0, y: 0, width: 200, height: 260))
        pv.isHostedOverGlassBackdrop = true
        pp.contentView = MSnipGlassPanelHostView(
            frame: pv.frame, content: pv,
            isInteractiveGlass: false,
            cardRectProvider: { [weak pv] in pv?.bounds ?? .zero },
            radiusProvider: { 10.0 }
        )
        self.previewPanel = pp
        self.previewView = pv

        let barSz = LongShotControlBarView.barSize
        let barX = min(max(screen.frame.minX + 8, appKitSel.maxX - barSz.width), screen.frame.maxX - barSz.width - 8)
        let belowY = appKitSel.minY - barSz.height - 10
        let aboveY = borderFrame.maxY + 8
        let barY = (belowY >= screen.visibleFrame.minY + 6)
            ? belowY
            : (aboveY + barSz.height <= screen.visibleFrame.maxY ? aboveY : screen.visibleFrame.minY + 12)
        let cp = makeLongShotPanel(frame: NSRect(x: round(barX), y: round(barY), width: barSz.width, height: barSz.height), ignoresMouse: false)
        let cv = LongShotControlBarView()
        cv.isHostedOverGlassBackdrop = true
        cv.pinHint = pinHint
        cv.onAction = { [weak self] act in self?.handleControlAction(act) }
        cp.contentView = MSnipGlassPanelHostView(
            frame: NSRect(origin: .zero, size: barSz), content: cv,
            cardRectProvider: { [weak cv] in cv?.bounds ?? .zero },
            radiusProvider: { 9.5 }
        )
        self.controlPanel = cp
        self.controlView = cv

        layoutPreviewPanel(axis: .vertical)
        bp.orderFrontRegardless()
        pp.orderFrontRegardless()
        cp.orderFrontRegardless()
    }

    /// 纵向时预览放在选区左右两侧、与选区同高；横向时放在选区上方或下方、与选区同宽。
    /// 预览面板不进入采集画面（自己的窗口已排除在外），但仍尽量不压住选区和操作栏
    func layoutPreviewPanel(axis: ScrollStitchAxis) {
        guard let panel = previewPanel, let view = previewView, let screen = targetScreen else { return }
        let sel = NSRect(x: screen.frame.minX + captureLocalRect.minX, y: screen.frame.maxY - captureLocalRect.maxY,
                         width: captureLocalRect.width, height: captureLocalRect.height)
        let vis = screen.visibleFrame
        let bar = controlPanel?.frame ?? .zero
        var frame: NSRect
        if axis == .vertical {
            let w = min(320, max(220, round(sel.width * 0.45)))
            let h = min(vis.height - 20, max(260, sel.height))
            let rightX = sel.maxX + 12, leftX = sel.minX - w - 12
            let x = rightX + w + 8 <= screen.frame.maxX ? rightX : (leftX >= screen.frame.minX + 8 ? leftX : screen.frame.maxX - w - 10)
            let y = min(max(vis.minY + 10, sel.maxY - h), vis.maxY - h - 10)
            frame = NSRect(x: round(x), y: round(y), width: w, height: round(h))
        } else {
            let w = min(vis.width - 20, max(320, sel.width)), h: CGFloat = 176
            let x = min(max(vis.minX + 10, sel.minX), vis.maxX - w - 10)
            let above = sel.maxY + LongShotBorderView.topBadgeSpace + 8
            let candidates = [above, bar.minY - h - 8, sel.minY - h - 10]
            let y = candidates.first { $0 >= vis.minY + 6 && $0 + h <= vis.maxY - 6 && !NSRect(x: x, y: $0, width: w, height: h).intersects(bar) }
                ?? (vis.minY + 10)
            frame = NSRect(x: round(x), y: round(y), width: round(w), height: h)
        }
        panel.setFrame(frame, display: false)
        panel.contentView?.frame = NSRect(origin: .zero, size: frame.size)
        view.frame = NSRect(origin: .zero, size: frame.size)
        (panel.contentView as? SurfaceRefreshable)?.refreshSurfaceAppearance()
        view.axis = axis
        let backing = max(1, screen.backingScaleFactor), area = view.imageArea
        let crossPt = axis == .vertical ? area.width : area.height, longPt = axis == .vertical ? area.height : area.width
        previewSpec.update(crossPx: Int((crossPt * backing).rounded(.down)), longPx: Int((longPt * backing).rounded(.down)))
        view.needsDisplay = true
    }

    private func makeLongShotPanel(frame: NSRect, ignoresMouse: Bool) -> NSPanel {
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.animationBehavior = .none; p.isFloatingPanel = true
        p.level = .statusBar; p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false; p.backgroundColor = .clear
        p.hasShadow = !ignoresMouse; p.ignoresMouseEvents = ignoresMouse
        AppAppearanceCoordinator.bindFloatingPanelAppearance(p)
        return p
    }
}

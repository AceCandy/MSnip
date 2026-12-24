import AppKit
import CoreGraphics
import Foundation
import MSnipCore
import QuartzCore

/// 选区动图/视频录制的商业级磨砂白底悬浮控制条（倒计时、录制中、封装中均保持同心圆角与精确像素对齐）
final class RecordingControlBarView: NSView {
    enum Action {
        case toggleInteractionHUD
        case toggleDrawing
        case clearDrawings
        case startRecording
        case togglePause
        case finishTrim
        case finishSave
        case finishSaveAs
        case finishCopy
        case cancel
    }

    static let barHeight: CGFloat = 44
    static let shadowPad: CGFloat = 12
    private static let outerPad: CGFloat = 7
    private static let btnH: CGFloat = 30
    private static let btnRadius: CGFloat = 7.5
    private static let coral = MSnipUITheme.rgba(0xED364FFF)

    var onAction: ((Action) -> Void)?
    var format: RecordingFormat = .gif { didSet { refreshLayout() } }
    var interactionHUDEnabled: Bool = true { didSet { refreshLayout() } }
    var isDrawingActive: Bool = false { didSet { refreshLayout() } }
    var countdownNumber = 3 { didSet { needsDisplay = true } }
    var isRecording: Bool = false { didSet { refreshLayout() } }
    var isPaused: Bool = false { didSet { refreshLayout() } }
    var isEncoding: Bool = false { didSet { refreshLayout() } }
    var elapsedSeconds: TimeInterval = 0 {
        didSet {
            let tier = Self.timerTier(for: elapsedSeconds)
            if tier != timerDigitTier {
                timerDigitTier = tier
                refreshLayout()
            } else {
                needsDisplay = true
            }
        }
    }
    var isHostedOverGlassBackdrop: Bool = false

    private enum SlotVisual {
        case cta(symbol: String, symPt: CGFloat, text: String, color: NSColor?)
        case icon(symbol: String, tint: NSColor, active: Bool, filledBg: Bool)
    }

    private struct HitSlot {
        let rect: CGRect
        let tip: String
        let action: Action
        let visual: SlotVisual
    }

    private var slots: [HitSlot] = []
    private var hoveredIdx: Int?
    private var dividerX: CGFloat?
    private var timerDigitTier: Int = 0
    override var isFlipped: Bool { true }

    private static func timerTier(for seconds: TimeInterval) -> Int {
        let total = max(0, Int(seconds))
        if total >= 36_000 { return 2 }
        if total >= 3_600 { return 1 }
        return 0
    }

    static func formattedElapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }

    static func formattedTrimDuration(_ seconds: TimeInterval, forceClock: Bool = false) -> String {
        let v = MediaClipEditPlan.displayDuration(seconds)
        guard forceClock || v >= 60 else { return String(format: "%.1fs", v) }
        let tenth = Int((v * 10).rounded()) % 10
        return tenth == 0 ? formattedElapsed(v) : formattedElapsed(v) + ".\(tenth)"
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: Self.barHeight + Self.shadowPad * 2))
        refreshLayout()
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.insetBy(dx: Self.shadowPad, dy: Self.shadowPad).contains(local) else { return nil }
        return super.hitTest(point)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let next = slots.firstIndex(where: { $0.rect.contains(p) })
        if next != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        if next != hoveredIdx {
            hoveredIdx = next
            if let i = next, slots.indices.contains(i) {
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
        guard !isEncoding else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard let s = slots.first(where: { $0.rect.contains(p) }) else { return }
        if case .finishSave = s.action, event.modifierFlags.contains(.option) { onAction?(.finishSaveAs) }
        else if case .toggleDrawing = s.action, event.modifierFlags.contains(.option) { onAction?(.clearDrawings) }
        else { onAction?(s.action) }
    }

    func refreshLayout() {
        var list: [HitSlot] = []
        let pad = Self.shadowPad
        let y = pad + Self.outerPad
        let h = Self.btnH
        dividerX = nil

        if isEncoding {
            hoveredIdx = nil
            FloatingTooltipHUD.hide(for: self)
            setFrameSize(NSSize(width: 224 + pad * 2, height: Self.barHeight + pad * 2))
            slots = []
            needsDisplay = true
            return
        }

        let hudTip = interactionHUDEnabled
            ? L("已开启：录屏显示鼠标点击波纹与快捷键角标（点击关闭）")
            : L("已关闭：点击开启录屏鼠标波纹与快捷键角标回显")
        let tagW = Self.formatTagWidth(for: format.badgeTitle)
        var x: CGFloat = pad + Self.outerPad

        if !isRecording {
            let lblW = ceil((L("即将录屏") as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .semibold)]).width)
            let divX = round(pad + 12 + 22 + 8 + lblW + 7 + tagW + 10)
            dividerX = divX
            x = divX + 11
            let nowTitle = L("立即开始")
            let nowW = max(94, ceil(GeekTheme.measureTextWidth(nowTitle, font: NSFont.systemFont(ofSize: 12.0, weight: .semibold)) + 28))
            let nowRect = CGRect(x: x, y: y, width: nowW, height: h)
            list.append(HitSlot(rect: nowRect, tip: L("跳过倒计时立即开始录制 (↩)"), action: .startRecording, visual: .cta(symbol: "play.fill", symPt: 9.5, text: nowTitle, color: MSnipUITheme.danger)))
            x += nowW + 6
            list.append(iconSlot(x: &x, y: y, symbol: "xmark", tip: L("取消录制"), tint: MSnipUITheme.inkSecondary, filledBg: true, action: .cancel))
        } else {
            let timerSample = timerDigitTier >= 2 ? "00:00:00" : (timerDigitTier == 1 ? "0:00:00" : "00:00")
            let timerW = ceil((timerSample as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)]).width)
            let divX = round(pad + 12 + 12 + 7 + timerW + 7 + tagW + 10)
            dividerX = divX
            x = divX + 10
            list.append(iconSlot(x: &x, y: y, symbol: "cursorarrow.click.2", tip: hudTip, tint: interactionHUDEnabled ? MSnipUITheme.accent : MSnipUITheme.inkPrimary, active: interactionHUDEnabled, action: .toggleInteractionHUD))
            let drawTip = isDrawingActive ? L("关闭录屏标注工具条（回到框内正常点击操作 · ⌥+点击清空全部）") : L("开启录屏实时标注工具条（画笔 / 荧光笔 / 箭头 / 框选 / 序号 / 文字 / 聚光灯 / 激光渐隐）")
            list.append(iconSlot(x: &x, y: y, symbol: "pencil.tip.crop.circle", tip: drawTip, tint: isDrawingActive ? MSnipUITheme.danger : MSnipUITheme.inkPrimary, active: isDrawingActive, action: .toggleDrawing))
            let pauseSym = isPaused ? "play.fill" : "pause.fill"
            let pauseTip = isPaused ? L("继续录制 (Space)") : L("暂停录制 (Space)")
            list.append(iconSlot(x: &x, y: y, symbol: pauseSym, tip: pauseTip, tint: isPaused ? MSnipUITheme.warning : MSnipUITheme.inkPrimary, action: .togglePause))
            let editTip = format == .mp4
                ? L("结束录制并打开剪辑窗口（裁切 / 删片段 / 倍速 / 转 GIF）")
                : L("结束录制并打开剪辑窗口（裁切 / 删片段 / 倍速 / 抽帧）")
            list.append(iconSlot(x: &x, y: y, symbol: "scissors", tip: editTip, tint: MSnipUITheme.inkPrimary, action: .finishTrim))
            list.append(iconSlot(x: &x, y: y, symbol: "square.and.arrow.down", tip: L("结束并保存 %@ 到默认目录（按住 ⌥ 点击另存为）", format.badgeTitle), tint: MSnipUITheme.inkPrimary, action: .finishSave))
            list.append(iconSlot(x: &x, y: y, symbol: "xmark", tip: L("放弃录制 (Esc)"), tint: MSnipUITheme.danger, action: .cancel))
            x += 2
            let copyTitle = L("复制")
            let copyWidth = max(68, ceil(GeekTheme.measureTextWidth(copyTitle, font: NSFont.systemFont(ofSize: 12.0, weight: .semibold)) + 28))
            let copyRect = CGRect(x: x, y: y, width: copyWidth, height: h)
            list.append(HitSlot(rect: copyRect, tip: L("结束录制并复制到剪贴板 (↩)"), action: .finishCopy, visual: .cta(symbol: "doc.on.doc", symPt: 10.5, text: copyTitle, color: nil)))
        }

        if let idx = hoveredIdx, !list.indices.contains(idx) || slots[idx].rect != list[idx].rect {
            hoveredIdx = nil
            FloatingTooltipHUD.hide(for: self)
        }
        slots = list
        let rightEdge = list.last?.rect.maxX ?? x
        setFrameSize(NSSize(width: round(rightEdge + Self.outerPad + pad), height: Self.barHeight + pad * 2))
        needsDisplay = true
    }

    @inline(never)
    private func iconSlot(x: inout CGFloat, y: CGFloat, symbol: String, tip: String, tint: NSColor, active: Bool = false, filledBg: Bool = false, action: Action) -> HitSlot {
        let r = CGRect(x: x, y: y, width: Self.btnH, height: Self.btnH)
        x += Self.btnH + 4
        return HitSlot(rect: r, tip: tip, action: action, visual: .icon(symbol: symbol, tint: tint, active: active, filledBg: filledBg))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let pad = Self.shadowPad
        let barRect = bounds.insetBy(dx: pad, dy: pad)
        if !(isHostedOverGlassBackdrop && GeekTheme.usesGlassSurface) {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 10, color: MSnipUITheme.rgba(0x00000033).cgColor)
            ctx.fillRoundedRect(barRect, radius: 12.0, color: MSnipUITheme.cardBg.cgColor)
            ctx.restoreGState()
            MSnipUITheme.drawPorcelainBar(ctx: ctx, bounds: barRect, radius: 12.0)
        }

        if isEncoding {
            Self.drawOpticalLabel(L("正在封装 %@…", format.badgeTitle), in: barRect, font: NSFont.systemFont(ofSize: 12.5, weight: .semibold), color: MSnipUITheme.accent)
            return
        }

        if !isRecording {
            let cd = countdownNumber
            let chipSize: CGFloat = 22
            let chipRect = CGRect(x: pad + 12, y: round(barRect.midY - chipSize * 0.5), width: chipSize, height: chipSize)
            ctx.setFillColor(Self.coral.withAlphaComponent(0.14).cgColor)
            ctx.fillEllipse(in: chipRect)
            ctx.setStrokeColor(Self.coral.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(1.25)
            ctx.strokeEllipse(in: chipRect.insetBy(dx: 0.75, dy: 0.75))
            Self.drawOpticalLabel("\(cd)", in: chipRect, font: NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .bold), color: Self.coral, yBias: 0)

            let lblFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
            let lblW = ceil((L("即将录屏") as NSString).size(withAttributes: [.font: lblFont]).width)
            let lblRect = CGRect(x: chipRect.maxX + 8, y: barRect.minY, width: lblW, height: barRect.height)
            Self.drawOpticalLabel(L("即将录屏"), in: lblRect, font: lblFont, color: MSnipUITheme.inkPrimary)
            Self.drawFormatTag(format.badgeTitle, atX: lblRect.maxX + 7, midY: barRect.midY, in: ctx)
        } else {
            MSnipUITheme.drawStatusDot(ctx: ctx, center: CGPoint(x: pad + 18, y: barRect.midY), color: isPaused ? MSnipUITheme.warning : MSnipUITheme.danger, halo: true)
            let txt = Self.formattedElapsed(elapsedSeconds)
            let tFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
            let tW = ceil((txt as NSString).size(withAttributes: [.font: tFont]).width)
            let tRect = CGRect(x: pad + 31, y: barRect.minY, width: tW, height: barRect.height)
            Self.drawOpticalLabel(txt, in: tRect, font: tFont, color: MSnipUITheme.inkPrimary, yBias: 0)
            Self.drawFormatTag(format.badgeTitle, atX: tRect.maxX + 7, midY: barRect.midY, in: ctx)
        }

        if let dx = dividerX {
            ctx.setFillColor(MSnipUITheme.borderHairline.cgColor)
            ctx.fill(CGRect(x: dx, y: round(barRect.midY - 10), width: 1, height: 20))
        }

        for (i, s) in slots.enumerated() {
            drawSlot(s, hovered: hoveredIdx == i, in: ctx)
        }
    }

    private func drawSlot(_ s: HitSlot, hovered hov: Bool, in ctx: CGContext) {
        let rect = s.rect
        switch s.visual {
        case .cta(let sym, let symPt, let text, let color):
            if let color { MSnipUITheme.drawPrimaryCTA(ctx: ctx, rect: rect, radius: Self.btnRadius, color: color, hovered: hov) }
            else { MSnipUITheme.drawPrimaryCTA(ctx: ctx, rect: rect, radius: Self.btnRadius, hovered: hov) }
            Self.drawIconAndLabel(symbol: sym, symPt: symPt, text: text, in: rect, color: .white)
        case .icon(let sym, let tint, let active, let filledBg):
            if filledBg && !hov && !active {
                ctx.fillRoundedRect(rect, radius: Self.btnRadius, color: MSnipUITheme.subtleFill.cgColor)
            } else {
                ToolbarView.drawButtonBg(ctx: ctx, rect: rect, active: active, hovered: hov)
            }
            ToolbarView.drawSymbol(sym, in: rect, alpha: 0.95, tint: tint)
        }
    }

    private static func formatTagWidth(for badge: String) -> CGFloat {
        let f = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .bold)
        return ceil((badge as NSString).size(withAttributes: [.font: f]).width + 12)
    }

    @inline(never)
    private static func drawFormatTag(_ badge: String, atX x: CGFloat, midY: CGFloat, in ctx: CGContext) {
        let w = formatTagWidth(for: badge)
        let r = CGRect(x: round(x), y: round(midY - 9.5), width: w, height: 19)
        ctx.drawRoundedRect(r.insetBy(dx: 0.5, dy: 0.5), radius: 5, fill: MSnipUITheme.subtleFill.cgColor, stroke: MSnipUITheme.borderHairline.cgColor, lineWidth: 1.0)
        drawOpticalLabel(badge, in: r, font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .bold), color: MSnipUITheme.inkSecondary, yBias: 0)
    }

    @inline(never)
    private static func drawIconAndLabel(symbol: String, symPt: CGFloat, text: String, in rect: CGRect, color: NSColor) {
        let font = NSFont.systemFont(ofSize: 12.0, weight: .semibold)
        let symW = GeekTheme.symbolEntry(symbol, pointSize: symPt, weight: .bold)?.pointSize.width ?? 10
        let textW = GeekTheme.measureTextWidth(text, font: font)
        let gap: CGFloat = 5.0
        let sx = GeekTheme.snap(rect.midX - (symW + gap + textW) * 0.5)
        GeekTheme.drawSymbol(symbol, pointSize: symPt, weight: .bold, in: CGRect(x: sx, y: rect.minY, width: symW, height: rect.height), alpha: 1.0, tint: color)
        GeekTheme.drawText(text, in: CGRect(x: sx + symW + gap, y: rect.minY, width: max(12, rect.maxX - (sx + symW + gap) - 4), height: rect.height), font: font, color: color)
    }

    @inline(never)
    private static func drawOpticalLabel(_ text: String, in rect: CGRect, font: NSFont, color: NSColor, yBias: CGFloat = 0) {
        GeekTheme.drawText(text, in: rect.offsetBy(dx: 0, dy: yBias), font: font, color: color, align: .center)
    }
}

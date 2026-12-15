import AppKit
import CoreGraphics
import Foundation
import MSnipCore
import QuartzCore

/// 极客单色分段切换控件（支持图文图标混排、等宽/按需分配、半点光学居中与弹簧滑块动效）
final class GeekSegmentControl: NSView {
    var items: [String] {
        didSet {
            syncSubviews(animated: false)
            needsDisplay = true
            labelsView.needsDisplay = true
        }
    }
    var symbols: [String]? {
        didSet {
            syncSubviews(animated: false)
            labelsView.needsDisplay = true
        }
    }
    var selectedIndex: Int = 0 {
        didSet {
            guard oldValue != selectedIndex else { return }
            let animate = window?.isVisible == true
                && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                && bounds.width > 1 && bounds.height > 1
            syncPillFrame(animated: animate)
            labelsView.needsDisplay = true
        }
    }
    var monoFont: Bool = false { didSet { labelsView.needsDisplay = true } }
    var fontSize: CGFloat? = nil { didSet { syncSubviews(animated: false); labelsView.needsDisplay = true } }
    /// 强制各段按文字宽度分配；为 false 时等宽，但等宽放不下（如较长译文）会自动改为按文字宽度分配
    var proportional: Bool = false {
        didSet {
            syncSubviews(animated: false)
            labelsView.needsDisplay = true
        }
    }
    var onSelect: ((Int) -> Void)?
    /// 旁白读到的各段（见 GeekControlAccessibility），段数变化时重建
    var accessibilityItems: [GeekSegmentAXItem] = []
    fileprivate var hoveredIdx: Int? { didSet { if oldValue != hoveredIdx { labelsView.needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private let pillView = GeekSegmentPillView()
    private let labelsView = GeekSegmentLabelsView()
    private var lastLaidOutSize: NSSize = .zero

    init(items: [String], symbols: [String]? = nil, selectedIndex: Int = 0, mono: Bool = false) {
        self.items = items
        self.symbols = symbols
        self.selectedIndex = selectedIndex
        self.monoFont = mono
        super.init(frame: .zero)
        wantsLayer = true
        pillView.wantsLayer = true
        pillView.layer?.contentsCenter = CGRect(x: 0.35, y: 0.35, width: 0.30, height: 0.30)
        labelsView.owner = self
        addSubview(pillView)
        addSubview(labelsView)
    }
    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func setFrameSize(_ newSize: NSSize) {
        let sizeChanged = abs(newSize.width - lastLaidOutSize.width) > 0.5
            || abs(newSize.height - lastLaidOutSize.height) > 0.5
        super.setFrameSize(newSize)
        if sizeChanged {
            lastLaidOutSize = newSize
            syncSubviews(animated: false)
        }
    }

    override func layout() {
        super.layout()
        let sizeChanged = abs(bounds.width - lastLaidOutSize.width) > 0.5
            || abs(bounds.height - lastLaidOutSize.height) > 0.5
        if sizeChanged {
            lastLaidOutSize = bounds.size
            syncSubviews(animated: false)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    override func mouseMoved(with event: NSEvent) {
        guard !items.isEmpty else { return }
        hoveredIdx = segmentIndex(atX: convert(event.locationInWindow, from: nil).x)
    }
    override func mouseExited(with event: NSEvent) { hoveredIdx = nil }

    override func mouseDown(with event: NSEvent) {
        guard !items.isEmpty else { return }
        let idx = segmentIndex(atX: convert(event.locationInWindow, from: nil).x)
        selectedIndex = idx
        onSelect?(idx)
    }

    fileprivate static let pad: CGFloat = 2.5

    fileprivate func segmentFont(active: Bool) -> NSFont {
        let weight: NSFont.Weight = active ? .semibold : .regular
        return monoFont
            ? .monospacedSystemFont(ofSize: fontSize ?? 12.0, weight: weight)
            : .systemFont(ofSize: fontSize ?? 12.5, weight: weight)
    }

    /// 单段完整显示文字（按选中态粗体）与图标所需的宽度
    private func contentWidths() -> [CGFloat] {
        let font = segmentFont(active: true)
        return items.enumerated().map { i, label in
            let iconW: CGFloat = (symbols?.indices.contains(i) == true) ? 14 + 5 : 0
            return GeekTheme.measureTextWidth(label, font: font) + 2 + iconW + 12
        }
    }

    /// 各段按文字宽度分配时完整显示所需的最小总宽度（比等宽时窄）
    var proportionalFittingWidth: CGFloat { ceil(contentWidths().reduce(0, +) + Self.pad * 2) }

    /// 各段等宽时完整显示最长一段所需的总宽度
    var fittingWidth: CGFloat {
        ceil((contentWidths().max() ?? 0) * CGFloat(items.count) + Self.pad * 2)
    }

    func segmentRects() -> [CGRect] {
        let inner = bounds.width - Self.pad * 2
        let h = bounds.height - Self.pad * 2
        var widths = Array(repeating: inner / CGFloat(max(1, items.count)), count: items.count)
        if proportional || fittingWidth > bounds.width + 0.5 {
            let content = contentWidths()
            let total = content.reduce(0, +)
            if total > inner, total > 0 {
                let scale = inner / total
                widths = content.map { $0 * scale }
            } else {
                let extra = max(0, inner - total) / CGFloat(max(1, items.count))
                widths = content.map { $0 + extra }
            }
        }
        var x = Self.pad
        return widths.map { w in
            defer { x += w }
            return CGRect(x: x, y: Self.pad, width: w, height: h)
        }
    }

    private func segmentIndex(atX x: CGFloat) -> Int {
        let rects = segmentRects()
        return rects.firstIndex { x < $0.maxX } ?? max(0, rects.count - 1)
    }

    private func syncSubviews(animated: Bool) {
        labelsView.frame = bounds
        syncPillFrame(animated: animated)
    }

    private func syncPillFrame(animated: Bool) {
        let rects = segmentRects()
        guard rects.indices.contains(selectedIndex), bounds.width > 1, bounds.height > 1 else {
            pillView.isHidden = true
            return
        }
        let targetFrame = rects[selectedIndex].insetBy(dx: -GeekSegmentPillView.shadowPad, dy: -GeekSegmentPillView.shadowPad)
        let wasHidden = pillView.isHidden
        pillView.isHidden = false

        guard animated, !wasHidden, let pillLayer = pillView.layer else {
            pillView.layer?.removeAnimation(forKey: "msnipPillPos")
            pillView.layer?.removeAnimation(forKey: "msnipPillWidth")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pillView.frame = targetFrame
            CATransaction.commit()
            pillView.needsDisplay = true
            return
        }

        // 从当前视觉位置起滑：快速连续点击不同标签时自然折返衔接，不跳变
        let pres = pillLayer.presentation()
        let fromPos = pres?.position ?? pillLayer.position
        let fromWidth = pres?.bounds.width ?? pillLayer.bounds.width

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pillView.frame = targetFrame
        CATransaction.commit()
        pillView.needsDisplay = true

        let toPos = pillLayer.position
        let toWidth = pillLayer.bounds.width

        let posSpring = CASpringAnimation(keyPath: "position")
        posSpring.fromValue = NSValue(point: fromPos)
        posSpring.toValue = NSValue(point: toPos)
        posSpring.mass = 1.0
        posSpring.stiffness = 520.0
        posSpring.damping = 38.0
        posSpring.duration = posSpring.settlingDuration
        pillLayer.add(posSpring, forKey: "msnipPillPos")

        if abs(fromWidth - toWidth) > 0.5 {
            let widthSpring = CASpringAnimation(keyPath: "bounds.size.width")
            widthSpring.fromValue = fromWidth
            widthSpring.toValue = toWidth
            widthSpring.mass = 1.0
            widthSpring.stiffness = 520.0
            widthSpring.damping = 38.0
            widthSpring.duration = widthSpring.settlingDuration
            pillLayer.add(widthSpring, forKey: "msnipPillWidth")
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, !items.isEmpty else { return }
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let glass = GeekTheme.usesGlassSurface
        ctx.saveGState()
        ctx.drawRoundedRect(r, radius: 8.0, fill: GeekTheme.segTrackBg.cgColor,
                            stroke: (glass ? GeekTheme.divider : GeekTheme.border).cgColor, lineWidth: glass ? 0.6 : 1.0)
        ctx.restoreGState()
    }
}

/// 选中态烤瓷胶囊滑块视图（外扩阴影留白避免图层裁边）
private final class GeekSegmentPillView: NSView {
    static let shadowPad: CGFloat = 3.0
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let sr = bounds.insetBy(dx: Self.shadowPad, dy: Self.shadowPad)
        guard sr.width > 2, sr.height > 2 else { return }
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 0.8), blur: 2.2, color: GeekTheme.softShadow.cgColor)
        ctx.fillRoundedRect(sr, radius: 6.0, color: GeekTheme.segActiveBg.cgColor)
        ctx.restoreGState()

        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ctx.saveGState()
        ctx.clip(to: CGRect(x: sr.minX, y: sr.minY, width: sr.width, height: 3.5))
        ctx.strokeRoundedRect(sr.insetBy(dx: 0.65, dy: 0.65), radius: 5.35,
                              color: MSnipUITheme.rgba(isDark ? 0xFFFFFF29 : 0xFFFFFFA6).cgColor, lineWidth: 0.9)
        ctx.restoreGState()
    }
}

/// 位于滑动胶囊之上的悬停底色、图标与文案绘制层
private final class GeekSegmentLabelsView: NSView {
    weak var owner: GeekSegmentControl?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let owner, !owner.items.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rects = owner.segmentRects()
        #if DEBUG
        // 各段按文字宽度分配后仍超出控件：记录到截断审计，避免窄宽度下静默挤压
        if owner.proportionalFittingWidth > bounds.width + 0.5 {
            TruncationAudit.record(owner.items.joined(separator: " | "), needed: owner.proportionalFittingWidth, available: bounds.width)
        }
        #endif
        ctx.saveGState()
        for (i, label) in owner.items.enumerated() {
            let sr = rects[i]
            let active = (i == owner.selectedIndex)
            if !active && owner.hoveredIdx == i {
                let p = CGPath(roundedRect: sr, cornerWidth: 6.0, cornerHeight: 6.0, transform: nil)
                ctx.setFillColor(GeekTheme.hoverSoft.cgColor)
                ctx.addPath(p); ctx.fillPath()
            }
            let font = owner.segmentFont(active: active)
            let fg = active ? GeekTheme.inkPrimary : GeekTheme.inkSecondary
            let scale = GeekTheme.contextScale(ctx)
            if let syms = owner.symbols, syms.indices.contains(i),
               let entry = GeekTheme.symbolEntry(syms[i], pointSize: 11.5, weight: .semibold, scale: scale) {
                let textW = GeekTheme.measureTextWidth(label, font: font)
                let gap: CGFloat = 5.0
                let innerMax = max(16, sr.width - 8)
                let visibleTextW = min(textW, max(10, innerMax - entry.pointSize.width - gap))
                let totalW = entry.pointSize.width + gap + visibleTextW
                let sx = GeekTheme.snap(sr.midX - totalW * 0.5, scale: scale)
                let symTint = active ? GeekTheme.accent : GeekTheme.inkMuted
                GeekTheme.drawSymbol(syms[i], pointSize: 11.5, weight: .semibold, in: CGRect(x: sx, y: sr.minY, width: entry.pointSize.width, height: sr.height), alpha: 0.96, tint: symTint)
                let textX = sx + entry.pointSize.width + gap
                let drawTextW = min(visibleTextW + 1, max(10, sr.maxX - textX - 2))
                GeekTheme.drawText(label, in: CGRect(x: textX, y: sr.minY, width: drawTextW, height: sr.height), font: font, color: fg)
            } else {
                GeekTheme.drawText(label, in: sr.insetBy(dx: 4, dy: 0), font: font, color: fg, align: .center)
            }
        }
        ctx.restoreGState()
    }
}

// MARK: - 一体化数值步进输入框（− | 数值 单位 | +）

/// 极客设置页一体化步进输入框：左右 `−` / `+` 按钮区、中间可编辑等宽数值与内置单位融为单个圆角胶囊，
/// 支持鼠标悬停分区高亮、键盘 `↑/↓` 步进、聚焦蓝边反馈与边界禁用态。
final class GeekNumericStepper: NSView {
    static let wingWidth: CGFloat = 28

    let field: NSTextField
    let unit: String
    let minusLabel: String
    let plusLabel: String
    var canDecrement: Bool = true { didSet { if oldValue != canDecrement { needsDisplay = true; window?.invalidateCursorRects(for: self) } } }
    var canIncrement: Bool = true { didSet { if oldValue != canIncrement { needsDisplay = true; window?.invalidateCursorRects(for: self) } } }
    var onStep: ((Int) -> Void)?

    private var hoveredWing: Int = 0 { didSet { if oldValue != hoveredWing { needsDisplay = true } } }
    private var hoveredAny = false { didSet { if oldValue != hoveredAny { needsDisplay = true } } }
    private var pressedWing: Int = 0 { didSet { if oldValue != pressedWing { needsDisplay = true } } }
    private var focused = false { didSet { if oldValue != focused { needsDisplay = true } } }
    private var responderObservation: NSKeyValueObservation?
    var axButtonsCache: [AnyObject]?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    init(frame: NSRect, unit: String, minusLabel: String, plusLabel: String) {
        self.field = NSTextField()
        self.unit = unit
        self.minusLabel = minusLabel
        self.plusLabel = plusLabel
        super.init(frame: frame)

        field.isBordered = false; field.isBezeled = false; field.drawsBackground = false; field.focusRingType = .none
        field.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        field.textColor = GeekTheme.inkPrimary
        field.alignment = .right
        field.setGeekPlaceholder("0")
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true; field.cell?.wraps = false
        addSubview(field)
        layoutField()
    }
    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    private var fieldMaxX: CGFloat {
        let wing = Self.wingWidth
        let centerW = max(40, bounds.width - wing * 2)
        return floor(wing + (MSnipL10n.usesEnglish ? centerW * 0.43 : centerW * 0.50))
    }

    private func layoutField() {
        let wing = Self.wingWidth
        let fh = ceil(field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 200, height: 40)).height ?? 17)
        let fx = wing + 3
        let fw = max(24, fieldMaxX - fx)
        // 使用整数点 y：半点坐标（如 6.5）在 1x 屏上进入编辑态时，AppKit _NSKeyboardFocusClipView 会将 bounds.y 错位 2pt 导致文字上跳
        field.frame = NSRect(x: fx, y: floor((bounds.height - fh) * 0.5), width: fw, height: fh)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutField()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        responderObservation?.invalidate(); responderObservation = nil
        guard let win = window else { focused = false; return }
        responderObservation = win.observe(\.firstResponder, options: [.initial, .new]) { [weak self] window, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let editor = window.firstResponder as? NSTextView, (editor.delegate as AnyObject?) === self.field {
                    self.focused = true
                } else {
                    self.focused = (window.firstResponder === self.field)
                }
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        field.textColor = GeekTheme.inkPrimary
        if let ph = field.placeholderAttributedString?.string, !ph.isEmpty { field.setGeekPlaceholder(ph) }
        needsDisplay = true
    }

    override func resetCursorRects() {
        let wing = Self.wingWidth
        if canDecrement { addCursorRect(NSRect(x: 0, y: 0, width: wing, height: bounds.height), cursor: .pointingHand) }
        addCursorRect(NSRect(x: wing, y: 0, width: max(0, bounds.width - wing * 2), height: bounds.height), cursor: .iBeam)
        if canIncrement { addCursorRect(NSRect(x: bounds.width - wing, y: 0, width: wing, height: bounds.height), cursor: .pointingHand) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    func isPointInCenterArea(_ windowPoint: NSPoint) -> Bool {
        let pt = convert(windowPoint, from: nil)
        return bounds.contains(pt) && pt.x >= Self.wingWidth && pt.x < bounds.width - Self.wingWidth
    }

    private func wingAt(_ pt: NSPoint) -> Int {
        guard bounds.contains(pt) else { return 0 }
        if pt.x < Self.wingWidth { return -1 }
        if pt.x >= bounds.width - Self.wingWidth { return 1 }
        return 0
    }

    override func mouseEntered(with event: NSEvent) { hoveredAny = true; hoveredWing = wingAt(convert(event.locationInWindow, from: nil)) }
    override func mouseMoved(with event: NSEvent) { hoveredWing = wingAt(convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { hoveredAny = false; hoveredWing = 0; pressedWing = 0 }

    func triggerStep(_ delta: Int) {
        guard (delta < 0 && canDecrement) || (delta > 0 && canIncrement) else { return }
        window?.makeFirstResponder(nil)
        onStep?(delta)
        GeekAccessibility.announceValueChange(field)
    }

    override func mouseDown(with event: NSEvent) {
        let w = wingAt(convert(event.locationInWindow, from: nil))
        if w == -1 {
            guard canDecrement else { return }
            pressedWing = -1; triggerStep(-1)
        } else if w == 1 {
            guard canIncrement else { return }
            pressedWing = 1; triggerStep(1)
        } else {
            window?.makeFirstResponder(field)
        }
    }

    override func mouseUp(with event: NSEvent) { pressedWing = 0 }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let wing = Self.wingWidth
        let outerPath = CGPath(roundedRect: r, cornerWidth: 7.5, cornerHeight: 7.5, transform: nil)

        // 1) 统一外阴影 + 中央输入框底色
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 0.6), blur: 1.6, color: GeekTheme.softShadow.cgColor)
        ctx.setFillColor(GeekTheme.inputBg.cgColor)
        ctx.addPath(outerPath); ctx.fillPath()
        ctx.restoreGState()

        // 2) 裁切在统一圆角胶囊内绘制左右 − / + 按钮区、悬停/按下态与细竖分隔线
        ctx.saveGState()
        ctx.addPath(outerPath); ctx.clip()

        let leftRect = CGRect(x: 0, y: 0, width: wing, height: bounds.height)
        let rightRect = CGRect(x: bounds.width - wing, y: 0, width: wing, height: bounds.height)

        let leftFill: NSColor = (pressedWing == -1 && canDecrement) ? GeekTheme.accentSoft
            : ((hoveredWing == -1 && canDecrement) ? GeekTheme.controlHover : GeekTheme.controlBg)
        ctx.setFillColor(leftFill.cgColor); ctx.fill(leftRect)

        let rightFill: NSColor = (pressedWing == 1 && canIncrement) ? GeekTheme.accentSoft
            : ((hoveredWing == 1 && canIncrement) ? GeekTheme.controlHover : GeekTheme.controlBg)
        ctx.setFillColor(rightFill.cgColor); ctx.fill(rightRect)

        ctx.setFillColor(GeekTheme.border.cgColor)
        ctx.fill(CGRect(x: wing - 0.5, y: 1, width: 1.0, height: bounds.height - 2))
        ctx.fill(CGRect(x: bounds.width - wing - 0.5, y: 1, width: 1.0, height: bounds.height - 2))
        ctx.restoreGState()

        // 3) 符号与内置单位
        let decAlpha: CGFloat = canDecrement ? ((hoveredWing == -1) ? 1.0 : 0.84) : 0.36
        let incAlpha: CGFloat = canIncrement ? ((hoveredWing == 1) ? 1.0 : 0.84) : 0.36
        GeekTheme.drawSymbol("minus", pointSize: 11.0, weight: .semibold, in: leftRect, alpha: decAlpha, tint: canDecrement ? GeekTheme.inkPrimary : GeekTheme.inkMuted)
        GeekTheme.drawSymbol("plus", pointSize: 11.0, weight: .semibold, in: rightRect, alpha: incAlpha, tint: canIncrement ? GeekTheme.inkPrimary : GeekTheme.inkMuted)

        let unitX = fieldMaxX + (MSnipL10n.usesEnglish ? 4 : 3)
        let unitRect = CGRect(x: unitX, y: 0, width: max(12, bounds.width - wing - unitX - 2), height: bounds.height)
        GeekTheme.drawText(unit, in: unitRect, font: .systemFont(ofSize: 11.5, weight: .regular), color: GeekTheme.inkMuted, align: .left)

        // 4) 统一外描边（编辑聚焦时整体亮蓝色边框）
        ctx.saveGState()
        let borderCol = focused ? GeekTheme.accent.withAlphaComponent(0.82) : (hoveredAny ? GeekTheme.borderStrong : GeekTheme.border)
        ctx.setStrokeColor(borderCol.cgColor)
        ctx.setLineWidth(focused ? 1.25 : 1.0)
        ctx.addPath(outerPath); ctx.strokePath()
        ctx.restoreGState()
    }
}

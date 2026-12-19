import AppKit
import CoreGraphics
import Foundation
import MSnipCore

// MARK: - 选区原位二维码悬浮结果胶囊

/// 截图选区命中二维码 / 条形码后展示的原位极简瓷白微胶囊（每张码独立贴于其中心正上方）
final class OverlayQRBannerView: GlassOverlayBarView {
    var item: DetectedBarcode? {
        didSet { rebuildLayout() }
    }
    /// 同屏存在多个同域名不同路径的链接时，在域名后追加末段路径便于区分
    var disambiguateHost: Bool = false {
        didSet { if oldValue != disambiguateHost { rebuildLayout() } }
    }

    var onCopy: ((ParsedBarcodePayload) -> Void)?
    var onOpen: ((ParsedBarcodePayload, URL) -> Void)?
    var onDismiss: (() -> Void)?
    var onHoverChanged: ((Bool) -> Void)?

    private enum HitKind: Equatable {
        case primary
        case copy
        case dismiss
    }

    private struct HitSlot {
        let rect: CGRect
        let kind: HitKind
        let tooltip: String
    }

    private var slots: [HitSlot] = []
    private var hoveredKind: HitKind?
    private var activeParsed: ParsedBarcodePayload?
    private var activeChipText: String = ""
    private var iconRect: CGRect = .zero
    private var titleRect: CGRect = .zero
    private var trailingGlyphRect: CGRect = .zero
    private var dividerX: CGFloat?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    static let barHeight: CGFloat = 24

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 148, height: Self.barHeight), cornerRadius: Self.barHeight * 0.5)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = MSnipUITheme.rgba(0x0A1429FF).cgColor
        layer?.shadowOpacity = 0.16
        layer?.shadowRadius = 7
        layer?.shadowOffset = CGSize(width: 0, height: 2)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    override var isHidden: Bool {
        didSet { if isHidden { clearHover() } }
    }

    private func rebuildLayout() {
        slots.removeAll()
        hoveredKind = nil
        dividerX = nil
        guard let item else {
            activeParsed = nil
            activeChipText = ""
            needsDisplay = true
            return
        }
        let parsed = ParsedBarcodePayload.parse(item.payload)
        activeParsed = parsed

        let h = Self.barHeight
        let pillH: CGFloat = 18
        let pillY = round((h - pillH) * 0.5)
        var x: CGFloat = 3

        // 参照 Apple Live Text 极简气泡：整块主芯片即直达动作（链接点击打开、Wi-Fi/文本点击复制），完整内容悬停展示
        let titleFont = NSFont.systemFont(ofSize: 11.0, weight: .medium)
        let chipText = chipDisplayTitle(for: parsed, font: titleFont)
        activeChipText = chipText
        let measuredTitleW = ceil(GeekTheme.measureTextWidth(chipText, font: titleFont))
        let titleW = min(108, max(36, measuredTitleW + 1))

        let hasOpen = (parsed.openActionLabel != nil && parsed.openableURL != nil)
        let chipStartX = x
        iconRect = CGRect(x: chipStartX + 5, y: round((h - 12) * 0.5), width: 12, height: 12)
        titleRect = CGRect(x: chipStartX + 20, y: 0, width: titleW, height: h)
        trailingGlyphRect = CGRect(x: titleRect.maxX + 3, y: round((h - 10) * 0.5), width: 10, height: 10)
        let primaryRect = CGRect(x: chipStartX, y: pillY, width: trailingGlyphRect.maxX - chipStartX + 6, height: pillH)
        let primaryTip = hasOpen
            ? "\(parsed.openActionLabel ?? L("打开")) · \(parsed.detailText)"
            : "\(parsed.primaryCopyLabel) · \(parsed.detailText)"
        slots.append(HitSlot(rect: primaryRect, kind: .primary, tooltip: primaryTip))
        x = primaryRect.maxX + 3

        dividerX = x + 0.5
        x += 4

        if hasOpen {
            let cr = CGRect(x: x, y: pillY, width: 18, height: pillH)
            slots.append(HitSlot(rect: cr, kind: .copy, tooltip: "\(parsed.primaryCopyLabel) · \(parsed.primaryCopyValue)"))
            x += 19
        }

        let dismissRect = CGRect(x: x, y: pillY, width: 16, height: pillH)
        slots.append(HitSlot(rect: dismissRect, kind: .dismiss, tooltip: L("暂时隐藏二维码提示")))
        x += 20

        let totalW = round(x)
        if abs(frame.width - totalW) > 0.5 {
            setFrameSize(NSSize(width: totalW, height: Self.barHeight))
        }
        needsDisplay = true
    }

    /// 气泡主标签精简文案：短链接显示域名+路径；长链接优先只展示域名（多码同域名不同路径时补末段区分）；Wi-Fi 仅显示网络名避免密码露在屏幕上
    private func chipDisplayTitle(for parsed: ParsedBarcodePayload, font: NSFont) -> String {
        switch parsed {
        case .url(let url, _, _):
            let host = url.host ?? ""
            let path = (url.path == "/" || url.path.isEmpty) ? "" : url.path
            let full = host + path
            if GeekTheme.measureTextWidth(full, font: font) <= 92 { return full }
            if disambiguateHost, !host.isEmpty {
                let last = url.lastPathComponent
                if !last.isEmpty && last != "/" { return "\(host)/\(last)" }
            }
            return host.isEmpty ? full : host
        case .wifi(let ssid, _, _, _, _):
            return ssid
        case .email(let addr, _):
            return addr
        case .phone(let num, _):
            return num
        case .text(let s):
            return s.replacingOccurrences(of: "\n", with: " ")
        }
    }

    static func compactDisplayTitle(for parsed: ParsedBarcodePayload) -> String {
        switch parsed {
        case .url(let url, _, _):
            let host = url.host ?? ""
            let path = (url.path == "/" || url.path.isEmpty) ? "" : url.path
            return host + path
        case .wifi(let ssid, let pass, _, _, _):
            if let pass { return "\(ssid) · \(pass)" }
            return ssid
        case .email(let addr, _):
            return addr
        case .phone(let num, _):
            return num
        case .text(let s):
            return s.replacingOccurrences(of: "\n", with: " ")
        }
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(atLocalPoint: convert(event.locationInWindow, from: nil))
    }

    func updateHover(atLocalPoint p: CGPoint) {
        let hit = slots.first(where: { $0.rect.contains(p) })
        let next = hit?.kind
        let wasHovering = (hoveredKind != nil)
        let isHovering = (next != nil)
        if isHovering { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        if hoveredKind != next {
            hoveredKind = next
            needsDisplay = true
        }
        if wasHovering != isHovering { onHoverChanged?(isHovering) }
        if let hit, !hit.tooltip.isEmpty {
            FloatingTooltipHUD.show(hit.tooltip, anchorRectInView: hit.rect, of: self)
        } else {
            FloatingTooltipHUD.hide(for: self)
        }
    }

    func clearHover() {
        FloatingTooltipHUD.hide(for: self)
        if hoveredKind != nil {
            hoveredKind = nil
            needsDisplay = true
            onHoverChanged?(false)
        }
    }

    override func mouseExited(with event: NSEvent) { clearHover() }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { clearHover() }
    }

    override func mouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        let p = convert(event.locationInWindow, from: nil)
        guard let hit = slots.first(where: { $0.rect.contains(p) }) else { return }
        switch hit.kind {
        case .primary:
            guard let parsed = activeParsed else { return }
            if let url = parsed.openableURL { onOpen?(parsed, url) } else { onCopy?(parsed) }
        case .copy:
            if let parsed = activeParsed { onCopy?(parsed) }
        case .dismiss:
            onDismiss?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let parsed = activeParsed else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if !glassCompanion.sync(for: self) {
            MSnipUITheme.drawPorcelainBar(ctx: ctx, bounds: bounds, radius: Self.barHeight * 0.5)
        }

        let hasOpen = (parsed.openableURL != nil && parsed.openActionLabel != nil)

        for slot in slots {
            let hov = (hoveredKind == slot.kind)
            switch slot.kind {
            case .primary:
                let tintAlpha: CGFloat = hov ? (isDark ? 0.28 : 0.17) : (isDark ? 0.15 : 0.09)
                ctx.saveGState()
                ctx.fillRoundedRect(slot.rect, radius: slot.rect.height * 0.5, color: MSnipUITheme.accent.withAlphaComponent(tintAlpha).cgColor)
                ctx.restoreGState()

                ToolbarView.drawToolbarIcon(parsed.symbolName, in: iconRect, baseSize: 10.6, alpha: 0.96, tint: MSnipUITheme.accent)
                let payloadText = activeChipText as NSString
                let para = NSMutableParagraphStyle()
                para.lineBreakMode = hasOpen ? .byTruncatingMiddle : .byTruncatingTail
                let titleAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 11.0, weight: .medium),
                    .foregroundColor: MSnipUITheme.inkPrimary,
                    .paragraphStyle: para
                ]
                let tSz = payloadText.size(withAttributes: titleAttrs)
                let ty = round(titleRect.midY - tSz.height * 0.5)
                payloadText.draw(in: CGRect(x: titleRect.minX, y: ty, width: titleRect.width, height: ceil(tSz.height) + 1), withAttributes: titleAttrs)

                let cueSymbol = hasOpen ? "arrow.up.right" : "doc.on.doc"
                let cueTint = hasOpen ? MSnipUITheme.accent : MSnipUITheme.inkSecondary
                ToolbarView.drawToolbarIcon(cueSymbol, in: trailingGlyphRect, baseSize: hasOpen ? 8.2 : 9.0, alpha: hov ? 0.98 : 0.78, tint: cueTint)
            case .copy:
                if hov {
                    ctx.saveGState()
                    ctx.setFillColor(MSnipUITheme.subtleFill.cgColor)
                    ctx.fillEllipse(in: slot.rect)
                    ctx.restoreGState()
                }
                ToolbarView.drawToolbarIcon("doc.on.doc", in: slot.rect, baseSize: 9.8, alpha: hov ? 0.96 : 0.72, tint: MSnipUITheme.inkPrimary)
            case .dismiss:
                if hov {
                    ctx.saveGState()
                    ctx.setFillColor(MSnipUITheme.subtleFill.cgColor)
                    ctx.fillEllipse(in: CGRect(x: slot.rect.midX - 8, y: slot.rect.midY - 8, width: 16, height: 16))
                    ctx.restoreGState()
                }
                ToolbarView.drawToolbarIcon("xmark", in: slot.rect, baseSize: 8.4, alpha: hov ? 0.92 : 0.48, tint: MSnipUITheme.inkSecondary)
            }
        }

        if let dx = dividerX {
            ctx.saveGState()
            ctx.setFillColor((isDark ? MSnipUITheme.rgba(0xFFFFFF24) : MSnipUITheme.rgba(0x0000001A)).cgColor)
            ctx.fill(CGRect(x: dx, y: round((Self.barHeight - 10) * 0.5), width: 1, height: 10))
            ctx.restoreGState()
        }
    }
}

// MARK: - 截图右侧快捷水印悬浮控制面板

/// 紧贴选区右侧水印圆钮的紧凑浮层（关 / 角标 / 平铺 + 日期 + 实时文案输入框 + 大小/不透明度双滑块）
final class OverlayWatermarkPanelView: GlassOverlayBarView, NSTextFieldDelegate {
    var activeStyle: CollageWatermarkStyle = .none { didSet { if oldValue != activeStyle { needsDisplay = true } } }
    var textValue: String = "" {
        didSet {
            if textField.stringValue != textValue { textField.stringValue = textValue }
        }
    }
    var sizeScaleValue: CGFloat = CaptureWatermarkConfig.defaultSizeScale {
        didSet {
            let clamped = CaptureWatermarkConfig.clampedSizeScale(sizeScaleValue)
            if abs(sizeScaleValue - clamped) > 0.0001 { sizeScaleValue = clamped; return }
            needsDisplay = true
        }
    }
    var opacityValue: CGFloat = CaptureWatermarkConfig.defaultOpacity {
        didSet {
            let clamped = CaptureWatermarkConfig.clampedOpacity(opacityValue)
            if abs(opacityValue - clamped) > 0.0001 { opacityValue = clamped; return }
            needsDisplay = true
        }
    }
    var includeDate: Bool = false { didSet { if oldValue != includeDate { needsDisplay = true } } }

    var onStyleChanged: ((CollageWatermarkStyle) -> Void)?
    var onTextChanged: ((String) -> Void)?
    var onSizeScaleChanged: ((CGFloat) -> Void)?
    var onOpacityChanged: ((CGFloat) -> Void)?
    var onIncludeDateChanged: ((Bool) -> Void)?
    var onRequestClose: (() -> Void)?

    static let panelSize = NSSize(width: 218, height: 98)
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private enum SliderKind { case size, opacity }

    private let textField = NSTextField()
    private let modeBar = CGRect(x: 7, y: 5, width: 141, height: 22)
    private var modeRects: [(CollageWatermarkStyle, CGRect, String)] = []
    private let dateRect = CGRect(x: 155, y: 5, width: 56, height: 22)
    private let inputWellRect = CGRect(x: 7, y: 31, width: OverlayWatermarkPanelView.panelSize.width - 14, height: 22)
    private let track: ClosedRange<CGFloat> = 61...166
    private var sizeSliderHitRect: CGRect { sliderHitRect(centerY: 65) }
    private var opacitySliderHitRect: CGRect { sliderHitRect(centerY: 85) }

    private var hoveredMode: CollageWatermarkStyle?
    private var hoveredDate = false
    private var hoveredInput = false { didSet { if oldValue != hoveredInput { needsDisplay = true } } }
    private var hoveredSlider: SliderKind?
    private var draggingSlider: SliderKind? { didSet { if oldValue != draggingSlider { needsDisplay = true } } }
    private var sizeScrollRemainder: CGFloat = 0

    var isEditingInput: Bool { !isHidden && fieldHasFocus }

    /// 输入框（含编辑中的字段编辑器）是否持有焦点，不管面板是否隐藏：隐藏时要靠它交还焦点
    private var fieldHasFocus: Bool {
        guard let fr = window?.firstResponder as? NSView else { return false }
        return fr === textField || fr.isDescendant(of: textField)
    }

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.panelSize), cornerRadius: 9.0)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = MSnipUITheme.rgba(0x0A1429FF).cgColor
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: 3)

        // 分段的点击范围连续，视觉上的内边距只在绘制时扣除。
        modeRects = [
            (.none,   CGRect(x: modeBar.minX,      y: modeBar.minY, width: 39, height: modeBar.height), L("关")),
            (.corner, CGRect(x: modeBar.minX + 39, y: modeBar.minY, width: 50, height: modeBar.height), L("角标")),
            (.tiled,  CGRect(x: modeBar.minX + 89, y: modeBar.minY, width: 52, height: modeBar.height), L("平铺"))
        ]
        setupTextField()
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    // 给滑块两端各留 8 pt，点击文字标签不会把数值直接改到最小。
    private func sliderHitRect(centerY: CGFloat) -> CGRect {
        CGRect(x: track.lowerBound - 8, y: centerY - 9, width: track.upperBound - track.lowerBound + 16, height: 18)
    }

    private func setupTextField() {
        // 无框透明输入控件嵌入自绘圆角凹槽中，消除暗黑模式下系统默认 NSTextField 浅灰生硬方框的割裂感
        textField.frame = NSRect(x: inputWellRect.minX + 7, y: inputWellRect.minY + 3.5, width: inputWellRect.width - 14, height: 15)
        textField.isBordered = false
        textField.isBezeled = false
        textField.drawsBackground = false
        textField.backgroundColor = .clear
        textField.focusRingType = .none
        textField.font = .systemFont(ofSize: 11.5, weight: .medium)
        textField.setAccessibilityLabel(L("水印"))
        textField.maximumNumberOfLines = 1
        textField.usesSingleLineMode = true
        textField.cell?.isScrollable = true
        textField.tag = IMEWindowLevelPolicy.imeTextFieldTag
        textField.delegate = self
        refreshInputPlaceholderStyle()
        addSubview(textField)
    }

    private func refreshInputPlaceholderStyle() {
        textField.textColor = MSnipUITheme.inkPrimary
        textField.placeholderAttributedString = NSAttributedString(
            string: L("输入水印文字（默认 MSnip）"),
            attributes: [
                .font: NSFont.systemFont(ofSize: 11.5),
                .foregroundColor: MSnipUITheme.inkMuted
            ]
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshInputPlaceholderStyle()
        needsDisplay = true
    }

    func endTextEditingIfNeeded() {
        if fieldHasFocus, let parent = superview {
            window?.makeFirstResponder(parent)
            needsDisplay = true
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    override var isHidden: Bool {
        didSet {
            if isHidden {
                draggingSlider = nil
                clearHover()
                endTextEditingIfNeeded()
            }
        }
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(atLocalPoint: convert(event.locationInWindow, from: nil))
    }

    func updateHover(atLocalPoint p: CGPoint) {
        guard draggingSlider == nil else { return }
        hoveredInput = inputWellRect.contains(p)
        if hoveredInput {
            NSCursor.iBeam.set()
            clearNonTextHover()
            return
        }
        let nextMode = modeRects.first(where: { $0.1.contains(p) })?.0
        let nextDate = (nextMode == nil) && dateRect.contains(p)
        let nextSlider: SliderKind? = {
            guard nextMode == nil && !nextDate else { return nil }
            if sizeSliderHitRect.contains(p) { return .size }
            if opacitySliderHitRect.contains(p) { return .opacity }
            return nil
        }()

        if nextMode != nil || nextDate || nextSlider != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        if hoveredMode != nextMode || hoveredDate != nextDate || hoveredSlider != nextSlider {
            hoveredMode = nextMode; hoveredDate = nextDate; hoveredSlider = nextSlider
            needsDisplay = true
        }
        if nextDate {
            FloatingTooltipHUD.show(L("在水印文案末尾自动附加今天日期"), anchorRectInView: dateRect, of: self)
        } else if nextSlider == .size {
            FloatingTooltipHUD.show(L("拖拽或滚轮调节水印大小（1–100）"), anchorRectInView: sizeSliderHitRect, of: self)
        } else if nextSlider == .opacity {
            FloatingTooltipHUD.show(L("拖拽或滚轮调节水印不透明度"), anchorRectInView: opacitySliderHitRect, of: self)
        } else {
            FloatingTooltipHUD.hide(for: self)
        }
    }

    private func clearNonTextHover() {
        FloatingTooltipHUD.hide(for: self)
        if hoveredMode != nil || hoveredDate || hoveredSlider != nil {
            hoveredMode = nil; hoveredDate = false; hoveredSlider = nil
            needsDisplay = true
        }
    }

    func clearHover() { hoveredInput = false; clearNonTextHover() }
    override func mouseExited(with event: NSEvent) { clearHover() }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { clearHover() }
    }

    override func mouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        let p = convert(event.locationInWindow, from: nil)
        if inputWellRect.contains(p) {
            if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
            window?.makeFirstResponder(textField)
            needsDisplay = true
            return
        }
        endTextEditingIfNeeded()
        if let hitMode = modeRects.first(where: { $0.1.contains(p) })?.0 {
            activeStyle = hitMode
            onStyleChanged?(hitMode)
            return
        }
        if dateRect.contains(p) {
            includeDate.toggle()
            onIncludeDateChanged?(includeDate)
            return
        }
        if sizeSliderHitRect.contains(p) {
            draggingSlider = .size
            updateSlider(.size, atX: p.x)
        } else if opacitySliderHitRect.contains(p) {
            draggingSlider = .opacity
            updateSlider(.opacity, atX: p.x)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let kind = draggingSlider else { return }
        updateSlider(kind, atX: convert(event.locationInWindow, from: nil).x)
    }

    override func mouseUp(with event: NSEvent) { draggingSlider = nil }

    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if p.y >= opacitySliderHitRect.minY {
            let delta = event.hasPreciseScrollingDeltas ? (-event.scrollingDeltaY * 0.004) : (event.scrollingDeltaY > 0 ? 0.05 : -0.05)
            guard abs(delta) > 0.0005 else { return }
            let next = CaptureWatermarkConfig.clampedOpacity(opacityValue + delta)
            opacityValue = next
            onOpacityChanged?(next)
        } else {
            let levelDelta: CGFloat = event.hasPreciseScrollingDeltas
                ? (-event.scrollingDeltaY * 0.35)
                : (event.scrollingDeltaY > 0 ? 3.0 : (event.scrollingDeltaY < 0 ? -3.0 : 0))
            guard abs(levelDelta) > 0.001 else { return }
            sizeScrollRemainder += levelDelta
            let step = Int(sizeScrollRemainder.rounded(.towardZero))
            guard step != 0 else { return }
            sizeScrollRemainder -= CGFloat(step)
            let curLevel = CaptureWatermarkConfig.sizeLevel(forScale: sizeScaleValue)
            let nextLevel = CaptureWatermarkConfig.clampedSizeLevel(curLevel + step)
            let nextScale = CaptureWatermarkConfig.sizeScale(forLevel: nextLevel)
            sizeScaleValue = nextScale
            onSizeScaleChanged?(nextScale)
        }
    }

    private func updateSlider(_ kind: SliderKind, atX x: CGFloat) {
        let ratio = min(1.0, max(0.0, (x - track.lowerBound) / (track.upperBound - track.lowerBound)))
        switch kind {
        case .size:
            let levelSpan = CaptureWatermarkConfig.maxSizeLevel - CaptureWatermarkConfig.minSizeLevel
            let level = CaptureWatermarkConfig.minSizeLevel + Int((ratio * CGFloat(levelSpan)).rounded())
            let next = CaptureWatermarkConfig.sizeScale(forLevel: level)
            sizeScaleValue = next
            onSizeScaleChanged?(next)
        case .opacity:
            let next = CaptureWatermarkConfig.minOpacity + ratio * (CaptureWatermarkConfig.maxOpacity - CaptureWatermarkConfig.minOpacity)
            opacityValue = next
            onOpacityChanged?(next)
        }
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidBeginEditing(_ obj: Notification) { needsDisplay = true }
    func controlTextDidEndEditing(_ obj: Notification) { needsDisplay = true }

    func controlTextDidChange(_ obj: Notification) {
        onTextChanged?(textField.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            endTextEditingIfNeeded()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            endTextEditingIfNeeded()
            onRequestClose?()
            return true
        }
        return false
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if !glassCompanion.sync(for: self) {
            MSnipUITheme.drawPorcelainBar(ctx: ctx, bounds: bounds, radius: 9.0)
        }

        let style = OverlayAdjustmentStyle(self)
        drawModes(ctx, style: style)
        drawDate(ctx, style: style)
        style.drawInput(ctx, rect: inputWellRect, focused: isEditingInput, hovered: hoveredInput)

        let level = CaptureWatermarkConfig.sizeLevel(forScale: sizeScaleValue)
        let sizeRatio = CGFloat(level - CaptureWatermarkConfig.minSizeLevel)
            / CGFloat(CaptureWatermarkConfig.maxSizeLevel - CaptureWatermarkConfig.minSizeLevel)
        let opacityRatio = (opacityValue - CaptureWatermarkConfig.minOpacity)
            / (CaptureWatermarkConfig.maxOpacity - CaptureWatermarkConfig.minOpacity)
        drawRow(ctx, style: style, kind: .size, title: L("文字大小"), value: String(level), ratio: sizeRatio)
        drawRow(ctx, style: style, kind: .opacity, title: L("不透明度"),
                value: "\(Int((opacityValue * 100).rounded()))%", ratio: opacityRatio)
    }

    private func drawModes(_ ctx: CGContext, style: OverlayAdjustmentStyle) {
        let background = style.dark ? MSnipUITheme.rgba(0x333844FF) : MSnipUITheme.sidebarBg
        ctx.fillRoundedRect(modeBar, radius: 6, color: background.cgColor)
        let inner = modeBar.insetBy(dx: 2, dy: 2)
        for (mode, hit, title) in modeRects {
            let rect = hit.intersection(inner)
            let selected = mode == activeStyle
            if selected {
                ctx.saveGState()
                ctx.setShadow(offset: CGSize(width: 0, height: 0.5), blur: 1.5,
                              color: NSColor.black.withAlphaComponent(style.dark ? 0.25 : 0.13).cgColor)
                let fill = style.dark ? MSnipUITheme.rgba(0x464E5EFF) : NSColor.white
                ctx.fillRoundedRect(rect, radius: 4.5, color: fill.cgColor)
                ctx.restoreGState()
            } else if mode == hoveredMode {
                ctx.fillRoundedRect(rect, radius: 4.5, color: MSnipUITheme.hoverFill.cgColor)
            }
            let color = selected ? (mode == .none ? MSnipUITheme.inkPrimary : style.selection) : style.secondary
            GeekTheme.drawText(title, in: rect, font: .systemFont(ofSize: 10.8, weight: selected ? .semibold : .medium),
                               color: color, align: .center)
        }
        // 仅在相邻的两个未选中项之间画分隔线。
        if activeStyle != .corner {
            let middle = modeRects[1].1
            let x = activeStyle == .tiled ? middle.minX : middle.maxX
            ctx.setFillColor(MSnipUITheme.borderStrong.cgColor)
            ctx.fill(CGRect(x: x - 0.25, y: modeBar.midY - 5, width: 0.5, height: 10))
        }
    }

    private func drawDate(_ ctx: CGContext, style: OverlayAdjustmentStyle) {
        let box = CGRect(x: dateRect.minX + 3, y: dateRect.midY - 6, width: 12, height: 12)
        if includeDate {
            ctx.fillRoundedRect(box, radius: 3.3, color: MSnipUITheme.accent.cgColor)
            GeekTheme.drawSymbol("checkmark", pointSize: 8.5, weight: .bold, in: box, tint: .white)
        } else {
            let edge = hoveredDate ? MSnipUITheme.accent : MSnipUITheme.inkMuted
            ctx.strokeRoundedRect(box.insetBy(dx: 0.5, dy: 0.5), radius: 3, color: edge.cgColor)
        }
        let label = CGRect(x: box.maxX + 5, y: dateRect.minY, width: dateRect.maxX - box.maxX - 5, height: dateRect.height)
        GeekTheme.drawText(L("加日期"), in: label, font: .systemFont(ofSize: 10.7, weight: .medium),
                           color: hoveredDate ? style.selection : MSnipUITheme.inkPrimary)
    }

    private func drawRow(_ ctx: CGContext, style: OverlayAdjustmentStyle, kind: SliderKind,
                         title: String, value: String, ratio: CGFloat) {
        let hit = kind == .size ? sizeSliderHitRect : opacitySliderHitRect
        let dragging = draggingSlider == kind
        let label = CGRect(x: 9, y: hit.minY, width: hit.minX - 9, height: hit.height)
        GeekTheme.drawText(title, in: label, font: .systemFont(ofSize: 10.6, weight: .medium), color: style.secondary)
        style.drawSlider(ctx, track: track, y: hit.midY, ratio: ratio, hovered: hoveredSlider == kind, dragging: dragging)
        let readout = CGRect(x: hit.maxX, y: hit.minY, width: bounds.width - 9 - hit.maxX, height: hit.height)
        let color = dragging ? MSnipUITheme.accent : (activeStyle == .none ? style.secondary : MSnipUITheme.inkPrimary)
        GeekTheme.drawText(value, in: readout, font: .monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                           color: color, align: .right)
    }
}

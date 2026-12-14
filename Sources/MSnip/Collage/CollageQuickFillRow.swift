import AppKit
import Foundation
import MSnipCore

/// 拼图底色快捷色板：一排圆点，点一下就换底色（纯白、柔灰、暖米、暗炭、极光渐变、透明）。
/// 任意颜色、其他渐变与吸色仍在色值框打开的弹窗里。
final class CollageQuickFillRow: NSView {
    struct Fill {
        let title: String
        let selection: CollageColorPickerPopover.Selection
    }

    static let fills: [Fill] = [
        Fill(title: L("纯白"), selection: .solid(RGBAColor(255, 255, 255))),
        Fill(title: L("柔灰"), selection: .solid(RGBAColor(244, 246, 250))),
        Fill(title: L("暖米"), selection: .solid(RGBAColor(250, 245, 237))),
        Fill(title: L("暗炭"), selection: .solid(RGBAColor(24, 26, 32))),
        Fill(title: CollageGradientPreset.aurora.title, selection: .gradient(.aurora)),
        Fill(title: L("透明"), selection: .transparent),
    ]
    static let dot: CGFloat = 18
    static let spacing: CGFloat = 5
    /// 刚好放下全部圆点（含选中光圈）所需的宽度
    var fittingWidth: CGFloat { CGFloat(visibleFills.count) * Self.dot + CGFloat(max(0, visibleFills.count - 1)) * Self.spacing + 2 }

    var current: CollageColorPickerPopover.Selection? { didSet { needsDisplay = true } }
    var onPick: ((CollageColorPickerPopover.Selection) -> Void)?
    private var hoveredIndex: Int? { didSet { if oldValue != hoveredIndex { needsDisplay = true } } }
    /// 旁白读到的各个色块，数量变化时重建
    private var axItems: [CollageQuickFillAXItem] = []

    var visibleFills: [Fill] { Self.fills }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// 圆点左对齐、固定间距
    func dotRects() -> [CGRect] {
        let n = visibleFills.count, d = Self.dot
        return (0..<n).map { CGRect(x: 1 + CGFloat($0) * (d + Self.spacing), y: round((bounds.height - d) * 0.5), width: d, height: d) }
    }

    func select(_ index: Int) {
        let fills = visibleFills
        guard fills.indices.contains(index) else { return }
        current = fills[index].selection
        onPick?(fills[index].selection)
        GeekAccessibility.announceValueChange(self)
    }

    var selectedIndex: Int? { visibleFills.firstIndex { $0.selection == current } }

    func screenFrame(ofFill index: Int) -> NSRect {
        let rects = dotRects()
        guard rects.indices.contains(index), let win = window else { return .zero }
        return win.convertToScreen(convert(rects[index].insetBy(dx: -3, dy: -3), to: nil))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        refreshTooltips()
    }

    private func refreshTooltips() {
        removeAllToolTips()
        for (rect, fill) in zip(dotRects(), visibleFills) { addToolTip(rect.insetBy(dx: -3, dy: -3), owner: fill.title as NSString, userData: nil) }
    }

    override func resetCursorRects() { dotRects().forEach { addCursorRect($0.insetBy(dx: -3, dy: -3), cursor: .pointingHand) } }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }
    private func index(at event: NSEvent) -> Int? {
        let p = convert(event.locationInWindow, from: nil)
        return dotRects().firstIndex { $0.insetBy(dx: -3, dy: -3).contains(p) }
    }
    override func mouseMoved(with event: NSEvent) { hoveredIndex = index(at: event) }
    override func mouseExited(with event: NSEvent) { hoveredIndex = nil }
    override func mouseDown(with event: NSEvent) { if let i = index(at: event) { select(i) } }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let selected = selectedIndex
        for (i, (rect, fill)) in zip(dotRects(), visibleFills).enumerated() {
            let circle = CGPath(ellipseIn: rect, transform: nil)
            ctx.saveGState(); ctx.addPath(circle); ctx.clip()
            switch fill.selection {
            case .solid(let c):
                ctx.setFillColor(c.cgColor); ctx.fill(rect)
            case .gradient(let g):
                CollageOverlaysRenderer.drawGradient(g, in: rect, ctx: ctx, topLeftToBottomRightInBottomUpCG: false)
            case .transparent:
                ctx.setFillColor(NSColor.white.cgColor); ctx.fill(rect)
                ctx.setFillColor(NSColor(white: 0.72, alpha: 1).cgColor)
                let q = rect.width / 2
                ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: q, height: q))
                ctx.fill(CGRect(x: rect.midX, y: rect.midY, width: q, height: q))
            }
            ctx.restoreGState()
            ctx.setStrokeColor((GeekTheme.isDark ? MSnipUITheme.rgba(0xFFFFFF38) : MSnipUITheme.rgba(0x00000029)).cgColor)
            ctx.setLineWidth(0.8); ctx.addPath(CGPath(ellipseIn: rect.insetBy(dx: 0.4, dy: 0.4), transform: nil)); ctx.strokePath()
            if i == selected || i == hoveredIndex {
                let ring = rect.insetBy(dx: -3, dy: -3)
                ctx.setStrokeColor((i == selected ? GeekTheme.accent : GeekTheme.borderStrong).cgColor)
                ctx.setLineWidth(i == selected ? 1.8 : 1.2)
                ctx.addPath(CGPath(ellipseIn: ring, transform: nil)); ctx.strokePath()
            }
        }
    }

    // MARK: 键盘与旁白（规则同设置窗口的 Geek 控件，见 GeekControlAccessibility）

    override var acceptsFirstResponder: Bool { GeekAccessibility.acceptsKeyboardFocus }
    override var canBecomeKeyView: Bool { GeekAccessibility.canBecomeKeyView(self) }
    override func becomeFirstResponder() -> Bool { GeekAccessibility.didBecomeFocused(self, super.becomeFirstResponder()) }
    override var focusRingMaskBounds: NSRect { dotRects().reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -4, dy: -4) }
    override func drawFocusRingMask() { GeekAccessibility.fillRoundedMask(focusRingMaskBounds, radius: 14) }
    override func keyDown(with event: NSEvent) {
        guard let step = GeekAccessibility.arrowStep(event) else { return super.keyDown(with: event) }
        select(min(visibleFills.count - 1, max(0, (selectedIndex ?? -1) + step)))
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioGroup }
    override func accessibilityLabel() -> String? { super.accessibilityLabel() ?? L("底色") }
    override func accessibilityChildren() -> [Any]? {
        if axItems.count != visibleFills.count { axItems = visibleFills.indices.map { CollageQuickFillAXItem(owner: self, index: $0) } }
        return axItems
    }
}

/// 快捷色板里的一格，旁白当作单选按钮读
final class CollageQuickFillAXItem: NSAccessibilityElement {
    weak var owner: CollageQuickFillRow?
    let index: Int

    init(owner: CollageQuickFillRow, index: Int) {
        self.owner = owner
        self.index = index
        super.init()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilityLabel() -> String? {
        guard let fills = owner?.visibleFills, fills.indices.contains(index) else { return nil }
        return fills[index].title
    }
    override func accessibilityValue() -> Any? { NSNumber(value: owner?.selectedIndex == index ? 1 : 0) }
    override func accessibilityParent() -> Any? { owner }
    override func accessibilityFrame() -> NSRect { owner?.screenFrame(ofFill: index) ?? .zero }
    override func accessibilityPerformPress() -> Bool {
        guard let owner else { return false }
        owner.select(index)
        return true
    }
}

/// 色板末尾的「更多颜色」：彩虹外圈表示还有更多；当前底色是色板里没有的颜色或渐变时，显示它并高亮。
/// 点击打开取色弹窗（色盘、#HEX、全部渐变与吸色）
final class CollageCustomFillButton: NSView {
    /// 色板里没有的当前底色；nil 表示当前底色就在色板里
    var custom: CollageColorPickerPopover.Selection? { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    private var dotRect: CGRect {
        let d = CollageQuickFillRow.dot
        return CGRect(x: round((bounds.width - d) * 0.5), y: round((bounds.height - d) * 0.5), width: d, height: d)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea()
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = dotRect
        ctx.saveGState(); ctx.addPath(CGPath(ellipseIn: r, transform: nil)); ctx.clip()
        switch custom {
        case .solid(let c)?:
            ctx.setFillColor(c.cgColor); ctx.fill(r)
        case .gradient(let g)?:
            CollageOverlaysRenderer.drawGradient(g, in: r, ctx: ctx, topLeftToBottomRightInBottomUpCG: false)
        default:
            // 12 个扇形拼成色环
            let center = CGPoint(x: r.midX, y: r.midY), slices = 12
            for i in 0..<slices {
                let a0 = CGFloat(i) / CGFloat(slices) * .pi * 2, a1 = CGFloat(i + 1) / CGFloat(slices) * .pi * 2 + 0.02
                ctx.move(to: center); ctx.addArc(center: center, radius: r.width, startAngle: a0, endAngle: a1, clockwise: false); ctx.closePath()
                ctx.setFillColor(NSColor(hue: CGFloat(i) / CGFloat(slices), saturation: 0.72, brightness: 0.95, alpha: 1).cgColor); ctx.fillPath()
            }
            let inner = r.insetBy(dx: 3.5, dy: 3.5)
            ctx.setFillColor(GeekTheme.controlBg.cgColor); ctx.fillEllipse(in: inner)
            ctx.setFillColor(GeekTheme.inkSecondary.cgColor)
            for dx in [-3.0, 0.0, 3.0] { ctx.fillEllipse(in: CGRect(x: r.midX + dx - 0.9, y: r.midY - 0.9, width: 1.8, height: 1.8)) }
        }
        ctx.restoreGState()
        if custom != nil || hovered {
            ctx.setStrokeColor((custom != nil ? GeekTheme.accent : GeekTheme.borderStrong).cgColor)
            ctx.setLineWidth(custom != nil ? 1.8 : 1.2)
            ctx.addPath(CGPath(ellipseIn: r.insetBy(dx: -3, dy: -3), transform: nil)); ctx.strokePath()
        }
    }

    override var acceptsFirstResponder: Bool { GeekAccessibility.acceptsKeyboardFocus }
    override var canBecomeKeyView: Bool { GeekAccessibility.canBecomeKeyView(self) }
    override var focusRingMaskBounds: NSRect { dotRect.insetBy(dx: -4, dy: -4) }
    override func drawFocusRingMask() { NSGraphicsContext.current?.cgContext.fillEllipse(in: focusRingMaskBounds) }
    override func keyDown(with event: NSEvent) {
        guard GeekAccessibility.isActivationKey(event) else { return super.keyDown(with: event) }
        onClick?()
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { L("更多颜色") }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}

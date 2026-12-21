import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// PopClip 风格划词悬浮动作胶囊（单动作自动退化为 26×26 圆形译标，多动作展示 28pt 高毛玻璃/液态玻璃胶囊）
final class SelectionActionBarView: NSView, GeekAXItemOwner {
    static let singleSize = NSSize(width: 26, height: 26)
    static let barHeight: CGFloat = 28
    private static let horizontalPad: CGFloat = 4
    private static let slotWidth: CGFloat = 28
    private static let copyWidth: CGFloat = 22
    private static let menuWidth: CGFloat = 18
    private static let dividerGap: CGFloat = 7

    let actions: [SelectionResolvedAction]
    var onTrigger: ((SelectionResolvedAction, Bool) -> Void)?
    var onCancel: (() -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    var onContextMenu: ((NSEvent) -> Void)?
    var isHostedOverGlassBackdrop = false
    var copyMenuOpen = false {
        didSet {
            if copyMenuOpen { FloatingTooltipHUD.hide(for: self) }
            needsDisplay = true
        }
    }
    /// 小箭头与弹窗共用视觉位置，实际点击范围由 slotRects 决定。
    let copyMenuAnchor: NSRect?
    let slotRects: [NSRect]
    private lazy var buttons = actions.indices.map { GeekActionAXItem(parent: self, role: .button, index: $0) }
    func axLabel(at i: Int) -> String? { actions.indices.contains(i) ? actions[i].title : nil }
    func axEnabled(at i: Int) -> Bool { window != nil && onTrigger != nil }
    func axFocused(at i: Int) -> Bool? { keyboardIndex == i }
    func axFrame(at i: Int) -> NSRect {
        guard let win = window, slotRects.indices.contains(i) else { return .zero }
        return win.convertToScreen(convert(slotRects[i], to: nil))
    }
    func axPress(at i: Int) -> Bool {
        guard actions.indices.contains(i), let onTrigger else { return false }
        onTrigger(actions[i], false); return true
    }
    private(set) var keyboardIndex: Int? {
        didSet {
            needsDisplay = true
            if let keyboardIndex {
                NSAccessibility.post(element: buttons[keyboardIndex], notification: .focusedUIElementChanged)
            }
        }
    }
    private let dividerXs: [CGFloat]
    private var hoveredIndex: Int? {
        didSet {
            guard oldValue != hoveredIndex else { return }
            needsDisplay = true
            syncTooltipForHover()
        }
    }
    private var pressedIndex: Int? {
        didSet { if oldValue != pressedIndex { needsDisplay = true } }
    }
    private var isMouseInside = false

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    init(actions: [SelectionResolvedAction]) {
        var resolved = actions.isEmpty ? [.standard(.translate)] : actions
        // 复制的副按钮跟随主按钮移动，不作为单独的设置项。
        if let copy = resolved.firstIndex(of: .standard(.copy)) {
            resolved.insert(.copyMenu, at: copy + 1)
        }
        // 同一遍排版确定窗口尺寸、鼠标热区和旁白位置。
        let single = resolved.count == 1
        let height = single ? Self.singleSize.height : Self.barHeight
        let pad = single ? 0 : Self.horizontalPad
        var x = pad, slots: [NSRect] = [], dividers: [CGFloat] = []
        var menu: NSRect?
        for (index, action) in resolved.enumerated() {
            if index > 0, resolved[index - 1].isContextInjected != action.isContextInjected {
                dividers.append(x + Self.dividerGap * 0.5)
                x += Self.dividerGap
            }
            let width: CGFloat
            switch action {
            case .standard(.copy): width = Self.copyWidth
            case .copyMenu:
                width = Self.menuWidth
                menu = NSRect(x: x, y: 0, width: 10, height: height)
            default: width = single ? Self.singleSize.width : Self.slotWidth
            }
            slots.append(NSRect(x: x, y: 0, width: width, height: height))
            x += width
        }
        self.actions = resolved
        self.slotRects = slots
        self.dividerXs = dividers
        self.copyMenuAnchor = menu
        super.init(frame: NSRect(x: 0, y: 0, width: x + pad, height: height))
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(L("划词工具条动作"))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func accessibilityChildren() -> [Any]? { buttons }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        guard let window, let index = slotIndex(at: convert(window.convertPoint(fromScreen: point), from: nil)) else { return self }
        return buttons[index]
    }

    // AppKit 在非激活面板首次显示时也会尝试设置初始响应者。用户进入键盘模式后才显示焦点。
    override var acceptsFirstResponder: Bool { window?.canBecomeKey == true }
    override func becomeFirstResponder() -> Bool {
        guard acceptsFirstResponder, super.becomeFirstResponder() else { return false }
        keyboardIndex = 0
        return true
    }
    override func resignFirstResponder() -> Bool {
        keyboardIndex = nil
        return super.resignFirstResponder()
    }
    override func keyDown(with event: NSEvent) {
        let current = keyboardIndex ?? 0
        if event.keyCode == 53 { onCancel?(); return }
        if GeekAccessibility.isActivationKey(event) {
            if !event.isARepeat { onTrigger?(actions[current], event.modifierFlags.contains(.option)) }
            return
        }
        let tab = event.keyCode == 48 && event.modifierFlags.intersection([.control, .command, .option]).isEmpty
        let step = tab ? (event.modifierFlags.contains(.shift) ? -1 : 1) : GeekAccessibility.arrowStep(event)
        guard let step else { return super.keyDown(with: event) }
        keyboardIndex = (current + step + actions.count) % actions.count
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for ta in trackingAreas { removeTrackingArea(ta) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    private func slotIndex(at point: NSPoint) -> Int? {
        guard bounds.contains(point) else { return nil }
        for (idx, rect) in slotRects.enumerated() where rect.contains(point) {
            return idx
        }
        return nil
    }

    override func mouseEntered(with event: NSEvent) {
        isMouseInside = true
        onHoverChanged?(true)
        hoveredIndex = slotIndex(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        hoveredIndex = slotIndex(at: pt)
    }

    override func mouseExited(with event: NSEvent) {
        isMouseInside = false
        hoveredIndex = nil
        pressedIndex = nil
        onHoverChanged?(false)
        FloatingTooltipHUD.hide(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        pressedIndex = slotIndex(at: pt)
        FloatingTooltipHUD.hide(for: self)
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        hoveredIndex = slotIndex(at: pt)
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let hit = slotIndex(at: pt)
        let target = (pressedIndex != nil && pressedIndex == hit) ? hit : nil
        pressedIndex = nil
        if let target, actions.indices.contains(target) {
            onTrigger?(actions[target], event.modifierFlags.contains(.option))
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        onContextMenu?(event)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            isMouseInside = false
            hoveredIndex = nil
            pressedIndex = nil
            FloatingTooltipHUD.hide(for: self)
        }
    }

    private func syncTooltipForHover() {
        guard !copyMenuOpen, isMouseInside, let idx = hoveredIndex, actions.indices.contains(idx) else {
            FloatingTooltipHUD.hide(for: self)
            return
        }
        let title: String
        switch actions[idx] {
        case .standard(.copy): title = L("复制（⌥ 点按追加）")
        case .standard(.shelf): title = L("放入顶部暂存架")
        default: title = actions[idx].title
        }
        let text = actions.count == 1 ? L("%@（右键可自定义或关闭）", title) : title
        FloatingTooltipHUD.show(text, anchorRectInView: slotRects[idx], of: self)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let useGlass = isHostedOverGlassBackdrop && GeekTheme.usesGlassSurface
        let isSingle = actions.count <= 1
        let outer = bounds.insetBy(dx: 0.75, dy: 0.75)
        let radius = outer.height * 0.5
        let shellPath = isSingle
            ? CGPath(ellipseIn: outer, transform: nil)
            : CGPath(roundedRect: outer, cornerWidth: radius, cornerHeight: radius, transform: nil)

        ctx.saveGState()
        if !useGlass {
            let bg = (isSingle && (hoveredIndex != nil || pressedIndex != nil))
                ? ResultTheme.activeSoftFill
                : ResultTheme.cardSolid.withAlphaComponent(0.96)
            ctx.setFillColor(bg.cgColor)
            ctx.addPath(shellPath)
            ctx.fillPath()

            let stroke = (isSingle && (hoveredIndex != nil || pressedIndex != nil))
                ? ResultTheme.accent.withAlphaComponent(0.65)
                : ResultTheme.borderStrong
            ctx.setStrokeColor(stroke.cgColor)
            ctx.setLineWidth(1.0)
            ctx.addPath(shellPath)
            ctx.strokePath()
        } else if isSingle && (hoveredIndex != nil || pressedIndex != nil) {
            ctx.setFillColor(ResultTheme.activeSoftFill.cgColor)
            ctx.addPath(shellPath)
            ctx.fillPath()
            ctx.setStrokeColor(ResultTheme.accent.withAlphaComponent(0.60).cgColor)
            ctx.setLineWidth(1.0)
            ctx.addPath(shellPath)
            ctx.strokePath()
        }

        for dx in dividerXs {
            let x = GeekTheme.snap(dx)
            ctx.setStrokeColor(GeekTheme.resolvedCGColor(GeekTheme.divider, for: self))
            ctx.setLineWidth(1.0)
            ctx.move(to: CGPoint(x: x, y: 6))
            ctx.addLine(to: CGPoint(x: x, y: bounds.height - 6))
            ctx.strokePath()
        }

        let hotIndex = keyboardIndex ?? hoveredIndex
        for (idx, action) in actions.enumerated() {
            // 鼠标与旁白都使用整高热区，绘制时保留原有的上下留白。
            var rect = slotRects[idx].insetBy(dx: 0, dy: isSingle ? 0 : 3)
            let isDown = (pressedIndex == idx)
            let isHot = hotIndex == idx || isDown
            let accent = ResultTheme.accent
            if case .copyMenu = action, let copyMenuAnchor {
                GeekTheme.drawSymbol("chevron.down", pointSize: 7.5, weight: .medium, in: copyMenuAnchor,
                                     alpha: isDown ? 0.75 : 1, tint: copyMenuOpen || isHot ? accent : ResultTheme.inkSecondary)
                continue
            }

            // 复制与箭头共用底色和焦点框，只点亮当前动作。主图标仍与前一项相距 28 pt。
            var group = rect
            var highlighted = hotIndex == idx
            var pressed = isDown
            if case .standard(.copy) = action {
                rect.size.width = Self.slotWidth
                group.size.width += Self.menuWidth
                highlighted = highlighted || hotIndex == idx + 1
                pressed = pressed || pressedIndex == idx + 1
            }
            if keyboardIndex != nil && highlighted {
                ctx.strokeRoundedRect(group.insetBy(dx: 1.5, dy: 1.5), radius: group.height * 0.5 - 1.5,
                                      color: accent.cgColor, lineWidth: 1.5)
            }
            if !isSingle && (highlighted || pressed) {
                let pillRect = group.insetBy(dx: 1.5, dy: 0.5)
                let fill = accent.withAlphaComponent(pressed ? 0.24 : 0.15)
                ctx.fillRoundedRect(pillRect, radius: pillRect.height * 0.5, color: GeekTheme.resolvedCGColor(fill, for: self))
            }

            if case .pinColor(let color) = action {
                drawColorSwatchDot(color, in: rect, ctx: ctx, highlighted: isHot)
            } else {
                // 静止态统一克制单色，悬停或单标态统一亮主题蓝；按各 SF Symbol 真实墨迹包围盒做视觉字号校准
                let iconTint: NSColor = (isHot || isSingle) ? accent : ResultTheme.inkPrimary
                let pt = Self.opticalPointSize(for: action, isSingle: isSingle)
                let alpha: CGFloat = isDown ? 0.82 : 0.94
                if case .openRelativePath = action {
                    // 原生符号没有文件夹搜索组合。给镜片留出透明间隙，适配磨砂和深浅色背景。
                    let lens = rect.offsetBy(dx: 4.5, dy: 3.5)
                    ctx.saveGState()
                    ctx.addRect(rect)
                    ctx.addEllipse(in: CGRect(x: lens.midX - 6, y: lens.midY - 6, width: 11, height: 11))
                    ctx.clip(using: .evenOdd)
                    GeekTheme.drawSymbol("folder", pointSize: pt, weight: .medium, in: rect.offsetBy(dx: -1, dy: -1), alpha: alpha, tint: iconTint)
                    ctx.restoreGState()
                    GeekTheme.drawSymbol("magnifyingglass", pointSize: 8.5, weight: .bold, in: lens, alpha: alpha, tint: iconTint)
                } else {
                    GeekTheme.drawSymbol(action.symbolName, pointSize: pt, weight: .medium, in: rect, alpha: alpha, tint: iconTint)
                }
            }
        }
        ctx.restoreGState()
    }

    /// 消除不同 SF Symbol 同字号下的墨迹落差（如 `arrow.up.forward.app` 12pt vs `doc.on.doc` 16pt），让整排视觉高度齐平
    private static func opticalPointSize(for action: SelectionResolvedAction, isSingle: Bool) -> CGFloat {
        let base: CGFloat
        switch action {
        case .openFile(_, false): base = 14.2
        case .openURL, .standard(.openLink), .standard(.search), .standard(.polish): base = 13.2
        case .openFile, .revealInFinder, .openRelativePath, .standard(.openPath): base = 12.8
        case .standard(.speak): base = 12.6
        case .standard(.explain): base = 12.2
        case .standard(.pin): base = 12.0
        case .pinImageFile: base = 11.5
        case .standard(.copy): base = 11.2
        default: base = 12.5
        }
        return isSingle ? max(11.0, base - 0.6) : base
    }

    private func drawColorSwatchDot(_ color: RGBAColor, in rect: NSRect, ctx: CGContext, highlighted: Bool) {
        let d: CGFloat = highlighted ? 14.0 : 13.0
        let circle = CGRect(x: round(rect.midX - d * 0.5), y: round(rect.midY - d * 0.5), width: d, height: d)
        ctx.saveGState()
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: circle)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(1.25)
        ctx.strokeEllipse(in: circle.insetBy(dx: 0.6, dy: 0.6))
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.24).cgColor)
        ctx.setLineWidth(0.6)
        ctx.strokeEllipse(in: circle)
        ctx.restoreGState()
    }
}

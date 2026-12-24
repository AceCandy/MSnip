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
    private static let chevronWidth: CGFloat = 10
    private static let chevronSize: CGFloat = 7.5
    private static let dividerGap: CGFloat = 7

    let actions: [SelectionResolvedAction]
    let isCompactTrigger: Bool
    var onTrigger: ((SelectionResolvedAction, SelectionCopyMode) -> Void)?
    var onCancel: (() -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    var onContextMenu: ((NSEvent) -> Void)?
    var onRequestExpand: (() -> Void)?
    var isHostedOverGlassBackdrop = false
    var prefersTooltipsBelow = false
    var copyMenuOpen = false {
        didSet {
            if copyMenuOpen { FloatingTooltipHUD.hide(for: self) }
            needsDisplay = true
        }
    }
    /// 小箭头与弹窗共用视觉位置，实际点击范围由 slotRects 决定。
    var copyMenuAnchor: NSRect? {
        guard let copyIndex else { return nil }
        var anchor = slotRects[copyIndex + 1]
        anchor.size.width = Self.chevronWidth
        return anchor
    }
    private let copyIndex: Int?
    let primaryIndex: Int
    var primaryAnchorX: CGFloat {
        slotRects.indices.contains(primaryIndex) ? slotRects[primaryIndex].midX : bounds.width * 0.5
    }
    private let canMerge: Bool
    private let iconRects: [NSRect]
    let slotRects: [NSRect]
    private lazy var buttons = actions.indices.map { GeekActionAXItem(parent: self, role: .button, index: $0) }
    func axLabel(at i: Int) -> String? { actions.indices.contains(i) ? actions[i].title : nil }
    func axHelp(at i: Int) -> String? { i == copyIndex ? copyHint : nil }
    func axEnabled(at i: Int) -> Bool { window != nil && onTrigger != nil }
    func axFocused(at i: Int) -> Bool? { keyboardIndex == i }
    func axFrame(at i: Int) -> NSRect {
        guard let win = window, slotRects.indices.contains(i) else { return .zero }
        return win.convertToScreen(convert(slotRects[i], to: nil))
    }
    func axPress(at i: Int) -> Bool {
        guard actions.indices.contains(i), let onTrigger else { return false }
        onTrigger(actions[i], .plain); return true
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

    init(actions: [SelectionResolvedAction], selection: String = "", scale: CGFloat = 2, isCompactTrigger: Bool = false, primaryIndex: Int = 0) {
        self.isCompactTrigger = isCompactTrigger
        var resolved = isCompactTrigger
            ? [actions.first ?? .standard(.translate)]
            : (actions.isEmpty ? [.standard(.translate)] : actions)
        var resolvedPrimary = isCompactTrigger ? 0 : min(max(0, primaryIndex), max(0, resolved.count - 1))
        // 复制的副按钮跟随主按钮移动，不作为单独的设置项（右下小标收起态始终保持 26×26 单圆标）。
        copyIndex = isCompactTrigger ? nil : resolved.firstIndex(of: .standard(.copy))
        if let copy = copyIndex {
            resolved.insert(.copyMenu, at: copy + 1)
            if copy < resolvedPrimary { resolvedPrimary += 1 }
            canMerge = TextTranslationPipeline.hasMultipleLines(selection)
        } else { canMerge = false }
        self.primaryIndex = resolvedPrimary
        // 保持工具条总宽和分隔线位置，在每个分组内单独平衡留白。
        let single = resolved.count == 1
        let height = single ? Self.singleSize.height : Self.barHeight
        let pad = single ? 0 : Self.horizontalPad
        var x = pad, slots: [NSRect] = [], dividers: [CGFloat] = []
        var start = 0
        for (index, action) in resolved.enumerated() {
            if index > 0, resolved[index - 1].isContextInjected != action.isContextInjected {
                Self.balance(&slots, from: start, actions: resolved, scale: scale)
                start = index
                dividers.append(x + Self.dividerGap * 0.5)
                x += Self.dividerGap
            }
            let width: CGFloat
            if single {
                width = Self.singleSize.width
            } else {
                switch action {
                case .standard(.copy): width = Self.copyWidth
                case .copyMenu: width = Self.menuWidth
                default: width = Self.slotWidth
                }
            }
            slots.append(NSRect(x: x, y: 0, width: width, height: height))
            x += width
        }
        Self.balance(&slots, from: start, actions: resolved, scale: scale)
        self.actions = resolved
        self.iconRects = slots
        self.dividerXs = dividers
        // 绘制框移动后，鼠标和旁白共用连续的热区。复制组保留 22 + 18 pt 的独立点击范围。
        var hits = slots
        for i in 1..<slots.count where resolved[i].isContextInjected == resolved[i - 1].isContextInjected {
            let left = slots[i - 1].maxX, right = slots[i].minX
            let edge: CGFloat
            if i == copyIndex { edge = right }
            else if case .copyMenu = resolved[i - 1] { edge = left }
            else { edge = GeekTheme.snap((left + right) / 2, scale: scale) }
            hits[i - 1].size.width = edge - hits[i - 1].minX
            hits[i].origin.x = edge
            hits[i].size.width = slots[i].maxX - edge
        }
        self.slotRects = hits
        super.init(frame: NSRect(x: 0, y: 0, width: x + pad, height: height))
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(L("划词工具条动作"))
    }

    /// 固定首尾图标，平摊中间的空隙。只在最终位置对齐像素，避免逐项舍入累积误差。
    private static func balance(_ slots: inout [NSRect], from start: Int, actions: [SelectionResolvedAction], scale: CGFloat) {
        guard slots.count - start > 2 else { return }
        var gaps: [CGFloat] = []
        var lastRight: CGFloat = 0
        for i in start..<slots.count {
            let action = actions[i]
            let menu = action == .copyMenu
            let size = menu ? chevronSize : opticalPointSize(for: action, isSingle: false)
            guard let mask = GeekTheme.symbolEntry(action.symbolName, pointSize: size, weight: .medium, scale: scale) else { return }
            let center = slots[i].minX + (menu ? chevronWidth : slotWidth) / 2
            if i != start && !menu { gaps.append(center - mask.ink.left - lastRight) }
            lastRight = center + mask.ink.right
        }
        guard gaps.count > 1 else { return }
        let spacing = gaps.reduce(0, +) / CGFloat(gaps.count)
        var shift: CGFloat = 0
        var next = 0
        for i in (start + 1)..<slots.count {
            if actions[i] != .copyMenu {
                shift += spacing - gaps[next]
                next += 1
            }
            slots[i].origin.x += GeekTheme.snap(shift, scale: scale)
        }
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
        keyboardIndex = primaryIndex
        return true
    }
    override func resignFirstResponder() -> Bool {
        keyboardIndex = nil
        return super.resignFirstResponder()
    }
    override func keyDown(with event: NSEvent) {
        let current = keyboardIndex ?? 0
        if event.keyCode == 53 { onCancel?(); return }
        if GeekAccessibility.isActivationKey(event, allowOption: current == copyIndex) {
            if !event.isARepeat { trigger(current, modifiers: event.modifierFlags) }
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
        var opts: NSTrackingArea.Options = [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect]
        if !isCompactTrigger, let window,
           bounds.contains(convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)) {
            opts.insert(.assumeInside)
        }
        addTrackingArea(NSTrackingArea(rect: bounds, options: opts, owner: self, userInfo: nil))
    }

    @discardableResult
    func syncHoverFromCurrentPointer() -> Bool {
        guard let window else { return false }
        let pt = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        guard bounds.contains(pt) else { return false }
        isMouseInside = true
        hoveredIndex = slotIndex(at: pt)
        return true
    }

    private func slotIndex(at point: NSPoint) -> Int? {
        guard bounds.contains(point) else { return nil }
        for (idx, rect) in slotRects.enumerated() where rect.contains(point) {
            return idx
        }
        return nil
    }

    override func mouseEntered(with event: NSEvent) {
        if isCompactTrigger {
            onRequestExpand?()
            return
        }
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
            trigger(target, modifiers: event.modifierFlags)
        }
    }

    private func trigger(_ index: Int, modifiers: NSEvent.ModifierFlags) {
        var mode = SelectionCopyMode.plain
        if index == copyIndex {
            if modifiers.contains(.option) { mode = .append }
            else if canMerge && modifiers.contains(.shift) { mode = .merge }
        }
        onTrigger?(actions[index], mode)
    }

    var copyChoices: [MSnipOptionItem] {
        var items = [MSnipOptionItem(id: SelectionCopyMode.append.rawValue, title: L("追加复制"),
                                     subtitle: L("⌥ 点按"), symbol: "plus.rectangle.on.rectangle")]
        if canMerge {
            items.append(MSnipOptionItem(id: SelectionCopyMode.merge.rawValue, title: L("复制为一行"),
                                         subtitle: L("⇧ 点按"), symbol: "text.alignleft"))
        }
        return items
    }

    var copyHint: String {
        var hint = ""
        for item in copyChoices {
            guard let shortcut = item.subtitle else { continue }
            if !hint.isEmpty { hint += "\n" }
            hint += shortcut + "  " + item.title
        }
        return hint
    }

    /// 主图标和下拉箭头用同一块悬停区域，点击仍各自命中。
    var copyHintAnchor: CGRect? {
        guard let copyIndex else { return nil }
        return slotRects[copyIndex].union(slotRects[copyIndex + 1])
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
        guard !isCompactTrigger, !copyMenuOpen, isMouseInside, let idx = hoveredIndex, actions.indices.contains(idx) else {
            FloatingTooltipHUD.hide(for: self)
            return
        }
        let title: String
        switch actions[idx] {
        case .standard(.copy), .copyMenu:
            guard let anchor = copyHintAnchor else { return }
            return FloatingTooltipHUD.show(copyHint, anchorRectInView: anchor, of: self, style: .callout, preferBelow: prefersTooltipsBelow)
        case .standard(.shelf): title = L("放入顶部暂存架")
        default: title = actions[idx].title
        }
        let text = actions.count == 1 ? L("%@（右键可自定义或关闭）", title) : title
        FloatingTooltipHUD.show(text, anchorRectInView: slotRects[idx], of: self, preferBelow: prefersTooltipsBelow)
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
            var rect = iconRects[idx].insetBy(dx: 0, dy: isSingle ? 0 : 3)
            let isDown = (pressedIndex == idx)
            let isHot = hotIndex == idx || isDown
            let accent = ResultTheme.accent
            if case .copyMenu = action, let copyMenuAnchor {
                GeekTheme.drawSymbol("chevron.down", pointSize: Self.chevronSize, weight: .medium, in: copyMenuAnchor,
                                     alpha: isDown ? 0.75 : 1, tint: copyMenuOpen || isHot ? accent : ResultTheme.inkSecondary)
                continue
            }

            // 复制与箭头共用底色和焦点框，只点亮当前动作。
            var group = rect
            var highlighted = hotIndex == idx
            var pressed = isDown
            if idx == copyIndex {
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

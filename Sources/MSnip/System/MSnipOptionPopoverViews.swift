import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 轻量通用自绘视图：合并全应用多处仅需自定义 draw / 悬停点击 / 开关态 / 穿透的微型 NSView 子类
final class GeekCustomDrawView: NSView {
    private let flippedFlag: Bool
    private let passThrough: Bool
    private let allowWindowDrag: Bool
    private let tracksHover: Bool
    private let pointingHandCursor: Bool
    private let accessibilityVisible: Bool
    var isControlEnabled: Bool = true { didSet { if oldValue != isControlEnabled { needsDisplay = true; window?.invalidateCursorRects(for: self) } } }
    var isToggledOn: Bool = false { didSet { if oldValue != isToggledOn { needsDisplay = true } } }
    private(set) var isHovered: Bool = false { didSet { if oldValue != isHovered { needsDisplay = true; onHoverChanged?(isHovered) } } }
    private(set) var isPressed: Bool = false { didSet { if oldValue != isPressed { needsDisplay = true } } }
    var onDraw: ((GeekCustomDrawView, CGContext, CGRect) -> Void)?
    var onMouseDown: (() -> Void)?
    var onClick: (() -> Void)?
    var onRightClick: (() -> Void)?
    var onPointer: ((CGPoint, Bool) -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    var customCursor: NSCursor?

    override var isFlipped: Bool { flippedFlag }
    override var mouseDownCanMoveWindow: Bool { allowWindowDrag }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { tracksHover || onMouseDown != nil || onClick != nil || onPointer != nil }
    override func hitTest(_ point: NSPoint) -> NSView? { passThrough ? nil : super.hitTest(point) }
    override func isAccessibilityElement() -> Bool { accessibilityVisible && !passThrough && super.isAccessibilityElement() }
    override func accessibilityChildren() -> [Any]? { passThrough ? [] : super.accessibilityChildren() }

    override func resetCursorRects() {
        if let cursor = customCursor ?? (pointingHandCursor ? .pointingHand : nil) {
            addCursorRect(bounds, cursor: isControlEnabled ? cursor : .arrow)
        } else {
            super.resetCursorRects()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if tracksHover { refreshBoundsTrackingArea() }
    }

    override func mouseEntered(with event: NSEvent) {
        if tracksHover { isHovered = true } else { super.mouseEntered(with: event) }
    }

    override func mouseExited(with event: NSEvent) {
        if tracksHover { isHovered = false; isPressed = false } else { super.mouseExited(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        if let onPointer {
            guard isControlEnabled else { return }
            onPointer(convert(event.locationInWindow, from: nil), false)
        } else if let onMouseDown {
            guard isControlEnabled else { return }
            onMouseDown()
        } else if onClick != nil {
            guard isControlEnabled else { return }
            isPressed = true
        } else {
            super.mouseDown(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if let onPointer {
            guard isControlEnabled else { return }
            onPointer(convert(event.locationInWindow, from: nil), true)
        } else {
            super.mouseDragged(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard onClick != nil else { return super.mouseUp(with: event) }
        let fire = isPressed && isControlEnabled && bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if fire { onClick?() }
    }

    override func rightMouseDown(with event: NSEvent) {
        if let onRightClick { onRightClick() } else { super.rightMouseDown(with: event) }
    }

    init(
        frame: NSRect = .zero,
        flipped: Bool = true,
        passThrough: Bool = false,
        allowWindowDrag: Bool = true,
        tracksHover: Bool = false,
        pointingHandCursor: Bool = false,
        accessibilityVisible: Bool = true,
        onDraw: ((GeekCustomDrawView, CGContext, CGRect) -> Void)? = nil
    ) {
        self.flippedFlag = flipped
        self.passThrough = passThrough
        self.allowWindowDrag = allowWindowDrag
        self.tracksHover = tracksHover
        self.pointingHandCursor = pointingHandCursor
        self.accessibilityVisible = accessibilityVisible
        self.onDraw = onDraw
        super.init(frame: frame)
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        onDraw?(self, ctx, bounds)
    }

    static func symbol(_ symbol: String, pointSize: CGFloat = 12.5, alpha: CGFloat = 0.9, tint: NSColor, frame: NSRect = .zero) -> GeekCustomDrawView {
        GeekCustomDrawView(frame: frame) { _, _, b in
            GeekTheme.drawSymbol(symbol, pointSize: pointSize, weight: .semibold, in: b, alpha: alpha, tint: tint)
        }
    }

    static func listHeader(_ title: String, color: NSColor = GeekTheme.inkMuted, insetX: CGFloat = 12, topPad: CGFloat = 4) -> GeekCustomDrawView {
        GeekCustomDrawView { _, _, b in
            GeekTheme.drawText(
                title, in: CGRect(x: insetX, y: topPad, width: max(40, b.width - insetX * 2), height: b.height - topPad),
                font: .systemFont(ofSize: 11.0, weight: .semibold), color: color
            )
        }
    }

    static func statusDot(color: NSColor, frame: NSRect) -> GeekCustomDrawView {
        GeekCustomDrawView(frame: frame) { _, ctx, b in
            MSnipUITheme.drawStatusDot(ctx: ctx, center: CGPoint(x: b.midX, y: b.midY), color: color, halo: color != GeekTheme.inkMuted)
        }
    }

    static func keyCap(text: String, highlight: NSColor?, frame: NSRect) -> GeekCustomDrawView {
        GeekCustomDrawView(frame: frame) { _, ctx, b in
            ctx.drawRoundedRect(
                b.insetBy(dx: 0.5, dy: 0.5), radius: 5.5,
                fill: (highlight?.withAlphaComponent(0.14) ?? GeekTheme.inputBg).cgColor,
                stroke: (highlight?.withAlphaComponent(0.55) ?? GeekTheme.borderStrong).cgColor
            )
            GeekTheme.drawText(text, in: b.insetBy(dx: 4, dy: 0), font: .monospacedSystemFont(ofSize: 12.0, weight: .semibold), color: highlight ?? GeekTheme.inkPrimary, align: .center)
        }
    }

    static func shortcutBadge(symbol: String, pointSize: CGFloat = 13.0, frame: NSRect) -> GeekCustomDrawView {
        GeekCustomDrawView(frame: frame) { _, ctx, b in
            ctx.drawRoundedRect(b.insetBy(dx: 0.5, dy: 0.5), radius: 7.5, fill: GeekTheme.controlBg.cgColor, stroke: GeekTheme.border.cgColor)
            GeekTheme.drawSymbol(symbol, pointSize: pointSize, weight: .medium, in: b, alpha: 0.94, tint: GeekTheme.inkPrimary)
        }
    }
}

final class GeekClickableTableView: NSTableView {
    var onRowClicked: ((Int) -> Void)?
    override func mouseDown(with event: NSEvent) {
        let r = row(at: convert(event.locationInWindow, from: nil))
        if r >= 0 { onRowClicked?(r) }
    }
}

final class OptionPopoverTableView: NSTableView, GeekAXItemOwner {
    var isActionMenu = false
    var onRowClicked: ((Int, Bool) -> Bool)?
    var onReorder: ((Int, Int) -> Void)?
    var onMoveHighlight: ((Int, Bool) -> Void)?
    var onExtendSelection: ((Int) -> Void)?
    var onConfirmHighlight: ((Bool) -> Void)?
    var onSelectAllToggle: (() -> Void)?
    var onCancel: (() -> Void)?

    var multiSelect = false
    var isDark = true
    var reorderableCount = 0
    var options: [MSnipOptionItem] = [] {
        willSet { cancelReorder() }
        didSet { choices = nil }
    }
    private var choices: [GeekActionAXItem]?
    private var press: (row: Int, start: NSPoint)?
    private var preview: OptionReorderPreview?

    // NSTableView 的 AXRow 是 AppKit 生成的代理，不会转发行视图的标签与按下动作。
    // 直接把逻辑选项暴露为单选 / 复选按钮；只在辅助工具请求时生成，无需实例化屏幕外的行视图。
    override func accessibilityRole() -> NSAccessibility.Role? { multiSelect || isActionMenu ? .list : .radioGroup }
    override func accessibilityChildren() -> [Any]? {
        if choices == nil {
            choices = options.indices.map {
                GeekActionAXItem(parent: self, role: multiSelect ? .checkBox : .radioButton, index: $0, id: options[$0].id)
            }
        }
        return choices
    }
    func axIsElement(at row: Int, id: String?) -> Bool { options.indices.contains(row) && options[row].id == id }
    func axRole(at row: Int) -> NSAccessibility.Role? {
        guard options.indices.contains(row) else { return nil }
        if isActionMenu { return .button }
        return options[row].isSectionHeader ? .staticText : (multiSelect ? .checkBox : .radioButton)
    }
    func axLabel(at row: Int) -> String? { options.indices.contains(row) ? options[row].title : nil }
    func axHelp(at row: Int) -> String? { options.indices.contains(row) ? options[row].subtitle : nil }
    func axEnabled(at row: Int) -> Bool { options.indices.contains(row) && options[row].isEnabled }
    func axValue(at row: Int) -> Any? {
        guard options.indices.contains(row), !options[row].isSectionHeader else { return nil }
        return NSNumber(value: options[row].isSelected)
    }
    func axFrame(at row: Int) -> NSRect {
        guard options.indices.contains(row), let window else { return .zero }
        return window.convertToScreen(convert(rect(ofRow: row), to: nil))
    }
    func axPress(at row: Int) -> Bool { onRowClicked?(row, false) == true }
    func axCustomActions(at row: Int, id: String?) -> [NSAccessibilityCustomAction]? {
        guard row < reorderableCount, axIsElement(at: row, id: id), axEnabled(at: row) else { return nil }
        return [-1, 1].compactMap { delta in
            guard (0..<reorderableCount).contains(row + delta) else { return nil }
            return NSAccessibilityCustomAction(name: delta < 0 ? L("上移") : L("下移")) { [weak self] in
                guard let self, self.axIsElement(at: row, id: id) else { return false }
                return self.moveOption(from: row, to: row + delta)
            }
        }
    }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        guard let window else { return self }
        let row = row(at: convert(window.convertPoint(fromScreen: point), from: nil))
        guard options.indices.contains(row) else { return self }
        return accessibilityChildren()?[row]
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // 拖动时原行会暂时隐藏，让表格持有从按下到松开的整次手势。
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return reorderableCount > 0 ? self : hit
    }

    @discardableResult
    func moveOption(from row: Int, to target: Int) -> Bool {
        guard let onReorder, press == nil, row != target,
              (0..<reorderableCount).contains(row), (0..<reorderableCount).contains(target),
              options.indices.contains(row), options[row].isEnabled else { return false }
        onReorder(row, target)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = row(at: point)
        guard options.indices.contains(index), options[index].isEnabled else { return }
        let shift = multiSelect && event.modifierFlags.contains(.shift)
        // 按住 Shift 点击直接触发范围连选/取消，不进入拖动排序
        guard !shift, index < reorderableCount else {
            _ = onRowClicked?(index, shift)
            return
        }
        press = (index, point)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let dy = convert(event.locationInWindow, from: nil).y - press.start.y
        if preview == nil {
            guard abs(dy) >= 4 else { return }
            let overlay = OptionReorderPreview(table: self, source: press.row)
            overlay.view.onDraw = { [weak self] _, ctx, b in self?.preview?.draw(in: ctx, bounds: b) }
            preview = overlay
            addSubview(overlay.view, positioned: .above, relativeTo: nil)
            NSCursor.closedHand.push()
        }
        preview?.update(offset: dy)
        if let dest = preview?.destination, !visibleRect.contains(rect(ofRow: dest)) {
            scrollRowToVisible(dest)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let press else { return }
        let point = convert(event.locationInWindow, from: nil)
        let target = preview?.destination
        cancelReorder()
        if let target {
            moveOption(from: press.row, to: target)
            return
        }
        // 重排后行视图可能还未重建，直接用列的几何范围判断，按下或松开在手柄上都不切换勾选。
        let frame = frameOfCell(atColumn: 0, row: press.row)
        guard row(at: point) == press.row, abs(point.x - press.start.x) < 5,
              max(press.start.x, point.x) < OptionRowView.gripFrame(in: frame).minX else { return }
        _ = onRowClicked?(press.row, multiSelect && event.modifierFlags.contains(.shift))
    }

    func cancelReorder() {
        press = nil
        guard let preview else { return }
        preview.view.removeFromSuperview()
        self.preview = nil
        NSCursor.pop()
        for row in 0..<reorderableCount {
            view(atColumn: 0, row: row, makeIfNecessary: false)?.isHidden = false
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { cancelReorder() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.shortcutModifiers
        if multiSelect, mods == .command, event.charactersIgnoringModifiers?.lowercased() == "a" {
            onSelectAllToggle?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if press != nil {
            if event.keyCode == 53 { cancelReorder() }
            return
        }
        let mods = event.shortcutModifiers
        switch event.keyCode {
        case 125, 126:
            let delta = event.keyCode == 125 ? 1 : -1
            if multiSelect, mods.contains(.shift) {
                onExtendSelection?(delta)
            } else {
                onMoveHighlight?(delta, mods.contains(.option))
            }
        case 36, 76, 49: onConfirmHighlight?(multiSelect && mods.contains(.shift))
        case 53: onCancel?()
        default: super.keyDown(with: event)
        }
    }
}

/// 拖动中只挪动已选服务的临时行。松手前不重排数据源，也不触发翻译或写设置。
@MainActor
private struct OptionReorderPreview {
    let view: GeekCustomDrawView
    private let source: Int
    private let step: CGFloat
    private let accent: NSColor
    private var cells: [OptionRowView] = []
    private(set) var destination: Int

    init(table: OptionPopoverTableView, source: Int) {
        self.source = source
        destination = source
        let count = table.reorderableCount
        let first = table.rect(ofRow: 0)
        step = table.rect(ofRow: 1).minY - first.minY
        accent = table.isDark ? GeekTheme.accent : MSnipUITheme.accent
        view = GeekCustomDrawView(frame: first.union(table.rect(ofRow: count - 1)), flipped: true, passThrough: true)
        view.wantsLayer = true
        for index in 0..<count {
            table.view(atColumn: 0, row: index, makeIfNecessary: true)?.isHidden = true
            let cell = OptionRowView(item: table.options[index], multiSelect: true, showLeadingGutter: true,
                                     keyboardFocused: false, dark: table.isDark, showsGrip: true, preview: true)
            cell.frame = CGRect(x: 0, y: CGFloat(index) * step, width: view.bounds.width, height: first.height)
            cells.append(cell)
            if index != source { view.addSubview(cell) }
        }
        let lifted = cells[source]
        lifted.floatingPosition = source + 1
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(table.isDark ? 0.5 : 0.23)
        shadow.shadowBlurRadius = 5
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        lifted.shadow = shadow
        view.addSubview(lifted)
    }

    mutating func update(offset: CGFloat) {
        let y = min(max(0, CGFloat(source) * step + offset), CGFloat(cells.count - 1) * step)
        cells[source].setFrameOrigin(NSPoint(x: 0, y: GeekTheme.snap(y)))
        let target = Int((y / step).rounded())
        guard target != destination else { return }
        destination = target
        cells[source].floatingPosition = target + 1
        view.needsDisplay = true
        let animate = view.window != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for (index, cell) in cells.enumerated() where index != source {
                let slot = index - (index > source ? 1 : 0)
                let row = slot + (slot >= target ? 1 : 0)
                let origin = NSPoint(x: 0, y: CGFloat(row) * step)
                if animate { cell.animator().setFrameOrigin(origin) } else { cell.setFrameOrigin(origin) }
            }
        }
    }

    func draw(in ctx: CGContext, bounds: CGRect) {
        let slot = CGRect(x: 6, y: CGFloat(destination) * step + 2, width: bounds.width - 12, height: step - 5)
        ctx.fillRoundedRect(slot, radius: 7, color: accent.withAlphaComponent(0.1).cgColor)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.strokeRoundedRect(slot, radius: 7, color: accent.withAlphaComponent(0.75).cgColor)
    }
}

final class OptionRowView: NSView {
    static let compactFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    private let compact: Bool
    let item: MSnipOptionItem
    let multiSelect: Bool
    let showLeadingGutter: Bool
    let keyboardFocused: Bool
    let dark: Bool
    let isFirstRow: Bool
    let showsGrip: Bool
    var floatingPosition = 0 { didSet { needsDisplay = true } }
    static let gripWidth: CGFloat = 24
    // 浮起的行使用白色前景，深色外观下也要保证底色足够深。
    private static let dragFill = MSnipUITheme.rgba(0x1365D6FF)
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    private var gripHovered = false { didSet { if oldValue != gripHovered { needsDisplay = true } } }
    override var isFlipped: Bool { true }

    init(
        item: MSnipOptionItem, multiSelect: Bool, showLeadingGutter: Bool,
        keyboardFocused: Bool, dark: Bool, isFirstRow: Bool = false,
        showsGrip: Bool = false, preview: Bool = false, compact: Bool = false
    ) {
        self.item = item
        self.multiSelect = multiSelect
        self.showLeadingGutter = showLeadingGutter
        self.keyboardFocused = keyboardFocused
        self.dark = dark
        self.isFirstRow = isFirstRow
        self.showsGrip = showsGrip
        self.compact = compact
        super.init(frame: .zero)
        guard !preview else { return }
        toolTip = item.isSectionHeader || compact ? nil : rowTip
        var opts: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        if showsGrip { opts.insert(.mouseMoved) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: opts, owner: self, userInfo: nil))
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }
    private var rowTip: String {
        guard let sub = item.subtitle, !sub.isEmpty else { return item.title }
        return "\(item.title) · \(sub)"
    }

    private var subtitleColor: NSColor {
        if multiSelect && item.isEnabled { return dark ? GeekTheme.inkSecondary : MSnipUITheme.inkSecondary }
        return dark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted
    }

    static func gripFrame(in row: CGRect) -> CGRect {
        CGRect(x: row.maxX - 6 - gripWidth, y: row.minY, width: gripWidth, height: row.height)
    }
    var gripRect: CGRect { Self.gripFrame(in: bounds) }

    override func resetCursorRects() {
        guard item.isEnabled else { return }
        guard showsGrip else { addCursorRect(bounds, cursor: .pointingHand); return }
        let (body, handle) = bounds.divided(atDistance: gripRect.minX, from: .minXEdge)
        addCursorRect(body, cursor: .pointingHand)
        addCursorRect(handle, cursor: .openHand)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) {
        if item.isEnabled { hovered = true; mouseMoved(with: event) }
    }
    override func mouseMoved(with event: NSEvent) {
        guard showsGrip else { return }
        let onGrip = convert(event.locationInWindow, from: nil).x >= gripRect.minX
        guard onGrip != gripHovered else { return }
        gripHovered = onGrip
        toolTip = onGrip ? L("拖动排序") + "  ⌥↑ / ⌥↓" : rowTip
    }
    override func mouseExited(with event: NSEvent) {
        hovered = false
        if gripHovered { gripHovered = false; toolTip = rowTip }
    }

    private func drawGrip(_ ctx: CGContext, accent: NSColor) {
        let grip = gripRect
        if floatingPosition > 0 {
            GeekTheme.drawText("#\(floatingPosition)", in: grip, font: .monospacedDigitSystemFont(ofSize: 11, weight: .bold),
                               color: .white, align: .center)
            return
        }
        let ink = dark ? GeekTheme.inkSecondary : MSnipUITheme.inkSecondary
        if gripHovered {
            ctx.fillRoundedRect(grip.insetBy(dx: 3, dy: 4), radius: 5, color: accent.withAlphaComponent(0.16).cgColor)
        }
        ctx.setFillColor((gripHovered ? accent : ink).cgColor)
        for dx: CGFloat in [-2.25, 2.25] {
            for dy: CGFloat in [-4.5, 0, 4.5] {
                ctx.fillEllipse(in: CGRect(x: grip.midX + dx - 1.25, y: grip.midY + dy - 1.25, width: 2.5, height: 2.5))
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if item.isSectionHeader {
            if !isFirstRow {
                ctx.setFillColor((dark ? GeekTheme.divider : MSnipUITheme.borderHairline).cgColor)
                ctx.fill(CGRect(x: 12, y: 2.5, width: max(0, bounds.width - 24), height: 0.75))
            }
            let textY: CGFloat = isFirstRow ? 3 : 6
            GeekTheme.drawText(
                item.title,
                in: CGRect(x: 13, y: textY, width: max(20, bounds.width - 26), height: bounds.height - textY),
                font: .systemFont(ofSize: 10.5, weight: .semibold),
                color: dark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted
            )
            return
        }
        let r = bounds.insetBy(dx: compact ? 4 : 6, dy: compact ? 0 : 1.5)
        let accent = dark ? GeekTheme.accent : MSnipUITheme.accent
        let showHover = hovered || keyboardFocused

        let lifted = floatingPosition > 0
        if lifted {
            ctx.fillRoundedRect(r, radius: 7, color: Self.dragFill.cgColor)
        } else if item.isEnabled && (item.isSelected || showHover) {
            let fill: NSColor
            if item.isSelected && !multiSelect {
                fill = dark ? GeekTheme.accentSoft : MSnipUITheme.activeSoftFill
            } else if showHover {
                fill = dark ? GeekTheme.controlHover : MSnipUITheme.hoverFill
            } else {
                fill = (dark ? GeekTheme.accentSoft : MSnipUITheme.activeSoftFill).withAlphaComponent(dark ? 0.11 : 0.08)
            }
            ctx.fillRoundedRect(r, radius: 7.0, color: fill.cgColor)
            if keyboardFocused && showsGrip {
                ctx.strokeRoundedRect(r, radius: 7, color: accent.withAlphaComponent(0.65).cgColor)
            }
        }

        var leftX: CGFloat = compact ? 28 : (showLeadingGutter ? 32 : 14)
        if multiSelect {
            let boxSize: CGFloat = 14
            let boxRect = CGRect(x: 13, y: round((bounds.height - boxSize) * 0.5), width: boxSize, height: boxSize)
            if item.isSelected {
                ctx.fillRoundedRect(boxRect, radius: 4.0, color: (lifted ? NSColor.white : accent).cgColor)
                GeekTheme.drawSymbol("checkmark", pointSize: 8.5, weight: .bold, in: boxRect, alpha: 1.0, tint: lifted ? Self.dragFill : .white)
            } else {
                let stroke: NSColor = !item.isEnabled
                    ? (dark ? GeekTheme.divider : MSnipUITheme.borderHairline)
                    : (showHover ? accent.withAlphaComponent(0.65) : (dark ? GeekTheme.borderStrong : MSnipUITheme.borderStrong))
                ctx.strokeRoundedRect(boxRect, radius: 4.0, color: stroke.cgColor, lineWidth: 1.1)
            }
            leftX = 33
        } else if item.isSelected {
            GeekTheme.drawSymbol("checkmark", pointSize: 11.0, weight: .bold, in: CGRect(x: 13, y: 0, width: 14, height: bounds.height), alpha: 1.0, tint: accent)
        } else if let sym = item.symbol {
            let tint = item.isEnabled ? (dark ? GeekTheme.inkSecondary : MSnipUITheme.inkSecondary) : (dark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted)
            GeekTheme.drawSymbol(sym, pointSize: compact ? 12 : 11.5, weight: .medium,
                                 in: CGRect(x: compact ? 8 : 13, y: 0, width: 15, height: bounds.height), alpha: 0.9, tint: tint)
        }

        let titleColor: NSColor
        if lifted {
            titleColor = .white
        } else if !item.isEnabled {
            titleColor = dark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted
        } else if item.isSelected {
            titleColor = accent
        } else {
            titleColor = dark ? GeekTheme.inkPrimary : MSnipUITheme.inkPrimary
        }

        let titleFont = compact ? Self.compactFont : NSFont.systemFont(ofSize: 12.5, weight: item.isSelected ? .semibold : .medium)
        if showsGrip { drawGrip(ctx, accent: accent) }
        let rightEdge = showsGrip ? gripRect.minX - 4 : bounds.width - (compact ? 10 : 14)
        var maxTitleRight = rightEdge
        if let sub = item.subtitle, !sub.isEmpty {
            let subFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
            let subW = GeekTheme.measureTextWidth(sub, font: subFont)
            let titleW = GeekTheme.measureTextWidth(item.title, font: titleFont)
            if leftX + min(titleW, 176) + 10 + subW <= rightEdge + 2 {
                GeekTheme.drawText(
                    sub,
                    in: CGRect(x: rightEdge - subW, y: 0, width: subW + 2, height: bounds.height),
                    font: subFont,
                    color: lifted ? .white : subtitleColor,
                    align: .right
                )
                maxTitleRight = rightEdge - subW - 8
            }
        }
        GeekTheme.drawText(
            item.title,
            in: CGRect(x: leftX, y: 0, width: max(36, maxTitleRight - leftX), height: bounds.height),
            font: titleFont,
            color: titleColor
        )
    }
}

enum MSnipOptionFooterRow {
    @MainActor
    static func configure(
        _ view: GeekCustomDrawView,
        dark: Bool,
        title: String,
        symbol: String?,
        isDestructive: Bool,
        isEnabled: Bool
    ) {
        view.isControlEnabled = isEnabled
        view.onDraw = { v, ctx, b in
            let hovered = v.isControlEnabled && v.isHovered
            if hovered {
                let r = b.insetBy(dx: 6, dy: 1.5)
                let fill = isDestructive
                    ? (dark ? GeekTheme.danger : MSnipUITheme.danger).withAlphaComponent(0.12)
                    : (dark ? GeekTheme.controlHover : MSnipUITheme.hoverFill)
                ctx.fillRoundedRect(r, radius: 7.0, color: fill.cgColor)
            }
            let fg: NSColor
            if !isEnabled {
                fg = dark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted
            } else if isDestructive {
                fg = hovered ? (dark ? GeekTheme.danger : MSnipUITheme.danger) : (dark ? GeekTheme.inkSecondary : MSnipUITheme.inkSecondary)
            } else {
                fg = hovered ? (dark ? GeekTheme.inkPrimary : MSnipUITheme.inkPrimary) : (dark ? GeekTheme.inkSecondary : MSnipUITheme.inkSecondary)
            }
            var leftX: CGFloat = 14
            if let sym = symbol {
                GeekTheme.drawSymbol(sym, pointSize: 11.0, weight: .medium, in: CGRect(x: 13, y: 0, width: 15, height: b.height), alpha: isEnabled ? 0.92 : 0.65, tint: fg)
                leftX = 33
            }
            GeekTheme.drawText(
                title,
                in: CGRect(x: leftX, y: 0, width: max(40, b.width - leftX - 14), height: b.height),
                font: .systemFont(ofSize: isEnabled ? 12.0 : 11.0, weight: isEnabled ? .medium : .regular),
                color: fg
            )
        }
        view.needsDisplay = true
    }
}

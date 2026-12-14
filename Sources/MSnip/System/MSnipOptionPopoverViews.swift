import AppKit
import CoreGraphics
import Foundation

/// 弹窗共用的轻量辅助视图组（SF Symbol 图标、可点击列表、分组头、选项行与底部动作行）
final class GeekSymbolIconView: NSView {
    let symbol: String
    let pointSize: CGFloat
    let alpha: CGFloat
    let tint: NSColor
    override var isFlipped: Bool { true }

    init(symbol: String, pointSize: CGFloat = 12.5, alpha: CGFloat = 0.9, tint: NSColor, frame: NSRect = .zero) {
        self.symbol = symbol; self.pointSize = pointSize; self.alpha = alpha; self.tint = tint
        super.init(frame: frame)
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        GeekTheme.drawSymbol(symbol, pointSize: pointSize, weight: .semibold, in: bounds, alpha: alpha, tint: tint)
    }
}

final class GeekClickableTableView: NSTableView {
    var onRowClicked: ((Int) -> Void)?
    override func mouseDown(with event: NSEvent) {
        let r = row(at: convert(event.locationInWindow, from: nil))
        if r >= 0 { onRowClicked?(r) }
    }
}

final class GeekListHeaderView: NSView {
    let title: String; let color: NSColor; let insetX: CGFloat; let topPad: CGFloat
    override var isFlipped: Bool { true }
    init(title: String, color: NSColor = GeekTheme.inkMuted, insetX: CGFloat = 12, topPad: CGFloat = 4) {
        self.title = title; self.color = color; self.insetX = insetX; self.topPad = topPad
        super.init(frame: .zero)
    }
    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        GeekTheme.drawText(
            title, in: CGRect(x: insetX, y: topPad, width: max(40, bounds.width - insetX * 2), height: bounds.height - topPad),
            font: .systemFont(ofSize: 11.0, weight: .semibold), color: color
        )
    }
}

final class OptionPopoverTableView: NSTableView {
    var onRowClicked: ((Int) -> Bool)?
    var onMoveHighlight: ((Int) -> Void)?
    var onConfirmHighlight: (() -> Void)?
    var onCancel: (() -> Void)?

    var multiSelect = false
    var options: [MSnipOptionItem] = [] { didSet { choices = nil } }
    private var choices: [OptionAXChoice]?

    // NSTableView 的 AXRow 是 AppKit 生成的代理，不会转发行视图的标签与按下动作。
    // 直接把逻辑选项暴露为单选 / 复选按钮；只在辅助工具请求时生成，无需实例化屏幕外的行视图。
    override func accessibilityRole() -> NSAccessibility.Role? { multiSelect ? .list : .radioGroup }
    override func accessibilityChildren() -> [Any]? {
        if choices == nil { choices = options.indices.map { OptionAXChoice(table: self, row: $0) } }
        return choices
    }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        guard let window else { return self }
        let row = row(at: convert(window.convertPoint(fromScreen: point), from: nil))
        guard options.indices.contains(row) else { return self }
        return accessibilityChildren()?[row]
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let r = row(at: convert(event.locationInWindow, from: nil))
        if r >= 0 { _ = onRowClicked?(r) }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125: onMoveHighlight?(1)
        case 126: onMoveHighlight?(-1)
        case 36, 76, 49: onConfirmHighlight?()
        case 53: onCancel?()
        default: super.keyDown(with: event)
        }
    }
}

private final class OptionAXChoice: NSAccessibilityElement {
    private weak var table: OptionPopoverTableView?
    private let row: Int
    private let id: String

    init(table: OptionPopoverTableView, row: Int) {
        self.table = table; self.row = row; id = table.options[row].id
        super.init()
    }
    private var item: MSnipOptionItem? {
        guard let table, table.options.indices.contains(row), table.options[row].id == id else { return nil }
        return table.options[row]
    }
    override func isAccessibilityElement() -> Bool { item != nil }
    override func accessibilityParent() -> Any? { table }
    override func accessibilityRole() -> NSAccessibility.Role? {
        if item?.isSectionHeader == true { return .staticText }
        return table?.multiSelect == true ? .checkBox : .radioButton
    }
    override func accessibilityLabel() -> String? { item?.title }
    override func accessibilityHelp() -> String? { item?.subtitle }
    override func isAccessibilityEnabled() -> Bool { item?.isEnabled == true }
    override func accessibilityValue() -> Any? {
        item?.isSectionHeader == true ? nil : NSNumber(value: item?.isSelected == true)
    }
    override func accessibilityFrame() -> NSRect {
        guard item != nil, let table, let window = table.window else { return .zero }
        return window.convertToScreen(table.convert(table.rect(ofRow: row), to: nil))
    }
    override func accessibilityPerformPress() -> Bool { isAccessibilityEnabled() && table?.onRowClicked?(row) == true }
}

final class OptionRowView: NSView {
    let item: MSnipOptionItem
    let multiSelect: Bool
    let showLeadingGutter: Bool
    let keyboardFocused: Bool
    let dark: Bool
    let isFirstRow: Bool
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    override var isFlipped: Bool { true }

    init(item: MSnipOptionItem, multiSelect: Bool, showLeadingGutter: Bool, keyboardFocused: Bool, dark: Bool, isFirstRow: Bool = false) {
        self.item = item
        self.multiSelect = multiSelect
        self.showLeadingGutter = showLeadingGutter
        self.keyboardFocused = keyboardFocused
        self.dark = dark
        self.isFirstRow = isFirstRow
        super.init(frame: .zero)
        self.toolTip = item.isSectionHeader ? nil : (item.subtitle.map { $0.isEmpty ? item.title : "\(item.title) · \($0)" } ?? item.title)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { if item.isEnabled { addCursorRect(bounds, cursor: .pointingHand) } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { if item.isEnabled { hovered = true } }
    override func mouseExited(with event: NSEvent) { hovered = false }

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
        let r = bounds.insetBy(dx: 6, dy: 1.5)
        let accent = dark ? GeekTheme.accent : MSnipUITheme.accent
        let showHover = hovered || keyboardFocused

        if item.isEnabled && (item.isSelected || showHover) {
            let fill: NSColor
            if item.isSelected && !multiSelect {
                fill = dark ? GeekTheme.accentSoft : MSnipUITheme.activeSoftFill
            } else if showHover {
                fill = dark ? GeekTheme.controlHover : MSnipUITheme.hoverFill
            } else {
                fill = (dark ? GeekTheme.accentSoft : MSnipUITheme.activeSoftFill).withAlphaComponent(dark ? 0.11 : 0.08)
            }
            ctx.fillRoundedRect(r, radius: 7.0, color: fill.cgColor)
        }

        var leftX: CGFloat = showLeadingGutter ? 32 : 14
        if multiSelect {
            let boxSize: CGFloat = 14
            let boxRect = CGRect(x: 13, y: round((bounds.height - boxSize) * 0.5), width: boxSize, height: boxSize)
            if item.isSelected {
                ctx.fillRoundedRect(boxRect, radius: 4.0, color: accent.cgColor)
                GeekTheme.drawSymbol("checkmark", pointSize: 8.5, weight: .bold, in: boxRect, alpha: 1.0, tint: .white)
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
            GeekTheme.drawSymbol(sym, pointSize: 11.5, weight: .medium, in: CGRect(x: 13, y: 0, width: 15, height: bounds.height), alpha: 0.9, tint: tint)
        }

        let titleColor: NSColor
        if !item.isEnabled {
            titleColor = dark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted
        } else if item.isSelected {
            titleColor = accent
        } else {
            titleColor = dark ? GeekTheme.inkPrimary : MSnipUITheme.inkPrimary
        }

        let titleFont = NSFont.systemFont(ofSize: 12.5, weight: item.isSelected ? .semibold : .medium)
        var maxTitleRight = bounds.width - 14
        if let sub = item.subtitle, !sub.isEmpty {
            let subFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
            let subW = GeekTheme.measureTextWidth(sub, font: subFont)
            let titleW = GeekTheme.measureTextWidth(item.title, font: titleFont)
            if leftX + min(titleW, 176) + 10 + subW <= bounds.width - 12 {
                GeekTheme.drawText(
                    sub,
                    in: CGRect(x: bounds.width - subW - 14, y: 0, width: subW + 2, height: bounds.height),
                    font: subFont,
                    color: dark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted,
                    align: .right
                )
                maxTitleRight = bounds.width - subW - 22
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

final class OptionFooterRowView: NSView {
    let dark: Bool
    var onClick: (() -> Void)?
    private var title: String = ""
    private var symbol: String?
    private var isDestructive = false
    private var isEnabled = true
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    override var isFlipped: Bool { true }

    init(dark: Bool) {
        self.dark = dark
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    func configure(title: String, symbol: String?, isDestructive: Bool, isEnabled: Bool) {
        self.title = title
        self.symbol = symbol
        self.isDestructive = isDestructive
        self.isEnabled = isEnabled
        if !isEnabled { hovered = false }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override func resetCursorRects() { if isEnabled { addCursorRect(bounds, cursor: .pointingHand) } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { if isEnabled { hovered = true } }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if isEnabled && hovered {
            let r = bounds.insetBy(dx: 6, dy: 1.5)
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
            GeekTheme.drawSymbol(sym, pointSize: 11.0, weight: .medium, in: CGRect(x: 13, y: 0, width: 15, height: bounds.height), alpha: isEnabled ? 0.92 : 0.65, tint: fg)
            leftX = 33
        }
        GeekTheme.drawText(
            title,
            in: CGRect(x: leftX, y: 0, width: max(40, bounds.width - leftX - 14), height: bounds.height),
            font: .systemFont(ofSize: isEnabled ? 12.0 : 11.0, weight: isEnabled ? .medium : .regular),
            color: fg
        )
    }
}

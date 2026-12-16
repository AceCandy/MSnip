import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 首次启动与随时回看的使用说明浮窗（Apple 欢迎页无框风，零常驻内存，关窗即释放）
@MainActor
final class QuickTipsWindowController: NSObject, NSWindowDelegate, ReleasableWindowOwner {
    static let seenDefaultsKey = "MSnip.hasSeenQuickTips"

    private struct IconTone {
        let darkHex: UInt32
        let lightHex: UInt32

        var color: NSColor {
            let d = MSnipUITheme.rgba(darkHex)
            let l = MSnipUITheme.rgba(lightHex)
            return NSColor(name: nil) { app in
                app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? d : l
            }
        }
    }

    private struct TipItem {
        let symbol: String
        let tone: IconTone
        let title: String
        let detail: String
    }

    private(set) var window: NSWindow?
    private weak var anchorWindow: NSWindow?
    private var appearanceObserver: NSObjectProtocol?
    private var shouldRestoreFocusOnClose = true
    var onWindowClosed: (() -> Void)?
    var onRestoreAnchorFocus: (() -> Void)?
    var isWindowVisible: Bool { window?.isVisible == true }

    #if DEBUG
    var debugContentView: NSView? { window?.contentView }
    #endif

    deinit {
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs) }
    }

    static var hasSeenTips: Bool {
        get { UserDefaults.standard.bool(forKey: seenDefaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: seenDefaultsKey) }
    }

    func show(markSeen: Bool = true, anchorWindow: NSWindow? = nil) {
        if markSeen { Self.hasSeenTips = true }
        if window == nil { buildWindow() }
        guard let win = window else { return }
        applyAppearance()

        if let prev = self.anchorWindow, prev !== anchorWindow {
            prev.removeChildWindow(win)
        }
        self.anchorWindow = anchorWindow
        shouldRestoreFocusOnClose = true

        if let anchor = anchorWindow, anchor.isVisible {
            let origin = Self.centeredOrigin(
                windowSize: win.frame.size,
                over: anchor.frame,
                visibleScreenFrame: (anchor.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            )
            win.setFrameOrigin(origin)
            win.level = anchor.level
            if win.parent !== anchor {
                anchor.addChildWindow(win, ordered: .above)
            }
        } else {
            win.level = .floating
            win.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    static func centeredOrigin(windowSize: NSSize, over anchorFrame: NSRect, visibleScreenFrame: NSRect?) -> NSPoint {
        var x = round(anchorFrame.midX - windowSize.width * 0.5)
        var y = round(anchorFrame.midY - windowSize.height * 0.5)
        if let vf = visibleScreenFrame {
            let pad: CGFloat = 12
            let minX = vf.minX + pad
            let maxX = max(minX, vf.maxX - windowSize.width - pad)
            let minY = vf.minY + pad
            let maxY = max(minY, vf.maxY - windowSize.height - pad)
            x = min(max(x, minX), maxX)
            y = min(max(y, minY), maxY)
        }
        return NSPoint(x: x, y: y)
    }

    #if DEBUG
    func prepareForDebugSnapshot(dark: Bool? = nil) {
        if window == nil { buildWindow() }
        if let dark, let win = window {
            let glass = GeekTheme.usesGlassSurface
            win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            win.isOpaque = !glass
            win.backgroundColor = glass ? .clear : GeekTheme.windowBg
            if let root = win.contentView {
                (root as? GeekSurfaceView)?.fillColor = glass ? nil : GeekTheme.windowBg
                MSnipGlassBackdropView.syncWindowBackdrop(in: root, active: glass)
                ResultWindowChrome.invalidateSubtree(root)
            }
        } else {
            applyAppearance()
        }
    }
    #endif

    func close(restoreFocus: Bool = true) {
        shouldRestoreFocusOnClose = restoreFocus
        guard let win = window else { return }
        if restoreFocus {
            shouldRestoreFocusOnClose = false
            detachFromAnchor(win)
            onRestoreAnchorFocus?()
        } else {
            detachFromAnchor(win)
        }
        win.close()
    }

    private func detachFromAnchor(_ win: NSWindow) {
        if let anchor = anchorWindow, win.parent === anchor {
            anchor.removeChildWindow(win)
        }
        anchorWindow = nil
    }

    func windowWillClose(_ notification: Notification) {
        if let obs = appearanceObserver {
            NotificationCenter.default.removeObserver(obs)
            appearanceObserver = nil
        }
        if let win = window { detachFromAnchor(win) }
        let restore = shouldRestoreFocusOnClose
        shouldRestoreFocusOnClose = true
        window?.delegate = nil
        window?.contentView = nil
        window = nil
        if restore { onRestoreAnchorFocus?() }
        onWindowClosed?()
    }

    private func buildWindow() {
        let W: CGFloat = 480
        let padX: CGFloat = 22
        let contentW = W - padX * 2
        let items = Self.tips()

        let listY: CGFloat = 96
        let rowsContainer = GeekFlippedView(frame: NSRect(x: padX, y: listY, width: contentW, height: 100))
        var y: CGFloat = 0
        for item in items {
            let row = buildRow(item, width: contentW)
            row.frame.origin = NSPoint(x: 0, y: y)
            rowsContainer.addSubview(row)
            y += row.frame.height + 12
        }
        rowsContainer.frame.size.height = max(0, y - 12)

        let ctaY = rowsContainer.frame.maxY + 18
        let hintY = ctaY + 30 + 8
        let H = hintY + 28

        let win = QuickTipsPanel(
            contentRect: NSRect(x: 0, y: 0, width: W, height: H),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.level = .floating
        win.delegate = self
        win.onEscapeOrReturn = { [weak self] in self?.close() }
        win.standardWindowButton(.miniaturizeButton)?.isHidden = true
        win.standardWindowButton(.zoomButton)?.isHidden = true

        let glass = GeekTheme.usesGlassSurface
        let root = GeekSurfaceView(frame: NSRect(x: 0, y: 0, width: W, height: H), fill: glass ? nil : GeekTheme.windowBg)
        win.contentView = root
        MSnipGlassBackdropView.syncWindowBackdrop(in: root, active: glass)

        root.addSubview(buildAppIcon(centerX: W * 0.5, y: 18))

        let title = NSTextField.msnipLabel(L("使用提示"), size: 16.5, weight: .bold, color: GeekTheme.inkPrimary)
        title.alignment = .center
        title.frame = NSRect(x: padX, y: 66, width: contentW, height: 22)
        root.addSubview(title)

        root.addSubview(rowsContainer)

        let okBtn = QuickTipsActionButton(title: L("知道了"))
        let okW = okBtn.widthFitting(atLeast: 168)
        okBtn.frame = NSRect(x: round((W - okW) * 0.5), y: ctaY, width: okW, height: 30)
        okBtn.onClick = { [weak self] in self?.close() }
        root.addSubview(okBtn)

        let hintLbl = NSTextField(labelWithAttributedString: Self.attributedDetail(
            L("随时可在设置右下角点 {help} 重新查看"),
            fontSize: 10.8,
            color: GeekTheme.inkMuted,
            alignment: .center
        ))
        hintLbl.setAccessibilityLabel(Self.plainText(from: L("随时可在设置右下角点 {help} 重新查看")))
        hintLbl.frame = NSRect(x: padX, y: hintY, width: contentW, height: 16)
        root.addSubview(hintLbl)

        window = win
        appearanceObserver = NotificationCenter.default.addObserver(forName: .msnipAppearanceDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.applyAppearance() }
        }
    }

    private func applyAppearance() {
        guard let win = window else { return }
        let glass = GeekTheme.usesGlassSurface
        win.appearance = GeekTheme.windowAppearance
        win.isOpaque = !glass
        win.backgroundColor = glass ? .clear : GeekTheme.windowBg
        if let root = win.contentView {
            (root as? GeekSurfaceView)?.fillColor = glass ? nil : GeekTheme.windowBg
            MSnipGlassBackdropView.syncWindowBackdrop(in: root, active: glass)
            ResultWindowChrome.invalidateSubtree(root)
        }
    }

    private func buildAppIcon(centerX: CGFloat, y: CGFloat) -> NSView {
        let size: CGFloat = 44
        let holder = GeekFlippedView(frame: NSRect(x: round(centerX - size * 0.5), y: y, width: size, height: size))
        holder.wantsLayer = true
        holder.shadow = {
            let s = NSShadow()
            s.shadowColor = NSColor.black.withAlphaComponent(0.18)
            s.shadowBlurRadius = 8
            s.shadowOffset = NSSize(width: 0, height: -2)
            return s
        }()
        let iv = NSImageView(frame: holder.bounds)
        let icon: NSImage = {
            if Bundle.main.bundleURL.pathExtension == "app", let img = NSApp.applicationIconImage?.copy() as? NSImage {
                return img
            }
            #if DEBUG
            if let img = NSImage(contentsOfFile: "/Applications/MSnip.app/Contents/Resources/AppIcon.icns") {
                return img
            }
            #endif
            return (NSApp.applicationIconImage?.copy() as? NSImage) ?? NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        }()
        icon.size = NSSize(width: size, height: size)
        iv.image = icon
        iv.imageScaling = .scaleProportionallyUpOrDown
        holder.addSubview(iv)
        return holder
    }

    private func buildRow(_ item: TipItem, width W: CGFloat) -> NSView {
        let iconSize: CGFloat = 30
        let textX = iconSize + 12
        let textW = W - textX

        let titleLbl = NSTextField.msnipLabel(item.title, size: 12.8, weight: .semibold, color: GeekTheme.inkPrimary, truncate: .byTruncatingTail)
        titleLbl.frame = NSRect(x: textX, y: 0, width: textW, height: 17)

        let detailLbl = NSTextField(wrappingLabelWithString: "")
        detailLbl.attributedStringValue = Self.attributedDetail(item.detail, fontSize: 11.4, color: GeekTheme.inkSecondary)
        detailLbl.setAccessibilityLabel(Self.plainText(from: item.detail))
        detailLbl.preferredMaxLayoutWidth = textW
        let detailH = ceil(detailLbl.sizeThatFits(NSSize(width: textW, height: 80)).height)
        detailLbl.frame = NSRect(x: textX, y: titleLbl.frame.maxY + 2, width: textW, height: detailH)

        let rowH = max(iconSize + 2, detailLbl.frame.maxY)
        let row = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: W, height: rowH))

        let iconView = GeekCustomDrawView(frame: NSRect(x: 0, y: 2, width: iconSize, height: iconSize)) { view, ctx, b in
            let dark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = MSnipUITheme.rgba(dark ? item.tone.darkHex : item.tone.lightHex)
            ctx.fillRoundedRect(b, radius: 8.5, color: c.withAlphaComponent(dark ? 0.16 : 0.11).cgColor)
        }
        if let sym = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil) {
            let iv = NSImageView(frame: iconView.bounds)
            iv.imageAlignment = .alignCenter
            iv.image = sym.withSymbolConfiguration(.init(pointSize: 14.0, weight: .semibold))
            iv.contentTintColor = item.tone.color
            iconView.addSubview(iv)
        }

        row.addSubview(iconView)
        row.addSubview(titleLbl)
        row.addSubview(detailLbl)
        return row
    }

    /// 把文案中的 `{pin}` / `{move}` / `{help}` 替换为与界面一致的真实 SF Symbol 内联图标
    private static func attributedDetail(
        _ raw: String,
        fontSize: CGFloat,
        color: NSColor,
        alignment: NSTextAlignment = .left
    ) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 1.6
        para.alignment = alignment
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .regular),
            .foregroundColor: color,
            .paragraphStyle: para
        ]

        let result = NSMutableAttributedString(string: raw, attributes: baseAttrs)
        let tokens: [(token: String, symbol: String, sizeDelta: CGFloat, tint: NSColor, yOffset: CGFloat)] = [
            ("{pin}", "pin", -1.4, GeekTheme.inkPrimary, -1.8),
            ("{move}", "arrow.up.and.down.and.arrow.left.and.right", -0.6, GeekTheme.accent, -2.2),
            ("{help}", "questionmark.circle", -0.5, color, -2.0)
        ]

        for entry in tokens {
            let ns = result.string as NSString
            var range = ns.range(of: entry.token)
            while range.location != NSNotFound {
                if let img = NSImage(systemSymbolName: entry.symbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: fontSize + entry.sizeDelta, weight: .semibold)) {
                    img.isTemplate = true
                    let att = NSTextAttachment()
                    att.image = img
                    att.bounds = CGRect(x: 0, y: entry.yOffset, width: img.size.width, height: img.size.height)
                    let symStr = NSMutableAttributedString(attachment: att)
                    symStr.addAttribute(.foregroundColor, value: entry.tint, range: NSRange(location: 0, length: symStr.length))
                    result.replaceCharacters(in: range, with: symStr)
                } else {
                    result.replaceCharacters(in: range, with: "")
                }
                range = (result.string as NSString).range(of: entry.token)
            }
        }
        return result
    }

    private static func plainText(from raw: String) -> String {
        raw.replacingOccurrences(of: "{pin}", with: "")
            .replacingOccurrences(of: "{move}", with: "")
            .replacingOccurrences(of: "{help}", with: "?")
    }

    private static func tips() -> [TipItem] {
        [
            TipItem(
                symbol: "pin.fill",
                tone: IconTone(darkHex: 0xFF9F0AFF, lightHex: 0xE67E00FF),
                title: L("窗口固定"),
                detail: L("设置、识字和翻译窗失去焦点会自动关闭释放内存，常驻点右上角 {pin} 图钉。")
            ),
            TipItem(
                symbol: "text.viewfinder",
                tone: IconTone(darkHex: 0x4DA3FFFF, lightHex: 0x0A6EF0FF),
                title: L("贴图选字"),
                detail: L("桌面贴图里可以直接划选并复制文字；全是字拖不动时，按住 ⌥ 拖动，或拖悬停工具栏的 {move} 移动图标。")
            ),
            TipItem(
                symbol: "terminal.fill",
                tone: IconTone(darkHex: 0xA78BFAFF, lightHex: 0x6D4AFFff),
                title: L("终端贴路径"),
                detail: L("截完图切回终端按 ⌘V 会贴出临时 PNG 路径，不用先存再拖。")
            ),
            TipItem(
                symbol: "arrow.uturn.backward.circle.fill",
                tone: IconTone(darkHex: 0xFF6B81FF, lightHex: 0xE03E52FF),
                title: L("退出截图"),
                detail: L("截图时 Esc 和右键会逐级退回，避免误触清掉标注；直接退出按 Q。")
            ),
            TipItem(
                symbol: "doc.on.clipboard.fill",
                tone: IconTone(darkHex: 0x34D399FF, lightHex: 0x0D9468FF),
                title: L("识字直拷"),
                detail: L("小段识字默认直接复制不弹窗，长文或表格才开双栏；按住 ⌥ 点击切换。")
            )
        ]
    }
}

/// Apple 欢迎页底部简洁纯色主按钮（悬停、按下、键盘与旁白支持）
private final class QuickTipsActionButton: NSView {
    let title: String
    var onClick: (() -> Void)?
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    private var pressed = false { didSet { if oldValue != pressed { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { GeekAccessibility.acceptsKeyboardFocus }
    override var canBecomeKeyView: Bool { GeekAccessibility.canBecomeKeyView(self) }

    init(title: String) {
        self.title = title
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func widthFitting(atLeast minW: CGFloat) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12.8, weight: .semibold)]
        return max(minW, ceil((title as NSString).size(withAttributes: attrs).width) + 48)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea()
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { onClick?() }
    }
    override func keyDown(with event: NSEvent) {
        if GeekAccessibility.isActivationKey(event) { onClick?(); return }
        super.keyDown(with: event)
    }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
    override func drawFocusRingMask() { GeekAccessibility.fillRoundedMask(bounds, radius: 8.5) }
    override var focusRingMaskBounds: NSRect { bounds }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let base = GeekTheme.accent
        let fill: NSColor = pressed ? base.blended(withFraction: 0.18, of: .black) ?? base
            : (hovered ? base.blended(withFraction: 0.12, of: .white) ?? base : base)
        ctx.fillRoundedRect(bounds, radius: 8.5, color: GeekTheme.resolvedCGColor(fill, for: self))

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.8, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let sz = (title as NSString).size(withAttributes: attrs)
        (title as NSString).draw(at: NSPoint(x: round((bounds.width - sz.width) * 0.5), y: round((bounds.height - sz.height) * 0.5)), withAttributes: attrs)
    }
}

private final class QuickTipsPanel: NSWindow {
    var onEscapeOrReturn: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 || event.keyCode == 36 || event.keyCode == 76 {
            onEscapeOrReturn?()
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w" {
            onEscapeOrReturn?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

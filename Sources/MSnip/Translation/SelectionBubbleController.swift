import AppKit
import ApplicationServices
import Foundation
import MSnipCore
import QuartzCore

/// 鼠标划词自动浮出悬浮译标控制器（零剪贴板触碰、关闭时零全局监听与零窗口常驻）
@MainActor
final class SelectionBubbleController: NSObject {
    var isSuppressed: (() -> Bool)?
    var onTranslateSelection: ((String, NSRunningApplication?, NSPoint) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onDisableBubble: (() -> Void)?

    private var isFeatureEnabled = false
    private var dragMonitor: Any?
    private var dismissGlobalMonitor: Any?
    private var dismissLocalMonitor: Any?
    private var appSwitchObserver: NSObjectProtocol?
    private var appearanceObserver: NSObjectProtocol?

    private struct MouseDown {
        let point: CGPoint    // Quartz 屏幕坐标，与 AX 命中测试同系
        let timestamp: TimeInterval
        let pid: pid_t
        let bundleID: String?
        let clickCount: Int
        let pasteboardCount: Int
        let optionHeld: Bool
    }
    private struct DownProbeResult {
        let ax: SelectionAXReader.Result
        let windowFrame: CGRect?
    }
    private var mouseDown: MouseDown?
    private var downProbe: Task<DownProbeResult, Never>?
    private var inspectTask: Task<Void, Never>?

    private var panel: SelectionBubblePanel?
    private var autoHideWorkItem: DispatchWorkItem?
    private var pendingText: String?
    private var pendingApp: NSRunningApplication?
    private var pendingAnchor: NSPoint = .zero
    private var isContextMenuOpen = false

    func syncEnabled(_ enabled: Bool) {
        isFeatureEnabled = enabled
        let shouldMonitor = enabled && AXIsProcessTrusted()
        if shouldMonitor {
            installDragMonitorIfNeeded()
        } else {
            teardownAll()
        }
    }

    func dismissImmediate() {
        cancelInspection()
        hideBubble()
    }

    func shutdown() {
        teardownAll()
    }

    // MARK: - Global Gesture Monitoring

    private func installDragMonitorIfNeeded() {
        guard dragMonitor == nil else { return }
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleGlobalMouseEvent(event)
            }
        }
    }

    private func teardownAll() {
        dismissImmediate()
        if let m = dragMonitor { NSEvent.removeMonitor(m); dragMonitor = nil }
    }

    private func cancelInspection() {
        mouseDown = nil
        downProbe?.cancel(); downProbe = nil
        inspectTask?.cancel(); inspectTask = nil
    }

    private func handleGlobalMouseEvent(_ event: NSEvent) {
        guard isFeatureEnabled, AXIsProcessTrusted() else { teardownAll(); return }
        guard isSuppressed?() != true else { dismissImmediate(); return }
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        // 全局监听回调可能在鼠标已经松开后才收到按下事件。距离和时长必须取事件本身。
        guard let primaryTop = NSScreen.screens.first?.frame.maxY else { return }
        func flipY(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: primaryTop - p.y) }
        let point = event.cgEvent?.location ?? flipY(NSEvent.mouseLocation)
        switch event.type {
        case .leftMouseDown:
            dismissImmediate()
            guard let app = SelectionTextGrabber.currentExternalFrontmostApp(),
                  !TextTranslationPipeline.isSensitiveBundleID(app.bundleIdentifier) else { return }
            let bundleID = app.bundleIdentifier
            let allowOpt = SelectionGestureFilter.allowsOptionSelectionDrag(forBundleID: bundleID)
            let blockedMods: NSEvent.ModifierFlags = allowOpt ? [.command, .control] : [.command, .control, .option]
            guard mods.intersection(blockedMods).isEmpty else { return }
            let pid = app.processIdentifier
            mouseDown = MouseDown(
                point: point, timestamp: event.timestamp, pid: pid, bundleID: bundleID,
                clickCount: event.clickCount, pasteboardCount: NSPasteboard.general.changeCount,
                optionHeld: mods.contains(.option)
            )
            downProbe = Task {
                let winFrame = SelectionAXReader.focusedWindowFrame(pid: pid)
                var result = await SelectionAXReader.read(pid: pid, at: point)
                // 已经拖开或松手时，读到的可能就是这次新选的文字，不能拿来当作旧选区过滤。
                if case .text = result {
                    let now = flipY(NSEvent.mouseLocation)
                    if NSEvent.pressedMouseButtons & 1 == 0 || hypot(now.x - point.x, now.y - point.y) >= 6 {
                        result = .unavailable
                    }
                }
                return DownProbeResult(ax: result, windowFrame: winFrame)
            }
        case .leftMouseUp:
            guard let start = mouseDown, let before = downProbe else { return }
            mouseDown = nil
            let clicks = max(start.clickCount, event.clickCount)
            let dragDist = hypot(point.x - start.point.x, point.y - start.point.y)
            let allowOpt = SelectionGestureFilter.allowsOptionSelectionDrag(forBundleID: start.bundleID)
            let blockedMods: NSEvent.ModifierFlags = allowOpt ? [.command, .control] : [.command, .control, .option]
            let hasDisqualifying = !mods.intersection(blockedMods).isEmpty
            guard SelectionGestureFilter.shouldInspect(
                dragDistance: dragDist,
                durationSeconds: event.timestamp - start.timestamp, clickCount: clicks,
                hasDisqualifyingModifiers: hasDisqualifying
            ) else { cancelInspection(); return }
            let anchor = flipY(point)
            installDismissMonitors()
            inspectTask = Task { [weak self] in
                guard let self else { return }
                defer {
                    if !Task.isCancelled {
                        downProbe = nil; inspectTask = nil
                        if panel == nil { hideBubble() }
                    }
                }
                let prior = await before.value
                guard prior.ax != .blocked else { return }
                var sawBlocked = false
                // 1) 优先零剪贴板触碰：AX 选区（兼顾 Copy-on-Select 终端自动写入剪贴板的零按键感知）
                for delay in [85, 160] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard let app = sourceApp(for: start.pid, allowOptionHeld: allowOpt) else { return }
                    if NSPasteboard.general.changeCount != start.pasteboardCount,
                       let autoCopied = NSPasteboard.general.string(forType: .string),
                       SelectionGestureFilter.isValidBubbleSelection(autoCopied) {
                        showBubble(text: autoCopied.trimmingCharacters(in: .whitespacesAndNewlines), sourceApp: app, near: anchor)
                        return
                    }
                    let result = await SelectionAXReader.read(pid: start.pid, at: point)
                    guard let app = sourceApp(for: start.pid, allowOptionHeld: allowOpt) else { return }
                    if result == .blocked { sawBlocked = true; return }
                    if case .text(let text) = result, clicks >= 2 || result != prior.ax {
                        guard SelectionGestureFilter.isValidBubbleSelection(text) else { return }
                        showBubble(text: text.trimmingCharacters(in: .whitespacesAndNewlines), sourceApp: app, near: anchor)
                        return
                    }
                }
                // 2) AX 不透明应用（Ghostty / Warp / xterm.js 终端 / Electron / PDF）：校验窗口未移动缩放后借剪贴板取词。
                //    先点应用菜单「拷贝」，不发按键；只有鼠标下是文字元素或已知终端 / 编辑器时才合成 ⌘C。
                //    远程桌面、虚拟机画面在本机没有文字元素，合成的 ⌘C 会被转发成裸字符 `c`（#27）
                guard !sawBlocked,
                      SelectionGestureFilter.allowsClipboardBubbleFallback(forBundleID: start.bundleID),
                      clicks >= 2 || dragDist >= 10,
                      sourceApp(for: start.pid, allowOptionHeld: allowOpt) != nil else { return }
                let afterFrame = SelectionAXReader.focusedWindowFrame(pid: start.pid)
                guard !SelectionGestureFilter.didWindowGeometryChange(before: prior.windowFrame, after: afterFrame) else { return }
                let command = await SelectionTextGrabber.planClipboardCommand(
                    pid: start.pid, bundleID: start.bundleID, commandKey: "C", pointer: point
                )
                guard command.plan != .skip, sourceApp(for: start.pid, allowOptionHeld: allowOpt) != nil else { return }
                let grabbed = await SelectionTextGrabber.copySelectionForBubble(
                    command: command, waitModifiers: start.optionHeld || allowOpt
                )
                if let grabbed,
                   let app = sourceApp(for: start.pid, allowOptionHeld: true),
                   SelectionGestureFilter.isValidBubbleSelection(grabbed) {
                    showBubble(text: grabbed.trimmingCharacters(in: .whitespacesAndNewlines), sourceApp: app, near: anchor)
                }
            }
        default:
            break
        }
    }

    private func sourceApp(for pid: pid_t, allowOptionHeld: Bool = false) -> NSRunningApplication? {
        let blockedMods: NSEvent.ModifierFlags = allowOptionHeld ? [.command, .control] : [.command, .control, .option]
        guard !Task.isCancelled, isFeatureEnabled, isSuppressed?() != true, !SelectionTextGrabber.isBusy,
              AXIsProcessTrusted(), NSEvent.modifierFlags.intersection(blockedMods).isEmpty,
              let app = SelectionTextGrabber.currentExternalFrontmostApp(), app.processIdentifier == pid,
              !TextTranslationPipeline.isSensitiveBundleID(app.bundleIdentifier) else { return nil }
        return app
    }

    // MARK: - Bubble Window Lifecycle

    private func showBubble(text: String, sourceApp: NSRunningApplication, near cursor: NSPoint) {
        pendingText = text
        pendingApp = sourceApp
        pendingAnchor = cursor

        let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let bubbleFrame = SelectionBubblePlacement.frame(near: cursor, screenVisibleFrame: vf, bubbleSize: SelectionBubbleView.preferredSize)

        let p = SelectionBubblePanel(
            contentRect: bubbleFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        AppAppearanceCoordinator.bindFloatingPanelAppearance(p)

        let bubbleView = SelectionBubbleView(frame: NSRect(origin: .zero, size: SelectionBubbleView.preferredSize))
        bubbleView.isHostedOverGlassBackdrop = true
        bubbleView.onTrigger = { [weak self] in self?.triggerPendingTranslation() }
        bubbleView.onHoverChanged = { [weak self] hovering in
            guard let self else { return }
            if hovering {
                self.autoHideWorkItem?.cancel(); self.autoHideWorkItem = nil
            } else if !self.isContextMenuOpen {
                self.scheduleAutoHide(after: 1.8)
            }
        }
        bubbleView.onContextMenu = { [weak self, weak bubbleView] event in
            guard let self, let view = bubbleView else { return }
            self.presentContextMenu(for: view, event: event)
        }
        let host = MSnipGlassPanelHostView(
            frame: NSRect(origin: .zero, size: SelectionBubbleView.preferredSize),
            content: bubbleView,
            cardRectProvider: { [weak bubbleView] in bubbleView?.bounds ?? .zero },
            radiusProvider: { SelectionBubbleView.preferredSize.height * 0.5 }
        )
        p.contentView = host
        host.wantsLayer = true
        p.alphaValue = 0
        p.orderFrontRegardless()
        if let layer = host.layer {
            let cx = host.bounds.midX, cy = host.bounds.midY
            var startT = CATransform3DMakeTranslation(cx, cy, 0)
            startT = CATransform3DScale(startT, 0.88, 0.88, 1.0)
            startT = CATransform3DTranslate(startT, -cx, -cy, 0)
            let scaleAnim = CABasicAnimation(keyPath: "transform")
            scaleAnim.fromValue = NSValue(caTransform3D: startT)
            scaleAnim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            scaleAnim.duration = 0.11
            scaleAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(scaleAnim, forKey: "bubblePop")
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.11
            p.animator().alphaValue = 1
        }
        self.panel = p
        scheduleAutoHide(after: 4.5)
    }

    private func triggerPendingTranslation() {
        let text = pendingText
        let app = pendingApp
        let anchor = pendingAnchor
        hideBubble()
        guard let text, !text.isEmpty else { return }
        onTranslateSelection?(text, app, anchor)
    }

    private func presentContextMenu(for view: NSView, event: NSEvent) {
        autoHideWorkItem?.cancel(); autoHideWorkItem = nil
        isContextMenuOpen = true
        let menu = NSMenu()
        let transItem = NSMenuItem(title: L("立即翻译"), action: #selector(menuTranslateClicked), keyEquivalent: "")
        transItem.target = self
        menu.addItem(transItem)

        let settingsItem = NSMenuItem(title: L("划词翻译设置…"), action: #selector(menuSettingsClicked), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let disableItem = NSMenuItem(title: L("关闭悬浮译标"), action: #selector(menuDisableClicked), keyEquivalent: "")
        disableItem.target = self
        menu.addItem(disableItem)

        NSMenu.popUpContextMenu(menu, with: event, for: view)
        isContextMenuOpen = false
        if panel != nil { scheduleAutoHide(after: 1.5) }
    }

    @objc private func menuTranslateClicked() { triggerPendingTranslation() }
    @objc private func menuSettingsClicked() { hideBubble(); onOpenSettings?() }
    @objc private func menuDisableClicked() { hideBubble(); onDisableBubble?() }

    private func installDismissMonitors() {
        dismissGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.rightMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            // 忽略本应用合成的瞬态 ⌘C 按键，避免 AX 兜底取词过程中把自身中断
            if event.type == .keyDown,
               event.cgEvent?.getIntegerValueField(.eventSourceUserData) == EditorPasteMonitor.syntheticPasteTag {
                return
            }
            MainActor.assumeIsolated { self?.dismissImmediate() }
        }
        dismissLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            if let self, self.panel == nil || event.window !== self.panel { self.dismissImmediate() }
            return event
        }
        appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissImmediate() }
        }
        appearanceObserver = NotificationCenter.default.addObserver(
            forName: .msnipAppearanceDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let p = self?.panel else { return }
                p.appearance = GeekTheme.windowAppearance
                if let root = p.contentView { ResultWindowChrome.invalidateSubtree(root) }
            }
        }
    }

    private func scheduleAutoHide(after seconds: TimeInterval) {
        autoHideWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.hideBubble() }
        }
        autoHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func hideBubble() {
        autoHideWorkItem?.cancel(); autoHideWorkItem = nil
        if let m = dismissGlobalMonitor { NSEvent.removeMonitor(m); dismissGlobalMonitor = nil }
        if let m = dismissLocalMonitor { NSEvent.removeMonitor(m); dismissLocalMonitor = nil }
        if let obs = appSwitchObserver { NSWorkspace.shared.notificationCenter.removeObserver(obs); appSwitchObserver = nil }
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs); appearanceObserver = nil }
        if let p = panel {
            if let v = p.contentView {
                FloatingTooltipHUD.hide(for: v)
                for sub in v.subviews { FloatingTooltipHUD.hide(for: sub) }
            }
            p.orderOut(nil)
            p.contentView = nil
            panel = nil
        }
        pendingText = nil
        pendingApp = nil
    }
}

private final class SelectionBubblePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 轻巧的 24×24 圆形悬浮译标徽章（深浅外观自适应，左键直翻、右键快捷设置/关闭）
final class SelectionBubbleView: NSView {
    static let preferredSize = NSSize(width: 24, height: 24)

    var onTrigger: (() -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    var onContextMenu: ((NSEvent) -> Void)?
    var isHostedOverGlassBackdrop = false

    private var hovered = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        onHoverChanged?(true)
        FloatingTooltipHUD.show(L("翻译选中文字（右键可关闭悬浮译标）"), anchorRectInView: bounds, of: self)
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        pressed = false
        onHoverChanged?(false)
        FloatingTooltipHUD.hide(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        FloatingTooltipHUD.hide(for: self)
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { onTrigger?() }
    }

    override func rightMouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        onContextMenu?(event)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { hovered = false; pressed = false; FloatingTooltipHUD.hide(for: self) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = bounds.insetBy(dx: 0.75, dy: 0.75)
        let useGlass = isHostedOverGlassBackdrop && GeekTheme.usesGlassSurface
        let path = CGPath(ellipseIn: r, transform: nil)
        ctx.saveGState()
        if !useGlass || pressed || hovered {
            let bg = (pressed || hovered) ? ResultTheme.activeSoftFill : ResultTheme.cardSolid.withAlphaComponent(0.96)
            ctx.setFillColor(bg.cgColor)
            ctx.addPath(path); ctx.fillPath()
        }
        if !useGlass || pressed || hovered {
            let border = (pressed || hovered) ? ResultTheme.accent.withAlphaComponent(0.65) : ResultTheme.borderStrong
            ctx.setStrokeColor(border.cgColor)
            ctx.setLineWidth(1.0)
            ctx.addPath(path); ctx.strokePath()
        }
        GeekTheme.drawSymbol("character.bubble", pointSize: 11.5, weight: .semibold, in: bounds, alpha: 0.98, tint: ResultTheme.accent)
        ctx.restoreGState()
    }
}

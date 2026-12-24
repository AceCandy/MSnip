import AppKit
import ApplicationServices
import Foundation
import MSnipCore
import QuartzCore

enum SelectionCopyMode: String {
    case plain, append, merge

    @MainActor
    func write(_ text: String, to board: NSPasteboard) -> Bool {
        if self == .append { return SelectionTextGrabber.appendSelection(text, to: board) }
        let result = self == .merge ? OCRTextFormatter.singleLineForCopy(text) : text
        return !result.isEmpty && ClipboardAndSave.copyText(result, to: board)
    }
}

/// 划词工具条优先读取辅助功能选区，必要时借用并还原剪贴板。关闭后移除全局监听和窗口。
@MainActor
final class SelectionBubbleController: NSObject {
    var isSuppressed: (() -> Bool)?
    var configuredActionsProvider: (() -> [SelectionActionKind])?
    var searchEngineProvider: (() -> SelectionSearchEngine)?
    var placementModeProvider: (() -> SelectionBubblePlacementMode)?
    var compactIconProvider: (() -> Bool)?
    var onChangePlacementMode: ((SelectionBubblePlacementMode) -> Void)?
    var onToggleCompactIcon: ((Bool) -> Void)?
    var onOpenTranslateWindow: ((String, NSRunningApplication?, NSPoint, TranslationTaskMode, Bool) -> Void)?
    var onPinText: ((String, NSPoint) -> Void)?
    var onShelveText: ((String) -> Void)?
    var onPinColor: ((RGBAColor, NSPoint) -> Void)?
    var onPinImageFile: ((URL, NSPoint) -> Void)?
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
        let dragCount: Int
    }
    private var otherToolCopied = false
    private var mouseDown: MouseDown?
    private var downProbe: Task<SelectionAXReader.Probe, Never>?
    private var inspectTask: Task<Void, Never>?
    private var fileLookupEpoch: UInt64 = 0

    private var panel: RecordingDrawPanel?
    private var lastControlRelease: TimeInterval?
    private var autoHideWorkItem: DispatchWorkItem?
    private var pendingRawText: String?
    private var pendingLocalPath: SelectionLocalPath?
    private var pendingApp: NSRunningApplication?
    private var pendingAnchor: NSPoint = .zero
    private var pendingScreen: NSScreen?
    private var pendingIsEditable = false
    private var pendingActions: [SelectionResolvedAction] = []
    private var isCompactCollapsed = false
    private var isContextMenuOpen = false
    private var quickSpeech: (text: String, speaker: SpeechPronouncer)?
    private var speechToast: ToastHUD.PendingToast?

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
        fileLookupEpoch &+= 1
        SelectionFileLookup.reset()
        stopSpeech()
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
                dragCount: NSPasteboard(name: .drag).changeCount
            )
            let trimTerminalSpaces = ClipboardTerminalAdapter.isTerminalBundleID(bundleID)
            downProbe = Task {
                var result = await SelectionAXReader.read(
                    pid: pid, at: point, preflight: true, trimTrailingLineSpaces: trimTerminalSpaces
                )
                // 已经拖开或松手时，读到的可能就是这次新选的文字，不能拿来当作旧选区过滤。
                if case .text = result.rawSelection {
                    let now = flipY(NSEvent.mouseLocation)
                    if NSEvent.pressedMouseButtons & 1 == 0 || hypot(now.x - point.x, now.y - point.y) >= 6 {
                        result.rawSelection = .unavailable
                    }
                }
                return result
            }
        case .leftMouseUp:
            guard let start = mouseDown, let before = downProbe else { return }
            mouseDown = nil
            let clicks = max(start.clickCount, event.clickCount)
            let dragDist = hypot(point.x - start.point.x, point.y - start.point.y)
            let allowOpt = SelectionGestureFilter.allowsOptionSelectionDrag(forBundleID: start.bundleID)
            let blockedMods: NSEvent.ModifierFlags = allowOpt ? [.command, .control] : [.command, .control, .option]
            let hasDisqualifying = !mods.intersection(blockedMods).isEmpty
            guard start.dragCount == NSPasteboard(name: .drag).changeCount, SelectionGestureFilter.shouldInspect(
                dragDistance: dragDist,
                durationSeconds: event.timestamp - start.timestamp, clickCount: clicks,
                hasDisqualifyingModifiers: hasDisqualifying
            ) else { cancelInspection(); return }
            let anchor = flipY(point)
            let released = ContinuousClock.now
            otherToolCopied = false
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
                guard prior.rawSelection != .blocked, !Task.isCancelled else { return }
                // 两次读取都以松手为起点，按下时的慢查询不会额外叠加固定延迟。
                var allowFallback = true
                for delay in [40, 120] {
                    do { try await Task.sleep(until: released + .milliseconds(delay), clock: .continuous) }
                    catch { return }
                    guard sourceApp(for: start.pid, allowOptionHeld: allowOpt) != nil else { return }
                    let current = await SelectionAXReader.read(
                        pid: start.pid, at: point,
                        trimTrailingLineSpaces: ClipboardTerminalAdapter.isTerminalBundleID(start.bundleID)
                    )
                    guard current.sameWindow(as: prior), !Task.isCancelled else { return }
                    let reading: SelectionReading
                    let isEditable: Bool
                    switch SelectionGestureFilter.bubbleStep(
                        before: prior.rawSelection, after: current.rawSelection, clickCount: clicks,
                        differentElement: current.differentElement(from: prior), final: delay == 120
                    ) {
                    case .stop: return
                    case .retry:
                        allowFallback = current.rawSelection == .unavailable
                        continue
                    case .show:
                        reading = current.selection
                        isEditable = current.isEditable
                    case .fallback:
                        guard allowFallback, !otherToolCopied, !SelectionTextGrabber.isBusy,
                              SelectionGestureFilter.allowsClipboardBubbleFallback(forBundleID: start.bundleID),
                              let fallback = await inspectClipboard(start, at: point, probe: current, released: released,
                                  mayCopy: clicks >= 2 || dragDist >= 10, allowOption: allowOpt),
                              !otherToolCopied, case .text(let text, _, _) = fallback,
                              SelectionGestureFilter.isValidBubbleSelection(text) else { return }
                        reading = fallback
                        isEditable = SelectionAXReader.isFocusedElementEditable(pid: start.pid)
                    }
                    guard let app = sourceApp(for: start.pid, allowOptionHeld: allowOpt),
                          case .text(let text, _, let bounds) = reading else { return }
                    let selection = bounds.map { CGRect(x: $0.minX, y: primaryTop - $0.maxY,
                                                        width: $0.width, height: $0.height) }
                    await presentBubbleForSelection(text, sourceApp: app, near: anchor, selection: selection, isEditable: isEditable)
                    return
                }
            }
        default:
            break
        }
    }

    private func inspectClipboard(_ start: MouseDown, at point: CGPoint, probe: SelectionAXReader.Probe,
                                  released: ContinuousClock.Instant, mayCopy: Bool, allowOption: Bool) async -> SelectionReading? {
        let pb = NSPasteboard.general
        let pid = start.pid
        // 让终端的选中即复制和其他工具先完成写入。普通应用即使写入了文字也不能把它当选区。
        if pb.changeCount == start.pasteboardCount {
            do { try await Task.sleep(until: released + .milliseconds(245), clock: .continuous) }
            catch { return nil }
        }
        guard !otherToolCopied, sourceApp(for: pid, allowOptionHeld: allowOption) != nil else { return nil }
        if pb.changeCount != start.pasteboardCount {
            guard await SelectionAXReader.isTerminal(pid: pid, bundleID: start.bundleID),
                  !otherToolCopied, sourceApp(for: pid, allowOptionHeld: allowOption) != nil else { return nil }
            return SelectionTextGrabber.terminalSelection(before: start.pasteboardCount, bundleID: start.bundleID).map { .text($0) }
        }
        guard mayCopy else { return nil }
        let command = await SelectionTextGrabber.planClipboardCommand(
            pid: pid, bundleID: start.bundleID, commandKey: "C", pointer: point
        )
        guard command.plan != .skip, !otherToolCopied,
              sourceApp(for: pid, allowOptionHeld: allowOption) != nil else { return nil }
        return await SelectionTextGrabber.copySelectionForBubble(
            command: command, pid: pid, pointer: point, probe: probe, before: start.pasteboardCount
        )
    }

    private func sourceApp(for pid: pid_t, allowOptionHeld: Bool = false) -> NSRunningApplication? {
        let blockedMods: NSEvent.ModifierFlags = allowOptionHeld ? [.command, .control] : [.command, .control, .option]
        guard !Task.isCancelled, isFeatureEnabled, isSuppressed?() != true,
              AXIsProcessTrusted(), NSEvent.modifierFlags.intersection(blockedMods).isEmpty,
              let app = SelectionTextGrabber.currentExternalFrontmostApp(), app.processIdentifier == pid,
              !TextTranslationPipeline.isSensitiveBundleID(app.bundleIdentifier) else { return nil }
        return app
    }

    // MARK: - Floating Action Bar Lifecycle

    private nonisolated static func detectPath(_ text: String) async -> SelectionLocalPath? {
        SelectionActionResolver.detectLocalPath(in: text)
    }

    private nonisolated static func checkedAction(_ action: SelectionResolvedAction, for file: SelectionLocalPath) async -> SelectionResolvedAction? {
        file.revalidated(action)
    }

    private func presentBubbleForSelection(_ raw: String, sourceApp: NSRunningApplication, near anchor: NSPoint,
                                           selection: CGRect? = nil, isEditable: Bool = false) async {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let configured = configuredActionsProvider?() ?? SelectionActionKind.defaultEnabled
        // 仅勾选了本地路径或贴便签（图片路径升级贴图）时才做后台路径探测
        let localPath: SelectionLocalPath?
        if trimmed.contains("/"), configured.contains(.openPath) || configured.contains(.pin) {
            localPath = await Self.detectPath(trimmed)
        } else {
            localPath = nil
        }
        guard !Task.isCancelled, isFeatureEnabled, isSuppressed?() != true, sourceApp.isActive else { return }
        showBubble(text: raw, localPath: localPath, sourceApp: sourceApp, near: anchor, selection: selection, isEditable: isEditable)
    }

    /// 面板外圈透明安全留白：给 macOS 26/27 `NSGlassEffectView` 曲面高光边与光学投影留足空间，避免 26×26 小圆标被窗口四边裁平。
    static let glassPad: CGFloat = 16

    static func makePanel(frame: NSRect) -> RecordingDrawPanel {
        let panel = RecordingDrawPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
        // AppKit 开启浮动面板时会把层级重置为 .floating，需在之后设置划词工具条的层级。
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = !GeekTheme.usesGlassSurface
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        AppAppearanceCoordinator.bindFloatingPanelAppearance(panel)
        return panel
    }

    private func installBarView(_ barView: SelectionActionBarView, in panel: RecordingDrawPanel) -> MSnipGlassPanelHostView {
        let barSize = barView.bounds.size
        let pad = Self.glassPad
        let panelSize = NSSize(width: barSize.width + pad * 2, height: barSize.height + pad * 2)
        let cardRect = CGRect(origin: NSPoint(x: pad, y: pad), size: barSize)
        barView.isHostedOverGlassBackdrop = true
        barView.onTrigger = { [weak self] action, mode in self?.executeAction(action, copyMode: mode) }
        barView.onCancel = { [weak self] in self?.hideBubble() }
        barView.onRequestExpand = { [weak self] in self?.expandCompactBubble(focusKeyboard: false) }
        barView.onHoverChanged = { [weak self] hovering in
            guard let self else { return }
            if hovering {
                self.autoHideWorkItem?.cancel(); self.autoHideWorkItem = nil
            } else if !self.isContextMenuOpen {
                self.scheduleAutoHide(after: 1.8)
            }
        }
        barView.onContextMenu = { [weak self, weak barView] event in
            guard let self, let view = barView else { return }
            self.presentContextMenu(for: view, event: event)
        }
        let host = MSnipGlassPanelHostView(
            frame: NSRect(origin: .zero, size: panelSize),
            content: barView,
            insetContentToCard: true,
            cardRectProvider: { cardRect },
            radiusProvider: { barSize.height * 0.5 }
        )
        panel.hasShadow = !GeekTheme.usesGlassSurface
        panel.contentView = host
        panel.initialFirstResponder = barView
        host.wantsLayer = true
        return host
    }

    // 路径探测有同步、异步两个出口，避免在每条路径内联一份工具条和面板的构造代码。
    @inline(never)
    private func showBubble(text: String, localPath: SelectionLocalPath?, sourceApp: NSRunningApplication,
                            near cursor: NSPoint, selection: CGRect?, isEditable: Bool) {
        let configured = configuredActionsProvider?() ?? SelectionActionKind.defaultEnabled
        let resolved = SelectionActionResolver.resolvedActions(for: text, configured: configured, localPath: localPath)
        guard !resolved.isEmpty else { return }
        let mode = placementModeProvider?() ?? .above
        let compact = compactIconProvider?() ?? false
        let canCollapse = compact && (resolved.count > 1 || resolved.contains(.standard(.copy)))
        pendingRawText = text
        pendingLocalPath = localPath
        pendingApp = sourceApp
        pendingAnchor = cursor
        pendingIsEditable = isEditable
        pendingActions = resolved
        isCompactCollapsed = canCollapse

        let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main ?? NSScreen.screens.first
        pendingScreen = screen
        let barView = SelectionActionBarView(
            actions: resolved, selection: text, scale: screen?.backingScaleFactor ?? 2, isCompactTrigger: canCollapse
        )
        let barSize = barView.bounds.size
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let bubbleFrame = SelectionBubblePlacement.frame(
            near: cursor, screenVisibleFrame: vf, bubbleSize: barSize, selection: selection, mode: mode, compact: compact
        )
        barView.prefersTooltipsBelow = bubbleFrame.midY < cursor.y

        let p = Self.makePanel(frame: bubbleFrame.insetBy(dx: -Self.glassPad, dy: -Self.glassPad))
        let host = installBarView(barView, in: p)
        p.alphaValue = 0
        p.orderFrontRegardless()
        let duration = 0.085
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = host.layer {
            let cx = host.bounds.midX, cy = host.bounds.midY
            var startT = CATransform3DMakeTranslation(cx, cy, 0)
            startT = CATransform3DScale(startT, 0.97, 0.97, 1.0)
            startT = CATransform3DTranslate(startT, -cx, -cy, 0)
            let scaleAnim = CABasicAnimation(keyPath: "transform")
            scaleAnim.fromValue = NSValue(caTransform3D: startT)
            scaleAnim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            scaleAnim.duration = duration
            scaleAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(scaleAnim, forKey: "bubblePop")
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            p.animator().alphaValue = 1
        }
        self.panel = p
        scheduleAutoHide(after: NSWorkspace.shared.isVoiceOverEnabled ? 15 : 4.5)
    }

    private func expandCompactBubble(focusKeyboard: Bool) {
        guard isCompactCollapsed, let p = panel, let raw = pendingRawText, !pendingActions.isEmpty else { return }
        isCompactCollapsed = false
        autoHideWorkItem?.cancel(); autoHideWorkItem = nil
        let screen = pendingScreen ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let dotFrame = p.frame.insetBy(dx: Self.glassPad, dy: Self.glassPad)
        let ordered = SelectionBubblePlacement.centeredExpansionOrder(for: pendingActions)
        let barView = SelectionActionBarView(
            actions: ordered.actions, selection: raw, scale: screen?.backingScaleFactor ?? 2,
            isCompactTrigger: false, primaryIndex: ordered.primaryIndex
        )
        let expanded = SelectionBubblePlacement.expandedFrame(
            fromDot: dotFrame, barSize: barView.bounds.size, anchorOffsetX: barView.primaryAnchorX, screenVisibleFrame: vf
        )
        let expandedPanel = expanded.insetBy(dx: -Self.glassPad, dy: -Self.glassPad)
        barView.prefersTooltipsBelow = expanded.midY < pendingAnchor.y
        let host = installBarView(barView, in: p)
        p.setFrame(expandedPanel, display: true)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = host.layer {
            let ax = max(0, min(host.bounds.width, dotFrame.midX - expandedPanel.minX))
            let ay = host.bounds.midY
            var startT = CATransform3DMakeTranslation(ax, ay, 0)
            startT = CATransform3DScale(startT, 0.76, 0.94, 1.0)
            startT = CATransform3DTranslate(startT, -ax, -ay, 0)
            let anim = CABasicAnimation(keyPath: "transform")
            anim.fromValue = NSValue(caTransform3D: startT)
            anim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            anim.duration = 0.105
            anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(anim, forKey: "bubbleExpand")
        }
        if !focusKeyboard && !barView.syncHoverFromCurrentPointer() {
            scheduleAutoHide(after: 1.8)
        }
    }

    private func executeAction(_ action: SelectionResolvedAction, copyMode: SelectionCopyMode = .plain) {
        guard let raw = pendingRawText else { return dismissImmediate() }
        if case .copyMenu = action { return presentCopyMenu() }
        let localPath = pendingLocalPath
        let app = pendingApp
        let anchor = pendingAnchor
        let editable = pendingIsEditable
        let reveal = NSEvent.modifierFlags.contains(.option)
        if case .openRelativePath(let input) = action, let app,
           let view = panel?.initialFirstResponder ?? panel?.contentView {
            let epoch = fileLookupEpoch
            // 弹窗需要一个在屏幕上的锚点，先移除划词监听，避免按键与列表点击被当成外部点击。
            hideBubble(keepingPanel: true)
            inspectTask = Task { [weak self, view] in
                await SelectionFileLookup.resolve(input, source: app, anchor: view, reveal: reveal) { [weak self, weak view] in
                    guard let self, let view, view.window === self.panel else { return }
                    self.hideBubble()
                } onPick: { [weak self] file in
                    guard let self, self.fileLookupEpoch == epoch else { return }
                    self.openLocal(file, action: action, reveal: reveal, near: anchor)
                }
            }
            return
        }
        hideBubble()
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        switch action {
        case .openURL(let url):
            NSWorkspace.shared.open(url)
        case .openFile, .revealInFinder, .pinImageFile:
            if let localPath { openLocal(localPath, action: action, reveal: reveal, near: anchor) }
        case .pinColor(let color):
            onPinColor?(color, anchor)
        case .standard(.translate):
            onOpenTranslateWindow?(text, app, anchor, .translate, editable)
        case .standard(.polish):
            onOpenTranslateWindow?(text, app, anchor, .polish, editable)
        case .standard(.explain):
            onOpenTranslateWindow?(text, app, anchor, .explain, editable)
        case .standard(.copy):
            copySelection(raw, mode: copyMode)
        case .standard(.shelf):
            onShelveText?(text)
        case .standard(.search):
            let engine = searchEngineProvider?() ?? .bing
            if let url = engine.searchURL(for: text) {
                NSWorkspace.shared.open(url)
            }
        case .standard(.pin):
            onPinText?(text, anchor)
        case .standard(.speak):
            speakSelection(text)
        case .copyMenu, .openRelativePath, .standard(.openLink), .standard(.openPath):
            break
        }
    }

    private func copySelection(_ text: String, mode: SelectionCopyMode) {
        guard mode.write(text, to: .general) else {
            return ToastHUD.show(message: mode == .append ? L("无法追加，请先复制普通文本") : L("未能复制，请重试"), essential: true)
        }
        let message: String
        switch mode {
        case .plain: message = L("已复制选中文字")
        case .append: message = L("已追加到剪贴板")
        case .merge: message = L("已复制为一行")
        }
        ToastHUD.show(message: message)
    }

    private func presentCopyMenu() {
        guard let panel, let anchor = panel.contentView, let bar = panel.initialFirstResponder as? SelectionActionBarView,
              let rect = bar.copyMenuAnchor else { return }
        let picker = MSnipOptionPopover.shared
        if bar.copyMenuOpen { return picker.closeIfAnchored(to: anchor) }
        autoHideWorkItem?.cancel()
        let keyboard = panel.allowKey
        bar.copyMenuOpen = true
        isContextMenuOpen = true
        panel.allowKey = true
        panel.makeKey()
        // 往选区外侧弹出。关闭时只还原当前工具条，不影响随后划出的新选区。
        let close = { [weak self, weak bar] in
            guard let self, let bar, let panel = self.panel, bar.window === panel else { return }
            bar.copyMenuOpen = false
            self.isContextMenuOpen = false
            if !keyboard {
                panel.makeFirstResponder(nil)
                panel.allowKey = false
                if panel.isKeyWindow { panel.resignKey() }
                self.scheduleAutoHide(after: 1.8)
            }
        }
        picker.showSingleSelect(
            anchoredTo: anchor, preferredEdge: panel.frame.midY > pendingAnchor.y ? .minY : .maxY,
            dark: GeekTheme.isDark, items: bar.copyChoices, minWidth: 128,
            animates: false, compactAnchor: bar.convert(rect, to: anchor), onDidClose: close
        ) { [weak self, weak bar] _, item in
            guard let self, let bar, let panel = self.panel, bar.window === panel,
                  let mode = SelectionCopyMode(rawValue: item.id) else { return }
            self.executeAction(.standard(.copy), copyMode: mode)
        }
        if !picker.isActive { close() }
    }

    private func openLocal(_ file: SelectionLocalPath, action: SelectionResolvedAction, reveal: Bool, near anchor: NSPoint) {
        inspectTask = Task { [weak self] in
            defer { if !Task.isCancelled { self?.inspectTask = nil } }
            let checked = await Self.checkedAction(action, for: file)
            guard !Task.isCancelled else { return }
            switch checked {
            case .openFile(let url, let directory):
                if reveal && !directory { return ClipboardAndSave.revealInFinder(file.url) }
                let workspace = NSWorkspace.shared
                if let position = file.sourceLocation,
                   let editor = workspace.urlForApplication(toOpen: url),
                   let id = Bundle(url: editor)?.bundleIdentifier,
                   let link = position.editorURL(for: url, bundleID: id),
                   workspace.urlsForApplications(toOpen: link).contains(editor) {
                    // 只交给文件的默认编辑器，避免同一协议被其他应用接管。
                    do {
                        _ = try await workspace.open([link], withApplicationAt: editor, configuration: .init())
                        return
                    } catch {
                        // 启动编辑器可能耗时，回退到普通打开前再次核对文件。
                        guard case .openFile(_, false) = await Self.checkedAction(action, for: file),
                              !Task.isCancelled else { return }
                    }
                }
                workspace.open(url)
            case .revealInFinder(let url): ClipboardAndSave.revealInFinder(url)
            case .pinImageFile(let url): self?.onPinImageFile?(url, anchor)
            default: ToastHUD.show(message: L("所选路径已失效或无法访问"))
            }
        }
    }

    private func speakSelection(_ text: String) {
        let sameText = quickSpeech?.text == text
        stopSpeech()
        guard !sameText else { return }
        let speaker = SpeechPronouncer()
        quickSpeech = (text, speaker)
        // 上一段的结束通知和异步「停止」回调都不能影响新选区。
        let stop = { [weak self, weak speaker] in
            guard let self, let speaker, self.quickSpeech?.speaker === speaker else { return }
            self.stopSpeech()
        }
        speaker.onStateChanged = { if $0 == nil { stop() } }
        speaker.onDidStart = { [weak self, weak speaker] in
            guard let self, let speaker, self.quickSpeech?.speaker === speaker else { return }
            self.speechToast = ToastHUD.showPending(message: L("正在朗读选中文字"), actionTitle: L("停止"), onAction: stop)
        }
        speaker.toggleSpeak(text: text, ownerID: "selection-bar")
    }

    private func stopSpeech() {
        quickSpeech?.speaker.stopAndRelease()
        quickSpeech = nil
        speechToast?.dismiss()
        speechToast = nil
    }

    private func presentContextMenu(for view: NSView, event: NSEvent) {
        autoHideWorkItem?.cancel(); autoHideWorkItem = nil
        isContextMenuOpen = true
        let menu = NSMenu()
        if let first = pendingActions.first {
            menu.addActionItem(first.title, target: self, action: #selector(menuPrimaryClicked))
        }
        menu.addActionItem(L("复制选中文字"), target: self, action: #selector(menuCopyClicked))
        menu.addItem(.separator())
        let compactItem = NSMenuItem(title: L("工具条折叠为小图标"), action: #selector(menuCompactIconClicked), keyEquivalent: "")
        compactItem.target = self
        compactItem.state = (compactIconProvider?() == true) ? .on : .off
        menu.addItem(compactItem)
        let posMenu = NSMenu()
        let currentMode = placementModeProvider?() ?? .above
        for mode in SelectionBubblePlacementMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(menuPlacementClicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (mode == currentMode) ? .on : .off
            posMenu.addItem(item)
        }
        let posParent = NSMenuItem(title: L("划词工具条位置"), action: nil, keyEquivalent: "")
        posParent.submenu = posMenu
        menu.addItem(posParent)
        menu.addActionItem(L("自定义动作条…"), target: self, action: #selector(menuSettingsClicked))
        menu.addActionItem(L("关闭划词工具条"), target: self, action: #selector(menuDisableClicked))

        NSMenu.popUpContextMenu(menu, with: event, for: view)
        isContextMenuOpen = false
        if panel != nil { scheduleAutoHide(after: 1.5) }
    }

    @objc private func menuPrimaryClicked() {
        guard let first = pendingActions.first else { return }
        executeAction(first)
    }
    @objc private func menuCopyClicked() { executeAction(.standard(.copy)) }
    @objc private func menuPlacementClicked(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = SelectionBubblePlacementMode(rawValue: raw) else { return }
        onChangePlacementMode?(mode)
        hideBubble()
    }
    @objc private func menuCompactIconClicked() {
        onToggleCompactIcon?(!(compactIconProvider?() ?? false))
        hideBubble()
    }
    @objc private func menuSettingsClicked() { hideBubble(); onOpenSettings?() }
    @objc private func menuDisableClicked() { hideBubble(); onDisableBubble?() }

    /// 只在工具条浮出时响应双击 Control，不抢原应用的 Tab、方向键或选区。
    private func handleModifierChange(_ event: NSEvent) {
        guard let panel, !panel.isKeyWindow, !isContextMenuOpen else { return }
        guard event.keyCode == 59 || event.keyCode == 62,
              event.modifierFlags.intersection([.command, .option, .shift, .function]).isEmpty else {
            lastControlRelease = nil
            return
        }
        guard !event.modifierFlags.contains(.control) else { return }
        guard let previous = lastControlRelease, event.timestamp - previous <= NSEvent.doubleClickInterval else {
            lastControlRelease = event.timestamp
            return
        }
        lastControlRelease = nil
        if isCompactCollapsed { expandCompactBubble(focusKeyboard: true) }
        panel.allowKey = true
        panel.makeKey()
        guard panel.isKeyWindow, panel.makeFirstResponder(panel.initialFirstResponder) else {
            hideBubble()
            return
        }
        autoHideWorkItem?.cancel(); autoHideWorkItem = nil
    }

    private func installDismissMonitors() {
        dismissGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.rightMouseDown, .scrollWheel, .keyDown, .flagsChanged]) { [weak self] event in
            if event.type == .flagsChanged {
                MainActor.assumeIsolated { self?.handleModifierChange(event) }
                return
            }
            if event.type == .keyDown, event.modifierFlags.contains([.control, .option]), NSWorkspace.shared.isVoiceOverEnabled { return }
            // 忽略本应用合成的瞬态 ⌘C 按键，避免 AX 兜底取词过程中把自身中断
            if event.type == .keyDown,
               event.cgEvent?.getIntegerValueField(.eventSourceUserData) == EditorPasteMonitor.syntheticPasteTag {
                return
            }
            // 其他划词工具发出的 ⌘C 不打断已经读到的 AX 选区。若双方都在复制，立即让出剪贴板。
            if event.type == .keyDown, event.keyCode == 8,
               event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
               let pid = event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID), pid > 0, pid != Int64(getpid()),
               !CGEventSource.flagsState(.hidSystemState).contains(.maskCommand) {
                MainActor.assumeIsolated {
                    self?.otherToolCopied = true
                    if SelectionTextGrabber.isBusy { self?.dismissImmediate() }
                }
                return
            }
            MainActor.assumeIsolated { self?.dismissImmediate() }
        }
        dismissLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            if let self, self.panel == nil || event.window !== self.panel {
                if self.isContextMenuOpen, let window = event.window, window === MSnipOptionPopover.shared.window { return event }
                self.dismissImmediate()
            }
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
            runOnMain { [weak self] in
                guard let p = self?.panel else { return }
                p.appearance = GeekTheme.windowAppearance
                p.hasShadow = !GeekTheme.usesGlassSurface
                if let root = p.contentView { ResultWindowChrome.invalidateSubtree(root) }
            }
        }
    }

    private func scheduleAutoHide(after seconds: TimeInterval) {
        autoHideWorkItem?.cancel()
        guard pendingRawText != nil, panel?.isKeyWindow != true else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.hideBubble() }
        }
        autoHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func hideBubble(keepingPanel: Bool = false) {
        lastControlRelease = nil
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
            if !keepingPanel {
                panel = nil
                if pendingRawText == nil || isContextMenuOpen {
                    if let anchor = p.contentView { MSnipOptionPopover.shared.closeIfAnchored(to: anchor) }
                    if let bar = p.initialFirstResponder { MSnipOptionPopover.shared.closeIfAnchored(to: bar) }
                }
                p.orderOut(nil)
                p.contentView = nil
            }
        }
        isContextMenuOpen = false
        isCompactCollapsed = false
        pendingRawText = nil
        pendingLocalPath = nil
        pendingApp = nil
        pendingScreen = nil
        pendingActions = []
    }
}

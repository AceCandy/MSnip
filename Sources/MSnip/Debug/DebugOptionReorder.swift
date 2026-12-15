#if DEBUG
import AppKit
import MSnipCore

extension DebugSettingsSnapshot {
    /// 与真实清单共用行视图、拖动预览和排序回调，数据全在内存里，不启动翻译或读写设置。
    @MainActor
    static func auditComparePopover(anchor: NSView, dir: URL, suffix: String) -> [String] {
        let previousMode = GeekTheme.currentMode
        defer { GeekTheme.currentMode = previousMode }
        var failures: [String] = []
        let cap = CompareEngineSelection.maxParallelCount
        for dark in [true, false] {
            GeekTheme.currentMode = dark ? .dark : .light
            var items = [
                MSnipOptionItem(id: "google", title: L("Google 翻译"), subtitle: L("免 Key"), isSelected: true),
                MSnipOptionItem(id: "llm", title: L("自定义中转"), subtitle: "LLM", isSelected: true),
                MSnipOptionItem(id: "apple", title: L("Apple 离线翻译"), subtitle: L("免费离线"), isSelected: true),
                MSnipOptionItem(id: "cloud", title: L("有道智云"), subtitle: L("云翻译")),
                MSnipOptionItem(id: "deepseek", title: "DeepSeek", subtitle: "LLM")
            ]
            var moves = 0, toggles = 0
            MSnipOptionPopover.shared.showMultiSelect(
                anchoredTo: anchor, dark: dark, headerTitle: L("多引擎并行对照"),
                headerSubtitle: L("勾选 2–%@ 个服务，拖动或点箭头排序", cap),
                maxSelection: cap, itemsProvider: { items },
                footerProvider: { MSnipOptionFooterAction(title: L("切回单引擎模式"), symbol: "arrow.uturn.backward") },
                minWidth: 268, maxWidth: 344,
                onReorder: { from, to in
                    moves += 1
                    let moved = items.remove(at: from)
                    items.insert(moved, at: to)
                },
                onToggle: { _, _ in toggles += 1 }
            )
            guard let root = MSnipOptionPopover.shared.debugContentView,
                  let table = root.subviews.compactMap({ ($0 as? NSScrollView)?.documentView as? OptionPopoverTableView }).first
            else { return ["Compare: missing table"] }
            // AppKit 丢弃未上屏窗口的鼠标事件。用透明、非激活的离屏面板走完整命中和分发流程。
            let panel = NSPanel(contentRect: root.bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.alphaValue = 0
            panel.setFrameOrigin(NSPoint(x: (NSScreen.screens.map(\.frame.minX).min() ?? 0) - root.bounds.width - 10, y: 0))
            panel.appearance = GeekTheme.windowAppearance
            panel.contentView = root
            panel.orderFront(nil)
            panel.makeFirstResponder(table)
            defer { table.cancelReorder(); panel.orderOut(nil); panel.contentView = nil }
            root.layoutSubtreeIfNeeded()
            table.layoutSubtreeIfNeeded()
            let name = suffix + "-pop-option-compare" + (dark ? "" : "-light")
            func snapshot(_ state: String) {
                writePNG(root, named: name + state, to: dir, background: GeekTheme.cardBg)
            }
            func mouse(_ type: NSEvent.EventType, row: Int, x: CGFloat, dy: CGFloat = 0) {
                let pt = NSPoint(x: x, y: table.rect(ofRow: row).midY + dy)
                guard let e = NSEvent.mouseEvent(with: type, location: table.convert(pt, to: nil), modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: 1) else { return }
                panel.sendEvent(e)
            }
            func key(_ code: UInt16) {
                let chars = code == 53 ? "\u{1b}" : (code == 126 ? "\u{f700}" : "\u{f701}")
                guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: code == 53 ? [] : .option,
                                               timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                               characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
                panel.sendEvent(e)
            }
            snapshot("")
            guard let first = table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? OptionRowView else {
                return ["Compare: missing first row"]
            }
            let grip = first.gripRect.midX
            let up = first.bounds.width - OptionRowView.reorderWidth + 12
            let down = up + 24
            for x in [up, grip] {
                mouse(.leftMouseDown, row: 0, x: x)
                mouse(.leftMouseUp, row: 0, x: x)
            }
            mouse(.leftMouseDown, row: 2, x: down)
            mouse(.leftMouseUp, row: 2, x: down)
            mouse(.leftMouseDown, row: 0, x: down)
            mouse(.leftMouseUp, row: 0, x: up)
            mouse(.leftMouseDown, row: 1, x: grip)
            mouse(.leftMouseDragged, row: 2, x: grip)
            mouse(.leftMouseDragged, row: 0, x: grip)
            mouse(.leftMouseDragged, row: 1, x: grip)
            mouse(.leftMouseUp, row: 1, x: grip)
            mouse(.leftMouseDown, row: 0, x: grip)
            mouse(.leftMouseDragged, row: 2, x: grip, dy: -9)
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            snapshot("-drag")
            if moves != 0 || toggles != 0 { failures.append("Compare: preview or inactive controls changed selection") }
            mouse(.leftMouseUp, row: 2, x: grip, dy: -9)
            if moves != 1 || items.map(\.id) != ["llm", "apple", "google", "cloud", "deepseek"] {
                failures.append("Compare: dropping must commit exactly once at the previewed position")
            }
            snapshot("-drop")
            mouse(.leftMouseDown, row: 2, x: 50)
            mouse(.leftMouseDragged, row: 0, x: 50)
            key(53)
            mouse(.leftMouseUp, row: 0, x: 50)
            if moves != 1 || toggles != 0 { failures.append("Compare: Escape must cancel without toggling a service") }
            key(126)
            mouse(.leftMouseDown, row: 1, x: up)
            mouse(.leftMouseUp, row: 1, x: up)
            if moves != 3 || items[0].id != "google" { failures.append("Compare: Option-Up and arrow must move one position each") }
            let ax = table.accessibilityChildren() as? [NSAccessibilityElement] ?? []
            let actions = ax.first?.accessibilityCustomActions() ?? []
            if ax.count != items.count || actions.map(\.name) != [L("下移")] || actions.first?.handler?() != true || items[1].id != "google"
                || ax[3].accessibilityCustomActions()?.isEmpty == false {
                failures.append("Compare: VoiceOver should expose only valid moves")
            }
            mouse(.leftMouseDown, row: 1, x: 50)
            mouse(.leftMouseUp, row: 1, x: 50)
            if toggles != 1 || moves != 4 { failures.append("Compare: simple clicks must still toggle exactly once") }
            mouse(.leftMouseDown, row: 0, x: 50)
            mouse(.leftMouseDragged, row: 4, x: 50)
            mouse(.leftMouseUp, row: 4, x: 50)
            if moves != 5 || toggles != 1 || items.map(\.id) != ["google", "apple", "llm", "cloud", "deepseek"] {
                failures.append("Compare: a drag past the selected group must stop at its last slot")
            }
            key(126)
            key(125)
            if moves != 7 || items[2].id != "llm" { failures.append("Compare: keyboard focus must follow the moved row") }
        }
        return failures
    }
}
#endif

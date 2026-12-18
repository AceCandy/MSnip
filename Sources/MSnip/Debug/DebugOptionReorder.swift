#if DEBUG
import AppKit
import MSnipCore

extension DebugSettingsSnapshot {
    /// 不触碰真实选区和剪贴板。逐个核对动作的屏幕位置、旁白名称，以及鼠标以外的触发方式。
    @MainActor
    static func auditSelectionBar() -> [String] {
        var failures = SelectionTextGrabber.auditAutomaticCopy()
        guard let input = SelectionRelativePath("src/main.swift:42") else { return ["Selection: relative path not recognized"] }
        for actions in [[SelectionResolvedAction.standard(.translate)],
                        [.openRelativePath(input), .standard(.copy)],
                        [.standard(.copy), .standard(.translate), .standard(.speak)]] {
            let bar = SelectionActionBarView(actions: actions)
            let panel = SelectionBubbleController.makePanel(frame: bar.bounds)
            panel.contentView = bar
            panel.initialFirstResponder = bar
            defer { panel.contentView = nil }
            if panel.level.rawValue <= NSWindow.Level.popUpMenu.rawValue || !panel.styleMask.contains(.nonactivatingPanel) {
                failures.append("Selection: expected a nonactivating toolbar above popup windows, got level \(panel.level.rawValue)")
            }
            var fired: [SelectionResolvedAction] = []
            bar.onTrigger = { fired.append($0) }
            guard !panel.canBecomeKey, !bar.acceptsFirstResponder, bar.keyboardIndex == nil, bar.accessibilityRole() == .toolbar,
                  let buttons = bar.accessibilityChildren() as? [NSAccessibilityElement], buttons.count == actions.count else {
                failures.append("Selection: missing toolbar buttons or unexpected keyboard capture")
                continue
            }
            for (index, button) in buttons.enumerated() {
                let frame = button.accessibilityFrame()
                let hit = bar.accessibilityHitTest(NSPoint(x: frame.midX, y: frame.midY))
                if frame.height != bar.bounds.height || (actions.count > 1 && frame.width != 28) {
                    failures.append("Selection: button \(index) does not use the full toolbar height")
                }
                if button.accessibilityRole() != .button || button.accessibilityLabel() != actions[index].title
                    || frame.isEmpty || hit as? NSAccessibilityElement !== button || !button.accessibilityPerformPress() {
                    failures.append("Selection: inaccessible button \(index)")
                }
            }
            if fired != actions { failures.append("Selection: wrong actions via VoiceOver") }
            fired.removeAll()
            for rect in bar.slotRects {
                let top = NSPoint(x: rect.midX, y: 1)
                let bottom = NSPoint(x: rect.midX, y: bar.bounds.height - 1)
                func mouse(_ type: NSEvent.EventType, at point: NSPoint) -> NSEvent? {
                    NSEvent.mouseEvent(with: type, location: bar.convert(point, to: nil), modifierFlags: [],
                        timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                }
                if let down = mouse(.leftMouseDown, at: top), let up = mouse(.leftMouseUp, at: bottom) {
                    bar.mouseDown(with: down)
                    bar.mouseUp(with: up)
                }
            }
            if fired != actions { failures.append("Selection: missed toolbar button edges") }
            fired.removeAll()
            panel.allowKey = true
            guard bar.acceptsFirstResponder, panel.makeFirstResponder(bar) else {
                failures.append("Selection: cannot focus action bar")
                continue
            }
            for (key, chars) in [(124, "\u{f703}"), (49, " "), (48, "\t"), (36, "\r")] {
                guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: 0, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                    isARepeat: false, keyCode: UInt16(key)) else { continue }
                bar.keyDown(with: event)
            }
            if fired != [actions[1 % actions.count], actions[2 % actions.count]] {
                failures.append("Selection: arrow/Tab or activation key selected the wrong action")
            }
        }
        return failures
    }

    /// 用虚构的同名路径验证候选面板，不查询 Spotlight，也不打开任何真实文件。
    @MainActor
    static func auditPathChooser(anchor: NSView, dir: URL, suffix: String) -> [String] {
        let paths = ["/Projects/Reader/src/main.swift", "/Projects/Writer/src/main.swift"].map {
            SelectionLocalPath(url: URL(fileURLWithPath: $0, isDirectory: false), isDirectory: false,
                               isImage: false, isExecutableOrBundle: false)
        }
        let options = SelectionFileLookup.choices(paths)
        let full = Array(repeating: paths[0], count: SelectionRelativePath.menuLimit)
        guard options.map(\.title) == ["/Projects/Reader/src", "/Projects/Writer/src"],
              SelectionFileLookup.choices(full + paths).count == full.count else {
            return ["Selection: path candidate order or limit"]
        }
        var selection: [Int] = []
        MSnipOptionPopover.shared.showSingleSelect(anchoredTo: anchor, dark: GeekTheme.isDark, headerTitle: "main.swift:42",
            items: options, minWidth: 218, maxWidth: 440, animates: false) { row, _ in selection.append(row) }
        guard let root = MSnipOptionPopover.shared.debugContentView,
              let table = root.subviews.compactMap({ ($0 as? NSScrollView)?.documentView as? OptionPopoverTableView }).first else {
            return ["Selection: missing path chooser"]
        }
        root.appearance = GeekTheme.windowAppearance
        table.reloadData()
        table.layoutSubtreeIfNeeded()
        writePNG(root, named: "\(suffix)-pop-selection-path", to: dir, background: GeekTheme.cardBg)
        guard let rows = table.accessibilityChildren() as? [NSAccessibilityElement], rows.count == paths.count,
              rows[1].accessibilityLabel() == options[1].title, rows[1].accessibilityPerformPress(), selection == [1] else {
            return ["Selection: path chooser accessibility or wrong action"]
        }
        return []
    }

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
                headerSubtitle: L("勾选 2–%@ 个服务，拖动排序", cap),
                maxSelection: cap, itemsProvider: { items },
                footerProvider: { MSnipOptionFooterAction(title: L("切回单引擎模式"), symbol: "arrow.uturn.backward") },
                minWidth: 236, maxWidth: 344,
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
            let edge = first.gripRect.minX
            mouse(.leftMouseDown, row: 0, x: grip)
            mouse(.leftMouseUp, row: 0, x: grip)
            mouse(.leftMouseDown, row: 0, x: edge - 1)
            mouse(.leftMouseUp, row: 0, x: edge + 1)
            mouse(.leftMouseDown, row: 1, x: grip)
            mouse(.leftMouseDragged, row: 2, x: grip)
            mouse(.leftMouseDragged, row: 0, x: grip)
            mouse(.leftMouseDragged, row: 1, x: grip)
            mouse(.leftMouseUp, row: 1, x: grip)
            mouse(.leftMouseDown, row: 0, x: grip)
            mouse(.leftMouseDragged, row: 2, x: grip, dy: -9)
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            snapshot("-drag")
            if moves != 0 || toggles != 0 { failures.append("Compare: grip clicks and drag previews must not change selection") }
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
            key(126)
            if moves != 3 || items[0].id != "google" { failures.append("Compare: Option-Up must follow the moved service") }
            let ax = table.accessibilityChildren() as? [NSAccessibilityElement] ?? []
            let actions = ax.first?.accessibilityCustomActions() ?? []
            if ax.count != items.count || actions.map(\.name) != [L("下移")] || actions.first?.handler?() != true || items[1].id != "google"
                || ax[3].accessibilityCustomActions()?.isEmpty == false {
                failures.append("Compare: VoiceOver should expose only valid moves")
            }
            // 手柄左侧已是行内容，不保留上移 / 下移按钮的隐形点击区。
            mouse(.leftMouseDown, row: 1, x: edge - 12)
            mouse(.leftMouseUp, row: 1, x: edge - 12)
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

    /// 划词动作勾选或取消勾选均保持原位不跳动，仅在拖动或 ⌥↑/↓ 时改变行顺序。
    @MainActor
    static func auditSelectionOptions(anchor: NSView) -> [String] {
        var config = AppConfig()
        let original = config.selectionBubbleActions
        let initialOrder = config.selectionBubbleActionOrder.map(\.rawValue)
        let settings = TranslationSettingsWindow()
        settings.appConfigProvider = { config }
        settings.onAppConfigMutated = { $0(&config) }
        settings.presentSelectionActionsPopover(anchoredTo: anchor)
        guard let root = MSnipOptionPopover.shared.debugContentView,
              let table = root.subviews.compactMap({ ($0 as? NSScrollView)?.documentView as? OptionPopoverTableView }).first,
              table.options.map(\.id) == initialOrder,
              let speak = table.options.firstIndex(where: { $0.id == SelectionActionKind.speak.rawValue }),
              let rows = table.accessibilityChildren() as? [NSAccessibilityElement],
              rows.indices.contains(speak), rows[speak].accessibilityPerformPress(),
              config.selectionBubbleActions == original + [.speak],
              table.options.map(\.id) == initialOrder else { return ["Selection: cannot enable Speak in place"] }
        func press(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
            let text = code == 49 ? " " : (code == 126 ? "\u{f700}" : "\u{f701}")
            guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)
            else { return }
            table.keyDown(with: key)
        }
        press(49)
        guard config.selectionBubbleActions == original, table.options.map(\.id) == initialOrder else {
            return ["Selection: Space toggled the wrong row or shifted order"]
        }
        // 取消靠前的已勾选项时不应跳到底部，再次勾选应原位恢复原有相对顺序
        guard table.onRowClicked?(1, false) == true,
              table.options.map(\.id) == initialOrder,
              !table.options[1].isSelected,
              table.reorderableCount == initialOrder.count,
              table.onRowClicked?(1, false) == true,
              config.selectionBubbleActions == original else {
            return ["Selection: unchecking top item shifted rows or broke reorder grips"]
        }
        table.onSelectAllToggle?()
        table.onSelectAllToggle?()
        press(125, .shift)
        press(125, .shift)
        let expected: [SelectionActionKind] = [.openLink, .openPath, .translate, .search]
        guard config.selectionBubbleActions == expected, table.options.map(\.id) == initialOrder else {
            return ["Selection: Shift-Down range check failed in stable order"]
        }
        press(126, .option)
        guard config.selectionBubbleActions == [.openLink, .openPath, .search, .translate] else {
            return ["Selection: Option-Up did not reorder in place"]
        }

        // 批量勾选到达上限，原目标被禁用后，确认与排序键都不能误改第一行。
        var selected = ["A"], changes = 0
        MSnipOptionPopover.shared.showMultiSelect(
            anchoredTo: anchor, dark: true, headerTitle: "Limit", maxSelection: 2,
            itemsProvider: {
                ["A", "B", "C", "D"].map {
                    MSnipOptionItem(id: $0, title: $0, isSelected: selected.contains($0),
                                    isEnabled: selected.count < 2 || selected.contains($0))
                }
            },
            onReorder: { _, _ in changes += 1 },
            onBatchToggle: { items, _ in selected += items.map(\.id) },
            onToggle: { _, _ in changes += 1 }
        )
        guard let limited = MSnipOptionPopover.shared.debugContentView?.subviews.compactMap({
            ($0 as? NSScrollView)?.documentView as? OptionPopoverTableView
        }).first, limited.onRowClicked?(3, true) == true else { return ["Compare: missing capped selection"] }
        limited.onConfirmHighlight?(false)
        limited.onMoveHighlight?(1, true)
        guard changes == 0, selected == ["A", "B"] else { return ["Compare: disabled target changed another row"] }
        limited.onMoveHighlight?(1, false)
        limited.onConfirmHighlight?(false)
        return changes == 1 ? [] : ["Compare: arrow navigation did not recover"]
    }
}
#endif

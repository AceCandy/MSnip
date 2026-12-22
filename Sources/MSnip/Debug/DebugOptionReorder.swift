#if DEBUG
import AppKit
import MSnipCore

extension DebugSettingsSnapshot {
    /// 不触碰真实选区和剪贴板。逐个核对动作的屏幕位置、旁白名称，以及鼠标以外的触发方式。
    @MainActor
    static func auditSelectionBar() -> [String] {
        var failures = SelectionTextGrabber.auditAutomaticCopy()
        guard let input = SelectionRelativePath("src/main.swift:42") else { return ["Selection: relative path not recognized"] }
        let image = URL(fileURLWithPath: "/tmp/example.png")
        let row: [SelectionResolvedAction] = [.standard(.translate), .standard(.pin), .standard(.copy), .standard(.search), .standard(.speak)]
        for items in [row, Array(row.reversed())] {
            for scale in [1, 2] {
                failures += auditSelectionSpacing(items, scale: scale)
            }
        }
        let configurations: [[SelectionResolvedAction]] = [
            [.standard(.translate)], [.standard(.copy)], [.openRelativePath(input), .standard(.copy)],
            [.standard(.copy), .standard(.translate), .standard(.speak), .standard(.shelf)],
            row, [.openFile(image, isDirectory: false), .revealInFinder(image), .pinImageFile(image)] + row,
            [.standard(.search), .standard(.shelf), .standard(.pin), .standard(.copy)]
        ]
        for configured in configurations {
            let bar = SelectionActionBarView(actions: configured, selection: "First.\n\nSecond.")
            var actions = configured
            if let copy = configured.firstIndex(of: .standard(.copy)) {
                actions.insert(.copyMenu, at: copy + 1)
            }
            let pad: CGFloat = actions.count == 1 ? 0 : 4
            guard bar.actions == actions, bar.slotRects.count == actions.count,
                  bar.slotRects.first?.minX == pad, bar.slotRects.last?.maxX == bar.bounds.width - pad else {
                failures.append("Selection: wrong copy menu placement")
                continue
            }
            let panel = SelectionBubbleController.makePanel(frame: bar.bounds)
            panel.contentView = bar
            panel.initialFirstResponder = bar
            defer { panel.contentView = nil }
            if panel.level.rawValue <= NSWindow.Level.popUpMenu.rawValue || !panel.styleMask.contains(.nonactivatingPanel) {
                failures.append("Selection: expected a nonactivating toolbar above popup windows, got level \(panel.level.rawValue)")
            }
            var fired: [SelectionResolvedAction] = []
            var modes: [SelectionCopyMode] = []
            bar.onTrigger = { action, mode in fired.append(action); modes.append(mode) }
            guard !panel.canBecomeKey, !bar.acceptsFirstResponder, bar.keyboardIndex == nil, bar.accessibilityRole() == .toolbar,
                  let buttons = bar.accessibilityChildren() as? [NSAccessibilityElement], buttons.count == actions.count else {
                failures.append("Selection: missing toolbar buttons or unexpected keyboard capture")
                continue
            }
            var expectedWidth = pad * 2
            for (index, button) in buttons.enumerated() {
                let frame = button.accessibilityFrame()
                let hit = bar.accessibilityHitTest(NSPoint(x: frame.midX, y: frame.midY))
                let slot = bar.slotRects[index]
                if index > 0 {
                    let gap: CGFloat = actions[index - 1].isContextInjected == actions[index].isContextInjected ? 0 : 7
                    if slot.minX - bar.slotRects[index - 1].maxX != gap { failures.append("Selection: hit area gap or overlap") }
                    expectedWidth += gap
                }
                let widthOK: Bool
                switch actions[index] {
                case .standard(.copy): widthOK = frame.width == 22; expectedWidth += 22
                case .copyMenu: widthOK = frame.width == 18; expectedWidth += 18
                default: widthOK = frame.width >= 22; expectedWidth += actions.count == 1 ? 26 : 28
                }
                if frame != panel.convertToScreen(bar.convert(slot, to: nil)) || frame.height != bar.bounds.height || !widthOK {
                    failures.append("Selection: incorrect hit area for button \(index)")
                }
                if button.accessibilityRole() != .button || button.accessibilityLabel() != actions[index].title
                    || frame.isEmpty || hit as? NSAccessibilityElement !== button || !button.accessibilityPerformPress() {
                    failures.append("Selection: inaccessible button \(index)")
                }
            }
            if bar.bounds.width != expectedWidth { failures.append("Selection: action bar changed width") }
            if fired != actions { failures.append("Selection: wrong actions via VoiceOver") }
            fired.removeAll()
            func mouse(_ type: NSEvent.EventType, at point: NSPoint, flags: NSEvent.ModifierFlags = []) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: bar.convert(point, to: nil), modifierFlags: flags,
                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            for rect in bar.slotRects {
                let top = NSPoint(x: rect.midX, y: 1)
                let bottom = NSPoint(x: rect.midX, y: bar.bounds.height - 1)
                if let down = mouse(.leftMouseDown, at: top), let up = mouse(.leftMouseUp, at: bottom) {
                    bar.mouseDown(with: down)
                    bar.mouseUp(with: up)
                }
            }
            if fired != actions { failures.append("Selection: missed toolbar button edges") }
            if let copy = actions.firstIndex(of: .standard(.copy)), let arrow = bar.copyMenuAnchor {
                let rect = bar.slotRects[copy]
                let center = NSPoint(x: rect.minX + 14, y: rect.midY)
                let chevron = NSPoint(x: arrow.midX, y: arrow.midY)
                if !bar.slotRects[copy + 1].contains(arrow) || chevron.x - center.x != 13 ||
                    bar.copyHintAnchor != rect.union(bar.slotRects[copy + 1]) {
                    failures.append("Selection: arrow detached from copy or outside its hit area")
                }
                fired.removeAll(); modes.removeAll()
                let left = NSPoint(x: rect.maxX - 0.5, y: rect.midY)
                let right = NSPoint(x: rect.maxX + 0.5, y: rect.midY)
                let clicks: [(NSPoint, NSPoint, NSEvent.ModifierFlags)] = [
                    (center, chevron, .option), (chevron, center, .shift), (chevron, chevron, .shift),
                    (center, center, []), (center, center, .option), (center, center, .shift),
                    (left, left, .option), (right, right, .option)
                ]
                for (start, end, flags) in clicks {
                    if let down = mouse(.leftMouseDown, at: start, flags: flags),
                       let up = mouse(.leftMouseUp, at: end, flags: flags) {
                        bar.mouseDown(with: down)
                        bar.mouseUp(with: up)
                    }
                }
                if modes != [.plain, .plain, .append, .merge, .append, .plain] ||
                    fired != [.copyMenu, .standard(.copy), .standard(.copy), .standard(.copy), .standard(.copy), .copyMenu] {
                    failures.append("Selection: wrong modifier or crossing split button")
                }
            }
            fired.removeAll()
            panel.allowKey = true
            guard bar.acceptsFirstResponder, panel.makeFirstResponder(bar) else {
                failures.append("Selection: cannot focus action bar")
                continue
            }
            if actions.first == .standard(.copy) {
                modes.removeAll()
                for flags: NSEvent.ModifierFlags in [.option, .shift, []] {
                    guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                        windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                        isARepeat: false, keyCode: 36) else { continue }
                    bar.keyDown(with: event)
                }
                if modes != [.append, .merge, .plain] { failures.append("Selection: copy keyboard shortcuts") }
                fired.removeAll()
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

    /// 从渲染结果量边缘，不假定不同系统上的 SF Symbols 都是同一个宽度。
    @MainActor
    private static func auditSelectionSpacing(_ actions: [SelectionResolvedAction], scale: Int) -> [String] {
        let bar = SelectionActionBarView(actions: actions, scale: CGFloat(scale))
        let width = Int(bar.bounds.width) * scale, height = Int(bar.bounds.height) * scale
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0) else { return ["Selection: cannot render action bar"] }
        bitmap.size = bar.bounds.size
        bar.cacheDisplay(in: bar.bounds, to: bitmap)
        guard let background = bitmap.colorAt(x: 5 * scale, y: height / 2)?.greenComponent else {
            return ["Selection: cannot sample toolbar background"]
        }
        var gaps: [Int] = [], previous: Int?
        for (i, slot) in bar.slotRects.enumerated() {
            let range = Int(slot.minX * CGFloat(scale))..<Int(slot.maxX * CGFloat(scale))
            let contrast = range.map { x in
                (5 * scale..<height - 5 * scale).map { y in
                    abs((bitmap.colorAt(x: x, y: y)?.greenComponent ?? background) - background)
                }.max() ?? 0
            }
            let threshold = (contrast.max() ?? 0) * 0.38
            guard let start = contrast.firstIndex(where: { $0 > threshold }),
                  let end = contrast.lastIndex(where: { $0 > threshold }) else { return ["Selection: missing icon \(i)"] }
            if let previous, bar.actions[i] != .copyMenu { gaps.append(range.lowerBound + start - previous) }
            previous = range.lowerBound + end + 1
        }
        // 留一像素用于位置取整，另一像素容纳抗锯齿边缘的色差。
        guard gaps.count == actions.count - 1, let lo = gaps.min(), let hi = gaps.max(), lo > 0, hi - lo <= 2 else {
            return ["Selection: uneven icon spacing at \(scale)x: \(gaps)"]
        }
        return []
    }

    @MainActor
    static func auditSelectionCopyMenu(dir: URL, suffix: String) -> [String] {
        let bar = SelectionActionBarView(actions: [.standard(.translate), .standard(.pin), .standard(.shelf), .standard(.copy)])
        guard let anchor = bar.copyMenuAnchor else { return ["Selection: missing copy arrow"] }
        bar.appearance = GeekTheme.windowAppearance
        writePNG(bar, named: "\(suffix)-bar-selection-copy-idle", to: dir, background: GeekTheme.windowBg)
        for (name, x) in [("main", anchor.minX - 8), ("arrow", anchor.midX)] {
            guard let event = NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: x, y: anchor.midY),
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
            else { return ["Selection: could not simulate hover"] }
            bar.mouseMoved(with: event)
            writePNG(bar, named: "\(suffix)-bar-selection-copy-\(name)", to: dir, background: GeekTheme.windowBg)
            bar.mouseExited(with: event)
        }
        bar.copyMenuOpen = true
        writePNG(bar, named: "\(suffix)-bar-selection-copy", to: dir, background: GeekTheme.windowBg)
        for (text, expected) in [("One line", ["append"]), ("A broken\r\nline", ["append", "merge"])] {
            var picked = ""
            let sample = SelectionActionBarView(actions: [.standard(.copy)], selection: text)
            let items = sample.copyChoices
            let hint = sample.copyHint
            guard hint.components(separatedBy: "\n") == items.map({ ($0.subtitle ?? "") + "  " + $0.title }),
                  sample.axLabel(at: 0) == L("复制"), sample.axHelp(at: 0) == hint else {
                return ["Selection: copy hint must list only available shortcuts"]
            }
            let tip = FloatingTooltipHUD.debugMakeBubbleView(text: hint, style: .callout)
            writePNG(tip, named: "\(suffix)-tip-selection-copy-\(items.count)", to: dir, background: GeekTheme.cardBg)
            let flipped = FloatingTooltipHUD.debugMakeBubbleView(text: hint, style: .callout, below: true)
            writePNG(flipped, named: "\(suffix)-tip-selection-copy-below-\(items.count)", to: dir, background: GeekTheme.cardBg)
            let screen = CGRect(x: -800, y: 40, width: 800, height: 600)
            for x in [screen.minX, screen.midX - 20, screen.maxX - 40] {
                for y in [screen.minY, screen.maxY - 28] {
                    let button = CGRect(x: x, y: y, width: 40, height: 28)
                    let placement = FloatingTooltipHUD.placement(size: tip.bounds.size, anchor: button, visibleFrame: screen,
                                                                 style: .callout)
                    guard let point = placement.tip, screen.contains(placement.frame) else {
                        return ["Selection: copy hint clipped or missing its pointer"]
                    }
                    let tipY = placement.frame.maxY - point.y
                    let gap = y == screen.minY ? tipY - button.maxY : button.minY - tipY
                    guard (button.minX...button.maxX).contains(placement.frame.minX + point.x), (3...5).contains(gap) else {
                        return ["Selection: copy hint pointing away from its button"]
                    }
                }
            }
            let picker = MSnipOptionPopover.shared
            picker.showSingleSelect(anchoredTo: bar, dark: GeekTheme.isDark, items: items, minWidth: 128,
                                    animates: false, compactAnchor: anchor) { _, item in picked = item.id }
            guard items.map(\.id) == expected, let root = picker.debugContentView,
                  let table = root.subviews.compactMap({ ($0 as? NSScrollView)?.documentView as? OptionPopoverTableView }).first,
                  root.bounds.height == CGFloat(expected.count * 24 + 8), root.bounds.width >= 128 else {
                return ["Selection: wrong copy options or menu size"]
            }
            root.appearance = GeekTheme.windowAppearance
            table.reloadData()
            table.layoutSubtreeIfNeeded()
            writePNG(root, named: "\(suffix)-pop-selection-copy-\(items.count)", to: dir, background: GeekTheme.cardBg)
            guard let rows = table.accessibilityChildren() as? [NSAccessibilityElement], rows.count == expected.count else {
                return ["Selection: inaccessible copy options"]
            }
            for (index, item) in items.enumerated() {
                guard let hint = item.subtitle,
                      table.rect(ofRow: index).height == 24,
                      rows[index].accessibilityRole() == .button, rows[index].accessibilityLabel() == item.title,
                      let symbol = item.symbol, NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil,
                      GeekTheme.measureTextWidth(item.title, font: OptionRowView.compactFont)
                        + GeekTheme.measureTextWidth(hint, font: .systemFont(ofSize: 10.5)) <= root.bounds.width - 48 else {
                    return ["Selection: copy option clipped or missing button \(index)"]
                }
            }
            if items.count == 1 {
                _ = rows[0].accessibilityPerformPress()
            } else {
                table.onMoveHighlight?(1, false)
                table.onMoveHighlight?(1, false)
                table.onConfirmHighlight?(false)
            }
            guard picked == expected.last else { return ["Selection: wrong copy action"] }
        }
        return []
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
        guard let shelf = table.options.firstIndex(where: { $0.id == SelectionActionKind.shelf.rawValue }),
              let copy = table.options.firstIndex(where: { $0.id == SelectionActionKind.copy.rawValue }),
              table.onRowClicked?(shelf, false) == true,
              table.onRowClicked?(copy, false) == true,
              let encoded = try? JSONEncoder().encode(config),
              let restored = try? JSONDecoder().decode(AppConfig.self, from: encoded),
              restored.selectionBubbleActions == [.openLink, .openPath, .search, .translate, .copy, .shelf],
              restored.selectionBubbleActionOrder == config.selectionBubbleActionOrder else {
            return ["Selection: shelf/copy configuration did not round-trip in display order"]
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

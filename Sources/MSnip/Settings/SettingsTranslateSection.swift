import AppKit
import ApplicationServices
import Foundation
import MSnipCore

/// 设置页「识字与翻译」的统一「翻译」卡片（默认引擎 / 目标语言 / 截图展示 / 划词与词典偏好）
extension TranslationSettingsWindow {
    func buildTranslateAndSelectionSections(
        in content: GeekFlippedView,
        cardX: CGFloat, cardW: CGFloat, headerX: CGFloat
    ) {
        let insetX: CGFloat = 16, rowH: CGFloat = 44, ctrlH: CGFloat = 28, ctrlY: CGFloat = 8
        let segW: CGFloat = 276, segX = cardW - insetX - segW

        // 1) 翻译（默认引擎 / 目标语言 / 截图与窗口展示）
        let (trHdr, trCard) = addDynamicSectionCard(title: L("翻译"), rows: 5, cardX: cardX, cardW: cardW, headerX: headerX, in: content)
        ocrLatex.transHeaderLabel = trHdr; ocrLatex.transCard = trCard

        ocrLatex.transEnginePill = addCustomDropdownRow(
            L("默认翻译引擎"), row: 0, width: segW, symbol: "apple.logo",
            tip: L("从「模型与服务」池中挑选默认翻译引擎（同时用于截图翻译与划词 / 文本翻译）"), in: trCard
        ) { [weak self] anchor in self?.presentTranslationEngineMenu(anchoredTo: anchor) }

        targetLangPill = addCustomDropdownRow(
            L("默认目标语言"), row: 1, width: segW, symbol: "globe",
            displayTitle: draft.targetLang.displayName, in: trCard
        ) { [weak self] anchor in self?.presentTargetLanguagePicker(from: anchor) }

        replaceTargetLangPill = addCustomDropdownRow(
            L("原地替换目标语言"), row: 2, width: segW, symbol: "globe",
            displayTitle: draft.replaceTargetLang?.displayName ?? L("跟随默认目标语言"),
            tip: L("仅用于「翻译并原地替换」快捷键；可指定固定语种，或选「按上次译文反译」（例：同应用内刚把日语译成中文，写中文替换时自动译成日语）"), in: trCard
        ) { [weak self] anchor in self?.presentReplaceTargetLanguagePicker(from: anchor) }

        ocrLatex.transModeSegment = addSegmentRow(
            L("截图翻译展示方式"), row: 3, width: segW, items: [L("原位译文"), L("双栏面板")],
            tip: L("原位译文：在截图选区内直接悬浮替换译文；双栏面板：打开双栏流式翻译对照窗（按住 ⌥ 点击可临时切换）。只对截图时生效，翻译贴图和长截图总是打开双栏面板"),
            in: trCard
        ) { [weak self] idx in
            self?.onAppConfigMutated? { $0.translateAutoOpenDualPane = (idx == 1) }
        }

        // 划词与文本翻译偏好（并入翻译卡片，保持「翻译 / OCR / LaTeX」三卡片对齐）
        ocrLatex.textPlacementSegment = addSegmentRow(
            L("翻译窗口显示位置"), row: 4, width: segW, items: TextTranslateWindowPlacement.allCases.map(\.title),
            tip: L("跟随鼠标：在划词或光标附近弹出；固定位置：默认在屏幕中央显示，拖动或调宽后自动记忆位置，跨屏时自动居中到当前屏"),
            in: trCard
        ) { [weak self] idx in
            let all = TextTranslateWindowPlacement.allCases
            guard all.indices.contains(idx) else { return }
            self?.onAppConfigMutated? { $0.textTranslatePlacement = all[idx] }
        }

        // 2) 划词（划词工具条、位置、收起小图标、动作条自定义、搜索引擎、断行合并与系统词典，顶栏右侧直达划词快捷键）
        let (selHdr, selCard) = addDynamicSectionCard(title: L("划词"), rows: 7, cardX: cardX, cardW: cardW, headerX: headerX, in: content)
        ocrLatex.selectionHeaderLabel = selHdr; ocrLatex.selectionCard = selCard

        let hkBtn = GeekButton(title: L("绑定快捷键 ›"), style: .ghost)
        hkBtn.toolTip = L("在任意应用中选中文字后按此快捷键直接划词翻译，未选中则打开输入翻译小窗（点击前往「快捷键」修改）")
        hkBtn.autoresizingMask = [.minXMargin]
        hkBtn.onClick = { [weak self] in self?.revealGlobalShortcuts(.textTranslate, .translateReplace) }
        content.addSubview(hkBtn); ocrLatex.textTransHotKeyBtn = hkBtn

        ocrLatex.selectionBubbleSwitch = addSwitchRow(
            L("选中文字后显示划词工具条"), row: 0, isOn: true,
            tip: L("在其他应用中拖选或双击文字后，光标旁显示划词工具条。连按两次 Control 可用键盘操作，右键可自定义或关闭。需要「辅助功能」权限。"),
            in: selCard
        ) { [weak self] on in
            self?.onAppConfigMutated? { $0.selectionBubbleEnabled = on }
            self?.relayoutOCRLatexCards()
        }

        // 动态权限轻提醒（仅开启划词工具条且未授「辅助功能」权限时展开）
        let axRow = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: cardW, height: 40))
        axRow.autoresizingMask = [.width]
        let axDiv = GeekSurfaceView(frame: NSRect(x: insetX, y: 0, width: cardW - insetX * 2, height: 1), fill: GeekTheme.divider)
        axDiv.autoresizingMask = [.width]
        axRow.addSubview(axDiv)
        let axBtn = GeekButton(title: L("前往开启"), style: .accent)
        let axBtnW = axBtn.widthFitting(atLeast: 84)
        axBtn.frame = NSRect(x: cardW - insetX - axBtnW, y: 6, width: axBtnW, height: 28)
        axBtn.autoresizingMask = [.minXMargin]
        axBtn.onClick = { [weak self] in self?.onOpenPermissionGuide?(.accessibility) }
        axRow.addSubview(axBtn)
        let axDot = GeekDotLabel.makeStaticRow(
            frame: NSRect(x: insetX, y: 0, width: axBtn.frame.minX - insetX - 10, height: 40),
            dotColor: GeekTheme.amber,
            text: L("自动划词取词与划词工具条需要「辅助功能」权限")
        )
        axDot.autoresizingMask = [.width]
        axRow.addSubview(axDot)
        selCard.addSubview(axRow); ocrLatex.selectionAXHintRow = axRow

        // 划词工具条默认收起形态与位置（上方 / 下方）
        (ocrLatex.selectionCompactRow, ocrLatex.selectionCompactSwitch) = addDynSwitchRow(
            L("折叠为小图标"), cardW: cardW,
            tip: L("划选后先在光标旁浮出小图标，鼠标移上去再展开全部动作"),
            in: selCard, onToggle: bindBoolConfig(\.selectionBubbleCompactIcon)
        )

        let posTip = L("上方：默认显示在上方，多行向下拖选时贴近松手端；下方：优先显示在选区下方，避开 PopClip 与顶部格式栏")
        let posRow = makeOCRLatexDynRow(L("划词工具条位置"), cardW: cardW, in: selCard, tip: posTip)
        let posSeg = GeekSegmentControl(items: SelectionBubblePlacementMode.allCases.map(\.title), selectedIndex: 0)
        posSeg.frame = NSRect(x: segX, y: ctrlY, width: segW, height: ctrlH)
        posSeg.autoresizingMask = [.minXMargin]
        posSeg.toolTip = posTip
        posSeg.onSelect = { [weak self] idx in
            let all = SelectionBubblePlacementMode.allCases
            guard all.indices.contains(idx) else { return }
            self?.onAppConfigMutated? { $0.selectionBubblePlacement = all[idx] }
        }
        posRow.addSubview(posSeg)
        ocrLatex.selectionPlacementRow = posRow; ocrLatex.selectionPlacementSegment = posSeg

        // 划词动作自定义（左侧淡灰摘要 + 右侧固定「自定义…」按钮，彻底避免增减项时宽度跳动）
        let actTip = L("勾选划词按钮并拖动排序。选中网址或文件路径时才会显示对应按钮。")
        let actRow = makeOCRLatexDynRow(L("划词工具条动作"), cardW: cardW, in: selCard, tip: actTip)
        let actBtn = GeekButton(title: L("自定义…"), style: .subtle)
        let actBtnW = actBtn.widthFitting(atLeast: 72)
        actBtn.frame = NSRect(x: cardW - insetX - actBtnW, y: ctrlY, width: actBtnW, height: ctrlH)
        actBtn.autoresizingMask = [.minXMargin]
        actBtn.toolTip = actTip
        actBtn.onClick = { [weak self, weak actBtn] in
            guard let actBtn else { return }
            self?.presentSelectionActionsPopover(anchoredTo: actBtn)
        }
        actRow.addSubview(actBtn)
        let actLabelRight = actRow.subviews.compactMap { $0 as? NSTextField }.first?.frame.maxX ?? 160
        let actSummaryX = actLabelRight + 12
        let actSummary = NSTextField.msnipLabel("", size: 12.2, color: GeekTheme.inkSecondary, truncate: .byTruncatingTail)
        actSummary.alignment = .right
        actSummary.autoresizingMask = [.width]
        actSummary.toolTip = actTip
        GeekTheme.placeCentered(actSummary, x: actSummaryX, width: max(40, actBtn.frame.minX - 10 - actSummaryX), centerY: rowH * 0.5)
        actRow.addSubview(actSummary)
        ocrLatex.selectionActionsRow = actRow; ocrLatex.selectionActionsSummary = actSummary; ocrLatex.selectionActionsBtn = actBtn

        // 划词搜索引擎（仅启用「搜索」动作时显示）
        let searchTip = L("点击「搜索」时，MSnip 将选中文字合并成一行，取前 300 个字符，通过默认浏览器发送给所选搜索引擎。")
        let searchRow = makeOCRLatexDynRow(L("划词搜索引擎"), cardW: cardW, in: selCard, tip: searchTip)
        let searchSeg = GeekSegmentControl(items: SelectionSearchEngine.allCases.map(\.title), selectedIndex: 0)
        searchSeg.frame = NSRect(x: segX, y: ctrlY, width: segW, height: ctrlH)
        searchSeg.autoresizingMask = [.minXMargin]
        searchSeg.toolTip = searchTip
        searchSeg.onSelect = { [weak self] idx in
            let all = SelectionSearchEngine.allCases
            guard all.indices.contains(idx) else { return }
            self?.onAppConfigMutated? { $0.selectionSearchEngine = all[idx] }
        }
        searchRow.addSubview(searchSeg)
        ocrLatex.selectionSearchRow = searchRow; ocrLatex.selectionSearchSegment = searchSeg

        (ocrLatex.textAutoMergeRow, ocrLatex.textAutoMergeSwitch) = addDynSwitchRow(
            L("划词时自动合并断行"), cardW: cardW, isOn: draft.autoMergeLineBreaks,
            tip: L("从 PDF、论文或终端划词取词时，自动将多行硬换行合并成连贯段落后再翻译（小窗内可随时点「合并断行」还原）"),
            in: selCard
        ) { [weak self] on in self?.draft.autoMergeLineBreaks = on; self?.persistDraft() }

        (ocrLatex.textDictRow, ocrLatex.textDictSwitch) = addDynSwitchRow(
            L("查词自动显示系统词典"), cardW: cardW,
            tip: L("选中或输入 1–3 个词时，在译文上方同步展示 macOS 内建词典音标与释义"),
            in: selCard, onToggle: bindBoolConfig(\.textTranslateShowDictionary)
        )
        refreshSelectionBarControls(with: appConfigProvider?() ?? AppConfig())
    }

    private func translationProviderSymbol(_ kind: TranslationProviderKind) -> String {
        switch kind {
        case .appleNative:   return "apple.logo"
        case .googleFree:    return "globe"
        case .customWebhook: return "network"
        default:             return kind.isLLMProtocol ? "cpu" : "cloud"
        }
    }

    private func translationProviderSubtitle(_ prof: TranslationProviderProfile) -> String? {
        switch prof.kind {
        case .appleNative: return L("免费离线")
        case .googleFree:  return L("免 Key")
        default:
            if !prof.isConfiguredReady { return L("待填写密钥") }
            if prof.kind.isLLMProtocol {
                let m = prof.model.trimmingCharacters(in: .whitespacesAndNewlines)
                return m.isEmpty ? nil : m
            }
            return L("云翻译")
        }
    }

    func refreshTranslationEnginePill() {
        guard let pill = ocrLatex.transEnginePill else { return }
        let enabled = draft.profiles.filter(\.isEnabled)
        ocrLatex.translationProfiles = enabled
        let active = draft.activeProfileID.flatMap { aid in enabled.first { $0.id == aid } } ?? enabled.first
        if let active {
            pill.symbolName = translationProviderSymbol(active.kind)
            pill.customDisplayTitle = active.displayName
        } else {
            pill.symbolName = "cpu"
            pill.customDisplayTitle = L("暂无可用服务")
        }
    }

    func selectTranslationEngine(profileID pickedID: UUID) {
        let prevOCRProf = resolvedVisionProfileID(for: .ocr)
        let prevLatexProf = resolvedVisionProfileID(for: .latex)
        draft.activeProfileID = pickedID
        if let row = draft.profiles.firstIndex(where: { $0.id == pickedID }) {
            // 「模型与服务」页按需构建，没打开过时服务列表还不存在：只记下选中行，打开该页时按它显示
            if let table = tableView {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            } else {
                selectedIndex = row
            }
        }
        persistDraft()
        if ocrLatex.hasLoadedConfigs {
            if ocrLatex.ocrConfig.engineKind == .visionLLM {
                clearIncompatibleVisionOverrideIfNeeded(for: .ocr, previousProfileID: prevOCRProf)
            }
            if ocrLatex.latexConfig.engineKind == .autoVisionLLM {
                clearIncompatibleVisionOverrideIfNeeded(for: .latex, previousProfileID: prevLatexProf)
            }
            saveOCRAndLatexConfigs()
        }
        refreshTranslationEnginePill()
        syncOCRLatexEnginePills()
    }

    func presentTranslationEngineMenu(anchoredTo anchor: NSView) {
        let enabled = draft.profiles.filter(\.isEnabled)
        ocrLatex.translationProfiles = enabled
        let activeID = draft.activeProfileID.flatMap { aid in enabled.first { $0.id == aid }?.id } ?? enabled.first?.id

        let builtins = enabled.filter { $0.kind == .appleNative || $0.kind == .googleFree }
        let llms = enabled.filter { $0.kind.isLLMProtocol }
        let clouds = enabled.filter { $0.kind != .appleNative && $0.kind != .googleFree && !$0.kind.isLLMProtocol }

        var items: [MSnipOptionItem] = []
        func appendGroup(_ headerID: String, title: String, list: [TranslationProviderProfile]) {
            guard !list.isEmpty else { return }
            items.append(MSnipOptionItem(id: headerID, title: title, isSectionHeader: true))
            for prof in list {
                items.append(MSnipOptionItem(
                    id: "tr:\(prof.id.uuidString)",
                    title: prof.displayName,
                    subtitle: translationProviderSubtitle(prof),
                    symbol: translationProviderSymbol(prof.kind),
                    isSelected: prof.id == activeID
                ))
            }
        }
        appendGroup("sec:builtin", title: L("内置与免 Key"), list: builtins)
        appendGroup("sec:llm", title: L("AI 大模型"), list: llms)
        appendGroup("sec:cloud", title: L("专用翻译接口"), list: clouds)
        if items.isEmpty {
            items.append(MSnipOptionItem(id: "action:manage", title: L("暂无可用服务"), symbol: "plus.circle"))
        }

        MSnipOptionPopover.shared.showSingleSelect(
            anchoredTo: anchor, dark: GeekTheme.isDark, items: items,
            footer: MSnipOptionFooterAction(title: L("管理「模型与服务」…"), symbol: "slider.horizontal.3") { [weak self] in
                self?.switchTab(.translation)
            },
            minWidth: max(300, anchor.bounds.width), maxWidth: 420, maxListHeight: 400
        ) { [weak self] _, picked in
            guard let self else { return }
            if picked.id == "action:manage" { self.switchTab(.translation); return }
            if picked.id.hasPrefix("tr:"), let uuid = UUID(uuidString: String(picked.id.dropFirst(3))) {
                self.selectTranslationEngine(profileID: uuid)
                GeekAccessibility.announceValueChange(anchor)
            }
        }
    }

    func refreshTextTranslateHotKeyBadge() {
        guard let btn = ocrLatex.textTransHotKeyBtn, let card = ocrLatex.selectionCard ?? ocrLatex.transCard else { return }
        let cfg = appConfigProvider?() ?? AppConfig()
        let combo = cfg.hotKeysEnabled ? cfg.activeCombo(for: .textTranslate)?.displayString : nil
        btn.title = combo.map { L("划词快捷键 · %@ ›", $0) } ?? L("绑定快捷键 ›")
        let btnW = btn.widthFitting(atLeast: 96)
        btn.frame.size = NSSize(width: btnW, height: 24)
        btn.frame.origin.x = card.frame.maxX - 16 - btnW
    }

    func refreshSelectionBarControls(with cfg: AppConfig) {
        let actions = SelectionActionKind.sanitized(cfg.selectionBubbleActions)
        let primary = actions.filter { !$0.isContextOnly }
        let preview = primary.isEmpty ? actions : primary
        let summary = actions.count <= 3
            ? actions.map(\.title).joined(separator: " · ")
            : L("%@ 等 %@ 项", preview.prefix(2).map(\.title).joined(separator: " · "), actions.count)
        ocrLatex.selectionActionsSummary?.stringValue = summary
        ocrLatex.selectionActionsBtn?.setAccessibilityValue(summary)
        if let idx = SelectionBubblePlacementMode.allCases.firstIndex(of: cfg.selectionBubblePlacement) {
            ocrLatex.selectionPlacementSegment?.selectedIndex = idx
        }
        ocrLatex.selectionCompactSwitch?.isOn = cfg.selectionBubbleCompactIcon
        if let idx = SelectionSearchEngine.allCases.firstIndex(of: cfg.selectionSearchEngine) {
            ocrLatex.selectionSearchSegment?.selectedIndex = idx
        }
    }

    func presentSelectionActionsPopover(anchoredTo anchor: NSView) {
        // 只有十个动作，直接沿用配置里的有序列表，避免每次刷新构建一份哈希表。
        let currentState: () -> (order: [SelectionActionKind], enabled: [SelectionActionKind]) = { [weak self] in
            let cfg = self?.appConfigProvider?() ?? AppConfig()
            let active = SelectionActionKind.sanitized(cfg.selectionBubbleActions)
            let order = SelectionActionKind.fullOrder(cfg.selectionBubbleActionOrder.isEmpty ? active : cfg.selectionBubbleActionOrder)
            return (order, active)
        }
        let commitState: ([SelectionActionKind], [SelectionActionKind], Bool) -> Void = { [weak self, weak anchor] order, enabled, announce in
            guard let self else { return }
            let full = SelectionActionKind.fullOrder(order)
            let active = SelectionActionKind.sanitized(full.filter { enabled.contains($0) })
            self.onAppConfigMutated? {
                $0.selectionBubbleActionOrder = full
                $0.selectionBubbleActions = active
            }
            let updated = self.appConfigProvider?() ?? AppConfig()
            self.refreshSelectionBarControls(with: updated)
            if announce {
                self.relayoutOCRLatexCards()
                if let anchor { GeekAccessibility.announceValueChange(anchor) }
            }
        }
        let makeItems: () -> [MSnipOptionItem] = {
            let state = currentState()
            return state.order.map { kind in
                MSnipOptionItem(
                    id: kind.rawValue,
                    title: kind.title,
                    subtitle: kind.subtitle,
                    symbol: kind.symbolName,
                    isSelected: state.enabled.contains(kind)
                )
            }
        }
        MSnipOptionPopover.shared.showMultiSelect(
            anchoredTo: anchor,
            dark: GeekTheme.isDark,
            headerTitle: L("划词工具条动作"),
            headerSubtitle: L("勾选按钮并拖动或 ⌥↑/↓ 排序（至少留 1 项）"),
            reordersAllItems: true,
            itemsProvider: makeItems,
            minWidth: 316,
            maxWidth: 380,
            onReorder: { fromIdx, toIdx in
                var (order, enabled) = currentState()
                guard order.indices.contains(fromIdx), order.indices.contains(toIdx), fromIdx != toIdx else { return }
                let moved = order.remove(at: fromIdx)
                order.insert(moved, at: toIdx)
                commitState(order, enabled, false)
            },
            onBatchToggle: { pickedItems, targetSelected in
                var (order, enabled) = currentState()
                let before = enabled.count
                for item in pickedItems {
                    guard let kind = SelectionActionKind(rawValue: item.id) else { continue }
                    if targetSelected {
                        if !enabled.contains(kind) { enabled.append(kind) }
                    } else if let idx = enabled.firstIndex(of: kind) {
                        guard enabled.count > 1 else { break }
                        enabled.remove(at: idx)
                    }
                }
                guard enabled.count != before else { return }
                commitState(order, enabled, true)
            },
            onToggle: { _, picked in
                guard let kind = SelectionActionKind(rawValue: picked.id) else { return }
                var (order, enabled) = currentState()
                if let idx = enabled.firstIndex(of: kind) {
                    guard enabled.count > 1 else { NSSound.beep(); return }
                    enabled.remove(at: idx)
                } else {
                    enabled.append(kind)
                }
                commitState(order, enabled, true)
            }
        )
    }

    func layoutTranslateSection(topY startY: CGFloat) -> CGFloat {
        guard let trCard = ocrLatex.transCard, let selCard = ocrLatex.selectionCard else { return startY }
        if let hdr = ocrLatex.transHeaderLabel {
            GeekTheme.placeCentered(hdr, x: trCard.frame.minX + 16, width: 180, centerY: startY + 8.0)
        }
        trCard.frame.origin.y = startY + 24
        trCard.frame.size.height = 44 * 5

        let selHeaderY = trCard.frame.maxY + 20
        if let hdr = ocrLatex.selectionHeaderLabel {
            GeekTheme.placeCentered(hdr, x: selCard.frame.minX + 16, width: 180, centerY: selHeaderY + 8.0)
        }
        if let btn = ocrLatex.textTransHotKeyBtn {
            refreshTextTranslateHotKeyBadge()
            btn.frame.origin.y = selHeaderY - 4
        }
        selCard.frame.origin.y = selHeaderY + 24

        let bubbleOn = (ocrLatex.selectionBubbleSwitch?.isOn == true)
        let showAXHint = bubbleOn && !AXIsProcessTrusted()
        let actions = SelectionActionKind.sanitized((appConfigProvider?() ?? AppConfig()).selectionBubbleActions)
        let showSearch = bubbleOn && actions.contains(.search)
        let rows: [(GeekFlippedView?, Bool)] = [
            (ocrLatex.selectionAXHintRow, showAXHint),
            (ocrLatex.selectionCompactRow, bubbleOn),
            (ocrLatex.selectionPlacementRow, bubbleOn),
            (ocrLatex.selectionActionsRow, bubbleOn),
            (ocrLatex.selectionSearchRow, showSearch),
            (ocrLatex.textAutoMergeRow, true),
            (ocrLatex.textDictRow, true)
        ]
        var y: CGFloat = 44
        for (row, vis) in rows {
            row?.isHidden = !vis
            if vis, let r = row { r.frame.origin.y = y; y += r.frame.height }
        }
        selCard.frame.size.height = y
        return selCard.frame.maxY
    }

    /// 右键划词工具条点「自定义动作条…」时直达「识字与翻译」页并滚至「划词」卡片
    func revealSelectionSettingsSection() {
        show(tab: .ocrAndLatex)
        if let selCard = ocrLatex.selectionCard {
            ocrLatex.scrollView?.documentView?.scrollToVisible(selCard.frame.insetBy(dx: 0, dy: -28))
        }
    }
}

import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 统一选项条目模型（供单选下拉、多选对照清单、历史记录与模型列表共用）
struct MSnipOptionItem {
    let id: String
    let title: String
    let subtitle: String?
    let symbol: String?
    let isSelected: Bool
    let isEnabled: Bool
    let isSectionHeader: Bool

    init(
        id: String,
        title: String,
        subtitle: String? = nil,
        symbol: String? = nil,
        isSelected: Bool = false,
        isEnabled: Bool = true,
        isSectionHeader: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.isSelected = isSelected
        self.isEnabled = isSectionHeader ? false : isEnabled
        self.isSectionHeader = isSectionHeader
    }
}

/// 弹窗底部固定动作条（如「切回单引擎模式」「清空翻译历史」，也可作为同高度静态提示）
struct MSnipOptionFooterAction {
    let title: String
    let symbol: String?
    let isDestructive: Bool
    let isEnabled: Bool
    let onAction: () -> Void

    init(
        title: String,
        symbol: String? = nil,
        isDestructive: Bool = false,
        isEnabled: Bool = true,
        onAction: @escaping () -> Void = {}
    ) {
        self.title = title
        self.symbol = symbol
        self.isDestructive = isDestructive
        self.isEnabled = isEnabled
        self.onAction = onAction
    }
}

/// 全软件统一的现代下拉选择器弹窗（与 `LanguagePickerPopover` / `ProviderAddAndPresetPopover` 视觉一致）
/// - 支持单选下拉（引擎 / 导出格式 / 历史 / 模型列表）与常驻多选清单（多引擎并行对照）；
/// - 尺寸在弹出前一次性锁定，多选勾选与搜索过滤绝不改变 `popover.contentSize`，避免 AppKit 实时动画错位；
/// - 自动跟随浅色 / 深色主题，支持键盘 `↑ / ↓ / ↩ / Esc`，关窗即清空内容与回调，保持零内存驻留。
@MainActor
final class MSnipOptionPopover: NSObject, NSPopoverDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    static let shared = MSnipOptionPopover()

    private let popover = NSPopover()

    #if DEBUG
    /// 仅 Debug 离屏渲染：已构建好的弹窗内容视图
    var debugContentView: NSView? { popover.contentViewController?.view }
    #endif

    private var isDark = true
    private var isMultiSelect = false
    private var reordersAllItems = false
    private var showLeadingGutter = true
    private var maxSelectionCount: Int?
    private var headerTitle: String?
    private var headerSubtitle: String?
    private var emptyMessage: String = L("暂无可用选项")
    private var isSearchable = false
    private var searchPlaceholder: String = L("搜索…")
    private var popoverWidth: CGFloat = 220
    private var fixedListHeight: CGFloat = 60
    private var maxListHeight: CGFloat = 288
    private var hasFooterSlot = false

    private var allItems: [MSnipOptionItem] = []
    private var filteredIndices: [Int] = []
    private var highlightedRow: Int = -1
    private var multiSelectAnchor: MultiSelectRangePlanner.Anchor?

    private var itemsProvider: (() -> [MSnipOptionItem])?
    private var footerProvider: (() -> MSnipOptionFooterAction?)?
    private var currentFooter: MSnipOptionFooterAction?
    private var onSelectSingle: ((Int, MSnipOptionItem) -> Void)?
    private var onToggleMulti: ((Int, MSnipOptionItem) -> Void)?
    private var onBatchToggleMulti: (([MSnipOptionItem], Bool) -> Void)?
    private var onReorderMulti: ((Int, Int) -> Void)?
    private var onDidClose: (() -> Void)?

    private var headerBadgeLabel: NSTextField?
    private var searchField: NSTextField?
    private var tableView: OptionPopoverTableView?
    private var emptyLabel: NSTextField?
    private var footerRowView: GeekCustomDrawView?

    private var isClosing = false

    /// 每次弹出加一；关闭回调只清理同一次弹出的状态，不能把紧接着弹出的新菜单清空

    private var presentGeneration = 0

    private var closingGeneration = -1
    private var currentAnchorID: ObjectIdentifier?
    private var lastClosedAnchorID: ObjectIdentifier?
    private var lastClosedUptime: TimeInterval = 0

    private override init() {
        super.init()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
    }

    var isShown: Bool { popover.isShown }
    var isActive: Bool { popover.isShown && !isClosing }
    var window: NSWindow? { popover.contentViewController?.view.window }
    private var compactAnchor: NSRect?
    private var listInset: CGFloat { compactAnchor == nil ? 5 : 4 }

    func closeIfShown() {
        if popover.isShown { popover.performClose(nil) }
    }

    /// 截图前同步收起划词候选，不干扰此后由设置等其他窗口打开的列表。
    func closeIfAnchored(to anchor: NSView) {
        if currentAnchorID == ObjectIdentifier(anchor), popover.isShown { closeImmediately() }
    }

    /// 弹出单选下拉列表（点击即选中并无闪烁收起）
    @inline(never)
    func showSingleSelect(
        anchoredTo anchor: NSView,
        preferredEdge: NSRectEdge = .maxY,
        dark: Bool,
        headerTitle: String? = nil,
        headerSubtitle: String? = nil,
        items: [MSnipOptionItem],
        emptyMessage: String? = nil,
        searchable: Bool = false,
        searchPlaceholder: String? = nil,
        footer: MSnipOptionFooterAction? = nil,
        minWidth: CGFloat? = nil,
        maxWidth: CGFloat = 340,
        maxListHeight: CGFloat? = nil,
        animates: Bool = true,
        compactAnchor: NSRect? = nil,
        onDidClose: (() -> Void)? = nil,
        onSelect: @escaping (Int, MSnipOptionItem) -> Void
    ) {
        if shouldConsumeToggleBounce(for: anchor) { return }
        resetState()
        self.isDark = dark
        self.isMultiSelect = false
        self.compactAnchor = compactAnchor
        self.reordersAllItems = false
        self.maxSelectionCount = nil
        self.headerTitle = headerTitle
        self.headerSubtitle = headerSubtitle
        self.emptyMessage = emptyMessage ?? L("暂无可用选项")
        self.isSearchable = searchable
        self.searchPlaceholder = searchPlaceholder ?? L("搜索…")
        self.allItems = items
        self.showLeadingGutter = items.contains { $0.isSelected || $0.symbol != nil }
        self.currentFooter = footer
        self.hasFooterSlot = (footer != nil)
        self.onSelectSingle = onSelect
        self.onDidClose = onDidClose
        self.maxListHeight = maxListHeight ?? (searchable ? 260 : 288)
        present(anchoredTo: anchor, preferredEdge: preferredEdge, minWidth: minWidth, maxWidth: maxWidth, animates: animates)
    }

    /// 弹出多选对照清单（点击行实时切换勾选，支持 `⇧ + 点击` / `⇧ + ↑↓` 范围快选、`⌘A` 全选/收起，以及拖动或 `⌥↑ / ⌥↓` 排序）
    @inline(never)
    func showMultiSelect(
        anchoredTo anchor: NSView,
        preferredEdge: NSRectEdge = .maxY,
        dark: Bool,
        headerTitle: String,
        headerSubtitle: String? = nil,
        maxSelection: Int? = nil,
        reordersAllItems: Bool = false,
        itemsProvider: @escaping () -> [MSnipOptionItem],
        footerProvider: (() -> MSnipOptionFooterAction?)? = nil,
        minWidth: CGFloat = 256,
        maxWidth: CGFloat = 330,
        onDidClose: (() -> Void)? = nil,
        onReorder: ((Int, Int) -> Void)? = nil,
        onBatchToggle: (([MSnipOptionItem], Bool) -> Void)? = nil,
        onToggle: @escaping (Int, MSnipOptionItem) -> Void
    ) {
        if shouldConsumeToggleBounce(for: anchor) { return }
        resetState()
        self.itemsProvider = itemsProvider
        self.footerProvider = footerProvider
        self.onToggleMulti = onToggle
        self.onBatchToggleMulti = onBatchToggle
        self.onReorderMulti = onReorder
        self.onDidClose = onDidClose
        presentMultiSelect(
            anchoredTo: anchor, preferredEdge: preferredEdge, dark: dark,
            headerTitle: headerTitle, headerSubtitle: headerSubtitle,
            maxSelection: maxSelection, reordersAllItems: reordersAllItems,
            minWidth: minWidth, maxWidth: maxWidth
        )
    }

    @inline(never)
    private func presentMultiSelect(
        anchoredTo anchor: NSView, preferredEdge: NSRectEdge, dark: Bool,
        headerTitle: String, headerSubtitle: String?, maxSelection: Int?,
        reordersAllItems: Bool, minWidth: CGFloat, maxWidth: CGFloat
    ) {
        isDark = dark; isMultiSelect = true; self.reordersAllItems = reordersAllItems
        showLeadingGutter = true; maxSelectionCount = maxSelection
        self.headerTitle = headerTitle; self.headerSubtitle = headerSubtitle
        emptyMessage = L("暂无可用选项"); isSearchable = false
        allItems = itemsProvider?() ?? []; currentFooter = footerProvider?()
        hasFooterSlot = (footerProvider != nil); maxListHeight = 310
        present(anchoredTo: anchor, preferredEdge: preferredEdge, minWidth: minWidth, maxWidth: maxWidth)
    }

    private var reorderableSelectedCount: Int {
        guard isMultiSelect, onReorderMulti != nil else { return 0 }
        if reordersAllItems {
            let n = allItems.prefix(while: { $0.isEnabled && !$0.isSectionHeader }).count
            return n >= 2 ? n : 0
        }
        var n = 0
        for item in allItems {
            if item.isSelected { n += 1 } else { break }
        }
        return n >= 2 ? n : 0
    }

    private func shouldConsumeToggleBounce(for anchor: NSView) -> Bool {
        let aid = ObjectIdentifier(anchor)
        if popover.isShown {
            let same = (currentAnchorID == aid)
            if same {
                popover.performClose(nil)
            } else {
                // 换到另一个下拉：立即关闭（不播动画），旧菜单的清理在新内容装上之前完成
                let animates = popover.animates
                popover.animates = false
                popover.close()
                popover.animates = animates
            }
            return same
        }
        if lastClosedAnchorID == aid, ProcessInfo.processInfo.systemUptime - lastClosedUptime < 0.18 {
            lastClosedAnchorID = nil
            return true
        }
        return false
    }

    private var headerAreaHeight: CGFloat {
        guard let t = headerTitle, !t.isEmpty else { return 0 }
        return (headerSubtitle?.isEmpty == false ? 44 : 30) + 1
    }

    private var listTopY: CGFloat {
        headerAreaHeight + (isSearchable ? 44 : listInset)
    }

    private func present(anchoredTo anchor: NSView, preferredEdge: NSRectEdge, minWidth: CGFloat?, maxWidth: CGFloat, animates: Bool = true) {
        presentGeneration &+= 1
        popover.animates = animates
        let baseMinW = minWidth ?? max(168, min(anchor.bounds.width, maxWidth))
        popoverWidth = computeIdealWidth(minWidth: baseMinW, maxWidth: maxWidth)
        filteredIndices = Array(allItems.indices)
        highlightedRow = -1

        let rawListH: CGFloat = compactAnchor != nil ? CGFloat(allItems.count * 24) :
            (allItems.isEmpty ? 42 : allItems.reduce(0) { $0 + ($1.isSectionHeader ? 25 : 31) })
        fixedListHeight = isSearchable
            ? min(max(rawListH, 124), maxListHeight)
            : min(rawListH, maxListHeight)
        let totalH: CGFloat = hasFooterSlot
            ? (listTopY + fixedListHeight + 4 + 36)
            : (listTopY + fixedListHeight + listInset)

        let vc = NSViewController()
        let root = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: popoverWidth, height: totalH))
        root.autoresizesSubviews = false
        root.wantsLayer = true
        root.layer?.backgroundColor = GeekTheme.usesGlassSurface
            ? NSColor.clear.cgColor
            : ResultTheme.cgColor(isDark ? GeekTheme.cardBg : MSnipUITheme.cardSolid, dark: isDark)
        vc.view = root

        buildContent(in: root)
        refreshDynamicContent()

        popover.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        popover.contentSize = NSSize(width: popoverWidth, height: totalH)
        popover.contentViewController = vc
        isClosing = false
        currentAnchorID = ObjectIdentifier(anchor)

        #if DEBUG
        if DebugSettingsSnapshot.suppressPopoverPresentation { return }
        #endif
        guard anchor.window != nil else { return }
        // 给翻转坐标按钮底部留 2pt 呼吸空隙，避免弹窗顶边贴压按钮边框或上方标题行
        var anchorRect = compactAnchor ?? anchor.bounds
        if anchor.isFlipped && preferredEdge == .maxY {
            anchorRect.size.height += 2
        }
        popover.show(relativeTo: anchorRect, of: anchor, preferredEdge: preferredEdge)
        if let sf = searchField {
            sf.window?.makeFirstResponder(sf)
        } else if let tv = tableView {
            tv.window?.makeFirstResponder(tv)
        }
    }

    private func computeIdealWidth(minWidth: CGFloat, maxWidth: CGFloat) -> CGFloat {
        let titleFont = compactAnchor == nil ? NSFont.systemFont(ofSize: 12.5, weight: .semibold) : OptionRowView.compactFont
        let subFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        let leadW: CGFloat = showLeadingGutter ? 34 : 16
        var needed = minWidth

        if let ht = headerTitle, !ht.isEmpty {
            let badgeSpace: CGFloat = (isMultiSelect && maxSelectionCount != nil) ? 46 : 0
            needed = max(needed, GeekTheme.measureTextWidth(ht, font: .systemFont(ofSize: 12.0, weight: .semibold)) + 28 + badgeSpace)
        }
        if let hs = headerSubtitle, !hs.isEmpty {
            needed = max(needed, GeekTheme.measureTextWidth(hs, font: subFont) + 28)
        }
        for item in allItems {
            if item.isSectionHeader {
                needed = max(needed, 28 + GeekTheme.measureTextWidth(item.title, font: .systemFont(ofSize: 10.5, weight: .semibold)))
                continue
            }
            var rowW = (compactAnchor == nil ? leadW + 20 : 40) + GeekTheme.measureTextWidth(item.title, font: titleFont)
            if onReorderMulti != nil { rowW += OptionRowView.gripWidth }
            if let sub = item.subtitle, !sub.isEmpty {
                rowW += 18 + GeekTheme.measureTextWidth(sub, font: subFont)
            }
            needed = max(needed, rowW)
        }
        if let footer = currentFooter {
            needed = max(needed, 34 + GeekTheme.measureTextWidth(footer.title, font: .systemFont(ofSize: 12.0, weight: .medium)) + 18)
        }
        return min(maxWidth, ceil(needed))
    }

    private func buildContent(in root: GeekFlippedView) {
        let W = popoverWidth
        let dividerCG = ResultTheme.cgColor(isDark ? GeekTheme.divider : MSnipUITheme.borderHairline, dark: isDark)

        // 1) 可选头部（标题 + 多选计数徽章 + 说明副标题）
        if let title = headerTitle, !title.isEmpty {
            let hasSub = (headerSubtitle?.isEmpty == false)
            let headerH: CGFloat = hasSub ? 44 : 30

            let tLbl = NSTextField.msnipLabel(title, size: 12.0, weight: .semibold, color: isDark ? GeekTheme.inkPrimary : MSnipUITheme.inkPrimary, truncate: .byTruncatingTail)
            let badgeW: CGFloat = (isMultiSelect && maxSelectionCount != nil) ? 40 : 0
            GeekTheme.placeCentered(tLbl, x: 12, width: W - 24 - badgeW, centerY: hasSub ? 15.5 : headerH * 0.5)
            root.addSubview(tLbl)

            if isMultiSelect, maxSelectionCount != nil {
                let badge = NSTextField.msnipLabel(size: 11.0, weight: .semibold, color: isDark ? GeekTheme.inkPrimary : MSnipUITheme.inkPrimary, align: .right, mono: true)
                GeekTheme.placeCentered(badge, x: W - 50, width: 38, centerY: hasSub ? 15.5 : headerH * 0.5)
                root.addSubview(badge)
                headerBadgeLabel = badge
            }

            if let sub = headerSubtitle, !sub.isEmpty {
                let ink = onReorderMulti != nil
                    ? (isDark ? GeekTheme.inkSecondary : MSnipUITheme.inkSecondary)
                    : (isDark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted)
                let sLbl = NSTextField.msnipLabel(sub, size: 10.5, color: ink, truncate: .byTruncatingTail)
                GeekTheme.placeCentered(sLbl, x: 12, width: W - 24, centerY: 32.0)
                root.addSubview(sLbl)
            }

            let div = NSView(frame: NSRect(x: 0, y: headerH, width: W, height: 1))
            div.wantsLayer = true
            div.layer?.backgroundColor = dividerCG
            root.addSubview(div)
        }

        // 2) 可选搜索框（用于拉取到的模型列表等长列表）
        if isSearchable {
            let searchY = headerAreaHeight + 8
            let box = GeekFlippedView(frame: NSRect(x: 10, y: searchY, width: W - 20, height: 30))
            box.styleRoundedLayer(
                radius: 7.5,
                fill: ResultTheme.cgColor(isDark ? GeekTheme.inputBg : MSnipUITheme.subtleFill, dark: isDark),
                border: ResultTheme.cgColor(isDark ? GeekTheme.borderStrong : MSnipUITheme.borderStrong, dark: isDark)
            )
            root.addSubview(box)

            let icon = GeekCustomDrawView.symbol(
                "magnifyingglass", pointSize: 12.0, alpha: 0.88,
                tint: isDark ? GeekTheme.inkSecondary : MSnipUITheme.inkSecondary,
                frame: NSRect(x: 8, y: 0, width: 15, height: 30)
            )
            box.addSubview(icon)

            let sf = NSTextField()
            sf.isBordered = false
            sf.drawsBackground = false
            sf.focusRingType = .none
            let sfFont = NSFont.systemFont(ofSize: 12.5, weight: .regular)
            sf.font = sfFont
            sf.textColor = isDark ? GeekTheme.inkPrimary : MSnipUITheme.inkPrimary
            sf.placeholderAttributedString = NSAttributedString(
                string: searchPlaceholder,
                attributes: [.font: sfFont, .foregroundColor: isDark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted]
            )
            sf.cell?.isScrollable = true
            sf.cell?.wraps = false
            GeekTheme.placeCentered(sf, x: 26, width: box.bounds.width - 34, centerY: 15.0)
            sf.delegate = self
            box.addSubview(sf)
            searchField = sf
        }

        // 3) 固定几何的滚动选项表
        let scroll = NSScrollView(frame: NSRect(x: 0, y: listTopY, width: W, height: fixedListHeight))
        scroll.configureOverlayScroll()

        let tv = OptionPopoverTableView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        tv.style = .plain
        tv.headerView = nil
        tv.backgroundColor = .clear
        tv.intercellSpacing = NSSize(width: 0, height: compactAnchor == nil ? 1 : 0)
        tv.isActionMenu = compactAnchor != nil
        tv.selectionHighlightStyle = .none
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("OptCol"))
        col.width = W
        tv.addTableColumn(col)
        tv.dataSource = self
        tv.delegate = self
        tv.multiSelect = isMultiSelect
        tv.isDark = isDark
        tv.onRowClicked = { [weak self, weak tv] row, shiftHeld in
            guard let self, let tv, self.tableView === tv else { return false }
            return self.activateRow(at: row, shiftHeld: shiftHeld)
        }
        if onReorderMulti != nil {
            tv.onReorder = { [weak self, weak tv] from, to in
                guard let self, let tv, self.tableView === tv else { return }
                self.reorderRow(from: from, to: to)
            }
        }
        tv.onMoveHighlight = { [weak self, weak tv] delta, reorder in
            guard let self, let tv, self.tableView === tv else { return }
            if reorder && tv.reorderableCount > 0 {
                let row = self.highlightedRow
                tv.moveOption(from: row, to: row + delta)
            } else {
                self.moveHighlight(by: delta)
            }
        }
        tv.onExtendSelection = { [weak self, weak tv] delta in
            guard let self, let tv, self.tableView === tv else { return }
            self.extendMultiSelection(by: delta)
        }
        tv.onConfirmHighlight = { [weak self] shiftHeld in self?.confirmHighlightedRow(shiftHeld: shiftHeld) }
        tv.onSelectAllToggle = { [weak self] in self?.toggleSelectAllMulti() }
        tv.onCancel = { [weak self] in self?.closeIfShown() }
        scroll.documentView = tv
        root.addSubview(scroll)
        tableView = tv

        let empty = NSTextField(labelWithString: emptyMessage)
        empty.font = .systemFont(ofSize: 12.0, weight: .regular)
        empty.textColor = isDark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted
        empty.alignment = .center
        empty.isHidden = true
        GeekTheme.placeCentered(empty, x: 12, width: W - 24, centerY: listTopY + fixedListHeight * 0.5)
        root.addSubview(empty)
        emptyLabel = empty

        // 4) 固定底部动作槽（存在时高度恒定，切换状态绝不改变弹窗高度）
        if hasFooterSlot {
            let fY = listTopY + fixedListHeight + 4
            let fDiv = NSView(frame: NSRect(x: 0, y: fY, width: W, height: 1))
            fDiv.wantsLayer = true
            fDiv.layer?.backgroundColor = dividerCG
            root.addSubview(fDiv)

            let fRow = GeekCustomDrawView(frame: NSRect(x: 0, y: fY + 3, width: W, height: 30), allowWindowDrag: false, tracksHover: true, pointingHandCursor: true)
            fRow.onClick = { [weak self] in self?.triggerFooterAction() }
            root.addSubview(fRow)
            footerRowView = fRow
        }
    }

    private func refreshDynamicContent() {
        let hasItems = !filteredIndices.isEmpty
        if let empty = emptyLabel {
            empty.isHidden = hasItems
            empty.stringValue = (isSearchable && !(searchField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true))
                ? L("没有匹配的选项")
                : emptyMessage
        }
        if let fRow = footerRowView {
            if let footer = currentFooter {
                MSnipOptionFooterRow.configure(
                    fRow, dark: isDark, title: footer.title, symbol: footer.symbol,
                    isDestructive: footer.isDestructive, isEnabled: footer.isEnabled
                )
                fRow.isHidden = false
            } else {
                fRow.isHidden = true
            }
        }
        updateHeaderBadge()
        tableView?.reorderableCount = reorderableSelectedCount
        tableView?.options = filteredIndices.map { allItems[$0] }
        tableView?.reloadData()
        if let tableView { NSAccessibility.post(element: tableView, notification: .layoutChanged) }
    }

    private func updateHeaderBadge() {
        guard let badge = headerBadgeLabel, let cap = maxSelectionCount else { return }
        let count = allItems.filter(\.isSelected).count
        badge.stringValue = "\(count)/\(cap)"
        badge.textColor = count >= 2
            ? (isDark ? GeekTheme.accent : MSnipUITheme.accent)
            : (isDark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted)
    }

    /// 选中条目或触发底部动作时立即收起，避免 150ms 淡出期间父窗口重排带动子弹窗跳位
    private func closeImmediately() {
        isClosing = true
        let prevAnim = popover.animates
        popover.animates = false
        popover.performClose(nil)
        popover.animates = prevAnim
    }

    // MARK: - 交互与键盘导航

    @discardableResult
    private func activateRow(at row: Int, shiftHeld: Bool = false) -> Bool {
        guard !isClosing, filteredIndices.indices.contains(row) else { return false }
        let origIdx = filteredIndices[row]
        guard allItems.indices.contains(origIdx) else { return false }
        let item = allItems[origIdx]
        guard item.isEnabled else { return false }

        if isMultiSelect {
            if shiftHeld {
                applyRangeMultiSelect(targetRow: row)
            } else {
                onToggleMulti?(origIdx, item)
                reloadMultiSelectItems(focusing: item.id, anchorState: !item.isSelected)
            }
        } else {
            let callback = onSelectSingle
            closeImmediately()
            callback?(origIdx, item)
        }
        return true
    }

    private func multiSelectEntries() -> [MultiSelectRangePlanner.Entry] {
        filteredIndices.map { idx in
            let it = allItems[idx]
            return MultiSelectRangePlanner.Entry(id: it.id, isSelected: it.isSelected, isSelectable: it.isEnabled && !it.isSectionHeader)
        }
    }

    private func applyRangeMultiSelect(targetRow: Int) {
        let entries = multiSelectEntries()
        guard let batch = MultiSelectRangePlanner.rangeBatch(
            entries: entries, targetRow: targetRow, anchor: multiSelectAnchor, maxSelection: maxSelectionCount
        ) else {
            NSSound.beep()
            return
        }
        let id = entries[targetRow].id
        applyBatchSelection(ids: batch.ids, targetSelected: batch.targetSelected)
        reloadMultiSelectItems(focusing: id, anchorState: batch.targetSelected)
    }

    private func extendMultiSelection(by delta: Int) {
        guard !isClosing, isMultiSelect, !filteredIndices.isEmpty else { return }
        let prevRow = highlightedRow
        let count = filteredIndices.count
        var next = (prevRow < 0) ? (delta > 0 ? 0 : count - 1) : (prevRow + delta)
        while filteredIndices.indices.contains(next) && !allItems[filteredIndices[next]].isEnabled {
            next += delta
        }
        guard filteredIndices.indices.contains(next), allItems[filteredIndices[next]].isEnabled else { return }
        if prevRow >= 0, filteredIndices.indices.contains(prevRow), multiSelectAnchor == nil {
            let prevItem = allItems[filteredIndices[prevRow]]
            if prevItem.isEnabled {
                multiSelectAnchor = MultiSelectRangePlanner.Anchor(id: prevItem.id, row: prevRow, targetSelected: !prevItem.isSelected)
            }
        }
        applyRangeMultiSelect(targetRow: next)
    }

    private func toggleSelectAllMulti() {
        guard !isClosing, isMultiSelect else { return }
        let entries = multiSelectEntries()
        guard let batch = MultiSelectRangePlanner.toggleSelectAllBatch(entries: entries, maxSelection: maxSelectionCount) else {
            NSSound.beep()
            return
        }
        let id = entries.indices.contains(highlightedRow) ? entries[highlightedRow].id : nil
        applyBatchSelection(ids: batch.ids, targetSelected: batch.targetSelected)
        reloadMultiSelectItems(focusing: id)
    }

    private func applyBatchSelection(ids: [String], targetSelected: Bool) {
        let idSet = Set(ids)
        let pickedItems = ids.compactMap { id in allItems.first(where: { $0.id == id }) }
        guard !pickedItems.isEmpty else { return }
        if let onBatchToggleMulti {
            onBatchToggleMulti(pickedItems, targetSelected)
        } else {
            for (origIdx, item) in allItems.enumerated() where idSet.contains(item.id) && item.isSelected != targetSelected {
                onToggleMulti?(origIdx, item)
            }
        }
    }

    private func reorderRow(from: Int, to: Int) {
        guard !isClosing, isMultiSelect, let handler = onReorderMulti, filteredIndices.indices.contains(from) else { return }
        let id = allItems[filteredIndices[from]].id
        handler(from, to)
        reloadMultiSelectItems(focusing: id)
    }

    /// 勾选后条目会移入已选组。焦点、连选起点和滚动目标都跟随同一个条目。
    private func reloadMultiSelectItems(focusing id: String?, anchorState: Bool? = nil) {
        if let provider = itemsProvider {
            allItems = provider()
            filteredIndices = Array(allItems.indices)
        }
        if let fProvider = footerProvider {
            currentFooter = fProvider()
        }
        highlightedRow = -1
        multiSelectAnchor = nil
        if let id, let row = filteredIndices.firstIndex(where: { allItems[$0].id == id && allItems[$0].isEnabled }) {
            highlightedRow = row
            if let anchorState, allItems[filteredIndices[row]].isSelected == anchorState {
                multiSelectAnchor = .init(id: id, row: row, targetSelected: anchorState)
            }
        }
        refreshDynamicContent()
        if highlightedRow >= 0 { tableView?.scrollRowToVisible(highlightedRow) }
    }

    private func triggerFooterAction() {
        guard let footer = currentFooter, footer.isEnabled else { return }
        let action = footer.onAction
        closeImmediately()
        action()
    }

    private func moveHighlight(by delta: Int) {
        guard !filteredIndices.isEmpty else { return }
        let count = filteredIndices.count
        var next = highlightedRow
        for _ in 0..<count {
            if next < 0 {
                next = delta > 0 ? 0 : count - 1
            } else {
                next = (next + delta + count) % count
            }
            if allItems[filteredIndices[next]].isEnabled { break }
        }
        highlightedRow = next
        tableView?.reloadData()
        tableView?.scrollRowToVisible(next)
    }

    private func confirmHighlightedRow(shiftHeld: Bool = false) {
        guard !isMultiSelect || highlightedRow >= 0 else { return }
        let target = highlightedRow >= 0 ? highlightedRow : filteredIndices.indices.first ?? -1
        guard target >= 0 else { return }
        activateRow(at: target, shiftHeld: shiftHeld)
    }

    // MARK: - 搜索过滤

    func controlTextDidChange(_ obj: Notification) {
        let q = (searchField?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            filteredIndices = Array(allItems.indices)
        } else {
            filteredIndices = allItems.indices.filter { idx in
                let it = allItems[idx]
                return it.title.lowercased().contains(q) || (it.subtitle?.lowercased().contains(q) ?? false)
            }
        }
        highlightedRow = filteredIndices.isEmpty ? -1 : 0
        refreshDynamicContent()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
            moveHighlight(by: 1); return true
        case #selector(NSResponder.moveUp(_:)):
            moveHighlight(by: -1); return true
        case #selector(NSResponder.insertNewline(_:)):
            confirmHighlightedRow(); return true
        case #selector(NSResponder.cancelOperation(_:)):
            closeIfShown(); return true
        default:
            return false
        }
    }

    // MARK: - NSTableViewDataSource & Delegate

    func numberOfRows(in tableView: NSTableView) -> Int { filteredIndices.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if compactAnchor != nil { return 24 }
        guard filteredIndices.indices.contains(row) else { return 30 }
        return allItems[filteredIndices[row]].isSectionHeader ? 24 : 30
    }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard filteredIndices.indices.contains(row) else { return nil }
        let item = allItems[filteredIndices[row]]
        return OptionRowView(
            item: item,
            multiSelect: isMultiSelect,
            showLeadingGutter: showLeadingGutter,
            keyboardFocused: row == highlightedRow,
            dark: isDark,
            isFirstRow: row == 0,
            showsGrip: row < reorderableSelectedCount, compact: compactAnchor != nil
        )
    }

    // MARK: - NSPopoverDelegate（零驻留清理）

    func popoverWillClose(_ notification: Notification) {
        tableView?.cancelReorder()
        closingGeneration = presentGeneration
        isClosing = true
        lastClosedAnchorID = currentAnchorID
        lastClosedUptime = ProcessInfo.processInfo.systemUptime
    }

    func popoverDidClose(_ notification: Notification) {
        // 关闭动画结束前已经弹出了新菜单：这是旧菜单的回调，不能清掉新菜单的回调与列表
        guard closingGeneration == presentGeneration else { return }
        let closedCallback = onDidClose
        popover.contentViewController = nil
        resetState()
        closedCallback?()
    }

    private func resetState() {
        tableView?.cancelReorder()
        isClosing = false
        reordersAllItems = false
        compactAnchor = nil
        currentAnchorID = nil
        allItems.removeAll()
        filteredIndices.removeAll()
        highlightedRow = -1
        multiSelectAnchor = nil
        itemsProvider = nil
        footerProvider = nil
        currentFooter = nil
        hasFooterSlot = false
        onSelectSingle = nil
        onToggleMulti = nil
        onBatchToggleMulti = nil
        onReorderMulti = nil
        onDidClose = nil
        headerBadgeLabel = nil
        searchField = nil
        tableView = nil
        emptyLabel = nil
        footerRowView = nil
    }
}

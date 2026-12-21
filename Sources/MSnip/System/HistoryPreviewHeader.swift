import AppKit
import MSnipCore

extension HistoryPreviewController {
    var zoomPercentage: String { "\(Int(round(zoom * 100)))%" }

    func configurePreviewHeader() {
        header.isHidden = false
        heading.lineBreakMode = .byTruncatingMiddle
        heading.cell?.truncatesLastVisibleLine = true
        dimensions.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        position.alignment = .center
        position.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        header.addSubview(heading)
        header.addSubview(dimensions)

        prevButton = ResultWindowChrome.addPill(
            symbol: "chevron.left", height: 28, tip: L("上一张") + "  ←", a11y: L("上一张"), in: header
        ) { [weak self] in self?.handleHorizontalArrow(-1) }
        header.addSubview(position)
        nextButton = ResultWindowChrome.addPill(
            symbol: "chevron.right", height: 28, tip: L("下一张") + "  →", a11y: L("下一张"), in: header
        ) { [weak self] in self?.handleHorizontalArrow(1) }
        prevButton?.isBorderless = true
        nextButton?.isBorderless = true

        func add(_ button: GeekButton, _ label: String, tip: String? = nil, action: @escaping () -> Void) {
            button.usesCompactSpacing = true
            button.setAccessibilityLabel(label)
            button.toolTip = tip ?? label
            button.onClick = action
            header.addSubview(button)
        }
        add(zoomButton, L("缩放与显示")) { [weak self] in
            guard let self else { return }
            presentHeaderMenu(buildZoomMenu(), at: zoomButton)
        }
        zoomButton.setAccessibilityValue(zoomPercentage)
        zoomButton.customIconDrawer = { [weak self] ctx, r, tint in
            guard let self else { return }
            var text = r
            if r.width > 60 {
                GeekTheme.drawSymbol("viewfinder", pointSize: 12, weight: .medium,
                                     in: CGRect(x: r.minX, y: r.minY, width: 14, height: r.height), tint: tint)
                text.origin.x += 18
                text.size.width -= 18
            }
            text.size.width -= 12
            GeekTheme.drawText(zoomPercentage, in: text, font: .monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                               color: tint, align: .center)
            GeekTheme.drawSymbol("chevron.down", pointSize: 8, weight: .semibold,
                                 in: CGRect(x: r.maxX - 9, y: r.minY, width: 9, height: r.height), tint: tint)
        }
        add(ocrButton, L("提取文字 (OCR)"), tip: L("提取文字 (OCR)") + "  O") { [weak self] in self?.ocrCurrent() }
        add(pinButton, L("贴图到桌面"), tip: L("贴图到桌面") + "  P") { [weak self] in self?.pinCurrent() }
        add(editButton, L("标注与编辑"), tip: L("标注与编辑") + "  E") { [weak self] in self?.enterInlineEditor() }
        add(saveButton, L("保存"), tip: L("保存到默认目录 (⌘S · 按住 ⇧ 点击另存为)")) { [weak self] in
            if NSEvent.modifierFlags.intersection([.shift, .option]).isEmpty { self?.quickSaveCurrent() }
            else { self?.saveCurrentAs() }
        }
        add(copyButton, L("复制"), tip: L("复制 (⌘C) · 复制并关闭 (⌘↩)")) { [weak self] in self?.copyCurrent() }
        add(moreButton, L("更多操作")) { [weak self] in
            guard let self else { return }
            presentHeaderMenu(buildMoreMenu(), at: moreButton)
        }
        alwaysOnTopBtn.acceptsInactiveClick = true
        alwaysOnTopBtn.onClick = { [weak self] in
            guard let self, let window else { return }
            autoClose.cancel()
            isPinned.toggle()
            ResultWindowKind.historyPreview.isAlwaysOnTop = isPinned
            ResultWindowChrome.applyWindowLevel(to: window, alwaysOnTop: isPinned)
        }
        isPinned = ResultWindowKind.historyPreview.isAlwaysOnTop
        header.addSubview(alwaysOnTopBtn)
        header.onDraw = { [weak self] _, ctx, bounds in
            guard let self, bounds.width >= 560 else { return }
            ctx.setFillColor(ResultTheme.borderHairline.cgColor)
            for x in [zoomButton.frame.maxX, editButton.frame.maxX] {
                ctx.fill(CGRect(x: x + 6, y: bounds.midY - 8, width: 1, height: 16))
            }
        }
    }

    func layoutPreviewHeader() {
        let w = header.bounds.width, cy = header.bounds.midY
        let multi = sources.count > 1
        let titleX: CGFloat = 78  // 留给系统窗口按钮
        let countText = "\(sources.count) / \(sources.count)"
        let countW = max(46, ceil(GeekTheme.measureTextWidth(countText, font: position.font ?? .systemFont(ofSize: 12))) + 8)
        let navW = multi ? countW + 60 : 0
        let gap: CGFloat = w >= 560 ? ResultControlSpacing.tools : 2
        let groupGap: CGFloat = w >= 560 ? 13 : gap
        let navGap: CGFloat = w >= 560 ? 8 : 4
        // 图钉始终贴着右边缘，换图和切换置顶状态都不移动其他按钮。
        let pinX = w - 10 - 28
        let pinGap: CGFloat = w >= 560 ? 9 : gap
        alwaysOnTopBtn.frame = NSRect(x: pinX, y: cy - 14, width: 28, height: 28)
        var x = pinX - pinGap
        let available = x - titleX - navW - (multi ? 2 * navGap : navGap)
        // 按总张数预留页码，按最宽百分比预留缩放。翻页、缩放都不会推移操作按钮。
        let zoomW = min(66, max(60, available - 3 * (28 + gap)))
        let minWidth = zoomW + 6 * 28 + 4 * gap + 2 * groupGap
        let centeredExtra = x - (w + navW) / 2 - navGap - minWidth
        // 中等宽度允许翻页区向左让出图钉和间距，优先保留不同语言下的操作名称。
        let extra = min(available - minWidth, centeredExtra + 28 + pinGap)
        let editExtra = editButton.fittingWidth - 28
        let titlesExtra = editExtra + ocrButton.fittingWidth + pinButton.fittingWidth - 56
        let showTitles = extra >= titlesExtra
        ocrButton.showsIconOnly = !showTitles
        pinButton.showsIconOnly = !showTitles
        editButton.showsIconOnly = extra < editExtra
        ocrButton.isHidden = available < minWidth
        pinButton.isHidden = available < minWidth - (28 + gap)
        saveButton.isHidden = available < minWidth - 2 * (28 + gap)

        func place(_ button: GeekButton, width: CGFloat = 28, spacing: CGFloat) {
            guard !button.isHidden else { return }
            x -= width
            button.frame = NSRect(x: x, y: cy - 14, width: width, height: 28)
            x -= spacing
        }
        place(moreButton, spacing: gap)
        place(copyButton, spacing: gap)
        place(saveButton, spacing: groupGap)
        place(editButton, width: editButton.showsIconOnly ? 28 : editButton.fittingWidth, spacing: gap)
        place(pinButton, width: showTitles ? pinButton.fittingWidth : 28, spacing: gap)
        place(ocrButton, width: showTitles ? ocrButton.fittingWidth : 28, spacing: groupGap)
        // 先保证操作名称完整，再给缩放加图标，避免把窗口拉宽反而丢掉文字。
        place(zoomButton, width: zoomW + (centeredExtra >= titlesExtra + 18 ? 18 : 0), spacing: navGap)
        header.needsDisplay = true

        position.isHidden = !multi
        prevButton?.isHidden = !multi
        nextButton?.isHidden = !multi
        if multi {
            let start = min(round((w - navW) / 2), x - navW)
            prevButton?.frame = NSRect(x: start, y: cy - 14, width: 28, height: 28)
            ResultWindowChrome.placeCenteredNonFlipped(position, x: start + 30, width: countW, centerY: cy)
            nextButton?.frame = NSRect(x: start + navW - 28, y: cy - 14, width: 28, height: 28)
            x = start - navGap
        }

        func labelWidth(_ label: NSTextField) -> CGFloat {
            let natural = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 4000, height: 40)).width ?? 0
            return ceil(max(natural, label.intrinsicContentSize.width)) + 2
        }
        let titleW = labelWidth(heading)
        let sizeW = labelWidth(dimensions)
        let room = x - titleX
        heading.isHidden = room < min(titleW, 84)
        dimensions.isHidden = heading.isHidden || room < titleW + 10 + sizeW
        if !heading.isHidden {
            let width = min(titleW, room)
            heading.toolTip = width < titleW ? heading.stringValue : nil
            ResultWindowChrome.placeCenteredNonFlipped(heading, x: titleX, width: width, centerY: cy)
            if !dimensions.isHidden {
                ResultWindowChrome.placeCenteredNonFlipped(dimensions, x: titleX + width + 10, width: sizeW, centerY: cy)
            }
        }
    }
}

// MARK: - 缩放与显示、更多操作、画布右键菜单

extension HistoryPreviewController {
    private func presentHeaderMenu(_ menu: NSMenu, at button: NSView) {
        // 在翻转坐标的按钮下展开，右边缘对齐按钮，并留在预览窗口内。
        let x = max(8 - button.frame.minX, button.bounds.width - menu.size.width)
        withPreviewPanel {
            menu.popUp(positioning: nil, at: NSPoint(x: x, y: button.bounds.maxY + 5), in: button)
        }
    }

    func buildZoomMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addActionItem(L("放大"), symbol: "plus.magnifyingglass", target: self, action: #selector(ctxZoomIn), key: "+", mods: [])
        menu.addActionItem(L("缩小"), symbol: "minus.magnifyingglass", target: self, action: #selector(ctxZoomOut), key: "-", mods: [])
        addViewOptions(to: menu)
        return menu
    }

    private func addViewOptions(to menu: NSMenu) {
        menu.addActionItem(L("适应窗口"), target: self, action: #selector(ctxFit), key: "0", mods: []).state = isFittingWindow ? .on : .off
        menu.addActionItem(L("实际大小 (100%)"), target: self, action: #selector(ctxActualSize), key: "1", mods: []).state = isShowingActualSize ? .on : .off
        menu.addItem(.separator())
        menu.addActionItem(L("透明背景棋盘格"), target: self, action: #selector(ctxCheckerboard), key: "t", mods: []).state = stageView?.showsCheckerboard == true ? .on : .off
        if sources.count > 1 {
            menu.addActionItem(L("显示缩略图"), target: self, action: #selector(ctxToggleFilmstrip), key: "f", mods: []).state = showsFilmstrip ? .on : .off
        }
    }

    func buildMoreMenu(context: Bool = false) -> NSMenu {
        let menu = NSMenu()
        if context {
            menu.addActionItem(L("复制"), symbol: "doc.on.doc", target: self, action: #selector(ctxCopy), key: "c")
        }
        if context || ocrButton.isHidden {
            menu.addActionItem(L("提取文字 (OCR)"), symbol: ocrButton.symbolName, target: self, action: #selector(ctxOCR), key: "o", mods: [])
        }
        if context || pinButton.isHidden {
            menu.addActionItem(L("贴图到桌面"), symbol: pinButton.symbolName, target: self, action: #selector(ctxPin), key: "p", mods: [])
        }
        if context {
            menu.addActionItem(L("标注与编辑"), symbol: editButton.symbolName, target: self, action: #selector(ctxEdit), key: "e", mods: [])
        }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        if let shelf, sources.indices.contains(currentIndex), let originalID = sources[currentIndex].historyID {
            let id = sources[currentIndex].shelvedEditID ?? (transformedImages[currentIndex] == nil ? originalID : nil)
            if let id, shelf.historyRing.isKeptOnShelf(id) {
                menu.addActionItem(L("已加入暂存架"), symbol: "checkmark").isEnabled = false
            } else {
                menu.addActionItem(L("加入暂存架"), symbol: "tray.and.arrow.down", target: self, action: #selector(ctxShelve))
            }
        }
        if context || saveButton.isHidden {
            menu.addActionItem(L("一键保存到默认目录"), symbol: saveButton.symbolName, target: self, action: #selector(ctxQuickSave), key: "s")
        }
        menu.addActionItem(L("另存为…"), symbol: "square.and.arrow.down", target: self, action: #selector(ctxSaveAs), key: "S", mods: [.command, .shift])
        menu.addActionItem(L("共享…"), symbol: "square.and.arrow.up", target: self, action: #selector(ctxShare))
        if hasDiskFile {
            menu.addActionItem(L("在访达中显示"), symbol: "folder", target: self, action: #selector(ctxRevealFinder))
        }
        menu.addActionItem(L("用「预览」打开"), symbol: "arrow.up.forward.square", target: self, action: #selector(ctxOpenPreview))
        menu.addItem(.separator())
        menu.addActionItem(L("向右旋转 90°"), symbol: "rotate.right", target: self, action: #selector(ctxRotateCW), key: "r", mods: [])
        menu.addActionItem(L("向左旋转 90°"), symbol: "rotate.left", target: self, action: #selector(ctxRotateCCW), key: "R", mods: .shift)
        menu.addActionItem(L("水平翻转"), symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", target: self, action: #selector(ctxFlipH), key: "h", mods: [])
        if context {
            menu.addItem(.separator())
            addViewOptions(to: menu)
        }
        return menu
    }

    func presentContextMenu(with event: NSEvent) {
        guard let root = window?.contentView else { return }
        withPreviewPanel { NSMenu.popUpContextMenu(buildMoreMenu(context: true), with: event, for: root) }
    }

    @objc private func ctxCopy() { copyCurrent() }
    @objc private func ctxOCR() { ocrCurrent() }
    @objc private func ctxPin() { pinCurrent() }
    @objc private func ctxEdit() { enterInlineEditor() }
    @objc private func ctxShelve() {
        guard let shelf, let currentImage, sources.indices.contains(currentIndex),
              let url = sources[currentIndex].fileURL else { return }
        if transformedImages[currentIndex] == nil, let entry = shelf.historyRing.managedEntry(for: url) {
            shelf.shelve(entry)
        } else {
            // 旋转、标注或历史已经轮换时，保留眼前这一版，不修改原图。
            let index = currentIndex
            shelf.shelve(currentImage, scale: currentScale) { [weak self] id in
                guard let self, self.sources.indices.contains(index),
                      self.sources[index].fileURL == url,
                      (self.transformedImages[index] ?? (self.currentIndex == index ? self.currentImage : nil)) === currentImage else { return }
                self.sources[index].shelvedEditID = id
            }
        }
    }

    @objc private func ctxQuickSave() { quickSaveCurrent() }
    @objc private func ctxSaveAs() { saveCurrentAs() }
    @objc private func ctxRotateCW() { rotateCurrent(clockwise: true) }
    @objc private func ctxRotateCCW() { rotateCurrent(clockwise: false) }
    @objc private func ctxFlipH() { flipCurrentHorizontal() }
    @objc private func ctxCheckerboard() { toggleCheckerboard() }
    @objc private func ctxToggleFilmstrip() { toggleFilmstrip() }
    @objc private func ctxShare() { shareFromDefaultAnchor() }
    @objc private func ctxRevealFinder() { revealInFinder() }
    @objc private func ctxOpenPreview() { openInSystemPreview() }
    @objc private func ctxZoomIn() { stepZoom(1) }
    @objc private func ctxZoomOut() { stepZoom(-1) }
    @objc private func ctxFit() { fitToWindow() }
    @objc private func ctxActualSize() { zoomToActualSize() }
}

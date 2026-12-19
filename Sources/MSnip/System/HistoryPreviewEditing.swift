import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 大图预览窗原位内嵌编辑扩展：
/// - 在同一个窗口内无缝切换「看图预览 ↔ 暗房标注编辑」（零弹新窗、零误贴桌面）；
/// - 同时支持从暂存架卡片画笔、截后浮窗与滚动长截图直接以编辑态启动。
extension HistoryPreviewController {
    var isEditing: Bool { inlineEditor?.isActive == true }

    func presentForEditing(cgImage: CGImage, scaleFactor: CGFloat, title: String, fileURL: URL? = nil) {
        let src = Source(
            title: title, pixelWidth: cgImage.width, pixelHeight: cgImage.height,
            scaleFactor: max(1.0, scaleFactor), fileURL: fileURL, loadImage: { cgImage }
        )
        present(sources: [src], startIndex: 0, editing: true)
    }

    func setupInlineEditorIfNeeded(in root: NSView) {
        guard inlineEditor == nil else { return }
        let editor = ImageInlineEditorView(frame: .zero)
        editor.onBack = { [weak self] in self?.handleEditorBackButton() }
        editor.onCommit = { [weak self] res in self?.handleEditorCommit(baked: res.baked, changed: res.hasChanges) }
        editor.onRevert = { [weak self] _ in self?.handleEditorRevertToSource() }
        editor.onExport = { [weak self] baked, scale, action in self?.handleEditorExport(baked: baked, scale: scale, action: action) }
        root.addSubview(editor)
        root.addSubview(editor.topControlsView)
        inlineEditor = editor
    }

    func enterInlineEditor() {
        guard let img = currentImage, let win = window, let root = win.contentView else { return }
        autoClose.cancel()
        setupInlineEditorIfNeeded(in: root)
        guard let editor = inlineEditor else { return }

        previewReverted = false
        copyButton.resetCopyFeedback()
        zoomHUD?.cancel()
        cancelPendingLiveTextDwell()
        liveImageView?.clearSelection()

        let src = sources.indices.contains(currentIndex) ? sources[currentIndex] : nil
        let title = src?.title ?? L("最近截图")
        let mode = ImageInlineEditorView.Mode.preview(writesToCollage: src?.onApplyEditedImage != nil,
                                                    hasRevert: transformedImages[currentIndex] != nil)
        editor.enter(title: title, cgImage: img, scaleFactor: currentScale, mode: mode)
        syncPreviewEditorChromeVisibility()
        layoutPreview()
        editor.layoutEditor(resetScroll: true)
        if let canvas = editor.annotationCanvas { win.makeFirstResponder(canvas) }
    }

    func dismissInlineEditorIfNeeded() {
        guard isEditing else { return }
        inlineEditor?.dismissInline()
        syncPreviewEditorChromeVisibility()
    }

    func syncPreviewEditorChromeVisibility() {
        let editing = isEditing
        backdropView?.isHidden = editing
        scrollView?.isHidden = editing
        header.isHidden = editing
        if editing {
            filmstripView?.isHidden = true
            zoomHUD?.cancel()
        }
    }

    func layoutInlineEditorIfActive(in root: NSView) {
        guard let editor = inlineEditor, editor.isActive else { return }
        let w = root.bounds.width, h = root.bounds.height
        editor.isHidden = false
        editor.topControlsView.isHidden = false
        editor.frame = NSRect(x: 0, y: 0, width: w, height: max(120, h - Self.editorBarHeight))
        editor.topControlsView.frame = NSRect(x: 72, y: h - Self.editorBarHeight, width: max(120, w - 72), height: Self.editorBarHeight)
        editor.layoutEditor()
    }

    private func handleEditorBackButton() {
        syncPreviewEditorChromeVisibility()
        resizePreview()
        scheduleLazyLiveTextIfNeeded()
    }

    private func handleEditorCommit(baked: CGImage, changed: Bool) {
        if sources.indices.contains(currentIndex), let onApply = sources[currentIndex].onApplyEditedImage {
            let shouldApply = changed || previewReverted || transformedImages[currentIndex] != nil
            window?.close()
            if shouldApply { onApply(baked) }
            return
        }
        guard changed || previewReverted else { handleEditorBackButton(); return }
        syncPreviewEditorChromeVisibility()
        replaceCurrentImage(baked, restoringOriginal: !changed)
    }

    private func handleEditorRevertToSource() -> CGImage? {
        // 还原是本次编辑里的操作，直到点完成才替换原来的预览。
        guard sources.indices.contains(currentIndex), let orig = sources[currentIndex].loadImage() else { return nil }
        previewReverted = transformedImages[currentIndex] != nil
        return orig
    }

    private func handleEditorExport(baked: CGImage, scale: CGFloat, action: ImageEditorExportAction) {
        switch action {
        case .copy:
            let copied = copyImage(baked, scale: scale)
            inlineEditor?.copyOutBtn?.showCopyFeedback(success: copied)
        case .pin:
            window?.close()
            onPinImage?(baked, scale)
        case .save:
            onQuickSaveImage?(baked, scale)
        case .saveAs:
            onSaveImageAs?(baked, scale)
        }
    }
}

#if DEBUG
extension HistoryPreviewController {
    func auditHeader(with image: CGImage, to dir: URL, suffix: String) -> [String] {
        ensureWindowCreated()
        guard let win = window, let root = win.contentView,
              let scrollView, let stageView else {
            return ["History preview unavailable"]
        }
        currentLogicalSize = NSSize(width: max(1, image.width / 2), height: max(1, image.height / 2))
        liveImageView?.setPreviewImageOnly(cgImage: image, logicalSize: currentLogicalSize)
        let sample = Source(title: L("截图 %@", "07:45:40"), pixelWidth: image.width, pixelHeight: image.height,
                            scaleFactor: 2, loadImage: { image })
        var failures: [String] = []
        if scrollView.toolTip != nil || scrollView.accessibilityHelp()?.isEmpty != false {
            failures.append("History: canvas gestures should be available to VoiceOver without a hover tooltip")
        }
        let buttons = [zoomButton, ocrButton, pinButton, editButton, saveButton, copyButton, moreButton]
        if buttons.contains(where: { $0.toolTip?.isEmpty != false || $0.accessibilityLabel()?.isEmpty != false }) {
            failures.append("History: preview toolbar buttons must retain their individual tooltips")
        }
        for (width, count) in [(1024, 16), (900, 8), (760, 4), (420, 200), (420, 1)] {
            sources = Array(repeating: sample, count: count)
            currentIndex = count == 16 ? 5 : count - 1
            rebuildFilmstrip()
            isUpdatingWindowFrame = true
            win.setContentSize(NSSize(width: width, height: width >= 760 ? 520 : 340))
            isUpdatingWindowFrame = false
            updateHeader()
            layoutStage(preservingScrollOrigin: false)
            let isDark = count == 200 || count == 8
            ResultWindowChrome.applyAppearance(to: win, dark: isDark)
            let snapBg = NSColor(cgColor: ResultTheme.cgColor(ResultTheme.canvasBg, dark: isDark)) ?? ResultTheme.canvasBg
            DebugSettingsSnapshot.writePNG(root, named: "\(suffix)-history-\(count)", to: dir, background: snapBg)
            let initialPin = isPinned
            let pinFrame = NSRect(x: header.bounds.width - 38, y: header.bounds.midY - 14, width: 28, height: 28)
            let moreFrame = moreButton.frame
            for pinned in [false, true] {
                isPinned = pinned
                layoutPreviewHeader()
                if alwaysOnTopBtn.isHidden || alwaysOnTopBtn.frame != pinFrame ||
                    !alwaysOnTopBtn.title.isEmpty || moreButton.frame != moreFrame ||
                    pinFrame.minX - moreFrame.maxX != (width >= 560 ? 9 : 2) ||
                    alwaysOnTopBtn.symbolName != (pinned ? "pin.fill" : "pin") ||
                    alwaysOnTopBtn.style != (pinned ? .accent : .ghost) ||
                    !alwaysOnTopBtn.acceptsFirstMouse(for: nil) ||
                    alwaysOnTopBtn.accessibilityLabel() != (pinned ? L("取消置顶") : L("置顶窗口")) ||
                    alwaysOnTopBtn.toolTip?.isEmpty != false {
                    failures.append("History \(width): pin must stay at the right edge with a stable hit area and tooltip")
                }
                if count == 16 || count == 8 || count == 200 {
                    DebugSettingsSnapshot.writePNG(header, named: "\(suffix)-history-pin-\(width)-\(pinned ? "on" : "off")",
                                                   to: dir, background: snapBg)
                }
            }
            isPinned = initialPin
            layoutPreviewHeader()
            if count == 4, let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
                root.cacheDisplay(in: root.bounds, to: rep)
                if let mid = rep.colorAt(x: Int(root.bounds.midX), y: Int(root.bounds.midY)),
                   mid.brightnessComponent > 0.85 {
                    failures.append("History 4: center preview image was obscured by sibling view")
                }
            }
            for arrow in [prevButton, nextButton].compactMap({ $0 }) {
                if arrow.isHidden != (count == 1) || arrow.superview !== header {
                    failures.append("History: navigation must stay in header and disappear on a single image")
                }
            }
            if copyButton.frame.size != NSSize(width: 28, height: 28) || !copyButton.title.isEmpty ||
                copyButton.shortcutHint != nil || copyButton.accessibilityLabel()?.isEmpty != false {
                failures.append("History: compact Copy must stay accessible")
            }
            failures += DebugSettingsSnapshot.checkRow(header.subviews, "History \(count)")
            let more = buildMoreMenu()
            let display = buildZoomMenu()
            for (button, title) in [(ocrButton as NSView, L("提取文字 (OCR)")), (pinButton, L("贴图到桌面")),
                                    (saveButton, L("一键保存到默认目录")), (alwaysOnTopBtn, L("固定窗口"))] {
                if (more.item(withTitle: title) != nil) != button.isHidden {
                    failures.append("History \(width): \(title) must be either in the header or in More")
                }
            }
            if (display.item(withTitle: L("显示缩略图")) != nil) != (count > 1) ||
                more.item(withTitle: L("显示缩略图")) != nil || more.item(withTitle: L("透明背景棋盘格")) != nil ||
                more.item(withTitle: L("另存为…"))?.keyEquivalentModifierMask != [.command, .shift] ||
                more.item(withTitle: L("在访达中显示")) != nil {
                failures.append("History \(width): misplaced view or file commands")
            }
            if width >= 900, heading.isHidden || dimensions.isHidden || alwaysOnTopBtn.isHidden ||
                ocrButton.showsIconOnly || pinButton.showsIconOnly || editButton.showsIconOnly ||
                pinButton.symbolName == alwaysOnTopBtn.symbolName {
                failures.append("History \(width): wide header must show the title, size and labeled actions")
            }
            for lbl in [heading, dimensions, position] where !lbl.isHidden {
                let cellW = ceil(lbl.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 4000, height: 40)).width ?? 0)
                if lbl.bounds.width < cellW && (lbl !== heading || width >= 760 || lbl.toolTip != lbl.stringValue) {
                    failures.append("History \(width)pt: '\(lbl.stringValue)' cellWidth \(cellW) > bounds \(lbl.bounds.width)")
                }
            }
            if header.frame.maxY != root.bounds.maxY || header.frame.minY != scrollView.frame.maxY ||
                scrollView.frame.minY != (count == 1 ? 0 : PreviewFilmstripView.barHeight) ||
                abs(stageView.imageFrame.midY - stageView.bounds.midY) > 0.5 {
                failures.append("History \(count): canvas must be centered between the header and thumbnails")
            }
            let canvasCenter = NSPoint(x: scrollView.frame.midX, y: scrollView.frame.midY)
            if !isCanvasInteractionPoint(canvasCenter) ||
                isCanvasInteractionPoint(NSPoint(x: header.frame.midX, y: header.frame.midY)) ||
                (count > 1 && isCanvasInteractionPoint(NSPoint(x: header.frame.midX, y: 24))) {
                failures.append("History \(count): canvas gestures must exclude both control rows")
            }
            if count == 200 {
                currentIndex = 8
                updateHeader()
                let arrowFrame = nextButton?.frame
                _ = nextButton?.accessibilityPerformPress()
                if currentIndex != 9 || nextButton?.frame != arrowFrame {
                    failures.append("History: the next button moved between pages 9 and 10")
                }
            }
        }
        failures += GeekAccessibility.audit(in: root)
        if let closeBtn = win.standardWindowButton(.closeButton) {
            let ptInWin = closeBtn.convert(NSPoint(x: closeBtn.bounds.midX, y: closeBtn.bounds.midY), to: nil)
            if isCanvasInteractionPoint(ptInWin) { failures.append("History close button falls inside canvas intercept") }
        }
        if let tallCtx = CGContext(data: nil, width: 400, height: 2400, bitsPerComponent: 8, bytesPerRow: 1600,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
           let tallImg = tallCtx.makeImage() {
            sources = [
                Source(title: "Long", pixelWidth: 400, pixelHeight: 2400, scaleFactor: 2, loadImage: { tallImg }),
                Source(title: "Wide", pixelWidth: 1178, pixelHeight: 90, scaleFactor: 2, loadImage: { image })
            ]
            rebuildFilmstrip()
            if !showEntry(at: 0, sizeWindow: true) || zoom < 0.95 || !canPanCanvas || scrollView.contentView.bounds.origin != .zero {
                failures.append("History long-image preview did not open at readable width from top")
            }
            failures += auditPreviewMenus(file: dir.appendingPathComponent("\(suffix)-history-4.png"))
            let steadyFrame = win.frame
            _ = showEntry(at: 1, sizeWindow: false)
            if win.frame != steadyFrame {
                failures.append("History preview window jumped size on page step")
            }
            let wBefore = currentImage?.width ?? 0, hBefore = currentImage?.height ?? 0
            performPreviewCommand(L("向右旋转 90°"), in: buildMoreMenu())
            if currentImage?.width != hBefore || currentImage?.height != wBefore {
                failures.append("History preview rotate did not swap image dimensions")
            }

            // 审计原窗内嵌编辑（普通预览切换 + 顶栏布局 + 长图可读宽度滚动）
            enterInlineEditor()
            if let ed = inlineEditor {
                if ed.primaryBtn?.title != L("完成") || ed.primaryBtn?.shortcutHint != nil ||
                    ed.toolbarView.frame.midY != ed.subbarView.frame.midY || ed.toolbarView.frame.intersects(ed.subbarView.frame) {
                    failures.append("History: expected Done and a single row for the default drawing tool")
                }
                ResultWindowChrome.applyAppearance(to: win, dark: false)
                DebugSettingsSnapshot.writePNG(root, named: "\(suffix)-history-edit", to: dir, background: ResultTheme.canvasBg)
                failures += DebugSettingsSnapshot.checkRow(
                    [ed.backBtn, ed.titleLabel, ed.cropBtn, ed.rotateBtn, ed.flipBtn, ed.revertBtn,
                     ed.copyOutBtn, ed.pinOutBtn, ed.saveOutBtn, ed.primaryBtn],
                    "History inline editor"
                )
            } else {
                failures.append("History inline editor failed to activate")
            }
            dismissInlineEditorIfNeeded()

            _ = showEntry(at: 0, sizeWindow: false)
            enterInlineEditor()
            if let ed = inlineEditor {
                if !ed.isLongReadableFit || !ed.canScrollStage || ed.currentZoom < 0.95 {
                    failures.append("History inline editor long-image did not open at scrollable readable width")
                }
            }
            dismissInlineEditorIfNeeded()

            if let spaceEv = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                              windowNumber: win.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ",
                                              isARepeat: false, keyCode: 49) {
                win.sendEvent(spaceEv)
                if isWindowVisible { failures.append("History preview Space keyDown did not close window") }
            }
        }
        let actions = HistoryPreviewController()
        failures += actions.auditPreviewActions(sample: sample, to: dir, suffix: suffix)
        failures += HistoryPreviewController().auditPreviewFocus(sample: sample)
        return failures
    }

    // 调试进程不激活应用。透明、离屏的面板跑真实的延迟关窗路径，不切走用户当前应用。
    private func auditPreviewFocus(sample: Source) -> [String] {
        ensureWindowCreated()
        defer { window?.close() }
        guard let win = window else { return ["History: missing focus fixture"] }
        let pin = alwaysOnTopBtn
        win.alphaValue = 0
        win.ignoresMouseEvents = true
        // 命中检查走父视图，测试窗口要能容纳整个宽度范围的顶栏。
        win.setContentSize(NSSize(width: 1060, height: 520))
        win.setFrameOrigin(NSPoint(x: (NSScreen.screens.map(\.frame.minX).min() ?? 0) - win.frame.width - 10, y: 0))
        win.orderFront(nil)
        isPinned = false
        for count in [1, 2, 16, 200, 1000] {
            sources = Array(repeating: sample, count: count)
            currentIndex = count - 1
            updateHeader()
            for width in stride(from: 420, through: 1060, by: 2) {
                header.setFrameSize(NSSize(width: CGFloat(width), height: Self.barHeight))
                layoutPreviewHeader()
                let issues = DebugSettingsSnapshot.checkRow(header.subviews, "History \(width)pt, \(count) images")
                if !issues.isEmpty { return issues }
                if pin.isHidden || pin.frame.maxX != header.bounds.width - 10 ||
                    header.subviews.contains(where: { !$0.isHidden && $0.frame.minX < 78 }) {
                    return ["History: missing pin or intrusion into window controls at \(width)pt for \(count) images"]
                }
            }
        }
        sources = [sample]
        guard showEntry(at: 0, sizeWindow: false), win.isVisible else { return ["History: missing offscreen window"] }
        let center = NotificationCenter.default
        center.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        center.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        RunLoop.main.run(until: Date().addingTimeInterval(0.22))
        guard window === win else { return ["History: quickly returning must cancel pending close"] }
        center.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        isPinned = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.22))
        guard window === win else { return ["History: a new pin must prevent pending close"] }
        isPinned = false
        center.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        let deadline = Date().addingTimeInterval(1)
        while window != nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        guard window == nil, sources.isEmpty, currentImage == nil else {
            return ["History: switching away from a clean preview must close it and release the image"]
        }
        return []
    }

    // 直接执行实际菜单项的 target / action，不弹系统菜单，不操作用户文件。
    private func performPreviewCommand(_ title: String, in menu: NSMenu) {
        if let item = menu.item(withTitle: title), let action = item.action, item.target === self {
            NSApp.sendAction(action, to: self, from: item)
        }
    }

    private func auditPreviewMenus(file: URL) -> [String] {
        var failures: [String] = []
        let frame = zoomButton.frame
        performPreviewCommand(L("适应窗口"), in: buildZoomMenu())
        if canPanCanvas || buildZoomMenu().item(withTitle: L("适应窗口"))?.state != .on {
            failures.append("History: Fit to Window must show the whole long image")
        }
        let fitted = zoom
        performPreviewCommand(L("显示缩略图"), in: buildZoomMenu())
        if filmstripView?.isHidden != true || zoom <= fitted || buildZoomMenu().item(withTitle: L("显示缩略图"))?.state != .off {
            failures.append("History: hiding thumbnails must reclaim the whole row")
        }
        performPreviewCommand(L("实际大小 (100%)"), in: buildZoomMenu())
        performPreviewCommand(L("显示缩略图"), in: buildZoomMenu())
        if !isShowingActualSize || filmstripView?.isHidden != false || !canPanCanvas {
            failures.append("History: showing thumbnails must preserve actual size")
        }
        performPreviewCommand(L("放大"), in: buildZoomMenu())
        if zoom != 1.25 || zoomButton.frame != frame || zoomButton.accessibilityValue() as? String != "125%" {
            failures.append("History: Zoom In moved the control or failed to update its value")
        }
        performPreviewCommand(L("缩小"), in: buildZoomMenu())
        performPreviewCommand(L("透明背景棋盘格"), in: buildZoomMenu())
        if zoom != 1 || buildZoomMenu().item(withTitle: L("透明背景棋盘格"))?.state != .on {
            failures.append("History: zoom or checkerboard menu actions failed")
        }
        performPreviewCommand(L("透明背景棋盘格"), in: buildZoomMenu())
        sources[currentIndex].fileURL = file
        var savedAs = false
        onSaveImageAs = { _, _ in savedAs = true }
        performPreviewCommand(L("另存为…"), in: buildMoreMenu())
        onSaveImageAs = nil
        if !savedAs || buildMoreMenu().item(withTitle: L("在访达中显示")) == nil {
            failures.append("History: a saved image needs Save As and Reveal in Finder")
        }
        performPreviewCommand(L("水平翻转"), in: buildMoreMenu())
        if transformedImages[currentIndex] == nil || buildMoreMenu().item(withTitle: L("在访达中显示")) != nil {
            failures.append("History: an edited image cannot reveal a stale original")
        }
        zoomHUD?.cancel()
        return failures
    }

    // 走实际旁白按下和窗口快捷键路径。独立剪贴板保证离屏检查不覆盖用户的内容。
    private func auditPreviewActions(sample: Source, to dir: URL, suffix: String) -> [String] {
        ensureWindowCreated()
        sources = [sample, sample]
        rebuildFilmstrip()
        defer { window?.close() }
        guard let win = window, let root = win.contentView, showEntry(at: 0, sizeWindow: false),
              let original = currentImage else { return ["History: missing preview action fixture"] }
        var failures: [String] = []
        let board = NSPasteboard.withUniqueName()
        defer { debugCopyImage = nil; board.clearContents(); board.releaseGlobally() }
        var reject = false
        debugCopyImage = { image, scale in
            !reject && ClipboardImagePromise.write(cgImage: image, scaleFactor: scale, to: board) >= 0
        }
        // 只改变离屏窗口状态，不写用户的窗口置顶偏好。
        isPinned = true
        if canAutoClosePreview { failures.append("History: pinned preview must survive app switches") }
        isPinned = false
        withPreviewPanel {
            withPreviewPanel {}
            if canAutoClosePreview { failures.append("History: active menu must protect preview after a nested panel") }
        }
        onSaveImageAs = { [weak self] _, _ in
            if self?.canAutoClosePreview != false { failures.append("History: Save As must protect preview") }
        }
        saveCurrentAs()
        onSaveImageAs = nil
        let service = NSSharingService(title: "Fixture", image: NSImage(size: NSSize(width: 16, height: 16)), alternateImage: nil) {}
        sharingService(service, willShareItems: [])
        if canAutoClosePreview { failures.append("History: active sharing service must protect preview") }
        sharingService(service, didShareItems: [])
        if !canAutoClosePreview { failures.append("History: clean preview should close after switching apps") }
        func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = .command) -> Bool {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: win.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text,
                isARepeat: false, keyCode: code) else { return false }
            return win.performKeyEquivalent(with: event)
        }
        if !copyButton.accessibilityPerformPress() || window !== win || copyButton.symbolName != "checkmark" ||
            board.data(forType: .png)?.isEmpty != false {
            failures.append("History: Copy must publish an image and leave the preview open")
        }
        DebugSettingsSnapshot.writePNG(root, named: "\(suffix)-history-copied", to: dir, background: ResultTheme.canvasBg)
        _ = nextButton?.accessibilityPerformPress()
        if currentIndex != 1 || copyButton.symbolName != "doc.on.doc" {
            failures.append("History: changing images must clear feedback")
        }
        _ = prevButton?.accessibilityPerformPress()
        if currentIndex != 0 || !key(8, "c") || window !== win || copyButton.symbolName != "checkmark" {
            failures.append("History: Command-C must keep the current page")
        }
        win.setContentSize(NSSize(width: 420, height: 340))
        let narrow = win.frame
        _ = editButton.accessibilityPerformPress()
        guard let ed = inlineEditor, let canvas = ed.annotationCanvas else { return failures + ["History: editor unavailable"] }
        if canAutoClosePreview { failures.append("History: editor must survive an app switch") }
        if !header.isHidden || filmstripView?.isHidden != true { failures.append("History: browser controls visible while editing") }
        if win.frame != narrow { failures.append("History: entering edit mode resized the narrow preview") }
        for tool in ToolKind.allCases {
            ed.handleToolbarAction(.selectTool(tool))
            failures += DebugSettingsSnapshot.checkRow([ed.toolbarView, ed.subbarView], "Editor \(tool.rawValue)")
            if let dock = ed.toolbarView.superview, !ed.bounds.contains(dock.frame) {
                failures.append("Editor \(tool.rawValue): dock outside canvas")
            }
            if tool == .rect {
                DebugSettingsSnapshot.writePNG(root, named: "\(suffix)-history-edit-narrow", to: dir, background: ResultTheme.canvasBg)
            }
        }
        ed.handleToolbarAction(.selectTool(.arrow))
        let firstTool = ed.toolbarView.convert(CGPoint.zero, to: ed).x
        let rotation = ed.rotateBtn?.frame
        canvas.doc.append(Annotation(payload: .rect(CGRect(x: 8, y: 8, width: 48, height: 32)), style: canvas.style))
        ed.syncToolbarFromCanvas()
        failures += DebugSettingsSnapshot.checkRow(
            [ed.backBtn, ed.titleLabel, ed.cropBtn, ed.rotateBtn, ed.flipBtn, ed.revertBtn,
             ed.copyOutBtn, ed.pinOutBtn, ed.saveOutBtn, ed.primaryBtn], "History narrow editor")
        if ed.toolbarView.convert(CGPoint.zero, to: ed).x + ed.toolbarView.leadingUndoWidth != firstTool {
            failures.append("History: adding undo moved the active tools")
        }
        if ed.rotateBtn?.frame != rotation || ed.revertBtn?.isEnabled != true {
            failures.append("History: enabling Revert must not move Rotate")
        }
        ed.toggleCropMode()
        win.cancelOperation(nil)
        if !isEditing || ed.cropOverlay != nil || ed.annotationCanvas?.doc.canUndo != true {
            failures.append("History: cancel crop must preserve annotations and undo")
        }
        _ = ed.rotateBtn?.accessibilityPerformPress()
        board.clearContents()
        _ = ed.copyOutBtn?.accessibilityPerformPress()
        let copied = board.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }
        if !isEditing || copied?.pixelsWide != original.height || ed.copyOutBtn?.symbolName != "checkmark" ||
            transformedImages[0] != nil {
            failures.append("History: copying the rotated draft must not apply it")
        }
        _ = ed.backBtn?.accessibilityPerformPress()
        if isEditing || header.isHidden || filmstripView?.isHidden != false ||
            currentImage !== original || window !== win || transformedImages[0] != nil {
            failures.append("History: Back must discard the copied draft")
        }
        _ = showEntry(at: 0, sizeWindow: true, editing: true)
        enterInlineEditor()
        if let draft = ed.annotationCanvas {
            draft.doc.append(Annotation(payload: .arrow(from: CGPoint(x: 245, y: 92), to: CGPoint(x: 166, y: 73)),
                                        style: draft.style))
            ed.syncToolbarFromCanvas()
            DebugSettingsSnapshot.writePNG(root, named: "\(suffix)-history-edit-wide", to: dir, background: ResultTheme.canvasBg)
        }
        _ = ed.rotateBtn?.accessibilityPerformPress()
        if !key(8, "c") || !isEditing || transformedImages[0] != nil {
            failures.append("History: Command-C must keep direct editing open")
        }
        _ = ed.primaryBtn?.accessibilityPerformPress()
        if isEditing || currentImage?.width != original.height || transformedImages[0] == nil || window !== win {
            failures.append("History: Done must return to the updated preview")
        }
        _ = showEntry(at: 1, sizeWindow: false)
        if canAutoClosePreview { failures.append("History: changes on another page must protect the session") }
        _ = showEntry(at: 0, sizeWindow: false)
        enterInlineEditor()
        _ = ed.revertBtn?.accessibilityPerformPress()
        win.cancelOperation(nil)
        if isEditing || transformedImages[0] == nil || currentImage?.width != original.height {
            failures.append("History: cancelling a revert lost the previous edit")
        }
        enterInlineEditor()
        _ = ed.cropBtn?.accessibilityPerformPress()
        board.clearContents()
        let copiedCrop = key(8, "c")
        let crop = board.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }
        if !copiedCrop || ed.cropOverlay == nil || currentImage?.width != original.height {
            failures.append("History: Command-C on a crop must leave the selection and preview intact")
        }
        _ = ed.primaryBtn?.accessibilityPerformPress()
        if isEditing || (currentImage?.width ?? Int.max) >= original.height ||
            currentImage?.width != crop?.pixelsWide || currentImage?.height != crop?.pixelsHigh {
            failures.append("History: Done must include the pending crop")
        }
        stepZoom(1, flashHUD: false)
        let savedZoom = zoom
        enterInlineEditor()
        _ = ed.flipBtn?.accessibilityPerformPress()
        _ = ed.primaryBtn?.accessibilityPerformPress()
        if zoom != savedZoom || isEditing { failures.append("History: equal-size edits must preserve manual zoom") }
        reject = true
        if !key(76, "\u{3}", [.command, .numericPad]) || window !== win || copyButton.symbolName == "checkmark" {
            failures.append("History: failed copy must not dismiss the preview or indicate success")
        }
        reject = false
        board.clearContents()
        if !key(36, "\r") || window != nil || board.data(forType: .png)?.isEmpty != false {
            failures.append("History: Command-Return must close only after publishing the image")
        }
        return failures
    }
}
#endif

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
        editor.onCommitStandalone = { [weak self] baked, changed in self?.handleEditorCommit(baked: baked, changed: changed) }
        editor.onRevertStandalone = { [weak self] in self?.handleEditorRevertToSource() }
        editor.onExportStandalone = { [weak self] baked, scale, action in self?.handleEditorExport(baked: baked, scale: scale, action: action) }
        root.addSubview(editor)
        root.addSubview(editor.topControlsView)
        inlineEditor = editor
    }

    func enterInlineEditor() {
        guard let img = currentImage, let win = window, let root = win.contentView else { return }
        setupInlineEditorIfNeeded(in: root)
        guard let editor = inlineEditor else { return }

        previewReverted = false
        copyButton.resetCopyFeedback()
        zoomHUD?.cancel()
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
        bottomDock?.isHidden = editing
        alwaysOnTopBtn?.isHidden = editing
        copyButton.isHidden = editing
        if editing {
            prevButton?.isHidden = true
            nextButton?.isHidden = true
            filmstripView?.isHidden = true
            filmstripBtn?.isHidden = true
            heading.isHidden = true
            dimensions.isHidden = true
            position.isHidden = true
            zoomHUD?.cancel()
        }
    }

    func layoutInlineEditorIfActive(in root: NSView) {
        guard let editor = inlineEditor, editor.isActive else { return }
        let w = root.bounds.width, h = root.bounds.height
        editor.isHidden = false
        editor.topControlsView.isHidden = false
        editor.frame = NSRect(x: 0, y: 0, width: w, height: max(120, h - Self.barHeight))
        editor.topControlsView.frame = NSRect(x: 72, y: h - Self.barHeight, width: max(120, w - 72), height: Self.barHeight)
        editor.layoutEditor()
    }

    private func handleEditorBackButton() {
        syncPreviewEditorChromeVisibility()
        resizePreview()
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

    func handleEditorEscape() { inlineEditor?.cancelAndExit() }

    func handleEditorCopyShortcut() {
        inlineEditor?.finishWithExport(.copy)
    }

    func handleEditorSaveShortcut(saveAs: Bool) {
        guard let editor = inlineEditor, editor.isActive else { return }
        if sources.indices.contains(currentIndex), sources[currentIndex].onApplyEditedImage != nil {
            editor.commitPrimaryAction()
        } else {
            editor.finishWithExport(saveAs ? .saveAs : .save)
        }
    }

    func handleEditorCommitShortcut() {
        inlineEditor?.commitPrimaryAction()
    }

    func handleEditorZoomByFactor(_ factor: CGFloat, anchorInWindow: NSPoint) {
        guard let editor = inlineEditor, editor.isActive else { return }
        editor.setManualZoom(editor.currentZoom * factor, anchorInWindow: anchorInWindow)
    }

    func handleEditorZoomStep(_ direction: Int) { inlineEditor?.stepZoom(direction) }
    func handleEditorZoomFit() { inlineEditor?.resetZoomToFit() }
    func handleEditorZoomActual() { inlineEditor?.zoomToActualSize() }
}

#if DEBUG
extension HistoryPreviewController {
    func auditHeader(with image: CGImage, to dir: URL, suffix: String) -> [String] {
        ensureWindowCreated()
        guard let win = window, let root = win.contentView,
              let filmstripBtn, let alwaysOnTopBtn, let bottomDock else {
            return ["History preview unavailable"]
        }
        currentLogicalSize = NSSize(width: max(1, image.width / 2), height: max(1, image.height / 2))
        liveImageView?.setPreviewImageOnly(cgImage: image, logicalSize: currentLogicalSize)
        let sample = Source(title: L("截图 %@", "07:45:40"), pixelWidth: image.width, pixelHeight: image.height,
                            scaleFactor: 2, loadImage: { image })
        var failures: [String] = []
        for (width, count) in [(760, 4), (420, 200), (420, 1)] {
            sources = Array(repeating: sample, count: count)
            currentIndex = count - 1
            rebuildFilmstrip()
            isUpdatingWindowFrame = true
            win.setContentSize(NSSize(width: width, height: width >= 760 ? 520 : 340))
            isUpdatingWindowFrame = false
            updateHeader()
            layoutStage(preservingScrollOrigin: false)
            let isDark = (count == 200)
            ResultWindowChrome.applyAppearance(to: win, dark: isDark)
            let snapBg = NSColor(cgColor: ResultTheme.cgColor(ResultTheme.canvasBg, dark: isDark)) ?? ResultTheme.canvasBg
            DebugSettingsSnapshot.writePNG(root, named: "\(suffix)-history-\(count)", to: dir, background: snapBg)
            if count == 4, let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
                root.cacheDisplay(in: root.bounds, to: rep)
                if let mid = rep.colorAt(x: Int(root.bounds.midX), y: Int(root.bounds.midY)),
                   mid.brightnessComponent > 0.85 {
                    failures.append("History 4: center preview image was obscured by sibling view")
                }
            }
            let topControls: [NSView] = [heading, dimensions, prevButton, position, nextButton,
                                         filmstripBtn, alwaysOnTopBtn, copyButton].compactMap { $0 }
            let top = root.bounds.height - Self.barHeight
            for arrow in [prevButton, nextButton].compactMap({ $0 }) {
                if arrow.isHidden != (count == 1) || (count > 1 && arrow.frame.minY < top) {
                    failures.append("History: navigation must stay in header and disappear on a single image")
                }
            }
            if copyButton.frame.size != NSSize(width: 28, height: 28) || !copyButton.title.isEmpty ||
                copyButton.shortcutHint != nil || copyButton.accessibilityLabel()?.isEmpty != false {
                failures.append("History: compact Copy must stay accessible")
            }
            failures += DebugSettingsSnapshot.checkRow(topControls, "History \(count)")
            for lbl in [heading, dimensions, position] where !lbl.isHidden {
                let cellW = ceil(lbl.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 4000, height: 40)).width ?? 0)
                if lbl.lineBreakMode != .byTruncatingMiddle && lbl.bounds.width < cellW {
                    failures.append("History \(width)pt: '\(lbl.stringValue)' cellWidth \(cellW) > bounds \(lbl.bounds.width)")
                }
            }
            if bottomDock.frame.maxX > root.bounds.width || bottomDock.frame.minX < 0 {
                failures.append("History \(count): bottom dock out of window bounds")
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
            if !showEntry(at: 0, sizeWindow: true) || zoom < 0.95 || !canPanCanvas || scrollView?.contentView.bounds.origin != .zero {
                failures.append("History long-image preview did not open at readable width from top")
            }
            let steadyFrame = win.frame
            _ = showEntry(at: 1, sizeWindow: false)
            if win.frame != steadyFrame {
                failures.append("History preview window jumped size on page step")
            }
            let wBefore = currentImage?.width ?? 0, hBefore = currentImage?.height ?? 0
            rotateCurrent(clockwise: true)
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
        enterInlineEditor()
        guard let ed = inlineEditor, let canvas = ed.annotationCanvas else { return failures + ["History: editor unavailable"] }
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
        if isEditing || currentImage !== original || window !== win || transformedImages[0] != nil {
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

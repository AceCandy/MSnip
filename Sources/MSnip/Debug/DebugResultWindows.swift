#if DEBUG
import AppKit
import MSnipCore

@MainActor
extension DebugSettingsSnapshot {
    /// 文字能装下并不代表能点到。逐行检查同级控件的真实边界，并在窗口坐标中命中按钮中心。
    static func checkRow(_ controls: [NSView?], _ name: String) -> [String] {
        var failures: [String] = []
        let visible = controls.compactMap { $0 }.filter { !$0.isHiddenOrHasHiddenAncestor }
        for (index, view) in visible.enumerated() {
            guard let parent = view.superview, let root = view.window?.contentView else { continue }
            if view.frame.isEmpty || !parent.bounds.contains(view.frame) {
                failures.append("\(name): \(view.frame) outside \(parent.bounds)")
            }
            for other in visible.prefix(index) where other.superview === parent && other.frame.intersects(view.frame) {
                failures.append("\(name): \(other.frame) overlaps \(view.frame)")
            }
            if view is NSTextField { continue }
            let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: root.superview)
            let hit = root.hitTest(point)
            if hit !== view && hit?.isDescendant(of: view) != true {
                failures.append("\(name): \(type(of: view)) at \(view.frame) unreachable")
            }
        }
        return failures
    }

    static func auditNarrowOCR(_ controller: OCRResultController, to dir: URL, suffix: String) -> [String] {
        guard let panel = controller.window, let root = panel.contentView else { return ["OCR unavailable"] }
        panel.delegate = nil
        panel.setContentSize(panel.minSize)
        controller.tableCopyButton.isHidden = false
        controller.relayoutContent()
        writePNG(root, named: "\(suffix)-ocr-narrow", to: dir, background: ResultTheme.canvasBg)
        return checkRow([controller.pinButton, controller.tableCopyButton, controller.copySourceFooterBtn, controller.copyButton], "OCR footer")
            + checkRow([controller.sourceHeaderLabel, controller.statsLabel, controller.ocrEnginePill, controller.mergeModeButton,
                        controller.exactModeButton, controller.sourceSpeakBtn, controller.copySourceMiniBtn], "OCR source")
            + checkRow([controller.transHeaderLabel, controller.sourceLangPill, controller.swapLangBtn, controller.targetLangPill,
                        controller.enginePill, controller.retranslateBtn, controller.transSpeakBtn, controller.copyTransMiniBtn], "OCR languages")
    }

    static func auditFormula(_ controller: LatexResultController, sample: CGImage?, to dir: URL, suffix: String) -> [String] {
        controller.config = LatexRecognitionConfig()
        controller.ensureWindowCreated()
        guard let panel = controller.window, let root = panel.contentView else { return ["Formula unavailable"] }
        panel.delegate = nil
        defer { controller.teardownPreviewWebView() }
        if let sample {
            controller.imageView.image = NSImage(cgImage: sample, size: NSSize(width: sample.width / 2, height: sample.height / 2))
        }
        controller.codeTextView.string = #"\int_0^1 x^2\,dx = \frac{1}{3}"#
        controller.updateStatsLabel()
        controller.syncFormatPills()
        var failures = GeekAccessibility.audit(in: root).map { "Formula: " + $0 }
        for dark in [false, true] {
            if dark {
                panel.setContentSize(panel.minSize)
                controller.noticeLabel.stringValue = L("公式识别引擎")
                controller.noticeBanner.isHidden = false
            }
            controller.applyWindowTheme(dark: dark)
            controller.relayout()
            writePNG(root, named: "\(suffix)-formula-" + (dark ? "narrow" : "light"), to: dir, background: ResultTheme.canvasBg)
            failures += checkRow([controller.codeTitleLabel, controller.copyAsLabel, controller.codeScrollView] + controller.formatButtons, "Formula formats")
            failures += checkRow([controller.previewTitleLabel, controller.noticeBanner, controller.previewView], "Formula preview")
            failures += checkRow([controller.pinButton, controller.statsLabel, controller.copyButton], "Formula footer")
        }
        return failures
    }

    static func auditEditing(_ editor: RecordingTrimWindowController) -> [String] {
        var failures: [String] = []
        func check() {
            failures += checkRow([editor.mediaInfo, editor.gifQualitySeg, editor.formatSeg], "Trim header")
            failures += checkRow([editor.undoBtn, editor.redoBtn, editor.splitBtn, editor.deleteClipBtn, editor.cropBtn,
                                  editor.snapshotBtn, editor.speedSeg, editor.muteBtn, editor.cropRatioSeg, editor.resetCropBtn,
                                  editor.cancelCropBtn, editor.confirmCropBtn], "Trim tools")
            failures += checkRow([editor.playBtn, editor.stepBackBtn, editor.stepFwdBtn, editor.timeLabel, editor.resetAllBtn,
                                  editor.saveBtn, editor.copyBtn], "Trim footer")
            let crop = editor.isEditingCrop
            if (editor.copyBtn?.shortcutHint == "↩") == crop || editor.confirmCropBtn?.isHidden != !crop ||
                editor.gifQualitySeg?.isHidden != (crop || editor.plan.outputFormat != .gif) {
                failures.append("Trim: wrong default action or export controls")
            }
        }
        check()
        if editor.isEditingCrop {
            editor.exitCropMode(commit: false)
            check()
        } else {
            if editor.sourceFormat == .mp4 {
                editor.performUndo()
                check()
                editor.performRedo()
                check()
            }
            editor.enterCropMode()
            check()
            editor.cropDraftRect = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
            editor.syncMediaInfo()
            let draft = editor.mediaInfo.stringValue
            editor.handleReturnKey()
            if editor.isEditingCrop || !editor.plan.hasCrop || draft != editor.mediaInfo.stringValue {
                failures.append("Trim: confirming crop changed the preview dimensions")
            }
            check()
        }
        return failures
    }

    static func auditCollage(_ studio: CollageStudioController, sample: CGImage, to dir: URL, suffix: String) -> [String] {
        studio.ensureWindowBuilt()
        guard let win = studio.window, let root = win.contentView else { return ["Collage unavailable"] }
        win.delegate = nil
        var failures: [String] = []
        func snapshot(_ state: String) {
            studio.layoutUI()
            writePNG(root, named: "\(suffix)-collage-\(state)", to: dir, background: ResultTheme.canvasBg)
            failures += checkRow([studio.titleLabel, studio.countLabel, studio.addFileBtn, studio.addClipBtn, studio.addRecentBtn], "Collage imports")
            failures += checkRow([studio.stripScrollView, studio.stripHint, studio.clearBtn], "Collage filmstrip")
            failures += checkRow([studio.inspectorScroll, studio.annotateBtn, studio.pinBtn, studio.saveBtn, studio.copyBtn], "Collage exports")
            let editor = studio.inlineEditor
            failures += checkRow([editor.backBtn, editor.titleLabel, editor.cropBtn, editor.rotateBtn, editor.flipBtn, editor.revertBtn,
                                  editor.copyOutBtn, editor.pinOutBtn, editor.saveOutBtn, editor.primaryBtn], "Collage editor")
        }
        studio.syncControlsFromOptions()
        studio.applyTheme()
        studio.reloadFilmstrip()
        studio.refreshExportCaption()
        snapshot("default")
        failures += GeekAccessibility.audit(in: root).map { "Collage: " + $0 }
        studio.options.layout = .grid
        studio.options.watermark = .corner
        studio.syncControlsFromOptions()
        studio.items = (1...4).map { studio.makeSourceItem(title: "#\($0)", cgImage: sample, scaleFactor: 2) }
        studio.canvasView?.previewImage = ImageCollageStitcher.stitch(images: studio.items.map(\.cgImage), options: studio.options, maxRefSide: 640)
        if let cg = studio.canvasView?.previewImage { studio.lastRawExportSize = (cg.width, cg.height) }
        studio.reloadFilmstrip()
        studio.refreshExportCaption()
        snapshot("grid")
        studio.items += studio.items + studio.items
        studio.reloadFilmstrip()
        win.setContentSize(win.minSize)
        studio.layoutUI()
        studio.stripScrollView?.contentView.scroll(to: NSPoint(x: 66, y: 0))
        snapshot("narrow")
        studio.inlineEditor.enter(title: L("素材 #%@", 1), cgImage: sample, scaleFactor: 2, mode: .sourceItem(index: 0, hasBackup: true))
        snapshot("editor")
        let editor = studio.inlineEditor
        _ = editor.rotateBtn?.accessibilityPerformPress()
        _ = editor.primaryBtn?.accessibilityPerformPress()
        if editor.isActive || studio.items.first?.cgImage.width != sample.height || studio.items.first?.originalBackup == nil {
            failures.append("Collage: Done must update the source and return to the studio")
        }
        studio.inlineEditor.enter(title: L("标注合成拼图"), cgImage: sample, scaleFactor: 2, mode: .stitchedCollage(hasRevert: true))
        snapshot("annotate")
        studio.options.exportScale = 1
        var copiedWidth = 0
        studio.onCopyCollage = { image, _ in copiedWidth = image.width; return true }
        _ = editor.rotateBtn?.accessibilityPerformPress()
        _ = editor.copyOutBtn?.accessibilityPerformPress()
        if !editor.isActive || copiedWidth != sample.height || editor.copyOutBtn?.symbolName != "checkmark" ||
            studio.editedCollageOverride != nil {
            failures.append("Collage: Copy should export the current draft without applying or dismissing it")
        }
        _ = editor.primaryBtn?.accessibilityPerformPress()
        if editor.isActive || studio.editedCollageOverride?.width != sample.height {
            failures.append("Collage: Done must apply the edited collage exactly once and leave the editor")
        }
        return failures
    }
}
#endif

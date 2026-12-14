import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 拼图工作室原窗口内嵌图片编辑器（零新开窗口：复用工作室顶栏与主舞台，支持单张素材与合成拼图的裁剪/旋转/翻转/11种标注/隐私打码）
@MainActor
final class CollageInlineEditorView: NSView {
    enum Mode {
        case sourceItem(index: Int, hasBackup: Bool)
        case stitchedCollage(hasRevert: Bool)
    }

    var onBack: (() -> Void)?
    var onApplySourceItem: ((Int, CGImage) -> Void)?
    var onRevertSourceItem: ((Int) -> Void)?
    var onCommitStitched: ((CGImage, CGImage, AnnotationDocument, Bool) -> Void)?
    var onRevertStitched: (() -> Void)?
    var onExportStitched: ((CGImage, CGFloat, CollageStudioController.ExportAction) -> Void)?

    let topControlsView = GeekFlippedView(frame: .zero)
    var backBtn, cropBtn, rotateBtn, flipBtn, revertBtn: GeekButton?
    var copyOutBtn, pinOutBtn, saveOutBtn, primaryBtn: GeekButton?
    var titleLabel: NSTextField?

    fileprivate var stageWell: CollageEditorBackdropWellView?
    fileprivate var imageStageView: CollageEditorImageStageView?
    var annotationCanvas: PinAnnotationCanvasView?
    var cropOverlay: PinCropOverlayView?
    var botDiv, bottomDock: GeekSurfaceView?
    let toolbarView = ToolbarView()
    let subbarView = ToolbarSubbarView()

    private(set) var isActive = false
    var mode: Mode = .stitchedCollage(hasRevert: false)
    var baseImage: CGImage?
    var imageScale: CGFloat = 2.0
    var fitZoom: CGFloat = 1.0
    var geometryModified = false

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
        topControlsView.isHidden = true
        buildUI()
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    private func buildUI() {
        let tLbl = NSTextField(labelWithString: "")
        tLbl.font = .systemFont(ofSize: 12.0, weight: .semibold)
        tLbl.lineBreakMode = .byTruncatingTail
        topControlsView.addSubview(tLbl)
        titleLabel = tLbl

        func tBtn(_ title: String, sym: String? = nil, style: GeekButton.Style = .subtle, tip: String? = nil, action: @escaping () -> Void) -> GeekButton {
            let b = GeekButton(title: title, symbol: sym, style: style); b.toolTip = tip; b.onClick = action
            topControlsView.addSubview(b); return b
        }
        backBtn = tBtn(L("返回"), sym: "chevron.left", style: .subtle, tip: L("返回拼图工作台 (Esc)")) { [weak self] in self?.cancelAndExit() }
        cropBtn = tBtn(L("裁剪"), sym: "crop", tip: L("自由框选裁剪画面")) { [weak self] in self?.toggleCropMode() }
        rotateBtn = tBtn(L("旋转"), sym: "rotate.right", tip: L("顺时针无损旋转 90°")) { [weak self] in self?.applyGeometryTransform(ImageTransform.rotateClockwise90) }
        flipBtn = tBtn(L("翻转"), sym: "arrow.left.and.right.righttriangle.left.righttriangle.right", tip: L("水平镜像翻转")) { [weak self] in self?.applyGeometryTransform(ImageTransform.flipHorizontal) }
        revertBtn = tBtn(L("还原"), sym: "arrow.uturn.backward", style: .amberSoft, tip: L("恢复编辑前初始图像")) { [weak self] in self?.handleRevertAction() }

        copyOutBtn = tBtn(L("复制"), sym: "doc.on.doc", tip: L("复制标注后的成品到剪贴板 (⌘C)")) { [weak self] in self?.finishWithExport(.copy) }
        pinOutBtn = tBtn(L("贴图"), sym: "pin", tip: L("将标注后的成品贴到桌面")) { [weak self] in self?.finishWithExport(.pin) }
        saveOutBtn = tBtn(L("保存"), sym: "square.and.arrow.down", tip: L("保存标注后的高清图片 (⌘S)")) { [weak self] in self?.finishWithExport(.save) }
        primaryBtn = tBtn(L("完成 (↩)"), sym: "checkmark", style: .accent, tip: L("应用当前修改并返回 (↩)")) { [weak self] in self?.commitPrimaryAction() }

        let well = CollageEditorBackdropWellView(frame: .zero)
        addSubview(well)
        let imgV = CollageEditorImageStageView(frame: .zero)
        well.addSubview(imgV)

        let bDiv = GeekSurfaceView(frame: .zero, fill: GeekTheme.divider); addSubview(bDiv)
        let bDock = GeekSurfaceView(frame: .zero, fill: GeekTheme.barBg); addSubview(bDock)
        toolbarView.isPinEditorMode = true; toolbarView.showsDragHandle = false; toolbarView.activeTool = .arrow
        subbarView.isPinEditorMode = true; subbarView.activeTool = .arrow
        bDock.addSubview(toolbarView); bDock.addSubview(subbarView)

        let handleBar: (ToolbarView.Action) -> Void = { [weak self] act in self?.handleToolbarAction(act) }
        toolbarView.onAction = handleBar; subbarView.onAction = handleBar

        stageWell = well; imageStageView = imgV; botDiv = bDiv; bottomDock = bDock
    }

    func enter(
        title: String,
        cgImage: CGImage,
        scaleFactor: CGFloat,
        mode: Mode,
        initialDoc: AnnotationDocument = AnnotationDocument(),
        alreadyModifiedGeometry: Bool = false
    ) {
        self.isActive = true
        self.mode = mode
        self.imageScale = max(1.0, scaleFactor)
        self.geometryModified = alreadyModifiedGeometry
        self.isHidden = false
        self.topControlsView.isHidden = false
        titleLabel?.textColor = GeekTheme.inkPrimary

        if toolbarView.activeTool == nil {
            toolbarView.activeTool = .arrow; subbarView.activeTool = .arrow
        }
        loadBaseImage(cgImage, titlePrefix: title, initialDoc: initialDoc)
        configureHeaderButtons()
        layoutEditor()
        if let canvas = annotationCanvas { window?.makeFirstResponder(canvas) }
    }

    func dismissInline() {
        guard isActive || baseImage != nil else { return }
        isActive = false
        isHidden = true
        topControlsView.isHidden = true
        cropOverlay?.removeFromSuperview(); cropOverlay = nil; cropBtn?.style = .subtle
        annotationCanvas?.commitTextField()
        annotationCanvas?.removeFromSuperview(); annotationCanvas = nil
        imageStageView?.cgImage = nil
        baseImage = nil
        AnnotationRenderer.purgeCaches()
    }

    func cancelAndExit() {
        if let ov = cropOverlay {
            ov.removeFromSuperview(); cropOverlay = nil; cropBtn?.style = .subtle
            if let c = annotationCanvas { window?.makeFirstResponder(c) }
            return
        }
        dismissInline()
        onBack?()
    }

    func layoutEditor() {
        let tw = topControlsView.bounds.width, th = topControlsView.bounds.height
        let btnH: CGFloat = 26
        let cy = round((th - btnH) * 0.5)
        // 按钮宽度取设计宽度与文字所需宽度的较大者（英文等较长译文不截断）
        let backW = backBtn?.widthFitting(atLeast: 56) ?? 56
        backBtn?.frame = NSRect(x: 2, y: cy, width: backW, height: btnH)

        var rx = tw - 10
        switch mode {
        case .sourceItem:
            let pw = primaryBtn?.widthFitting(atLeast: 108) ?? 108
            rx -= pw; primaryBtn?.frame = NSRect(x: rx, y: cy, width: pw, height: btnH)
        case .stitchedCollage:
            let pw = primaryBtn?.widthFitting(atLeast: 82) ?? 82
            rx -= pw; primaryBtn?.frame = NSRect(x: rx, y: cy, width: pw, height: btnH)
            for b in [saveOutBtn, pinOutBtn, copyOutBtn] {
                let bw = b?.widthFitting(atLeast: 54) ?? 54
                rx -= bw + 5; b?.frame = NSRect(x: rx, y: cy, width: bw, height: btnH)
            }
        }

        let geoBtns = [cropBtn, rotateBtn, flipBtn, revertBtn].compactMap { $0 }.filter { !$0.isHidden }
        let geoWidths = geoBtns.map { $0.widthFitting(atLeast: 56) }
        let geoW = geoWidths.reduce(0, +) + CGFloat(max(0, geoBtns.count - 1)) * 5
        var gx = max(backW + 84, rx - geoW - 12)
        for (b, bw) in zip(geoBtns, geoWidths) {
            b.frame = NSRect(x: gx, y: cy, width: bw, height: btnH); gx += bw + 5
        }
        let titleMaxW = max(60, (geoBtns.first?.frame.minX ?? rx) - backW - 14)
        if let tLbl = titleLabel {
            GeekTheme.placeCentered(tLbl, x: backW + 8, width: titleMaxW, centerY: th * 0.5)
        }

        let w = bounds.width, h = bounds.height
        let showSub = (annotationCanvas?.activeStyleTool != nil)
        let dockH: CGFloat = showSub
            ? (ToolbarView.barHeight + ToolbarSubbarView.subHeight + 16)
            : (ToolbarView.barHeight + 12)
        botDiv?.frame = NSRect(x: 0, y: h - dockH - 1, width: w, height: 1)
        bottomDock?.frame = NSRect(x: 0, y: h - dockH, width: w, height: dockH)
        // 按撤销 / 重做显示时的宽度居中：它们出现或收起时其余按钮不挪位置
        let undoReserve = toolbarView.hiddenUndoWidth
        toolbarView.frame.origin = NSPoint(x: round((w - toolbarView.frame.width - undoReserve) * 0.5 + undoReserve), y: 6)
        if showSub {
            subbarView.frame.origin = NSPoint(x: round((w - subbarView.frame.width) * 0.5), y: 6 + ToolbarView.barHeight + 4)
        }

        let wellRect = NSRect(x: 10, y: 9, width: max(120, w - 20), height: max(120, h - dockH - 18))
        stageWell?.frame = wellRect
        if baseImage != nil, let canvas = annotationCanvas {
            let availW = max(40, wellRect.width - 20), availH = max(40, wellRect.height - 20)
            fitZoom = max(0.05, min(availW / max(1, canvas.baseSize.width), availH / max(1, canvas.baseSize.height)))
            let dw = round(canvas.baseSize.width * fitZoom), dh = round(canvas.baseSize.height * fitZoom)
            let imgR = NSRect(x: round((wellRect.width - dw) * 0.5), y: round((wellRect.height - dh) * 0.5), width: dw, height: dh)
            stageWell?.imageFrame = imgR
            imageStageView?.frame = imgR; canvas.frame = imgR; cropOverlay?.frame = imgR
        }
    }
}

/// 与预览主画布同款的点阵暗房舞台（让进入/退出原窗口内嵌标注毫无割裂感）
private final class CollageEditorBackdropWellView: NSView {
    var imageFrame: NSRect = .zero { didSet { if oldValue != imageFrame { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let isDark = GeekTheme.isDark
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let p = CGPath(roundedRect: r, cornerWidth: 11.5, cornerHeight: 11.5, transform: nil)
        ctx.saveGState()
        let bg = isDark ? MSnipUITheme.rgba(0x16191FFF) : MSnipUITheme.rgba(0xECEFF4FF)
        ctx.setFillColor(bg.cgColor); ctx.addPath(p); ctx.fillPath()
        ctx.addPath(p); ctx.clip()
        ctx.setFillColor((isDark ? NSColor(white: 1, alpha: 0.055) : MSnipUITheme.rgba(0x1A294711)).cgColor)
        var gy: CGFloat = 12
        while gy < bounds.height - 6 {
            var gx: CGFloat = 12
            while gx < bounds.width - 6 { ctx.fillEllipse(in: CGRect(x: gx, y: gy, width: 1.3, height: 1.3)); gx += 16 }
            gy += 16
        }
        if imageFrame.width > 4 && imageFrame.height > 4 {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 5), blur: 18, color: NSColor.black.withAlphaComponent(isDark ? 0.50 : 0.16).cgColor)
            ctx.setFillColor(MSnipUITheme.rgba(0x00000033).cgColor)
            ctx.fill(imageFrame)
            ctx.restoreGState()
        }
        ctx.restoreGState()
        ctx.saveGState()
        ctx.setStrokeColor(GeekTheme.border.cgColor); ctx.setLineWidth(1.0); ctx.addPath(p); ctx.strokePath()
        ctx.restoreGState()
    }
}

private final class CollageEditorImageStageView: NSView {
    var cgImage: CGImage? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        guard let cg = cgImage, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        let isDark = GeekTheme.isDark
        ctx.setFillColor((isDark ? NSColor(white: 0.22, alpha: 1) : NSColor(white: 0.96, alpha: 1)).cgColor); ctx.fill(bounds)
        ctx.setFillColor((isDark ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.88, alpha: 1)).cgColor)
        var y: CGFloat = 0, row = 0
        while y < bounds.height {
            var x: CGFloat = (row % 2 == 0) ? 0 : 10
            while x < bounds.width { ctx.fill(CGRect(x: x, y: y, width: 10, height: 10)); x += 20 }
            y += 10; row += 1
        }
        NSImage(cgImage: cg, size: bounds.size).draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
        ctx.restoreGState()
    }
}

/// 顶栏标题旁轻量等宽像素元信息胶囊（如 `2 张 · 2448×579`）
final class CollageMetaPillView: NSView {
    var text: String = "" { didSet { if oldValue != text { isHidden = text.isEmpty; needsDisplay = true } } }
    override var isFlipped: Bool { true }

    func fittingWidth() -> CGFloat {
        guard !text.isEmpty else { return 0 }
        return ceil(GeekTheme.measureTextWidth(text, font: .monospacedDigitSystemFont(ofSize: 10.2, weight: .medium))) + 14
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let p = CGPath(roundedRect: r, cornerWidth: r.height * 0.5, cornerHeight: r.height * 0.5, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(GeekTheme.pillSubtle.cgColor); ctx.addPath(p); ctx.fillPath()
        ctx.setStrokeColor(GeekTheme.border.cgColor); ctx.setLineWidth(0.75); ctx.addPath(p); ctx.strokePath()
        GeekTheme.drawText(text, in: r, font: .monospacedDigitSystemFont(ofSize: 10.2, weight: .medium), color: GeekTheme.inkSecondary, align: .center)
        ctx.restoreGState()
    }
}

// MARK: - 内嵌二次标注操作与工具栏

/// 拼图原窗口内嵌编辑器操作扩展：自由裁剪、90°旋转/翻转、11 种标注工具联动与离线隐私敏感信息遮盖
extension CollageInlineEditorView {
    func loadBaseImage(_ cg: CGImage, titlePrefix: String? = nil, initialDoc: AnnotationDocument = AnnotationDocument()) {
        cropOverlay?.removeFromSuperview(); cropOverlay = nil; cropBtn?.style = .subtle
        annotationCanvas?.removeFromSuperview(); annotationCanvas = nil

        baseImage = cg
        imageStageView?.cgImage = cg
        if let p = titlePrefix {
            titleLabel?.stringValue = "\(p) · \(cg.width)×\(cg.height)"
        } else if let cur = titleLabel?.stringValue.components(separatedBy: " · ").first {
            titleLabel?.stringValue = "\(cur) · \(cg.width)×\(cg.height)"
        }

        let baseSz = NSSize(width: max(8, CGFloat(cg.width) / imageScale), height: max(8, CGFloat(cg.height) / imageScale))
        let canvas = PinAnnotationCanvasView(baseSampler: PixelSampler(cgImage: cg), baseSize: baseSz, imageScale: imageScale)
        canvas.doc = initialDoc
        canvas.activeTool = toolbarView.activeTool
        canvas.zoomProvider = { [weak self] in self?.fitZoom ?? 1.0 }
        canvas.onCommit = { [weak self] _ in self?.commitPrimaryAction() }
        canvas.onCancel = { [weak self] in self?.cancelAndExit() }
        canvas.onDocStateChanged = { [weak self] in self?.syncToolbarFromCanvas() }
        stageWell?.addSubview(canvas)
        annotationCanvas = canvas
        syncToolbarFromCanvas()
        layoutEditor()
    }

    func bakeCurrentImage() -> CGImage? {
        guard let canvas = annotationCanvas, let base = baseImage else { return baseImage }
        canvas.commitTextField()
        if canvas.doc.isEmpty { return base }
        return AnnotationRenderer.bakeExportImage(
            sampler: canvas.baseSampler, selection: CGRect(origin: .zero, size: canvas.baseSize),
            imageScale: imageScale, annotations: canvas.doc.objects
        ) ?? base
    }

    func applyGeometryTransform(_ fn: (CGImage) -> CGImage?) {
        guard let cur = bakeCurrentImage(), let transformed = fn(cur) else { return }
        geometryModified = true
        loadBaseImage(transformed)
        configureHeaderButtons()
        if let c = annotationCanvas { window?.makeFirstResponder(c) }
    }

    func toggleCropMode() {
        if let ov = cropOverlay {
            ov.removeFromSuperview(); cropOverlay = nil; cropBtn?.style = .subtle
            if let c = annotationCanvas { window?.makeFirstResponder(c) }
            return
        }
        guard let cur = bakeCurrentImage(), let imgV = imageStageView else { return }
        if annotationCanvas?.doc.isEmpty == false { loadBaseImage(cur) }
        cropBtn?.style = .accent
        let ov = PinCropOverlayView(frame: imgV.frame)
        ov.onCancelCrop = { [weak self] in
            guard let self else { return }
            self.cropOverlay?.removeFromSuperview(); self.cropOverlay = nil; self.cropBtn?.style = .subtle
            if let c = self.annotationCanvas { self.window?.makeFirstResponder(c) }
        }
        ov.onCommitCrop = { [weak self] norm in
            guard let self, let src = self.baseImage else { return }
            let px = max(0, Int((norm.minX * CGFloat(src.width)).rounded()))
            let py = max(0, Int((norm.minY * CGFloat(src.height)).rounded()))
            let pw = max(16, min(src.width - px, Int((norm.width * CGFloat(src.width)).rounded())))
            let ph = max(16, min(src.height - py, Int((norm.height * CGFloat(src.height)).rounded())))
            if let sub = src.cropping(to: CGRect(x: px, y: py, width: pw, height: ph)) {
                self.geometryModified = true
                self.loadBaseImage(ImageTransform.detachedCopy(sub))
                self.configureHeaderButtons()
                if let c = self.annotationCanvas { self.window?.makeFirstResponder(c) }
            }
        }
        stageWell?.addSubview(ov)
        cropOverlay = ov; window?.makeFirstResponder(ov)
    }

    func handleToolbarAction(_ act: ToolbarView.Action) {
        guard let canvas = annotationCanvas else { return }
        canvas.commitTextField()
        switch act {
        case .selectTool(let t): canvas.activeTool = t; syncToolbarFromCanvas(); layoutEditor()
        case .toggleTextCapsule: canvas.togglePinTextCapsule()
        case .selectColor(let c): canvas.applyStyleColor(c); syncToolbarFromCanvas()
        case .selectStroke(let w): canvas.applyStrokeWidth(w); syncToolbarFromCanvas()
        case .undo: canvas.selectedIndex = nil; _ = canvas.doc.undo(); canvas.needsDisplay = true; syncToolbarFromCanvas()
        case .redo: canvas.selectedIndex = nil; _ = canvas.doc.redo(); canvas.needsDisplay = true; syncToolbarFromCanvas()
        case .clearAnnotations: canvas.doc.clearAll(); canvas.selectedIndex = nil; canvas.needsDisplay = true; syncToolbarFromCanvas()
        case .autoRedact:
            guard let img = baseImage else { return }
            let useBlur = (canvas.activeTool == .gaussianBlur), st = canvas.style, bSz = canvas.baseSize
            ToastHUD.show(message: L("正在离线扫描隐私敏感信息…"))
            Task { @MainActor [weak canvas, weak self] in
                let boxes = await VisionTextExtractor.detectSensitiveBoxesOffMain(cgImage: img)
                guard let canvas, !boxes.isEmpty else { ToastHUD.show(message: L("未检测到敏感信息")); return }
                canvas.doc.beginTransaction()
                var objs = canvas.doc.objects
                for nb in boxes {
                    let r = CGRect(x: nb.minX * bSz.width, y: (1 - nb.maxY) * bSz.height, width: nb.width * bSz.width, height: nb.height * bSz.height).insetBy(dx: -3, dy: -2).intersection(CGRect(origin: .zero, size: bSz))
                    if r.width >= 4, r.height >= 4 { objs.append(Annotation(payload: useBlur ? .gaussianBlur(r) : .mosaic(r), style: st)) }
                }
                canvas.doc.replaceObjectsWithoutHistory(objs); canvas.doc.commitTransaction(changed: true)
                canvas.needsDisplay = true; self?.syncToolbarFromCanvas()
                ToastHUD.show(message: L("✓ 已自动遮盖 %@ 处隐私信息", boxes.count))
            }
        case .cancel: cancelAndExit()
        case .confirmCopy: commitPrimaryAction()
        default: break
        }
    }

    func syncToolbarFromCanvas() {
        guard let c = annotationCanvas else { return }
        toolbarView.activeTool = c.activeTool; toolbarView.textCapsule = c.style.textCapsule
        toolbarView.canUndo = c.doc.canUndo; toolbarView.canRedo = c.doc.canRedo
        toolbarView.nextStepNumber = c.doc.nextStepNumber(); toolbarView.colorIndex = c.colorIndex; toolbarView.lineWidth = c.style.lineWidth
        let oldBarW = toolbarView.frame.width
        toolbarView.refreshState()
        let subTool = c.activeStyleTool
        let wasHidden = subbarView.isHidden
        subbarView.activeTool = subTool; subbarView.lineWidth = c.style.lineWidth
        subbarView.colorIndex = c.colorIndex; subbarView.textCapsule = c.style.textCapsule
        subbarView.isHidden = (subTool == nil); subbarView.refresh()
        if wasHidden != subbarView.isHidden || toolbarView.frame.width != oldBarW { layoutEditor() }
        configureHeaderButtons()
    }

    func configureHeaderButtons() {
        let hasDoc = (annotationCanvas?.doc.isEmpty == false)
        switch mode {
        case .sourceItem(_, let hasBackup):
            primaryBtn?.title = L("应用修改 (↩)")
            [copyOutBtn, pinOutBtn, saveOutBtn].forEach { $0?.isHidden = true }
            revertBtn?.isHidden = !(hasBackup || geometryModified || hasDoc)
        case .stitchedCollage(let hasRevert):
            primaryBtn?.title = L("完成 (↩)")
            [copyOutBtn, pinOutBtn, saveOutBtn].forEach { $0?.isHidden = false }
            revertBtn?.isHidden = !(hasRevert || geometryModified || hasDoc)
        }
    }

    func handleRevertAction() {
        switch mode {
        case .sourceItem(let idx, let hasBackup):
            if hasBackup { dismissInline(); onRevertSourceItem?(idx) }
            else { cancelAndExit() }
        case .stitchedCollage:
            dismissInline(); onRevertStitched?()
        }
    }

    func commitPrimaryAction() {
        switch mode {
        case .sourceItem(let idx, _):
            guard let baked = bakeCurrentImage() else { return }
            dismissInline(); onApplySourceItem?(idx, baked)
        case .stitchedCollage:
            guard let base = baseImage, let baked = bakeCurrentImage() else { return }
            let doc = annotationCanvas?.doc ?? AnnotationDocument()
            let geoMod = geometryModified
            dismissInline(); onCommitStitched?(baked, base, doc, geoMod)
        }
    }

    func finishWithExport(_ action: CollageStudioController.ExportAction) {
        guard let base = baseImage, let baked = bakeCurrentImage() else { return }
        let sc = imageScale
        let doc = annotationCanvas?.doc ?? AnnotationDocument()
        let geoMod = geometryModified
        if action != .copy {
            dismissInline()
        }
        onCommitStitched?(baked, base, doc, geoMod)
        onExportStitched?(baked, sc, action)
    }
}

/// 拼图工作室主控制器与原窗口内嵌编辑器的状态桥接扩展
extension CollageStudioController {
    func wireInlineEditorCallbacks() {
        inlineEditor.onBack = { [weak self] in self?.layoutUI() }
        inlineEditor.onApplySourceItem = { [weak self] idx, updated in self?.applyEditedSourceItem(at: idx, cgImage: updated) }
        inlineEditor.onRevertSourceItem = { [weak self] idx in self?.revertSourceItem(at: idx) }
        inlineEditor.onCommitStitched = { [weak self] baked, base, doc, geoMod in
            guard let self else { return }
            if !doc.isEmpty || geoMod {
                self.editedCollageOverride = baked; self.collageEditorBase = base
                self.collageEditorDoc = doc; self.collageEditorGeoModified = geoMod
            } else { self.resetCollageEdits() }
            self.syncAnnotateButtonBadge(); self.layoutUI(); self.schedulePreviewRender()
        }
        inlineEditor.onRevertStitched = { [weak self] in
            guard let self else { return }
            self.resetCollageEdits(); self.layoutUI(); self.schedulePreviewRender()
        }
        inlineEditor.onExportStitched = { [weak self] img, scale, act in self?.deliverStitchedExport(img, scale: scale, action: act) }
    }

    func resetCollageEdits() {
        editedCollageOverride = nil; collageEditorBase = nil
        collageEditorDoc = AnnotationDocument(); collageEditorGeoModified = false
        syncAnnotateButtonBadge()
    }

    func clearDiscardedBackup() {
        backupExpireWork?.cancel(); backupExpireWork = nil
        lastDiscardedCollageBackup = nil
    }

    func invalidateCollageEditsAndRender() {
        if items.isEmpty {
            clearDiscardedBackup(); resetCollageEdits(); schedulePreviewRender(); return
        }
        if let ov = editedCollageOverride, let base = collageEditorBase {
            clearDiscardedBackup()
            lastDiscardedCollageBackup = (ov, base, collageEditorDoc, collageEditorGeoModified)
            let expire = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.clearDiscardedBackup() } }
            backupExpireWork = expire
            DispatchQueue.main.asyncAfter(deadline: .now() + 7.5, execute: expire)
            resetCollageEdits()
            ToastHUD.show(message: L("拼图参数已调整，原合成标注已暂存"), actionTitle: L("恢复标注 ›")) { [weak self] in
                self?.restoreDiscardedCollageEdits()
            }
        } else {
            resetCollageEdits()
        }
        schedulePreviewRender()
    }

    func restoreDiscardedCollageEdits() {
        guard !items.isEmpty, let bak = lastDiscardedCollageBackup else { clearDiscardedBackup(); return }
        editedCollageOverride = bak.override; collageEditorBase = bak.base
        collageEditorDoc = bak.doc; collageEditorGeoModified = bak.geoMod
        clearDiscardedBackup()
        syncAnnotateButtonBadge(); schedulePreviewRender()
    }

    func syncAnnotateButtonBadge() {
        let active = (editedCollageOverride != nil)
        annotateBtn?.title = active ? L("已标注") : L("标注")
        annotateBtn?.style = active ? .amberSoft : .subtle
    }

    func openSourceEditor(at index: Int) {
        guard items.indices.contains(index) else { return }
        colorPopover.closeIfShown()
        let it = items[index]
        inlineEditor.enter(title: L("素材 #%@", index + 1), cgImage: it.cgImage, scaleFactor: it.scaleFactor,
                           mode: .sourceItem(index: index, hasBackup: it.originalBackup != nil))
        layoutUI()
    }

    func openCollageEditor() {
        colorPopover.closeIfShown()
        let refScale = items.last?.scaleFactor ?? 2.0
        if let existingBase = collageEditorBase {
            inlineEditor.enter(title: L("标注合成拼图"), cgImage: existingBase, scaleFactor: refScale,
                               mode: .stitchedCollage(hasRevert: editedCollageOverride != nil),
                               initialDoc: collageEditorDoc, alreadyModifiedGeometry: collageEditorGeoModified)
            layoutUI(); return
        }
        let imgs = items.map(\.cgImage), opts = options
        guard !imgs.isEmpty else { return }
        Task { @MainActor [weak self] in
            let hd = await Task.detached(priority: .userInitiated) { ImageCollageStitcher.stitch(images: imgs, options: opts, maxRefSide: 2400) }.value
            guard let self, let hd else { return }
            self.inlineEditor.enter(title: L("标注合成拼图"), cgImage: hd, scaleFactor: refScale, mode: .stitchedCollage(hasRevert: false))
            self.layoutUI()
        }
    }

    func applyEditedSourceItem(at index: Int, cgImage: CGImage) {
        guard items.indices.contains(index) else { layoutUI(); return }
        if items[index].originalBackup == nil { items[index].originalBackup = items[index].cgImage }
        items[index].cgImage = cgImage
        items[index].thumbnail = ImageOrientationLoader.makeThumbnailNSImage(from: cgImage, maxPixelSize: 240)
        reloadFilmstrip(); layoutUI(); invalidateCollageEditsAndRender()
    }

    func transformSourceItem(at index: Int, using fn: (CGImage) -> CGImage?) {
        guard items.indices.contains(index), let next = fn(items[index].cgImage) else { return }
        applyEditedSourceItem(at: index, cgImage: next)
    }

    func revertSourceItem(at index: Int) {
        guard items.indices.contains(index), let orig = items[index].originalBackup else { layoutUI(); return }
        items[index].cgImage = orig; items[index].originalBackup = nil
        items[index].thumbnail = ImageOrientationLoader.makeThumbnailNSImage(from: orig, maxPixelSize: 240)
        reloadFilmstrip(); layoutUI(); invalidateCollageEditsAndRender()
    }
}

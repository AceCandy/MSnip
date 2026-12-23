import AppKit
import CoreGraphics
import Foundation
import MSnipCore

enum ImageEditorExportAction {
    case copy, pin, save, saveAs
}

/// 通用原窗口内嵌图片编辑器（供大图预览窗、暂存架/截后/长截图直接标注与拼图工作室共同复用）：
/// - 支持自由裁剪、无损 90° 旋转、水平镜像翻转、11 种标注工具与离线隐私自动打码；
/// - 舞台自带滚轮/捏合缩放与长图可读宽度起读滚动，滚动长截图不再被压缩成细线。
@MainActor
final class ImageInlineEditorView: NSView {
    enum Mode {
        case sourceItem(index: Int, hasBackup: Bool)
        case stitchedCollage(hasRevert: Bool)
        case preview(writesToCollage: Bool, hasRevert: Bool)
    }

    struct CommitResult {
        let mode: Mode
        let baked: CGImage
        let base: CGImage
        let doc: AnnotationDocument
        let geometryModified: Bool
        let hasChanges: Bool
    }

    private static let minZoom: CGFloat = 0.08
    private static let maxZoom: CGFloat = 6.0

    var onBack: (() -> Void)?
    var onCommit: ((CommitResult) -> Void)?
    var onRevert: ((Mode) -> CGImage?)?
    var onExport: ((CGImage, CGFloat, ImageEditorExportAction) -> Void)?

    let topControlsView = GeekFlippedView(frame: .zero)
    var backBtn, cropBtn, rotateBtn, flipBtn, revertBtn: GeekButton?
    var copyOutBtn, pinOutBtn, saveOutBtn, primaryBtn: GeekButton?
    var titleLabel: NSTextField?
    private var titlePrefix = ""

    private let backdrop = PreviewStageView.makeStudioBackdrop()
    var stageScrollView: NSScrollView?
    var stageDocView: GeekCustomDrawView?
    var imageStageView: GeekCustomDrawView?
    private var stageImageFrame: NSRect = .zero
    var annotationCanvas: PinAnnotationCanvasView?
    var cropOverlay: PinCropOverlayView?
    private let bottomDock = GeekCustomDrawView(allowWindowDrag: false)
    let toolbarView = ToolbarView(embedded: true)
    let subbarView = ToolbarSubbarView(embedded: true)

    private(set) var isActive = false
    var mode: Mode = .stitchedCollage(hasRevert: false)
    var baseImage: CGImage?
    private var initialEntryImage: CGImage?
    var imageScale: CGFloat = 2.0
    var currentZoom: CGFloat = 1.0
    var autoFitZoom: CGFloat = 1.0
    private var isManualZoom = false
    private(set) var isLongReadableFit = false
    var geometryModified = false

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    var hasUnsavedChanges: Bool {
        geometryModified || (annotationCanvas?.doc.isEmpty == false)
    }

    var canScrollStage: Bool {
        guard let sv = stageScrollView, let doc = stageDocView else { return false }
        let vp = sv.contentView.bounds.size
        return doc.frame.width > vp.width + 1.0 || doc.frame.height > vp.height + 1.0
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
        topControlsView.isHidden = true
        clipsToBounds = true
        buildUI()
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    private static func isDarkAppearance(of view: NSView) -> Bool {
        view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func buildUI() {
        let tLbl = NSTextField(labelWithString: "")
        tLbl.font = .systemFont(ofSize: 11.5, weight: .medium)
        tLbl.lineBreakMode = .byTruncatingTail
        topControlsView.addSubview(tLbl)
        titleLabel = tLbl

        func tBtn(_ title: String, sym: String? = nil, style: GeekButton.Style = .ghost, tip: String? = nil, action: @escaping () -> Void) -> GeekButton {
            let b = GeekButton(title: title, symbol: sym, style: style)
            b.usesCompactSpacing = true
            b.toolTip = tip; b.onClick = action
            topControlsView.addSubview(b); return b
        }
        backBtn = tBtn(L("返回"), sym: "chevron.left", tip: L("返回拼图工作台 (Esc)")) { [weak self] in self?.cancelAndExit() }
        cropBtn = tBtn(L("裁剪"), sym: "crop", tip: L("自由框选裁剪画面")) { [weak self] in self?.toggleCropMode() }
        rotateBtn = tBtn(L("旋转"), sym: "rotate.right", tip: L("顺时针无损旋转 90°")) { [weak self] in self?.applyGeometryTransform(ImageTransform.rotateClockwise90) }
        flipBtn = tBtn(L("翻转"), sym: "arrow.left.and.right.righttriangle.left.righttriangle.right", tip: L("水平镜像翻转")) { [weak self] in self?.applyGeometryTransform(ImageTransform.flipHorizontal) }
        revertBtn = tBtn(L("还原"), sym: "arrow.uturn.backward", tip: L("恢复编辑前初始图像")) { [weak self] in self?.handleRevertAction() }

        copyOutBtn = tBtn("", sym: "doc.on.doc", tip: L("复制标注后的成品到剪贴板 (⌘C)")) { [weak self] in self?.finishWithExport(.copy) }
        pinOutBtn = tBtn(L("贴图"), sym: "pin", tip: L("将标注后的成品贴到桌面")) { [weak self] in self?.finishWithExport(.pin) }
        saveOutBtn = tBtn(L("保存"), sym: "square.and.arrow.down", tip: L("保存标注后的高清图片 (⌘S)")) { [weak self] in self?.finishWithExport(.save) }
        copyOutBtn?.setAccessibilityLabel(L("复制"))
        primaryBtn = tBtn(L("完成"), tip: L("应用当前修改并返回 (↩)")) { [weak self] in self?.commitPrimaryAction() }

        addSubview(backdrop)

        let sv = NSScrollView(frame: .zero)
        sv.drawsBackground = false; sv.borderType = .noBorder
        sv.verticalScroller = MSnipSlimScroller(); sv.horizontalScroller = MSnipSlimScroller()
        sv.hasVerticalScroller = true; sv.hasHorizontalScroller = true
        sv.autohidesScrollers = true; sv.scrollerStyle = .overlay
        sv.verticalScrollElasticity = .automatic; sv.horizontalScrollElasticity = .automatic
        sv.clipsToBounds = true

        let doc = GeekCustomDrawView(allowWindowDrag: false) { [weak self] view, ctx, _ in
            guard let self, self.stageImageFrame.width > 4, self.stageImageFrame.height > 4 else { return }
            let dark = Self.isDarkAppearance(of: view)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 5), blur: 18, color: NSColor.black.withAlphaComponent(dark ? 0.5 : 0.16).cgColor)
            ctx.setFillColor(MSnipUITheme.rgba(0x00000033).cgColor)
            ctx.fill(self.stageImageFrame)
            ctx.restoreGState()
        }
        doc.clipsToBounds = true
        sv.documentView = doc
        addSubview(sv)

        let imgV = GeekCustomDrawView(allowWindowDrag: false) { [weak self] view, ctx, b in
            guard let cg = self?.baseImage else { return }
            ctx.saveGState()
            ctx.clip(to: b)
            CollagePreviewCanvasView.drawCheckerboard(in: b, ctx: ctx, isDark: Self.isDarkAppearance(of: view))
            NSImage(cgImage: cg, size: b.size).draw(in: b, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            ctx.restoreGState()
        }
        imgV.clipsToBounds = true
        doc.addSubview(imgV)

        bottomDock.onDraw = { [weak self] view, ctx, bounds in
            guard let self else { return }
            let dark = Self.isDarkAppearance(of: view)
            let fill = dark ? NSColor(srgbRed: 0.13, green: 0.15, blue: 0.20, alpha: 0.90) : NSColor(white: 0.99, alpha: 0.92)
            let stroke = NSColor(white: dark ? 1 : 0, alpha: dark ? 0.18 : 0.11)
            ctx.drawRoundedRect(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 19, fill: fill.cgColor, stroke: stroke.cgColor, lineWidth: 0.8)
            if !subbarView.isHidden && toolbarView.frame.midY == subbarView.frame.midY {
                let x = round((toolbarView.frame.maxX + subbarView.frame.minX) * 0.5)
                ctx.setFillColor(NSColor(white: dark ? 1 : 0, alpha: dark ? 0.15 : 0.10).cgColor)
                ctx.fill(CGRect(x: x, y: bounds.midY - 8, width: 1, height: 16))
            }
        }
        addSubview(bottomDock)
        toolbarView.showsPinEditorActions = false
        toolbarView.isPinEditorMode = true; toolbarView.showsDragHandle = false; toolbarView.activeTool = .arrow
        subbarView.isPinEditorMode = true; subbarView.activeTool = .arrow
        bottomDock.addSubview(toolbarView); bottomDock.addSubview(subbarView)

        let handleBar: (ToolbarView.Action) -> Void = { [weak self] act in self?.handleToolbarAction(act) }
        toolbarView.onAction = handleBar; subbarView.onAction = handleBar

        stageScrollView = sv; stageDocView = doc; imageStageView = imgV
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
        self.initialEntryImage = cgImage
        self.isManualZoom = false
        self.isHidden = false
        self.topControlsView.isHidden = false
        titleLabel?.textColor = ResultTheme.inkMuted

        if toolbarView.activeTool == nil {
            toolbarView.activeTool = .arrow; subbarView.activeTool = .arrow
        }
        loadBaseImage(cgImage, titlePrefix: title, initialDoc: initialDoc, resetScroll: true)
        if let canvas = annotationCanvas { window?.makeFirstResponder(canvas) }
    }

    func dismissInline() {
        guard isActive || baseImage != nil else { return }
        isActive = false
        copyOutBtn?.resetCopyFeedback()
        isHidden = true
        topControlsView.isHidden = true
        cropOverlay?.removeFromSuperview(); cropOverlay = nil; cropBtn?.style = .ghost
        annotationCanvas?.commitTextField()
        annotationCanvas?.removeFromSuperview(); annotationCanvas = nil
        baseImage = nil
        initialEntryImage = nil
        isManualZoom = false
        imageStageView?.needsDisplay = true
        AnnotationRenderer.purgeCaches()
    }

    func cancelAndExit() {
        if let ov = cropOverlay {
            ov.removeFromSuperview(); cropOverlay = nil; cropBtn?.style = .ghost
            if let c = annotationCanvas { window?.makeFirstResponder(c) }
            return
        }
        dismissInline()
        onBack?()
    }

    // 长文案或窄窗收起图标旁的文字，保留「完成」和所有按钮的悬停说明。
    private func layoutHeaderActions() {
        let tw = topControlsView.bounds.width
        let y = round((topControlsView.bounds.height - 28) * 0.5)
        let buttons = [primaryBtn, saveOutBtn, pinOutBtn, copyOutBtn, revertBtn, flipBtn, rotateBtn, cropBtn]
            .compactMap { $0 }.filter { !$0.isHidden }
        let backW = tw < 390 ? 28 : (backBtn?.widthFitting(atLeast: 56) ?? 56)
        backBtn?.showsIconOnly = backW == 28
        backBtn?.frame = NSRect(x: 2, y: y, width: backW, height: 28)

        let left = backW + 8
        var x = tw - 12
        let total = buttons.reduce(CGFloat.zero) { $0 + $1.fittingWidth + 6 }
        let compact = total > x - left
        for button in buttons {
            button.showsIconOnly = compact && button !== primaryBtn
            let width = button.showsIconOnly || button === copyOutBtn ? 28 : button.fittingWidth
            x -= width
            button.frame = NSRect(x: x, y: y, width: width, height: 28)
            x -= tw < 390 ? 4 : 6
        }
        guard let titleLabel, let image = baseImage else { return }
        let width = max(0, x - left)
        let size = "\(image.width) × \(image.height) px"
        let title = NSAttributedString(string: titlePrefix, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold), .foregroundColor: ResultTheme.inkPrimary
        ])
        let detail = NSAttributedString(string: "   " + size, attributes: [
            .font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: ResultTheme.inkMuted
        ])
        let full = NSMutableAttributedString(attributedString: title)
        full.append(detail)
        let label = [full, title, detail].first { ceil($0.size().width) + 5 <= width }
        titleLabel.isHidden = label == nil
        if let label {
            titleLabel.attributedStringValue = label
            titleLabel.toolTip = label === full ? nil : full.string
            GeekTheme.placeCentered(titleLabel, x: left, width: width, centerY: y + 14)
        }
    }

    func layoutEditor(resetScroll: Bool = false) {
        layoutHeaderActions()
        let w = bounds.width, h = bounds.height
        // 用撤销组出现时的宽度判断是否换行，首次绘制不会推动其他工具或改变画布缩放。
        let reserve = toolbarView.hiddenUndoWidth
        let main = toolbarView.frame.width + reserve
        let style = subbarView.isHidden ? 0 : subbarView.frame.width
        let gap: CGFloat = 10, pad: CGFloat = 6
        let combined = main + (style > 0 ? gap + style : 0)
        let stacked = style > 0 && combined + 2 * pad + 24 > w
        let width = stacked ? max(main, style) : combined
        let dockH = ToolbarView.barHeight + 4 + (stacked ? ToolbarSubbarView.subHeight + 2 : 0)
        let inset = stacked ? 0 : reserve
        // 撤销组只向左展开。用展开前后两个中心的中点对齐，尽量缩小视觉偏移。
        let undo = reserve + toolbarView.leadingUndoWidth
        let dockX = stacked ? round((w - width) * 0.5) : max(pad + 12, round((w - width - undo * 0.5) * 0.5))
        bottomDock.frame = NSRect(x: dockX - pad + inset, y: h - dockH - 12,
                                  width: width + 2 * pad - inset, height: dockH)
        let mainX = stacked ? max(0, round((width - main - undo * 0.5) * 0.5)) + reserve : 0
        toolbarView.frame.origin = NSPoint(x: mainX + pad, y: 2)
        if style > 0 {
            subbarView.frame.origin = stacked
                ? NSPoint(x: round((width - style) * 0.5) + pad, y: ToolbarView.barHeight + 4)
                : NSPoint(x: toolbarView.frame.maxX + gap, y: 3)
        }
        bottomDock.needsDisplay = true
        backdrop.frame = bounds
        stageScrollView?.frame = NSRect(x: 0, y: 0, width: w, height: max(1, h - dockH - 14))
        layoutStageContent(preservingScrollOrigin: !resetScroll, resetToTopIfLong: resetScroll)
    }

    private static let stagePad: CGFloat = 14

    private func computeAutoZoom(baseSize: NSSize, viewport: NSSize) -> (zoom: CGFloat, longMode: Bool) {
        let availW = max(40, viewport.width - Self.stagePad * 2)
        let availH = max(40, viewport.height - Self.stagePad * 2)
        let fitW = availW / max(1, baseSize.width)
        let fitH = availH / max(1, baseSize.height)
        let aspect = baseSize.height / max(1, baseSize.width)
        let invAspect = baseSize.width / max(1, baseSize.height)
        if aspect >= 2.2 && baseSize.height > availH * 1.15 {
            return (max(Self.minZoom, min(1.0, fitW)), true)
        }
        if invAspect >= 2.4 && baseSize.width > availW * 1.25 {
            return (max(Self.minZoom, min(1.0, fitH)), true)
        }
        return (max(0.05, min(2.0, min(fitW, fitH))), false)
    }

    func layoutStageContent(preservingScrollOrigin: Bool, resetToTopIfLong: Bool = false) {
        guard baseImage != nil, let canvas = annotationCanvas, let sv = stageScrollView, let doc = stageDocView else { return }
        let vp = sv.contentView.bounds.size
        guard vp.width > 10, vp.height > 10 else { return }
        let (autoZ, longMode) = computeAutoZoom(baseSize: canvas.baseSize, viewport: vp)
        autoFitZoom = autoZ
        isLongReadableFit = longMode
        if !isManualZoom { currentZoom = autoZ }

        let prevOrigin = sv.contentView.bounds.origin
        let dw = max(1, floor(canvas.baseSize.width * currentZoom))
        let dh = max(1, floor(canvas.baseSize.height * currentZoom))
        let pad = Self.stagePad
        let docW = max(vp.width, dw + pad * 2)
        let docH = max(vp.height, dh + pad * 2)
        let imgR = NSRect(x: round((docW - dw) * 0.5), y: round((docH - dh) * 0.5), width: dw, height: dh)

        doc.frame = NSRect(origin: .zero, size: NSSize(width: docW, height: docH))
        if stageImageFrame != imgR { stageImageFrame = imgR; doc.needsDisplay = true }
        imageStageView?.frame = imgR
        canvas.frame = imgR
        cropOverlay?.frame = imgR
        canvas.needsDisplay = true

        if resetToTopIfLong || !preservingScrollOrigin {
            let targetX = max(0, round((docW - vp.width) * 0.5))
            let targetY: CGFloat = longMode ? 0 : max(0, round((docH - vp.height) * 0.5))
            sv.contentView.scroll(to: NSPoint(x: targetX, y: targetY))
            sv.reflectScrolledClipView(sv.contentView)
        } else {
            let maxX = max(0, docW - vp.width), maxY = max(0, docH - vp.height)
            sv.contentView.scroll(to: NSPoint(x: min(max(0, prevOrigin.x), maxX), y: min(max(0, prevOrigin.y), maxY)))
            sv.reflectScrolledClipView(sv.contentView)
        }
    }

    func setManualZoom(_ targetZoom: CGFloat, anchorInWindow: NSPoint?) {
        guard cropOverlay == nil, let sv = stageScrollView, let doc = stageDocView, let canvas = annotationCanvas else { return }
        canvas.commitTextField()
        let clamped = min(Self.maxZoom, max(Self.minZoom, targetZoom))
        guard abs(clamped - currentZoom) > 0.0005 else { return }

        let oldZoom = max(0.05, currentZoom)
        let vp = sv.contentView.bounds.size
        let anchorInClip: NSPoint
        if let pt = anchorInWindow {
            anchorInClip = sv.contentView.convert(pt, from: nil)
        } else {
            anchorInClip = NSPoint(x: sv.contentView.bounds.midX, y: sv.contentView.bounds.midY)
        }
        let anchorInDoc = doc.convert(anchorInClip, from: sv.contentView)
        let normX = (anchorInDoc.x - stageImageFrame.minX) / oldZoom
        let normY = (anchorInDoc.y - stageImageFrame.minY) / oldZoom

        isManualZoom = true
        currentZoom = clamped
        layoutStageContent(preservingScrollOrigin: true)

        let newDocX = stageImageFrame.minX + normX * currentZoom
        let newDocY = stageImageFrame.minY + normY * currentZoom
        let offsetInVpX = anchorInClip.x - sv.contentView.bounds.minX
        let offsetInVpY = anchorInClip.y - sv.contentView.bounds.minY
        let maxX = max(0, doc.frame.width - vp.width), maxY = max(0, doc.frame.height - vp.height)
        sv.contentView.scroll(to: NSPoint(
            x: min(max(0, round(newDocX - offsetInVpX)), maxX),
            y: min(max(0, round(newDocY - offsetInVpY)), maxY)
        ))
        sv.reflectScrolledClipView(sv.contentView)
    }

    func stepZoom(_ direction: Int) {
        let factor: CGFloat = direction > 0 ? 1.25 : (1.0 / 1.25)
        setManualZoom(currentZoom * factor, anchorInWindow: nil)
    }

    func resetZoomToFit() {
        guard cropOverlay == nil else { return }
        annotationCanvas?.commitTextField()
        isManualZoom = false
        layoutStageContent(preservingScrollOrigin: false, resetToTopIfLong: true)
    }

    func zoomToActualSize() {
        setManualZoom(1.0, anchorInWindow: nil)
    }

    /// 供宿主窗口在编辑态拦截 ⌘/⌃+滚轮、双指捏合缩放，以及失焦后的 Esc / ↩ 快捷操作
    func handleEvent(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard isActive else { return false }
        switch event.type {
        case .scrollWheel where !event.modifierFlags.intersection([.command, .control]).isEmpty:
            let raw = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : (event.scrollingDeltaY * 14.0)
            if abs(raw) > 0.01 { setManualZoom(currentZoom * pow(1.006, raw), anchorInWindow: event.locationInWindow) }
            return true
        case .magnify:
            setManualZoom(currentZoom * max(0.25, 1.0 + event.magnification), anchorInWindow: event.locationInWindow)
            return true
        case .keyDown where event.shortcutModifiers.isEmpty:
            if let tv = window.firstResponder as? NSTextView {
                guard event.keyCode == 53, annotationCanvas?.textField == nil, !tv.hasMarkedText() else { return false }
                window.makeFirstResponder(nil)
                return true
            }
            if window.firstResponder is PinAnnotationCanvasView || window.firstResponder is PinCropOverlayView {
                return false
            }
            if event.keyCode == 53 {
                if let crop = cropOverlay { crop.onCancelCrop?() } else { cancelAndExit() }
                return true
            }
            if event.keyCode == 36 || event.keyCode == 76 {
                if let crop = cropOverlay { crop.commitCurrentCrop() } else { commitPrimaryAction() }
                return true
            }
            return false
        default:
            return false
        }
    }

    /// 供宿主窗口复用的编辑态 ⌘ 快捷键路由；返回 `nil` 时交回 `super.performKeyEquivalent`
    func handleKeyEquivalent(_ event: NSEvent, in window: NSWindow) -> Bool? {
        guard isActive else { return nil }
        let flags = event.shortcutModifiers
        let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == .command && ch == "w" { window.close(); return true }
        if flags == .command || flags == [.command, .shift] {
            if ch == "=" || ch == "+" { stepZoom(1); return true }
            if ch == "-" || ch == "_" { stepZoom(-1); return true }
            if ch == "0" { resetZoomToFit(); return true }
            if flags == .command && ch == "1" { zoomToActualSize(); return true }
        }
        let isSave = ch == "s" && (flags == .command || flags == [.command, .shift])
        func triggerSave() {
            switch mode {
            case .sourceItem, .preview(writesToCollage: true, _):
                commitPrimaryAction()
            case .stitchedCollage:
                finishWithExport(.save)
            case .preview(writesToCollage: false, _):
                finishWithExport(flags.contains(.shift) ? .saveAs : .save)
            }
        }
        if window.firstResponder is NSTextView {
            if isSave { triggerSave(); return true }
            return nil
        }
        if let canvas = window.firstResponder as? PinAnnotationCanvasView {
            if isSave { triggerSave(); return true }
            if flags == .command && ch == "c" && canvas.selectedIndex == nil { finishWithExport(.copy); return true }
            return canvas.performKeyEquivalent(with: event)
        }
        if flags == .command && ch == "c" { finishWithExport(.copy); return true }
        if window.firstResponder is PinCropOverlayView { return false }
        if isSave { triggerSave(); return true }
        if flags == .command && ch == "v" { return true }
        return nil
    }
}

// MARK: - 内嵌二次标注操作与工具栏

extension ImageInlineEditorView {
    func loadBaseImage(_ cg: CGImage, titlePrefix: String? = nil, initialDoc: AnnotationDocument = AnnotationDocument(), resetScroll: Bool = false) {
        copyOutBtn?.resetCopyFeedback()
        cropOverlay?.removeFromSuperview(); cropOverlay = nil; cropBtn?.style = .ghost
        annotationCanvas?.removeFromSuperview(); annotationCanvas = nil

        baseImage = cg
        imageStageView?.needsDisplay = true
        if let titlePrefix { self.titlePrefix = titlePrefix }
        if resetScroll { isManualZoom = false }

        let baseSz = NSSize(width: max(8, CGFloat(cg.width) / imageScale), height: max(8, CGFloat(cg.height) / imageScale))
        let canvas = PinAnnotationCanvasView(baseSampler: PixelSampler(cgImage: cg), baseSize: baseSz, imageScale: imageScale)
        canvas.doc = initialDoc
        canvas.activeTool = toolbarView.activeTool
        canvas.zoomProvider = { [weak self] in self?.currentZoom ?? 1.0 }
        canvas.onCommit = { [weak self] _ in self?.commitPrimaryAction() }
        canvas.onCancel = { [weak self] in self?.cancelAndExit() }
        canvas.onDocStateChanged = { [weak self] in self?.syncToolbarFromCanvas() }
        stageDocView?.addSubview(canvas)
        annotationCanvas = canvas
        syncToolbarFromCanvas()
        layoutEditor(resetScroll: resetScroll)
    }

    func bakeCurrentImage() -> CGImage? {
        guard let canvas = annotationCanvas, let base = baseImage else { return baseImage }
        canvas.commitTextField()
        if canvas.doc.isEmpty { return base }
        let image = AnnotationRenderer.bakeExportImage(
            sampler: canvas.baseSampler, selection: CGRect(origin: .zero, size: canvas.baseSize),
            imageScale: imageScale, annotations: canvas.doc.objects
        )
        if image == nil { NSSound.beep() }
        return image
    }

    private func croppedImage(_ src: CGImage, in norm: CGRect) -> CGImage? {
        let px = max(0, Int((norm.minX * CGFloat(src.width)).rounded()))
        let py = max(0, Int((norm.minY * CGFloat(src.height)).rounded()))
        let pw = max(16, min(src.width - px, Int((norm.width * CGFloat(src.width)).rounded())))
        let ph = max(16, min(src.height - py, Int((norm.height * CGFloat(src.height)).rounded())))
        guard let sub = src.cropping(to: CGRect(x: px, y: py, width: pw, height: ph)) else { return nil }
        return ImageTransform.detachedCopy(sub)
    }

    func applyGeometryTransform(_ fn: (CGImage) -> CGImage?) {
        guard let cur = bakeCurrentImage(), let transformed = fn(cur) else { return }
        geometryModified = true
        loadBaseImage(transformed, resetScroll: true)
        if let c = annotationCanvas { window?.makeFirstResponder(c) }
    }

    func toggleCropMode() {
        if let ov = cropOverlay {
            ov.removeFromSuperview(); cropOverlay = nil; cropBtn?.style = .ghost
            if let c = annotationCanvas { window?.makeFirstResponder(c) }
            return
        }
        guard baseImage != nil, let imgV = imageStageView else { return }
        annotationCanvas?.commitTextField()
        cropBtn?.style = .accent
        let ov = PinCropOverlayView(frame: imgV.frame)
        ov.onCancelCrop = { [weak self] in
            guard let self else { return }
            self.cropOverlay?.removeFromSuperview(); self.cropOverlay = nil; self.cropBtn?.style = .ghost
            if let c = self.annotationCanvas { self.window?.makeFirstResponder(c) }
        }
        ov.onCommitCrop = { [weak self] norm in
            guard let self, let src = self.bakeCurrentImage(), let sub = self.croppedImage(src, in: norm) else { return }
            self.geometryModified = true
            self.loadBaseImage(sub, resetScroll: true)
            if let c = self.annotationCanvas { self.window?.makeFirstResponder(c) }
        }
        stageDocView?.addSubview(ov)
        cropOverlay = ov; window?.makeFirstResponder(ov)
    }

    func handleToolbarAction(_ act: ToolbarView.Action) {
        guard let canvas = annotationCanvas else { return }
        canvas.commitTextField()
        switch act {
        case .selectTool(let t): canvas.activeTool = t; syncToolbarFromCanvas(); layoutEditor()
        case .toggleTextCapsule: canvas.togglePinTextCapsule()
        case .selectArrowStyle(let s): canvas.applyArrowStyle(s)
        case .toggleDashed: canvas.toggleDashed()
        case .selectShapeStyle(let s): canvas.applyShapeStyle(s)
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
        let oldBarW = toolbarView.frame.width, oldSubW = subbarView.frame.width
        toolbarView.refreshState()
        let subTool = c.activeStyleTool
        let wasHidden = subbarView.isHidden
        subbarView.activeTool = subTool; subbarView.lineWidth = c.style.lineWidth
        subbarView.colorIndex = c.colorIndex; subbarView.textCapsule = c.style.textCapsule
        subbarView.arrowStyle = c.style.arrowStyle; subbarView.dashed = c.style.dashed; subbarView.shapeStyle = c.style.shapeStyle
        subbarView.isHidden = (subTool == nil); subbarView.refresh()
        if wasHidden != subbarView.isHidden || toolbarView.frame.width != oldBarW || subbarView.frame.width != oldSubW { layoutEditor() }
        configureHeaderButtons()
    }

    func configureHeaderButtons() {
        let showExports: Bool
        let canRevert: Bool
        let primaryTip: String
        switch mode {
        case .sourceItem(_, let hasBackup):
            showExports = false
            canRevert = hasBackup
            primaryTip = L("应用当前修改并返回 (↩)")
        case .stitchedCollage(let hasRevert):
            showExports = true
            canRevert = hasRevert
            primaryTip = L("应用当前修改并返回 (↩)")
        case .preview(let writesToCollage, let hasRevert):
            showExports = !writesToCollage
            canRevert = hasRevert
            primaryTip = writesToCollage ? L("应用当前修改并写回拼图 (↩)") : L("应用当前修改并返回预览 (↩)")
        }
        if case .preview = mode { backBtn?.toolTip = L("返回大图预览 (Esc)") }
        else { backBtn?.toolTip = L("返回拼图工作台 (Esc)") }
        primaryBtn?.toolTip = primaryTip
        primaryBtn?.ghostTint = GeekTheme.accent
        [copyOutBtn, pinOutBtn, saveOutBtn].forEach { $0?.isHidden = !showExports }
        // 不隐藏「还原」，连续点两次「旋转」时第二次仍要命中同一个按钮。
        revertBtn?.isEnabled = canRevert || hasUnsavedChanges
        layoutHeaderActions()
    }

    func handleRevertAction() {
        switch mode {
        case .sourceItem(_, let hasBackup):
            if hasBackup { let m = mode; dismissInline(); _ = onRevert?(m) }
            else { cancelAndExit() }
        case .stitchedCollage:
            let m = mode; dismissInline(); _ = onRevert?(m)
        case .preview(let writesToCollage, _):
            guard let orig = onRevert?(mode) ?? initialEntryImage else { return }
            geometryModified = false
            mode = .preview(writesToCollage: writesToCollage, hasRevert: false)
            loadBaseImage(orig, initialDoc: AnnotationDocument(), resetScroll: true)
            if let c = annotationCanvas { window?.makeFirstResponder(c) }
        }
    }

    func commitPrimaryAction() {
        if let cropOverlay {
            let original = baseImage
            cropOverlay.commitCurrentCrop()
            guard self.cropOverlay == nil, baseImage !== original else { return }
        }
        guard let base = baseImage, let baked = bakeCurrentImage() else { return }
        if case .sourceItem = mode, !hasUnsavedChanges { cancelAndExit(); return }
        let res = CommitResult(mode: mode, baked: baked, base: base,
                               doc: annotationCanvas?.doc ?? AnnotationDocument(),
                               geometryModified: geometryModified, hasChanges: hasUnsavedChanges)
        dismissInline()
        onCommit?(res)
    }

    func finishWithExport(_ action: ImageEditorExportAction) {
        guard let base = baseImage, var baked = bakeCurrentImage() else { return }
        if action == .copy, let cropOverlay {
            guard let rect = cropOverlay.normalizedCropRect, let crop = croppedImage(baked, in: rect) else { return }
            baked = crop
        }
        let sc = imageScale
        switch mode {
        case .sourceItem:
            return
        case .stitchedCollage:
            if action != .copy {
                let res = CommitResult(mode: mode, baked: baked, base: base,
                                       doc: annotationCanvas?.doc ?? AnnotationDocument(),
                                       geometryModified: geometryModified, hasChanges: hasUnsavedChanges)
                dismissInline()
                onCommit?(res)
            }
            onExport?(baked, sc, action)
        case .preview:
            if action == .pin { dismissInline() }
            onExport?(baked, sc, action)
        }
    }
}

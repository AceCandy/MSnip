import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 拼图工作室单张素材模型（支持原位二次编辑/裁剪/旋转，按需懒存初始原图备份以便一键无损还原）
struct CollageSourceItem {
    let id = UUID()
    let title: String
    var cgImage: CGImage
    let scaleFactor: CGFloat
    var thumbnail: NSImage
    var originalBackup: CGImage?
}

/// 拼图点阵暗房画布（微点阵舞台背景 + 悬停放大微标 + 点击大图预览 + 右键快捷进入标注编辑）
final class CollagePreviewCanvasView: NSView {
    var previewImage: CGImage? { didSet { needsDisplay = true } }
    var showsCheckerboard: Bool = false { didSet { if oldValue != showsCheckerboard { needsDisplay = true } } }
    var onDropImageURLs: (([URL]) -> Void)?
    var onDropImages: (([CGImage]) -> Void)?
    var onInspectCollage: (() -> Void)?
    var onEditCollage: (() -> Void)?

    private var isDragTargeted = false { didSet { if oldValue != isDragTargeted { needsDisplay = true } } }
    private var isHoveringCollage = false { didSet { if oldValue != isHoveringCollage { needsDisplay = true } } }
    private var hoveredEditPill = false { didSet { if oldValue != hoveredEditPill { needsDisplay = true } } }
    private var hoveredZoomPill = false { didSet { if oldValue != hoveredZoomPill { needsDisplay = true } } }
    private var lastCollageRect: CGRect = .zero

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, .png, .tiff])
        self.toolTip = L("点击预览图可打开全尺寸高清大图（滚轮缩放 · 拖拽平移）")
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    override func resetCursorRects() {
        if previewImage != nil {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let inside = (previewImage != nil && lastCollageRect.contains(p))
        isHoveringCollage = inside
        if inside, let pills = collageHoverPillRects(anchorRect: lastCollageRect) {
            hoveredEditPill = pills.edit?.contains(p) ?? false
            hoveredZoomPill = pills.zoom.contains(p)
        } else {
            hoveredEditPill = false; hoveredZoomPill = false
        }
    }

    override func mouseExited(with event: NSEvent) {
        isHoveringCollage = false; hoveredEditPill = false; hoveredZoomPill = false
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard previewImage != nil, lastCollageRect.contains(p) else { return }
        if let editRect = collageHoverPillRects(anchorRect: lastCollageRect)?.edit, editRect.contains(p) {
            onEditCollage?()
            return
        }
        onInspectCollage?()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard previewImage != nil else { return nil }
        let m = NSMenu()
        let editIt = NSMenuItem(title: L("编辑 / 标注合成拼图…"), action: #selector(triggerEditMenu), keyEquivalent: "")
        let zoomIt = NSMenuItem(title: L("全尺寸大图预览"), action: #selector(triggerZoomMenu), keyEquivalent: "")
        editIt.target = self; zoomIt.target = self
        m.addItem(editIt); m.addItem(zoomIt)
        return m
    }

    @objc private func triggerEditMenu() { onEditCollage?() }
    @objc private func triggerZoomMenu() { onInspectCollage?() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { isDragTargeted = true; return .copy }
    override func draggingExited(_ sender: NSDraggingInfo?) { isDragTargeted = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDragTargeted = false
        let pb = sender.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            onDropImageURLs?(urls); return true
        }
        if let raw = pb.data(forType: .png) ?? pb.data(forType: .tiff),
           let ns = NSImage(data: raw), let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            onDropImages?([ImageTransform.detachedCopy(cg)]); return true
        }
        return false
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let isDark = GeekTheme.isDark
        Self.drawBoard(in: bounds, ctx: ctx)
        if let cg = previewImage { drawCollagePreview(cg, in: ctx, isDark: isDark) }
        else { drawEmptyHint(in: ctx) }

        if isDragTargeted {
            let dr = bounds.insetBy(dx: 5, dy: 5)
            let dp = CGPath(roundedRect: dr, cornerWidth: 9, cornerHeight: 9, transform: nil)
            ctx.saveGState()
            ctx.setFillColor(GeekTheme.accent.withAlphaComponent(isDark ? 0.18 : 0.10).cgColor)
            ctx.addPath(dp); ctx.fillPath()
            ctx.setStrokeColor(GeekTheme.accent.cgColor)
            ctx.setLineWidth(1.8); ctx.setLineDash(phase: 0, lengths: [6, 4])
            ctx.addPath(dp); ctx.strokePath()
            GeekTheme.drawText(L("松手即可加入拼图素材"), in: dr, font: .systemFont(ofSize: 13.0, weight: .semibold), color: GeekTheme.accent, align: .center)
            ctx.restoreGState()
        }
    }

    /// 成品预览和内嵌标注使用相同的点阵画布。
    static func drawBoard(in bounds: CGRect, ctx: CGContext, shadow: CGRect? = nil, isDark: Bool? = nil) {
        let isDark = isDark ?? GeekTheme.isDark
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let bgPath = CGPath(roundedRect: r, cornerWidth: 11.5, cornerHeight: 11.5, transform: nil)

        ctx.saveGState()
        let boardBg = MSnipUITheme.rgba(isDark ? 0x1D2430FF : 0xE8EDF4FF)
        ctx.setFillColor(boardBg.cgColor)
        ctx.addPath(bgPath); ctx.fillPath()
        ctx.addPath(bgPath); ctx.clip()

        // 细腻点阵暗房底纹（16pt 栅格微点，增强成品卡片悬浮层次）
        ctx.setFillColor((isDark ? NSColor(white: 1, alpha: 0.055) : MSnipUITheme.rgba(0x1A294711)).cgColor)
        let step: CGFloat = 16
        var gy: CGFloat = 12
        while gy < bounds.height - 6 {
            var gx: CGFloat = 12
            while gx < bounds.width - 6 {
                ctx.fillEllipse(in: CGRect(x: gx, y: gy, width: 1.3, height: 1.3))
                gx += step
            }
            gy += step
        }
        if let shadow, shadow.width > 4, shadow.height > 4 {
            ctx.setShadow(offset: CGSize(width: 0, height: 5), blur: 18, color: NSColor.black.withAlphaComponent(isDark ? 0.5 : 0.16).cgColor)
            ctx.setFillColor(MSnipUITheme.rgba(0x00000033).cgColor)
            ctx.fill(shadow)
        }
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(GeekTheme.border.cgColor)
        ctx.setLineWidth(0.5); ctx.addPath(bgPath); ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawCollagePreview(_ cg: CGImage, in ctx: CGContext, isDark: Bool) {
        let inset = bounds.insetBy(dx: 12, dy: 12)
        let iw = CGFloat(cg.width), ih = CGFloat(cg.height)
        let sc = min(inset.width / max(1, iw), inset.height / max(1, ih))
        let dw = round(iw * sc), dh = round(ih * sc)
        let dst = CGRect(x: round(inset.midX - dw * 0.5), y: round(inset.midY - dh * 0.5), width: dw, height: dh)
        lastCollageRect = dst
        let clip = CGPath(roundedRect: dst, cornerWidth: 6.5, cornerHeight: 6.5, transform: nil)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 4), blur: 14, color: NSColor.black.withAlphaComponent(isDark ? 0.46 : 0.15).cgColor)
        ctx.setFillColor(NSColor.white.cgColor); ctx.addPath(clip); ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(clip); ctx.clip()
        if showsCheckerboard { Self.drawCheckerboard(in: dst, ctx: ctx, isDark: isDark) }
        NSImage(cgImage: cg, size: dst.size).draw(in: dst, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(isDark ? 0.35 : 0.08).cgColor)
        ctx.setLineWidth(0.75); ctx.addPath(clip); ctx.strokePath()
        ctx.restoreGState()

        if isHoveringCollage, let pills = collageHoverPillRects(anchorRect: dst) {
            if let editR = pills.edit {
                drawActionHintPill(in: ctx, rect: editR, symbol: "pencil", label: L("编辑"),
                                   fill: hoveredEditPill ? GeekTheme.accent.withAlphaComponent(0.92) : MSnipUITheme.rgba(0x000000A3))
            }
            drawActionHintPill(in: ctx, rect: pills.zoom, symbol: "magnifyingglass", label: L("大图"),
                               fill: NSColor.black.withAlphaComponent(hoveredZoomPill ? 0.80 : 0.64))
        }
    }

    private func collageHoverPillRects(anchorRect: CGRect) -> (edit: CGRect?, zoom: CGRect)? {
        guard anchorRect.width >= 68, anchorRect.height >= 28 else { return nil }
        let font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        let zoomW = max(52, ceil(GeekTheme.measureTextWidth(L("大图"), font: font)) + 26)
        let zoomR = CGRect(x: anchorRect.maxX - zoomW - 6, y: anchorRect.maxY - 26, width: zoomW, height: 20)
        var editR: CGRect?
        if onEditCollage != nil {
            let editW = max(52, ceil(GeekTheme.measureTextWidth(L("编辑"), font: font)) + 26)
            let candidate = CGRect(x: zoomR.minX - editW - 6, y: zoomR.minY, width: editW, height: 20)
            if candidate.minX >= anchorRect.minX + 6 { editR = candidate }
        }
        return (editR, zoomR)
    }

    private func drawActionHintPill(in ctx: CGContext, rect pill: CGRect, symbol: String, label: String, fill: NSColor) {
        ctx.saveGState()
        ctx.fillRoundedRect(pill, radius: 10, color: fill.cgColor)
        ToolbarView.drawSymbol(symbol, in: CGRect(x: pill.minX + 6, y: pill.minY + 4, width: 11, height: 12), pointSize: 10.0, alpha: 0.96, tint: .white)
        GeekTheme.drawText(label, in: CGRect(x: pill.minX + 19, y: pill.minY, width: pill.width - 24, height: pill.height),
                           font: .systemFont(ofSize: 10.5, weight: .semibold), color: .white)
        ctx.restoreGState()
    }

    private func drawEmptyHint(in ctx: CGContext) {
        let mid = round(bounds.midY)
        GeekTheme.drawSymbol("photo.on.rectangle.angled", pointSize: 33, weight: .regular,
                             in: CGRect(x: bounds.midX - 23, y: mid - 53, width: 46, height: 44), alpha: 0.85, tint: ResultTheme.accent)
        GeekTheme.drawText(L("将图片拖到这里"), in: CGRect(x: 10, y: mid - 1, width: bounds.width - 20, height: 23),
                           font: .systemFont(ofSize: 15, weight: .semibold), color: ResultTheme.inkPrimary, align: .center)
        GeekTheme.drawText(L("用 ⌘V 粘贴，或点「添加图片」选择文件"), in: CGRect(x: 10, y: mid + 25, width: bounds.width - 20, height: 20),
                           font: .systemFont(ofSize: 12, weight: .medium), color: ResultTheme.inkMuted, align: .center)
    }

    static func drawCheckerboard(in rect: CGRect, ctx: CGContext, isDark: Bool) {
        let cell: CGFloat = 10
        ctx.setFillColor((isDark ? NSColor(white: 0.22, alpha: 1) : NSColor(white: 0.96, alpha: 1)).cgColor); ctx.fill(rect)
        ctx.setFillColor((isDark ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.87, alpha: 1)).cgColor)
        var y = rect.minY, row = 0
        while y < rect.maxY {
            var x = rect.minX + (row % 2 == 0 ? 0 : cell)
            while x < rect.maxX { ctx.fill(CGRect(x: x, y: y, width: cell, height: cell)); x += cell * 2 }
            y += cell; row += 1
        }
    }
}

// MARK: - 拼接画布与胶片缩略图视图

/// 底部紧凑单行素材缩略卡（支持单击看大图、左下角 ✎ 编辑裁剪/打码、右键快捷旋转/还原、直接拖拽换序、右上角 ✕ 移除）
private final class CollageFilmstripCardView: NSView {
    static let cardSize = NSSize(width: 68, height: 48)
    static let spacing: CGFloat = 6
    static let step: CGFloat = cardSize.width + spacing

    let index: Int
    let totalCount: Int
    let item: CollageSourceItem
    var onInspect: ((Int) -> Void)?
    var onEdit: ((Int) -> Void)?
    var onRotate90: ((Int) -> Void)?
    var onFlipH: ((Int) -> Void)?
    var onRevert: ((Int) -> Void)?
    var onRemove: ((Int) -> Void)?
    var onDragMove: ((Int, CGFloat) -> Void)?
    var onDragEnd: ((Int) -> Void)?

    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    private var hoveredRemove = false { didSet { if oldValue != hoveredRemove { needsDisplay = true } } }
    private var hoveredEdit = false { didSet { if oldValue != hoveredEdit { needsDisplay = true } } }
    private var isDragging = false { didSet { if oldValue != isDragging { needsDisplay = true } } }
    private var dragDownInParent: CGPoint?
    private var origOriginX: CGFloat = 0

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: isDragging ? .closedHand : .pointingHand) }

    init(index: Int, totalCount: Int, item: CollageSourceItem) {
        self.index = index; self.totalCount = totalCount; self.item = item
        super.init(frame: NSRect(origin: .zero, size: Self.cardSize))
        self.toolTip = L("%@ · %@×%@\n单击看大图 · 左下 ✎ 编辑/裁剪 · 拖拽换序 · 右键更多", item.title, item.cgImage.width, item.cgImage.height)
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    private var removeRect: CGRect { CGRect(x: bounds.width - 17, y: 3, width: 14, height: 14) }
    private var editRect: CGRect { CGRect(x: 3, y: bounds.height - 17, width: 15, height: 14) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false; hoveredRemove = false; hoveredEdit = false }
    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        hoveredRemove = removeRect.contains(p)
        hoveredEdit = editRect.contains(p)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if removeRect.contains(p) { onRemove?(index); return }
        if editRect.contains(p) { onEdit?(index); return }
        dragDownInParent = superview?.convert(event.locationInWindow, from: nil)
        origOriginX = frame.origin.x; isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragDownInParent, let parent = superview, totalCount > 1 else { return }
        let cur = parent.convert(event.locationInWindow, from: nil), dx = cur.x - start.x
        if !isDragging && hypot(dx, cur.y - start.y) > 5 {
            isDragging = true; parent.addSubview(self, positioned: .above, relativeTo: nil)
            alphaValue = 0.92; window?.invalidateCursorRects(for: self)
        }
        guard isDragging else { return }
        frame.origin.x = min(CGFloat(max(0, totalCount - 1)) * Self.step, max(0, origOriginX + dx))
        onDragMove?(index, frame.midX)
    }

    override func mouseUp(with event: NSEvent) {
        let wasDragging = isDragging, hadDown = (dragDownInParent != nil)
        dragDownInParent = nil; isDragging = false; alphaValue = 1.0
        if wasDragging { onDragEnd?(index) }
        else if hadDown && bounds.contains(convert(event.locationInWindow, from: nil)) { onInspect?(index) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        func add(_ t: String, _ sel: Selector) { let i = NSMenuItem(title: t, action: sel, keyEquivalent: ""); i.target = self; m.addItem(i) }
        add(L("编辑 / 裁剪 / 标注此图…"), #selector(actEdit))
        add(L("顺时针旋转 90°"), #selector(actRot))
        add(L("水平镜像翻转"), #selector(actFlip))
        if item.originalBackup != nil { add(L("还原初始原图"), #selector(actRevert)) }
        m.addItem(.separator())
        add(L("全尺寸大图预览"), #selector(actInspect))
        add(L("从列表中移除"), #selector(actRemove))
        return m
    }

    @objc private func actEdit() { onEdit?(index) }
    @objc private func actRot() { onRotate90?(index) }
    @objc private func actFlip() { onFlipH?(index) }
    @objc private func actRevert() { onRevert?(index) }
    @objc private func actInspect() { onInspect?(index) }
    @objc private func actRemove() { onRemove?(index) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = CGPath(roundedRect: r, cornerWidth: 7.5, cornerHeight: 7.5, transform: nil)
        ctx.saveGState(); ctx.addPath(path); ctx.clip()
        ctx.setFillColor((GeekTheme.isDark ? NSColor(white: 0.14, alpha: 1) : NSColor(white: 0.93, alpha: 1)).cgColor)
        ctx.fill(r)
        let img = item.thumbnail
        let sc = max(r.width / max(1, img.size.width), r.height / max(1, img.size.height))
        let dw = img.size.width * sc, dh = img.size.height * sc
        img.draw(in: NSRect(x: r.midX - dw * 0.5, y: r.midY - dh * 0.5, width: dw, height: dh), from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(((hovered || isDragging) ? GeekTheme.accent : GeekTheme.borderStrong).cgColor)
        ctx.setLineWidth(isDragging ? 2.0 : (hovered ? 1.4 : 0.75)); ctx.addPath(path); ctx.strokePath()

        let badge = CGRect(x: 3.5, y: 3.5, width: 15, height: 14)
        ctx.fillRoundedRect(badge, radius: 7, color: (item.originalBackup != nil ? GeekTheme.accent : NSColor.black).withAlphaComponent(0.68).cgColor)
        GeekTheme.drawText("\(index + 1)", in: badge, font: .monospacedDigitSystemFont(ofSize: 8.8, weight: .bold), color: .white, align: .center)

        if hovered && !isDragging {
            let rr = removeRect
            ctx.fillRoundedRect(rr, radius: 7, color: (hoveredRemove ? NSColor.systemRed.withAlphaComponent(0.92) : MSnipUITheme.rgba(0x000000AD)).cgColor)
            ToolbarView.drawSymbol("xmark", in: rr.insetBy(dx: 2, dy: 2), alpha: 0.96, tint: .white)

            let er = editRect
            ctx.fillRoundedRect(er, radius: 7, color: (hoveredEdit ? GeekTheme.accent.withAlphaComponent(0.95) : MSnipUITheme.rgba(0x000000AD)).cgColor)
            ToolbarView.drawSymbol("pencil", in: er.insetBy(dx: 2.2, dy: 2.0), alpha: 0.96, tint: .white)
        }
        ctx.restoreGState()
    }
}

/// 拼图工作室紧凑左右分栏布局与拖拽排序扩展
extension CollageStudioController {
    func layoutUI() {
        guard let root = rootView else { return }
        let w = root.bounds.width, h = root.bounds.height
        // 英文标签更长：侧栏略放宽，其余控件再按文字实际宽度排布
        let barH: CGFloat = 38, pad: CGFloat = 12, gap: CGFloat = 10, sideW: CGFloat = MSnipL10n.usesEnglish ? 260 : 240
        topBarView?.frame = NSRect(x: 0, y: 0, width: w, height: barH)
        layoutTopBarMeta()

        if inlineEditor.isActive {
            [canvasView, stripCard, inspectorCard].forEach { $0?.isHidden = true }
            inlineEditor.isHidden = false
            inlineEditor.frame = NSRect(x: 0, y: barH, width: w, height: max(200, h - barH))
            inlineEditor.layoutEditor()
            return
        }
        inlineEditor.isHidden = true
        [canvasView, stripCard, inspectorCard].forEach { $0?.isHidden = false }

        let workY = barH, workH = max(340, h - workY - pad)
        let leftW = max(420, w - sideW - pad * 2 - gap), stripH: CGFloat = 66
        let canvasH = max(240, workH - stripH - 8)

        canvasView?.frame = NSRect(x: pad, y: workY, width: leftW, height: canvasH)
        stripCard?.frame = NSRect(x: pad, y: workY + canvasH + 8, width: leftW, height: stripH)
        layoutFilmstrip()

        let rx = pad + leftW + gap
        inspectorCard?.frame = NSRect(x: rx, y: workY, width: sideW, height: workH)
        let ix: CGFloat = 10, inW = sideW - 20

        // 1) 底部操作按钮固定在卡片底部
        let copyY = workH - 42, toolsY = copyY - 35, thirdW = floor(inW / 3)
        copyBtn?.frame = NSRect(x: ix, y: copyY, width: inW, height: 31)
        // 三个按钮等宽；较长的译文放不下时按实际文字和图标宽度分配。
        if let annotateBtn, let pinBtn, let saveBtn {
            let annotateW = annotateBtn.fittingWidth, pinW = pinBtn.fittingWidth, saveW = saveBtn.fittingWidth
            let even = max(annotateW, pinW, saveW) <= thirdW
            let scale = inW / (annotateW + pinW + saveW)
            let first = even ? thirdW : floor(annotateW * scale)
            let second = even ? thirdW : floor(pinW * scale)
            annotateBtn.frame = NSRect(x: ix, y: toolsY, width: first, height: 28)
            pinBtn.frame = NSRect(x: ix + first, y: toolsY, width: second, height: 28)
            saveBtn.frame = NSRect(x: ix + first + second, y: toolsY, width: inW - first - second, height: 28)
        }
        let actionsTop = toolsY - 7
        divExport?.frame = NSRect(x: ix, y: actionsTop, width: inW, height: 0.5)

        // 2) 设置区按分组排在可滚动的容器里：布局 / 样式 / 角标与水印 / 导出
        let showCols = (options.layout == .grid)
        let showWMInput = (options.watermark != .none)
        let showSliders = showsSpacingSliders
        [gapRow, padRow, radiusRow].forEach { $0?.isHidden = !showSliders }
        colsSeg?.isHidden = !showCols
        watermarkBox?.isHidden = !showWMInput
        syncFillControls(); syncPresetHighlight()
        // 行标题列按最宽标题统一放宽，右侧分段控件随之收窄
        let rowLabels = [alignLabel, aspectLabel, badgeLabel, watermarkLabel].compactMap { $0 }
        let labelW = rowLabels.reduce(CGFloat(30)) { max($0, ceil($1.intrinsicContentSize.width) + 2) }
        let segX = ix + labelW + 3, segW = inW - labelW - 3
        let sliders = [gapRow, padRow, radiusRow, exportScaleRow].compactMap { $0 }
        let sliderTitleW = sliders.reduce(CGFloat(34)) { max($0, $1.titleFittingWidth) }
        sliders.forEach { $0.titleColumnWidth = sliderTitleW }
        // 间距在宽松与紧凑之间按需取值：先按宽松的排；内容多（网格列数、水印文字、自定义微调）或窗口矮、放不下时，
        // 只收紧到刚好放下为止（多一行只收一点，切换选项时面板不会整体跳一下），紧凑也放不下才出滚动条。
        struct Spacing { let top, header, row, slider, around: CGFloat }
        let roomy = Spacing(top: 14, header: 9, row: 10, slider: 6, around: 14)
        let compact = Spacing(top: 10, header: 5, row: 5, slider: 2, around: 8)
        func mix(_ t: CGFloat) -> Spacing {
            func v(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * t).rounded() }
            return Spacing(top: v(compact.top, roomy.top), header: v(compact.header, roomy.header), row: v(compact.row, roomy.row),
                           slider: v(compact.slider, roomy.slider), around: v(compact.around, roomy.around))
        }
        var sp = roomy
        func section(_ label: NSTextField?, _ y: inout CGFloat) {
            if let l = label { GeekTheme.placeCentered(l, x: ix, width: inW, centerY: y + 8) }
            y += 16 + sp.header
        }
        /// 标题在左、控件在右；分段控件在右侧放不下时标题单独一行、控件占满下一行
        func row(_ label: NSTextField?, _ control: NSView?, _ y: inout CGFloat, height: CGFloat = 22) {
            if let seg = control as? GeekSegmentControl, seg.proportionalFittingWidth > segW + 0.5 {
                if let l = label { GeekTheme.placeCentered(l, x: ix, width: inW, centerY: y + 8) }
                y += 16 + sp.slider
                control?.frame = NSRect(x: ix, y: y, width: inW, height: height); y += height + sp.row
                return
            }
            if let l = label { GeekTheme.placeCentered(l, x: ix, width: labelW, centerY: y + height * 0.5) }
            control?.frame = NSRect(x: segX, y: y, width: segW, height: height); y += height + sp.row
        }
        func full(_ control: NSView?, _ y: inout CGFloat, height: CGFloat, gap: CGFloat? = nil) {
            control?.frame = NSRect(x: ix, y: y, width: inW, height: height); y += height + (gap ?? sp.row)
        }
        /// 分组之间的细线：与上一组最后一行、下一组标题各隔 `around`
        func divider(_ d: NSView?, _ y: inout CGFloat) {
            y += max(0, sp.around - sp.row); d?.frame = NSRect(x: ix, y: y, width: inW, height: 0.5); y += 1 + sp.around
        }
        /// 标题行右侧的小控件（恢复默认、快捷倍数）与标题垂直居中
        func trailing(_ view: NSView?, headerY: CGFloat, width: CGFloat, height: CGFloat, nudge: CGFloat = 0) {
            view?.frame = NSRect(x: ix + inW - width + nudge, y: GeekTheme.snap(headerY + 8 - height * 0.5), width: width, height: height)
        }
        /// 底色一行：快捷色板、「更多颜色」，右侧放「柔影」；放不下时柔影换到下一行
        func fillRow(_ y: inout CGFloat) {
            let quickW = quickFillRow?.fittingWidth ?? 140
            quickFillRow?.frame = NSRect(x: ix, y: y, width: quickW, height: 26)
            customFillBtn?.frame = NSRect(x: ix + quickW + 1, y: y + 1, width: 24, height: 24)
            let shadowW = max(53, shadowPill?.fittingWidth ?? 53)
            if ix + quickW + 31 + shadowW <= ix + inW {
                shadowPill?.frame = NSRect(x: ix + inW - shadowW, y: y + 2.5, width: shadowW, height: 21); y += 26 + sp.row
            } else {
                y += 26 + sp.slider; shadowPill?.frame = NSRect(x: ix, y: y, width: shadowW, height: 21); y += 21 + sp.row
            }
        }

        @inline(never) func layoutBody() -> CGFloat {
            var cy = sp.top
            section(layoutHeader, &cy)
            full(layoutSeg, &cy, height: 25)
            if showCols { full(colsSeg, &cy, height: 22) }
            row(alignLabel, alignSeg, &cy)
            row(aspectLabel, aspectSeg, &cy)
            divider(div1, &cy)

            // 样式：预设一行占满（选「自定义」才展开三条微调），「恢复默认」在标题右侧
            let styleY = cy
            section(styleSection, &cy)
            trailing(resetStyleBtn, headerY: styleY, width: min(inW * 0.55, resetStyleBtn?.fittingWidth ?? 80), height: 20, nudge: 4)
            full(presetBar, &cy, height: 20)
            if showSliders {
                full(gapRow, &cy, height: 21, gap: sp.slider)
                full(padRow, &cy, height: 21, gap: sp.slider)
                full(radiusRow, &cy, height: 21)
            }
            fillRow(&cy)
            divider(div2, &cy)

            section(labelsSection, &cy)
            row(badgeLabel, badgeSeg, &cy)
            row(watermarkLabel, watermarkSeg, &cy)
            if showWMInput { full(watermarkBox, &cy, height: 25) }
            divider(div3, &cy)

            // 导出：标题右侧是快捷倍数，下面是 25%–200% 的缩放滑条与换算后的像素尺寸
            let exportY = cy
            section(exportSection, &cy)
            trailing(exportQuickBar, headerY: exportY, width: min(inW * 0.6, exportQuickBar?.fittingWidth ?? 90), height: 19)
            full(exportScaleRow, &cy, height: 21, gap: sp.slider)
            exportCaption?.frame = NSRect(x: ix + sliderTitleW, y: cy, width: inW - sliderTitleW, height: 15); cy += 15 + sp.top
            return cy
        }

        let visibleH = max(80, actionsTop - 4)
        var bodyH = layoutBody()
        if bodyH > visibleH {
            var lo: CGFloat = 0, hi: CGFloat = 1
            for _ in 0..<7 {
                let mid = (lo + hi) / 2
                sp = mix(mid)
                if layoutBody() <= visibleH { lo = mid } else { hi = mid }
            }
            sp = mix(lo); bodyH = layoutBody()
        }
        inspectorScroll?.frame = NSRect(x: 0, y: 0, width: sideW, height: visibleH)
        inspectorBody?.frame = NSRect(x: 0, y: 0, width: sideW, height: max(visibleH, bodyH))
    }

    /// 单独更新可视宽度，不在窗口缩放过程中重建卡片或打断拖动。
    private func layoutFilmstrip() {
        guard let card = stripCard, let doc = stripDocView, let scroll = stripScrollView, let hint = stripHint else { return }
        let w = card.bounds.width
        clearBtn?.isHidden = items.isEmpty
        clearBtn?.frame = NSRect(x: w - 41, y: 18, width: 30, height: 30)
        let contentW = CGFloat(items.count) * CollageFilmstripCardView.step + 54
        let right = w - (items.isEmpty ? 12 : 52)
        let hintW = ceil(hint.intrinsicContentSize.width)
        let hintX = items.isEmpty ? 78 : right - hintW
        hint.isHidden = hintX < contentW + 19 || hintX + hintW > right
        GeekTheme.placeCentered(hint, x: hintX, width: hintW, centerY: 33)
        let end = hint.isHidden ? right : hintX - 10
        scroll.frame = NSRect(x: 9, y: 7, width: max(54, end - 9), height: 52)
        doc.frame = NSRect(x: 0, y: 0, width: max(scroll.bounds.width, contentW), height: scroll.bounds.height)
    }

    func reloadFilmstrip() {
        guard let doc = stripDocView else { return }
        doc.subviews.forEach { $0.removeFromSuperview() }
        let hasItems = !items.isEmpty
        [copyBtn, annotateBtn, pinBtn, saveBtn, clearBtn].forEach { $0?.isEnabled = hasItems }

        let step = CollageFilmstripCardView.step
        for (i, item) in items.enumerated() {
            let card = CollageFilmstripCardView(index: i, totalCount: items.count, item: item)
            card.frame = NSRect(x: CGFloat(i) * step, y: 2, width: CollageFilmstripCardView.cardSize.width, height: CollageFilmstripCardView.cardSize.height)
            card.onInspect = { [weak self] idx in self?.openSourcePreview(startIndex: idx) }
            card.onEdit = { [weak self] idx in self?.openSourceEditor(at: idx) }
            card.onRotate90 = { [weak self] idx in self?.transformSourceItem(at: idx, using: ImageTransform.rotateClockwise90) }
            card.onFlipH = { [weak self] idx in self?.transformSourceItem(at: idx, using: ImageTransform.flipHorizontal) }
            card.onRevert = { [weak self] idx in self?.revertSourceItem(at: idx) }
            card.onRemove = { [weak self] idx in
                guard let self, self.items.indices.contains(idx) else { return }
                self.items.remove(at: idx); self.reloadFilmstrip(); self.invalidateCollageEditsAndRender()
            }
            card.onDragMove = { [weak self] from, midX in self?.handleCardDragMove(from: from, midX: midX) }
            card.onDragEnd = { [weak self] from in self?.handleCardDragEnd(from: from) }
            doc.addSubview(card)
        }
        let addX = CGFloat(items.count) * step
        let addTile = CollageAddTileView(frame: NSRect(x: addX, y: 2, width: 50, height: CollageFilmstripCardView.cardSize.height))
        addTile.onClick = { [weak self] in self?.pickImageFiles() }
        doc.addSubview(addTile)
        stripHint?.stringValue = hasItems ? L("点按预览 · 拖动排序") : L("添加图片后，可拖动缩略图调整顺序")
        layoutFilmstrip()
        layoutTopBarMeta()
    }

    func handleCardDragMove(from: Int, midX: CGFloat) {
        guard let doc = stripDocView, items.count > 1 else { return }
        let step = CollageFilmstripCardView.step
        let target = min(items.count - 1, max(0, Int(floor(midX / step))))
        guard target != dragTargetIndex else { return }
        dragTargetIndex = target
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            for case let card as CollageFilmstripCardView in doc.subviews where card.index != from {
                let slot = (from < target && card.index > from && card.index <= target) ? card.index - 1
                    : (from > target && card.index >= target && card.index < from) ? card.index + 1 : card.index
                card.animator().frame.origin.x = CGFloat(slot) * step
            }
        }
    }

    func handleCardDragEnd(from: Int) {
        let target = dragTargetIndex; dragTargetIndex = nil
        if let target, target != from, items.indices.contains(from), items.indices.contains(target) {
            items.insert(items.remove(at: from), at: target); reloadFilmstrip(); invalidateCollageEditsAndRender()
        } else { reloadFilmstrip() }
    }
}

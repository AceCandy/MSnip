import AppKit
import CoreGraphics
import Foundation
import MSnipCore

extension GeekButton {
    func showCopyFeedback(success: Bool) {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(resetCopyFeedback), object: nil)
        symbolName = success ? "checkmark" : "exclamationmark.triangle"
        ghostTint = success ? GeekTheme.emerald : GeekTheme.danger
        perform(#selector(resetCopyFeedback), with: nil, afterDelay: 0.9)
    }

    @objc func resetCopyFeedback() {
        guard ghostTint != nil else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(resetCopyFeedback), object: nil)
        symbolName = "doc.on.doc"
        ghostTint = nil
    }
}

private extension NSView {
    var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}

// MARK: - 纯净中性暗房背景与图像舞台

/// 预览画布底衬：浅色模式柔和中性灰、深色模式专业暗房深灰，顶边附 `1px` 分割线，彻底隔离桌面杂色透出
final class PreviewStudioBackdropView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = isDarkAppearance
        let bg = dark ? MSnipUITheme.rgba(0x141820FF) : MSnipUITheme.rgba(0xE9EDF3FF)
        ctx.setFillColor(bg.cgColor)
        ctx.fill(bounds)
        let line = dark ? MSnipUITheme.rgba(0xFFFFFF18) : MSnipUITheme.rgba(0x00000014)
        ctx.setFillColor(line.cgColor)
        ctx.fill(CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1))
    }
}

/// 预览图像承载舞台（`isFlipped = true` 顶部为原点，支持透明棋盘格底、精致外框阴影与 `⌘ + 拖拽` 直投 PNG 文件）
final class PreviewStageView: NSView, NSDraggingSource {
    var showsCheckerboard: Bool = false { didSet { if oldValue != showsCheckerboard { needsDisplay = true } } }
    var imageFrame: CGRect = .zero { didSet { if oldValue != imageFrame { needsDisplay = true } } }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard !imageFrame.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = isDarkAppearance
        ctx.saveGState()
        let shadowColor = NSColor(white: 0, alpha: dark ? 0.42 : 0.16).cgColor
        ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 16, color: shadowColor)
        ctx.setFillColor((dark ? MSnipUITheme.rgba(0x1B202AFF) : MSnipUITheme.rgba(0xFFFFFFFF)).cgColor)
        ctx.fill(imageFrame)
        ctx.restoreGState()

        if showsCheckerboard {
            drawCheckerboard(in: ctx, rect: imageFrame, dark: dark)
        }
        ctx.setStrokeColor((dark ? MSnipUITheme.rgba(0xFFFFFF22) : MSnipUITheme.rgba(0x00000018)).cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(imageFrame.insetBy(dx: -0.5, dy: -0.5))
    }

    private func drawCheckerboard(in ctx: CGContext, rect: CGRect, dark: Bool) {
        ctx.saveGState()
        ctx.clip(to: rect)
        let a = (dark ? MSnipUITheme.rgba(0x232833FF) : MSnipUITheme.rgba(0xFFFFFFFF)).cgColor
        let b = (dark ? MSnipUITheme.rgba(0x2E3543FF) : MSnipUITheme.rgba(0xE1E6EEFF)).cgColor
        ctx.setFillColor(a); ctx.fill(rect)
        ctx.setFillColor(b)
        let tile: CGFloat = 10
        let cols = Int(ceil(rect.width / tile)), rows = Int(ceil(rect.height / tile))
        var squares: [CGRect] = []
        squares.reserveCapacity((cols * rows) / 2 + 1)
        for r in 0..<rows {
            let y = rect.minY + CGFloat(r) * tile
            for c in 0..<cols where ((r + c) & 1) == 1 {
                squares.append(CGRect(x: rect.minX + CGFloat(c) * tile, y: y, width: tile, height: tile))
            }
        }
        ctx.fill(squares)
        ctx.restoreGState()
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .generic]
    }

    func startPNGFileDrag(with event: NSEvent, cgImage: CGImage, scaleFactor: CGFloat) {
        guard let url = ClipboardAndSave.writeTempPNGFile(cgImage: cgImage, scaleFactor: scaleFactor, prefix: "MSnip-Preview") else {
            NSSound.beep(); return
        }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let aspect = CGFloat(cgImage.width) / max(1.0, CGFloat(cgImage.height))
        let maxSide: CGFloat = 140
        let sz = aspect >= 1.0
            ? NSSize(width: maxSide, height: max(32, maxSide / aspect))
            : NSSize(width: max(32, maxSide * aspect), height: maxSide)
        let local = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: local.x - sz.width * 0.5, y: local.y - sz.height * 0.5, width: sz.width, height: sz.height),
                              contents: NSImage(cgImage: cgImage, size: sz))
        beginDraggingSession(with: [item], event: event, source: self)
    }
}

// MARK: - 底部居中悬浮毛玻璃看图控制条（微信看图 / Pixea 风格）

@MainActor
final class PreviewBottomDockView: NSView {
    struct Callbacks {
        var onZoomOut: () -> Void
        var onToggleZoom: () -> Void
        var onZoomIn: () -> Void
        var onFitWindow: () -> Void
        var onRotateCW: () -> Void
        var onFlipH: () -> Void
        var onOCR: () -> Void
        var onPin: () -> Void
        var onEdit: () -> Void
        var onSave: (Bool) -> Void
        var onMore: (NSView) -> Void
    }

    private let zoomOutBtn, zoomPctBtn, zoomInBtn, fitBtn: OCRPillButton
    private let rotateBtn, flipBtn, ocrBtn, pinBtn, editBtn, saveBtn, moreBtn: OCRPillButton
    private var dividerXs: [CGFloat] = []

    init(callbacks: Callbacks) {
        func makeIcon(_ sym: String, tip: String, a11y: String, action: @escaping () -> Void) -> OCRPillButton {
            let b = OCRPillButton(title: "", symbol: sym, height: 28, fontSize: 12.5)
            b.isBorderless = true; b.toolTip = tip; b.setAccessibilityLabel(a11y); b.onClick = action
            return b
        }
        zoomOutBtn = makeIcon("minus.magnifyingglass", tip: L("缩小") + "  −", a11y: L("缩小"), action: callbacks.onZoomOut)
        zoomPctBtn = OCRPillButton(title: "100%", height: 28, fontSize: 11.5)
        zoomPctBtn.isBorderless = true
        zoomPctBtn.toolTip = L("点击切换实际大小与适应窗口") + "  (1 / 0)"
        zoomPctBtn.setAccessibilityLabel(L("点击切换实际大小与适应窗口"))
        zoomPctBtn.onClick = callbacks.onToggleZoom
        zoomInBtn = makeIcon("plus.magnifyingglass", tip: L("放大") + "  +", a11y: L("放大"), action: callbacks.onZoomIn)
        fitBtn = makeIcon("viewfinder", tip: L("适应窗口") + "  0", a11y: L("适应窗口"), action: callbacks.onFitWindow)
        rotateBtn = makeIcon("rotate.right", tip: L("顺时针旋转 90°") + "  R", a11y: L("顺时针旋转 90°"), action: callbacks.onRotateCW)
        flipBtn = makeIcon("arrow.left.and.right.righttriangle.left.righttriangle.right", tip: L("水平镜像翻转") + "  H", a11y: L("水平镜像翻转"), action: callbacks.onFlipH)
        ocrBtn = makeIcon("text.viewfinder", tip: L("提取文字 (OCR)") + "  O", a11y: L("提取文字 (OCR)"), action: callbacks.onOCR)
        pinBtn = makeIcon("pin", tip: L("贴图到桌面") + "  P", a11y: L("贴图到桌面"), action: callbacks.onPin)
        editBtn = makeIcon("pencil", tip: L("标注与编辑") + "  E", a11y: L("标注与编辑"), action: callbacks.onEdit)
        saveBtn = makeIcon("square.and.arrow.down", tip: L("保存到默认目录 (⌘S · 按住 ⇧ 点击另存为)"), a11y: L("保存")) {
            callbacks.onSave(!NSEvent.modifierFlags.intersection([.shift, .option]).isEmpty)
        }
        moreBtn = OCRPillButton(title: "", symbol: "ellipsis", height: 28, fontSize: 12.5)
        moreBtn.isBorderless = true; moreBtn.toolTip = L("更多操作"); moreBtn.setAccessibilityLabel(L("更多操作"))

        super.init(frame: NSRect(x: 0, y: 0, width: 380, height: 38))
        wantsLayer = true
        moreBtn.onClick = { [weak self] in guard let self else { return }; callbacks.onMore(self.moreBtn) }
        for b in [zoomOutBtn, zoomPctBtn, zoomInBtn, fitBtn, rotateBtn, flipBtn, ocrBtn, pinBtn, editBtn, saveBtn, moreBtn] {
            addSubview(b)
        }
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    func updateZoomPercent(_ percent: Int) { zoomPctBtn.title = "\(percent)%" }

    func preferredSize(maxWidth: CGFloat) -> NSSize {
        let compact = maxWidth < 430, ultraCompact = maxWidth < 330
        let itemW: CGFloat = 28, pctW: CGFloat = 46, gap: CGFloat = 2, divGap: CGFloat = 11
        var x: CGFloat = 10
        dividerXs.removeAll(keepingCapacity: true)

        func place(_ b: OCRPillButton, w: CGFloat = itemW, visible: Bool = true) {
            b.isHidden = !visible
            guard visible else { return }
            b.frame = NSRect(x: x, y: 5, width: w, height: 28)
            x += w + gap
        }
        func placeDiv(_ visible: Bool) {
            guard visible else { return }
            x += 3; dividerXs.append(x); x += divGap - 3
        }

        place(zoomOutBtn, visible: !ultraCompact)
        place(zoomPctBtn, w: pctW, visible: true)
        place(zoomInBtn, visible: !ultraCompact)
        place(fitBtn, visible: !compact)
        placeDiv(!compact)
        place(rotateBtn, visible: !compact)
        place(flipBtn, visible: !compact)
        placeDiv(true)
        place(ocrBtn, visible: !ultraCompact)
        place(pinBtn, visible: true)
        editBtn.title = compact ? "" : L("编辑")
        place(editBtn, w: compact ? itemW : editBtn.intrinsicContentSize.width)
        place(saveBtn, visible: true)
        place(moreBtn, visible: true)
        needsDisplay = true
        return NSSize(width: x - gap + 10, height: 38)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        Self.drawBackground(in: self, ctx: ctx, dividers: dividerXs)
    }

    static func drawBackground(in host: NSView, ctx: CGContext, dividers: [CGFloat]) {
        let dark = host.isDarkAppearance
        let bounds = host.bounds
        let fill = dark
            ? NSColor(srgbRed: 0.13, green: 0.15, blue: 0.20, alpha: 0.90)
            : NSColor(white: 0.99, alpha: 0.92)
        let stroke = dark ? NSColor(white: 1.0, alpha: 0.18) : NSColor(white: 0.0, alpha: 0.11)
        ctx.saveGState()
        ctx.drawRoundedRect(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 19, fill: fill.cgColor, stroke: stroke.cgColor, lineWidth: 0.8)
        let divColor = (dark ? NSColor(white: 1, alpha: 0.15) : NSColor(white: 0, alpha: 0.10)).cgColor
        ctx.setFillColor(divColor)
        for dx in dividers { ctx.fill(CGRect(x: dx, y: bounds.midY - 8, width: 1, height: 16)) }
        ctx.restoreGState()
    }
}

// MARK: - 缩放比例中心轻提示浮标

final class PreviewZoomHUDView: NSView {
    private let label = NSTextField(labelWithString: "100%")
    private var fadeWork: DispatchWorkItem?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true; alphaValue = 0; isHidden = true
        label.font = .monospacedDigitSystemFont(ofSize: 13.5, weight: .semibold)
        label.textColor = .white; label.alignment = .center
        addSubview(label)
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func flash(_ text: String, in parentBounds: NSRect) {
        fadeWork?.cancel()
        label.stringValue = text
        let cellW = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 400, height: 30)).width ?? 52
        let w = max(68, ceil(cellW) + 26), h: CGFloat = 32
        frame = NSRect(x: round(parentBounds.midX - w * 0.5), y: round(parentBounds.midY - h * 0.5), width: w, height: h)
        label.frame = NSRect(x: 0, y: 7, width: w, height: 18)
        isHidden = false; alphaValue = 1; needsDisplay = true
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22; self.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated { if self?.alphaValue == 0 { self?.isHidden = true } }
            })
        }
        fadeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: work)
    }

    func cancel() { fadeWork?.cancel(); fadeWork = nil; isHidden = true; alphaValue = 0 }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.drawRoundedRect(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 16,
                            fill: NSColor(srgbRed: 0.08, green: 0.10, blue: 0.14, alpha: 0.78).cgColor,
                            stroke: NSColor(white: 1.0, alpha: 0.16).cgColor, lineWidth: 0.75)
    }
}

// MARK: - 多图底部迷你缩略图胶片带

final class PreviewFilmstripView: NSView {
    static let barHeight: CGFloat = 52
    private static let cellSize = NSSize(width: 48, height: 36)
    private static let gap: CGFloat = 6

    var onSelectIndex: ((Int) -> Void)?
    private let scrollView = NSScrollView(frame: .zero)
    private let docView = GeekFlippedView(frame: .zero)
    private var cells: [PreviewFilmstripCell] = []
    private var selectedIndex: Int = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
        scrollView.drawsBackground = false; scrollView.borderType = .noBorder
        scrollView.horizontalScroller = MSnipSlimScroller()
        scrollView.hasHorizontalScroller = true; scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = true; scrollView.scrollerStyle = .overlay
        scrollView.documentView = docView
        addSubview(scrollView)
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    func configure(count: Int, selectedIndex: Int, thumbnailAt: (Int) -> NSImage?, titleAt: (Int) -> String) {
        self.selectedIndex = selectedIndex
        docView.subviews.forEach { $0.removeFromSuperview() }
        cells.removeAll(keepingCapacity: true)
        for i in 0..<count {
            let cell = PreviewFilmstripCell(index: i, title: titleAt(i), thumbnail: thumbnailAt(i))
            cell.isSelected = (i == selectedIndex)
            cell.onSelect = { [weak self] idx in self?.onSelectIndex?(idx) }
            docView.addSubview(cell)
            cells.append(cell)
        }
        layoutStrip()
        scrollToSelected(animated: false)
    }

    func updateSelection(to index: Int) {
        selectedIndex = index
        for (i, c) in cells.enumerated() { c.isSelected = (i == index) }
        scrollToSelected(animated: true)
    }

    func updateThumbnail(_ image: NSImage?, at index: Int) {
        guard cells.indices.contains(index) else { return }
        cells[index].setThumbnail(image)
    }

    func layoutStrip() {
        scrollView.frame = NSRect(x: 10, y: 0, width: max(40, bounds.width - 20), height: Self.barHeight)
        let n = cells.count
        let totalW = n > 0 ? CGFloat(n) * Self.cellSize.width + CGFloat(max(0, n - 1)) * Self.gap : 0
        let contentW = max(scrollView.bounds.width, totalW + 8)
        let startX = totalW < scrollView.bounds.width ? round((scrollView.bounds.width - totalW) * 0.5) : 4
        docView.frame = NSRect(x: 0, y: 0, width: contentW, height: Self.barHeight)
        let y = round((Self.barHeight - Self.cellSize.height) * 0.5)
        for (i, c) in cells.enumerated() {
            c.frame = NSRect(x: startX + CGFloat(i) * (Self.cellSize.width + Self.gap), y: y,
                             width: Self.cellSize.width, height: Self.cellSize.height)
        }
    }

    private func scrollToSelected(animated: Bool) {
        guard cells.indices.contains(selectedIndex) else { return }
        let target = cells[selectedIndex].frame
        let vpW = scrollView.contentView.bounds.width
        let maxX = max(0, docView.frame.width - vpW)
        guard maxX > 1 else { return }
        let desiredX = min(max(0, round(target.midX - vpW * 0.5)), maxX)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                scrollView.contentView.animator().setBoundsOrigin(NSPoint(x: desiredX, y: 0))
            }
        } else {
            scrollView.contentView.scroll(to: NSPoint(x: desiredX, y: 0))
        }
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = isDarkAppearance
        let bg = dark ? MSnipUITheme.rgba(0x191E28FF) : MSnipUITheme.rgba(0xF3F6FAFF)
        ctx.setFillColor(bg.cgColor); ctx.fill(bounds)
        let sep = dark ? MSnipUITheme.rgba(0xFFFFFF18) : MSnipUITheme.rgba(0x00000014)
        ctx.setFillColor(sep.cgColor)
        ctx.fill(CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1))
    }
}

private final class PreviewFilmstripCell: NSView {
    let index: Int
    var onSelect: ((Int) -> Void)?
    var isSelected: Bool = false { didSet { if oldValue != isSelected { needsDisplay = true } } }
    private var thumbCG: CGImage?
    private var isHovered = false { didSet { if oldValue != isHovered { needsDisplay = true } } }

    init(index: Int, title: String, thumbnail: NSImage?) {
        self.index = index
        self.thumbCG = thumbnail?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        super.init(frame: .zero)
        wantsLayer = true; toolTip = title
        setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel(title)
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    func setThumbnail(_ image: NSImage?) {
        thumbCG = image?.cgImage(forProposedRect: nil, context: nil, hints: nil); needsDisplay = true
    }

    override func updateTrackingAreas() { super.updateTrackingAreas(); refreshBoundsTrackingArea() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onSelect?(index) }
    }
    override func accessibilityPerformPress() -> Bool { onSelect?(index); return true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = isDarkAppearance
        let r = bounds.insetBy(dx: 1.5, dy: 1.5)
        let path = CGPath(roundedRect: r, cornerWidth: 5.5, cornerHeight: 5.5, transform: nil)
        ctx.saveGState()
        ctx.addPath(path); ctx.clip()
        ctx.setFillColor((dark ? MSnipUITheme.rgba(0x252B37FF) : MSnipUITheme.rgba(0xDDE3ECFF)).cgColor)
        ctx.fill(r)
        if let cg = thumbCG {
            let iw = max(1, CGFloat(cg.width)), ih = max(1, CGFloat(cg.height))
            let sc = max(r.width / iw, r.height / ih)
            let dw = iw * sc, dh = ih * sc
            let dst = CGRect(x: r.midX - dw * 0.5, y: r.midY - dh * 0.5, width: dw, height: dh)
            ctx.interpolationQuality = .medium; ctx.draw(cg, in: dst)
        } else {
            GeekTheme.drawSymbol("photo", pointSize: 13, weight: .regular, in: r, alpha: 0.55, tint: GeekTheme.inkSecondary)
        }
        ctx.restoreGState()

        let stroke: CGColor
        let lw: CGFloat
        if isSelected {
            stroke = GeekTheme.accent.cgColor; lw = 2.0
        } else if isHovered {
            stroke = (dark ? MSnipUITheme.rgba(0xFFFFFF66) : MSnipUITheme.rgba(0x00000044)).cgColor; lw = 1.0
        } else {
            stroke = (dark ? MSnipUITheme.rgba(0xFFFFFF1F) : MSnipUITheme.rgba(0x00000018)).cgColor; lw = 0.75
        }
        ctx.saveGState()
        ctx.setStrokeColor(stroke); ctx.setLineWidth(lw); ctx.addPath(path); ctx.strokePath()
        ctx.restoreGState()
    }
}

// MARK: - 预览窗口原生事件与快捷键路由

final class HistoryPreviewPanel: NSPanel {
    private enum DragInteraction { case none, pendingCommandDrag(NSPoint), panning(NSPoint) }

    weak var owner: HistoryPreviewController?
    private var dragState: DragInteraction = .none
    private var middlePanStart: NSPoint?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) {
        if owner?.isEditing == true { owner?.handleEditorEscape() } else { close() }
    }

    override func sendEvent(_ event: NSEvent) {
        if owner?.isEditing == true {
            if case .panning = dragState { NSCursor.pop() }
            if middlePanStart != nil { NSCursor.pop(); middlePanStart = nil }
            dragState = .none
            switch event.type {
            case .scrollWheel where !event.modifierFlags.intersection([.command, .control]).isEmpty:
                let raw = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : (event.scrollingDeltaY * 14.0)
                if abs(raw) > 0.01 { owner?.handleEditorZoomByFactor(pow(1.006, raw), anchorInWindow: event.locationInWindow) }
                return
            case .magnify:
                owner?.handleEditorZoomByFactor(max(0.25, 1.0 + event.magnification), anchorInWindow: event.locationInWindow)
                return
            default:
                super.sendEvent(event)
                return
            }
        }
        switch event.type {
        case .leftMouseDown:
            let pt = event.locationInWindow
            guard owner?.isCanvasInteractionPoint(pt) == true else {
                super.sendEvent(event); return
            }
            if !isKeyWindow { makeKeyAndOrderFront(nil) }
            if event.modifierFlags.contains(.command) { dragState = .pendingCommandDrag(pt); return }
            if !event.modifierFlags.contains(.option), owner?.hasLiveTextHit(at: pt) == true {
                dragState = .none; super.sendEvent(event); return
            }
            owner?.clearLiveTextSelection()
            if event.clickCount == 2 { dragState = .none; owner?.toggleFitOrActual(anchorInWindow: pt, flashHUD: true); return }
            if owner?.canPanCanvas == true {
                dragState = .panning(NSEvent.mouseLocation)
                owner?.beginCanvasPan(); NSCursor.closedHand.push(); return
            }
            dragState = .none; performDrag(with: event)

        case .leftMouseDragged:
            switch dragState {
            case .pendingCommandDrag(let start):
                let cur = event.locationInWindow
                if hypot(cur.x - start.x, cur.y - start.y) >= 4 { dragState = .none; owner?.startFileDrag(with: event) }
            case .panning(let startScreen):
                let now = NSEvent.mouseLocation
                owner?.applyPanDelta(dx: now.x - startScreen.x, dy: now.y - startScreen.y)
            case .none:
                super.sendEvent(event)
            }

        case .leftMouseUp:
            if case .panning = dragState { NSCursor.pop() }
            if case .none = dragState { super.sendEvent(event); return }
            dragState = .none

        case .otherMouseDown:
            if owner?.isCanvasInteractionPoint(event.locationInWindow) == true, owner?.canPanCanvas == true {
                if !isKeyWindow { makeKeyAndOrderFront(nil) }
                middlePanStart = NSEvent.mouseLocation
                owner?.beginCanvasPan(); NSCursor.closedHand.push(); return
            }
            super.sendEvent(event)

        case .otherMouseDragged:
            if let start = middlePanStart {
                let now = NSEvent.mouseLocation
                owner?.applyPanDelta(dx: now.x - start.x, dy: now.y - start.y); return
            }
            super.sendEvent(event)

        case .otherMouseUp:
            if middlePanStart != nil { middlePanStart = nil; NSCursor.pop(); return }
            super.sendEvent(event)

        case .rightMouseDown:
            let pt = event.locationInWindow
            if owner?.isCanvasInteractionPoint(pt) == true {
                if !isKeyWindow { makeKeyAndOrderFront(nil) }
                if owner?.shouldShowCustomMenu(at: pt) == true { owner?.presentContextMenu(with: event); return }
            }
            super.sendEvent(event)

        case .scrollWheel:
            let pt = event.locationInWindow
            if owner?.isCanvasInteractionPoint(pt) == true, !event.modifierFlags.intersection([.command, .control]).isEmpty {
                let raw = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : (event.scrollingDeltaY * 14.0)
                if abs(raw) > 0.01 { owner?.multiplyZoom(by: pow(1.006, raw), anchorInWindow: pt) }
                return
            }
            super.sendEvent(event)

        case .magnify:
            let pt = event.locationInWindow
            if owner?.isCanvasInteractionPoint(pt) == true {
                owner?.multiplyZoom(by: max(0.25, 1.0 + event.magnification), anchorInWindow: pt); return
            }
            super.sendEvent(event)

        case .keyDown:
            if handleSingleKeyShortcut(event) { return }
            super.sendEvent(event)

        default:
            super.sendEvent(event)
        }
    }

    private func handleSingleKeyShortcut(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if mods == .shift && ch == "r" { owner?.rotateCurrent(clockwise: false); return true }
        guard mods.isEmpty else { return false }
        switch event.keyCode {
        case 53, 49: close(); return true
        case 123: owner?.handleHorizontalArrow(-1); return true
        case 124: owner?.handleHorizontalArrow(1); return true
        case 126: if owner?.canPanCanvas == true { owner?.scrollBy(dx: 0, dy: -140); return true }
        case 125: if owner?.canPanCanvas == true { owner?.scrollBy(dx: 0, dy: 140); return true }
        case 116: if owner?.canPanCanvas == true { owner?.scrollBy(dx: 0, dy: -420); return true }
        case 121: if owner?.canPanCanvas == true { owner?.scrollBy(dx: 0, dy: 420); return true }
        case 115: if owner?.canPanCanvas == true { owner?.scrollBy(dx: 0, dy: -99999); return true }
        case 119: if owner?.canPanCanvas == true { owner?.scrollBy(dx: 0, dy: 99999); return true }
        default: break
        }
        switch ch {
        case "r": owner?.rotateCurrent(clockwise: true); return true
        case "h": owner?.flipCurrentHorizontal(); return true
        case "o": owner?.ocrCurrent(); return true
        case "p": owner?.pinCurrent(); return true
        case "e": owner?.enterInlineEditor(); return true
        case "t": owner?.toggleCheckerboard(); return true
        case "f": owner?.toggleFilmstrip(); return true
        case "0": owner?.resetOrToggleFitZoom(flashHUD: true); return true
        case "1": owner?.zoomToActualSize(flashHUD: true); return true
        case "+", "=": owner?.stepZoom(1, flashHUD: true); return true
        case "-", "_": owner?.stepZoom(-1, flashHUD: true); return true
        default: return false
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if owner?.isEditing == true {
            if flags == .command && ch == "w" { close(); return true }
            if flags == .command || flags == [.command, .shift] {
                if ch == "=" || ch == "+" { owner?.handleEditorZoomStep(1); return true }
                if ch == "-" || ch == "_" { owner?.handleEditorZoomStep(-1); return true }
                if ch == "0" { owner?.handleEditorZoomFit(); return true }
                if flags == .command && ch == "1" { owner?.handleEditorZoomActual(); return true }
            }
            if firstResponder is NSTextView {
                if ch == "s" && (flags == .command || flags == [.command, .shift]) {
                    owner?.handleEditorSaveShortcut(saveAs: flags.contains(.shift)); return true
                }
                if flags.isEmpty && event.keyCode == 53 && !(firstResponder?.nextResponder is PinAnnotationCanvasView) {
                    makeFirstResponder(nil); return true
                }
                return super.performKeyEquivalent(with: event)
            }
            if let canvas = firstResponder as? PinAnnotationCanvasView {
                if ch == "s" && (flags == .command || flags == [.command, .shift]) {
                    owner?.handleEditorSaveShortcut(saveAs: flags.contains(.shift)); return true
                }
                if flags == .command && ch == "c" && canvas.selectedIndex == nil {
                    owner?.handleEditorCopyShortcut(); return true
                }
                return canvas.performKeyEquivalent(with: event)
            }
            if flags == .command && ch == "c" { owner?.handleEditorCopyShortcut(); return true }
            if firstResponder is PinCropOverlayView { return false }
            if ch == "s" && (flags == .command || flags == [.command, .shift]) {
                owner?.handleEditorSaveShortcut(saveAs: flags.contains(.shift)); return true
            }
            if flags.isEmpty && event.keyCode == 53 { owner?.handleEditorEscape(); return true }
            if flags.isEmpty && (event.keyCode == 36 || event.keyCode == 76) { owner?.handleEditorCommitShortcut(); return true }
            return super.performKeyEquivalent(with: event)
        }
        if flags.subtracting([.numericPad, .function]) == .command && (event.keyCode == 36 || event.keyCode == 76) {
            if !event.isARepeat { owner?.copyCurrent(closeAfterCopy: true) }
            return true
        }
        if ch == "s" && (flags == .command || flags == [.command, .shift]) {
            if flags.contains(.shift) { owner?.saveCurrentAs() } else { owner?.quickSaveCurrent() }
            return true
        }
        if flags == .command {
            switch ch {
            case "c": owner?.copyCurrent(); return true
            case "w": close(); return true
            case "r": owner?.rotateCurrent(clockwise: true); return true
            case "o": owner?.ocrCurrent(); return true
            case "p": owner?.pinCurrent(); return true
            case "e": owner?.enterInlineEditor(); return true
            case "1": owner?.zoomToActualSize(flashHUD: true); return true
            default: break
            }
        }
        if flags == .command || flags == [.command, .shift] {
            if ch == "=" || ch == "+" { owner?.stepZoom(1, flashHUD: true); return true }
            if ch == "-" || ch == "_" { owner?.stepZoom(-1, flashHUD: true); return true }
            if ch == "0" { owner?.resetOrToggleFitZoom(flashHUD: true); return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - 预览窗口更多菜单与右键菜单

extension HistoryPreviewController {
    func buildMoreMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ sel: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = [], checked: Bool = false, enabled: Bool = true) {
            let it = NSMenuItem(title: title, action: enabled ? sel : nil, keyEquivalent: key)
            it.keyEquivalentModifierMask = mods; it.target = self
            it.state = checked ? .on : .off; it.isEnabled = enabled; menu.addItem(it)
        }
        add(L("顺时针旋转 90°"), #selector(ctxRotateCW), "r")
        add(L("逆时针旋转 90°"), #selector(ctxRotateCCW), "R", [.shift])
        add(L("水平镜像翻转"), #selector(ctxFlipH), "h")
        menu.addItem(.separator())
        add(L("透明棋盘格底"), #selector(ctxCheckerboard), "t", checked: isCheckerboardEnabled)
        if sourceCount > 1 {
            add(L("显示 / 隐藏缩略图带"), #selector(ctxToggleFilmstrip), "f", checked: showsFilmstripSetting)
        }
        menu.addItem(.separator())
        add(L("系统共享…"), #selector(ctxShare))
        add(L("在访达中显示"), #selector(ctxRevealFinder), enabled: hasDiskFile)
        add(L("用系统「预览」打开"), #selector(ctxOpenPreview))
        return menu
    }

    func presentMoreMenu(anchoredTo anchor: NSView) {
        buildMoreMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 6), in: anchor)
    }

    func presentContextMenu(with event: NSEvent) {
        guard let root = previewContentView else { return }
        let menu = NSMenu()
        func add(_ title: String, _ sel: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = [], checked: Bool = false) {
            let it = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            it.keyEquivalentModifierMask = mods; it.target = self; it.state = checked ? .on : .off; menu.addItem(it)
        }
        add(L("复制"), #selector(ctxCopy), "c", [.command])
        add(L("提取文字 (OCR)"), #selector(ctxOCR), "o")
        add(L("贴图到桌面"), #selector(ctxPin), "p")
        add(L("标注与编辑"), #selector(ctxEdit), "e")
        menu.addItem(.separator())
        add(L("一键保存到默认目录"), #selector(ctxQuickSave), "s", [.command])
        add(L("另存为…"), #selector(ctxSaveAs), "S", [.command, .shift])
        add(L("系统共享…"), #selector(ctxShare))
        if hasDiskFile { add(L("在访达中显示"), #selector(ctxRevealFinder)) }
        add(L("用系统「预览」打开"), #selector(ctxOpenPreview))
        menu.addItem(.separator())
        add(L("顺时针旋转 90°"), #selector(ctxRotateCW), "r")
        add(L("水平镜像翻转"), #selector(ctxFlipH), "h")
        add(L("透明棋盘格底"), #selector(ctxCheckerboard), "t", checked: isCheckerboardEnabled)
        add(L("适应窗口"), #selector(ctxFit), "0")
        add(L("实际大小 (100%)"), #selector(ctxActualSize), "1")
        NSMenu.popUpContextMenu(menu, with: event, for: root)
    }

    @objc private func ctxCopy() { copyCurrent() }
    @objc private func ctxOCR() { ocrCurrent() }
    @objc private func ctxPin() { pinCurrent() }
    @objc private func ctxEdit() { enterInlineEditor() }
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
    @objc private func ctxFit() { resetOrToggleFitZoom(flashHUD: true) }
    @objc private func ctxActualSize() { zoomToActualSize(flashHUD: true) }
}

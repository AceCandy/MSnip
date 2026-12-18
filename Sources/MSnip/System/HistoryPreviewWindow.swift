import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 统一专业大图预览窗口（菜单栏最近截图 `⌥ + 点击`、顶部暂存架右键、拼图工作室高清预览共用）：
/// - 稳态大画布（翻页 `← / →` 窗口外框与按钮位置纹丝不动）、纯净深/浅中性暗房底衬（可一键切透明棋盘格底）；
/// - 遵循常规窗口层级（在 MSnip 内高于贴图，切走不遮挡其他应用；顶栏可按需一键置顶）；
/// - 底部悬浮毛玻璃控制条（缩放、1:1、适应、旋转、镜像、OCR、贴图、标注、保存、共享、访达/预览打开）+ 多图缩略图带。
@MainActor
final class HistoryPreviewController: NSObject, NSWindowDelegate, ReleasableWindowOwner {
    var onWindowClosed: (() -> Void)?
    var onPinImage: ((CGImage, CGFloat) -> Void)?
    var onOCRImage: ((CGImage, CGFloat) -> Void)?
    var onQuickSaveImage: ((CGImage, CGFloat) -> Void)?
    var onSaveImageAs: ((CGImage, CGFloat) -> Void)?
    var isWindowVisible: Bool { window?.isVisible ?? false }

    struct Source {
        let title: String?
        let pixelWidth: Int
        let pixelHeight: Int
        let scaleFactor: CGFloat
        var fileURL: URL? = nil
        var thumbnail: (() -> NSImage?)? = nil
        var onApplyEditedImage: ((CGImage) -> Void)? = nil
        let loadImage: () -> CGImage?
    }

    private enum AutoFitMode { case fitWindow, fitWidth, fitHeight, manual }

    static let barHeight: CGFloat = 38
    private static let dockMarginBottom: CGFloat = 14
    private static let dockClearance: CGFloat = 60
    private static let stageInset: CGFloat = 20
    private static let minZoom: CGFloat = 0.08, maxZoom: CGFloat = 6.0

    let heading = ResultWindowChrome.makeLabel(L("最近截图"), size: 13, weight: .semibold, color: ResultTheme.inkPrimary)
    let dimensions = ResultWindowChrome.makeLabel("", size: 11, weight: .regular, color: ResultTheme.inkMuted)
    let position = ResultWindowChrome.makeLabel("", size: 12, weight: .semibold, color: ResultTheme.inkSecondary)
    let copyButton = GeekButton(title: "", symbol: "doc.on.doc", style: .ghost)
    var filmstripBtn: OCRPillButton?
    var alwaysOnTopBtn: OCRPillButton?

    var window: HistoryPreviewPanel?
    var backdropView: PreviewStudioBackdropView?
    var scrollView: NSScrollView?
    var stageView: PreviewStageView?
    var liveImageView: LiveTextImageView?
    var prevButton, nextButton: OCRPillButton?
    var bottomDock: PreviewBottomDockView?
    var zoomHUD: PreviewZoomHUDView?
    var filmstripView: PreviewFilmstripView?
    var inlineEditor: ImageInlineEditorView?
    var previewReverted = false
    var sources: [Source] = []
    var transformedImages: [Int: CGImage] = [:]
    var currentIndex: Int = 0
    var currentImage: CGImage?
    var currentScale: CGFloat = 2.0
    var currentLogicalSize = NSSize(width: 320, height: 220)
    var zoom: CGFloat = 1.0, defaultZoom: CGFloat = 1.0
    private var fitMode: AutoFitMode = .fitWindow
    var showsFilmstrip = true, isUpdatingWindowFrame = false
    private var panStartOrigin: NSPoint = .zero
    private var activeSharingPicker: NSSharingServicePicker?
    nonisolated(unsafe) private var appearanceObserver: NSObjectProtocol?
    nonisolated(unsafe) private var activationObservers: [NSObjectProtocol] = []

    deinit {
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs) }
        for obs in activationObservers { NotificationCenter.default.removeObserver(obs) }
    }

    var canPanCanvas: Bool {
        guard let sv = scrollView, let st = stageView else { return false }
        let vp = sv.contentView.bounds.size
        return st.frame.width > vp.width + 1.0 || st.frame.height > vp.height + 1.0
    }

    private var isFilmstripVisible: Bool { showsFilmstrip && sources.count > 1 }
    private var filmstripHeight: CGFloat { isFilmstripVisible ? PreviewFilmstripView.barHeight : 0 }

    func present(entries: [CaptureHistoryEntry], startIndex: Int, historyRing: CaptureHistoryRing) {
        let mapped = entries.map { e in
            Source(title: nil, pixelWidth: e.pixelWidth, pixelHeight: e.pixelHeight, scaleFactor: e.scaleFactor,
                   fileURL: historyRing.fileURL(for: e),
                   thumbnail: { [weak historyRing] in historyRing?.shelfThumbnail(for: e) },
                   loadImage: { [weak historyRing] in historyRing?.loadCGImage(for: e) })
        }
        present(sources: mapped, startIndex: startIndex)
    }

    func present(sources: [Source], startIndex: Int, editing: Bool = false) {
        guard !sources.isEmpty else { NSSound.beep(); return }
        dismissInlineEditorIfNeeded()
        self.sources = sources; self.transformedImages.removeAll()
        self.currentIndex = min(max(0, startIndex), sources.count - 1)
        let wasVisible = window?.isVisible == true
        ensureWindowCreated(); applyTheme(); rebuildFilmstrip()
        guard showEntry(at: currentIndex, sizeWindow: !wasVisible, editing: editing), let win = window else { window?.close(); return }
        if editing { enterInlineEditor() }
        NSApp.activate(ignoringOtherApps: true)
        ResultWindowChrome.applyWindowLevel(to: win, alwaysOnTop: ResultWindowKind.historyPreview.isAlwaysOnTop)
        win.makeKeyAndOrderFront(nil)
    }

    func ensureWindowCreated() {
        if window != nil { return }
        let win = HistoryPreviewPanel(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        win.titlebarAppearsTransparent = true; win.titleVisibility = .hidden
        win.minSize = NSSize(width: 420, height: 320)
        win.isMovableByWindowBackground = true; win.becomesKeyOnlyIfNeeded = false
        win.isReleasedWhenClosed = false
        win.delegate = self; win.owner = self
        ResultWindowChrome.applyWindowLevel(to: win, alwaysOnTop: ResultWindowKind.historyPreview.isAlwaysOnTop)
        activationObservers = ResultWindowChrome.observeAppActivation(of: win, kind: .historyPreview)

        let root = NSView(frame: NSRect(origin: .zero, size: win.frame.size))
        root.wantsLayer = true; win.contentView = root

        let backdrop = PreviewStudioBackdropView(frame: .zero)
        root.addSubview(backdrop)

        let sv = NSScrollView(frame: .zero)
        sv.drawsBackground = false; sv.borderType = .noBorder
        sv.verticalScroller = MSnipSlimScroller(); sv.horizontalScroller = MSnipSlimScroller()
        sv.hasVerticalScroller = true; sv.hasHorizontalScroller = true
        sv.autohidesScrollers = true; sv.scrollerStyle = .overlay
        sv.verticalScrollElasticity = .automatic; sv.horizontalScrollElasticity = .automatic

        let stage = PreviewStageView(frame: .zero)
        let view = LiveTextImageView(scaling: .scaleAxesIndependently)
        stage.addSubview(view)
        sv.documentView = stage
        root.addSubview(sv)

        prevButton = ResultWindowChrome.addPill(
            symbol: "chevron.left", height: 28, tip: L("上一张") + "  ←", a11y: L("上一张"), in: root
        ) { [weak self] in self?.step(by: -1) }
        nextButton = ResultWindowChrome.addPill(
            symbol: "chevron.right", height: 28, tip: L("下一张") + "  →", a11y: L("下一张"), in: root
        ) { [weak self] in self?.step(by: 1) }
        prevButton?.isBorderless = true; nextButton?.isBorderless = true

        let dock = PreviewBottomDockView(callbacks: .init(
            onZoomOut: { [weak self] in self?.stepZoom(-1, flashHUD: true) },
            onToggleZoom: { [weak self] in self?.toggleFitOrActual(anchorInWindow: nil, flashHUD: true) },
            onZoomIn: { [weak self] in self?.stepZoom(1, flashHUD: true) },
            onFitWindow: { [weak self] in self?.resetOrToggleFitZoom(flashHUD: true) },
            onRotateCW: { [weak self] in self?.rotateCurrent(clockwise: true) },
            onFlipH: { [weak self] in self?.flipCurrentHorizontal() },
            onOCR: { [weak self] in self?.ocrCurrent() },
            onPin: { [weak self] in self?.pinCurrent() },
            onEdit: { [weak self] in self?.enterInlineEditor() },
            onSave: { [weak self] saveAs in if saveAs { self?.saveCurrentAs() } else { self?.quickSaveCurrent() } },
            onMore: { [weak self] anchor in self?.presentMoreMenu(anchoredTo: anchor) }
        ))
        root.addSubview(dock)

        let hud = PreviewZoomHUDView(frame: .zero); root.addSubview(hud)
        let strip = PreviewFilmstripView(frame: .zero)
        strip.onSelectIndex = { [weak self] idx in
            guard let self, idx != self.currentIndex else { return }
            _ = self.showEntry(at: idx, sizeWindow: false)
        }
        root.addSubview(strip)

        sv.toolTip = L("双击切换实际大小与适应窗口 · ⌘滚轮或双指缩放 · ⌘拖拽分享文件")
        heading.lineBreakMode = .byTruncatingMiddle; heading.cell?.truncatesLastVisibleLine = true
        dimensions.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        position.alignment = .center; position.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        root.addSubview(heading); root.addSubview(dimensions); root.addSubview(position)

        let stripBtn = ResultWindowChrome.addPill(
            symbol: "rectangle.grid.1x2", height: 28,
            tip: L("显示 / 隐藏缩略图带") + "  F", a11y: L("显示 / 隐藏缩略图带"), in: root
        ) { [weak self] in self?.toggleFilmstrip() }
        stripBtn.isBorderless = true; stripBtn.isToggledOn = showsFilmstrip

        let pinWinBtn = ResultWindowChrome.makePinButton(kind: .historyPreview) { [weak self] in self?.window }
        pinWinBtn.isBorderless = true; pinWinBtn.setAccessibilityLabel(L("固定窗口")); root.addSubview(pinWinBtn)

        copyButton.setAccessibilityLabel(L("复制"))
        copyButton.toolTip = L("复制 (⌘C) · 复制并关闭 (⌘↩)")
        copyButton.onClick = { [weak self] in self?.copyCurrent() }; root.addSubview(copyButton)

        self.backdropView = backdrop; self.scrollView = sv; self.stageView = stage; self.liveImageView = view
        self.bottomDock = dock; self.zoomHUD = hud
        self.filmstripView = strip; self.filmstripBtn = stripBtn; self.alwaysOnTopBtn = pinWinBtn; self.window = win
        applyTheme(); layoutPreview()

        if appearanceObserver == nil {
            appearanceObserver = NotificationCenter.default.addObserver(forName: .msnipAppearanceDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyTheme() }
            }
        }
    }

    func applyTheme() {
        guard let window else { return }
        ResultWindowChrome.applyAppearance(to: window, dark: GeekTheme.isDark)
        if isEditing { inlineEditor?.configureHeaderButtons() }
        if let root = window.contentView { ResultWindowChrome.invalidateSubtree(root) }
    }

    private static func labelWidth(_ field: NSTextField) -> CGFloat {
        let cellW = field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 4000, height: 40)).width ?? 0
        return ceil(max(field.intrinsicContentSize.width, cellW)) + 2
    }

    func updateHeader(pixelWidth: Int? = nil, pixelHeight: Int? = nil) {
        guard sources.indices.contains(currentIndex) else { return }
        let src = sources[currentIndex]
        let pw = pixelWidth ?? currentImage?.width ?? src.pixelWidth
        let ph = pixelHeight ?? currentImage?.height ?? src.pixelHeight
        heading.stringValue = src.title ?? L("最近截图")
        dimensions.stringValue = "\(pw) × \(ph) px"
        position.stringValue = "\(currentIndex + 1) / \(sources.count)"
        bottomDock?.updateZoomPercent(Int(round(zoom * 100)))
        window?.title = "\(heading.stringValue) · \(position.stringValue) · \(dimensions.stringValue)"
        layoutPreview()
    }

    func windowDidResize(_ notification: Notification) { resizePreview() }

    func resizePreview() {
        layoutPreview()
        guard !isUpdatingWindowFrame, !isEditing else { return }
        if fitMode != .manual {
            zoom = clampZoom(computeAutoFitZoom(for: fitMode)); defaultZoom = zoom
            updateHeader(pixelWidth: currentImage?.width, pixelHeight: currentImage?.height)
        }
        layoutStage(preservingScrollOrigin: true)
    }

    private func canvasBounds() -> NSRect {
        guard let root = window?.contentView else { return NSRect(x: 0, y: 0, width: 760, height: 482) }
        let bottom = filmstripHeight
        return NSRect(x: 0, y: bottom, width: max(1, root.bounds.width), height: max(1, root.bounds.height - Self.barHeight - bottom))
    }

    private func usableFitSize() -> NSSize {
        let cb = canvasBounds()
        return NSSize(
            width: max(80, cb.width - Self.stageInset * 2),
            height: max(80, cb.height - Self.stageInset - Self.dockClearance)
        )
    }

    private func computeAutoFitZoom(for mode: AutoFitMode) -> CGFloat {
        let fit = usableFitSize()
        switch mode {
        case .fitWindow: return min(1.0, min(fit.width / max(1, currentLogicalSize.width), fit.height / max(1, currentLogicalSize.height)))
        case .fitWidth:  return min(1.0, fit.width / max(1, currentLogicalSize.width))
        case .fitHeight: return min(1.0, fit.height / max(1, currentLogicalSize.height))
        case .manual:    return zoom
        }
    }

    func layoutPreview() {
        guard let root = window?.contentView else { return }
        let w = root.bounds.width, h = root.bounds.height, cy = h - Self.barHeight / 2
        ResultWindowChrome.alignTrafficLights(in: window, barHeight: Self.barHeight)
        if isEditing {
            syncPreviewEditorChromeVisibility()
            layoutInlineEditorIfActive(in: root)
            return
        }

        let multi = sources.count > 1
        let stripH = filmstripHeight
        let canvasRect = NSRect(x: 0, y: stripH, width: w, height: max(0, h - Self.barHeight - stripH))
        backdropView?.frame = canvasRect
        scrollView?.frame = canvasRect

        filmstripView?.isHidden = !isFilmstripVisible
        if isFilmstripVisible {
            filmstripView?.frame = NSRect(x: 0, y: 0, width: w, height: stripH)
            filmstripView?.layoutStrip()
        }

        // 底部居中悬浮毛玻璃控制条
        if let dock = bottomDock {
            let sz = dock.preferredSize(maxWidth: max(200, w - 28))
            dock.frame = NSRect(x: round((w - sz.width) * 0.5), y: stripH + Self.dockMarginBottom, width: sz.width, height: sz.height)
        }

        // 页码按总张数预留宽度。个位数翻到两位数时，箭头与右侧操作均不挪位。
        let end = w - 12
        copyButton.frame = NSRect(x: end - 28, y: cy - 14, width: 28, height: 28)
        alwaysOnTopBtn?.frame = copyButton.frame.offsetBy(dx: -34, dy: 0)
        filmstripBtn?.frame = copyButton.frame.offsetBy(dx: -68, dy: 0)
        filmstripBtn?.isHidden = !multi
        filmstripBtn?.isToggledOn = showsFilmstrip
        position.isHidden = !multi
        prevButton?.isHidden = !multi
        nextButton?.isHidden = !multi
        var limit = end - 70
        if multi {
            let full = "\(sources.count) / \(sources.count)"
            let countW = max(46, ceil(GeekTheme.measureTextWidth(full, font: position.font ?? .systemFont(ofSize: 12))) + 8)
            let posX = min(round((w - countW) * 0.5), end - 136 - countW)
            ResultWindowChrome.placeCenteredNonFlipped(position, x: posX, width: countW, centerY: cy)
            prevButton?.frame = NSRect(x: posX - 30, y: cy - 14, width: 28, height: 28)
            nextButton?.frame = NSRect(x: posX + countW + 2, y: cy - 14, width: 28, height: 28)
            limit = posX - 38
        }

        let titleX: CGFloat = 78
        let fullTitleW = Self.labelWidth(heading)
        let sizeW = Self.labelWidth(dimensions)
        let availW = limit - titleX
        // 窄窗宁可省掉放不下的长标题，也不要只剩首尾几个字符。
        if availW >= min(fullTitleW, 84) {
            heading.isHidden = false
            let titleW = min(fullTitleW, availW)
            heading.toolTip = (titleW < fullTitleW) ? heading.stringValue : nil
            ResultWindowChrome.placeCenteredNonFlipped(heading, x: titleX, width: titleW, centerY: cy)
            ResultWindowChrome.placeCenteredNonFlipped(dimensions, x: heading.frame.maxX + 10, width: sizeW, centerY: cy)
            dimensions.isHidden = (titleW < fullTitleW) || (dimensions.frame.maxX > limit)
        } else {
            heading.isHidden = true
            dimensions.isHidden = true
        }
    }

    func layoutStage(preservingScrollOrigin: Bool) {
        guard let sv = scrollView, let stage = stageView, let live = liveImageView else { return }
        let vp = sv.frame.size
        let prevOrigin = sv.contentView.bounds.origin
        let imgW = max(1, round(currentLogicalSize.width * zoom))
        let imgH = max(1, round(currentLogicalSize.height * zoom))
        let topPad: CGFloat = Self.stageInset
        let bottomPad: CGFloat = Self.dockClearance
        let sidePad: CGFloat = Self.stageInset

        let fitsVisually = (imgW <= vp.width - sidePad * 2 + 1) && (imgH <= vp.height - topPad - bottomPad + 1)
        let stageW = fitsVisually ? vp.width : max(vp.width, imgW + sidePad * 2)
        let stageH = fitsVisually ? vp.height : max(vp.height, imgH + topPad + bottomPad)
        let imgX = round((stageW - imgW) * 0.5)
        let imgY: CGFloat
        if fitsVisually {
            // 整图可见时居中在顶边到底部悬浮控制条上方的净空区，绝不被底部工具条压住底边
            let freeH = max(imgH, vp.height - bottomPad)
            imgY = max(8, round((freeH - imgH) * 0.5))
        } else {
            imgY = (imgH + topPad + bottomPad <= vp.height) ? max(topPad, round((vp.height - bottomPad - imgH) * 0.5)) : topPad
        }

        stage.frame = NSRect(x: 0, y: 0, width: stageW, height: stageH)
        let imgRect = NSRect(x: imgX, y: imgY, width: imgW, height: imgH)
        live.frame = imgRect
        stage.imageFrame = imgRect
        if preservingScrollOrigin {
            sv.contentView.scroll(to: NSPoint(
                x: min(max(0, prevOrigin.x), max(0, stageW - vp.width)),
                y: min(max(0, prevOrigin.y), max(0, stageH - vp.height))
            ))
            sv.reflectScrolledClipView(sv.contentView)
        }
    }

    func rebuildFilmstrip() {
        guard let strip = filmstripView else { return }
        guard sources.count > 1 else {
            strip.configure(count: 0, selectedIndex: 0, thumbnailAt: { _ in nil }, titleAt: { _ in "" })
            return
        }
        let srcs = sources
        strip.configure(
            count: srcs.count,
            selectedIndex: currentIndex,
            thumbnailAt: { [weak self] i in
                if let transformed = self?.transformedImages[i] {
                    return ImageOrientationLoader.makeThumbnailNSImage(from: transformed, maxPixelSize: 120)
                }
                if let quick = srcs[i].thumbnail?() { return quick }
                if let cg = srcs[i].loadImage() {
                    return ImageOrientationLoader.makeThumbnailNSImage(from: cg, maxPixelSize: 120)
                }
                return nil
            },
            titleAt: { i in srcs[i].title ?? "\(L("最近截图")) #\(i + 1)" }
        )
    }

    // MARK: - 缩放、平移与长图起读

    private func clampZoom(_ raw: CGFloat) -> CGFloat {
        let fitAll = computeAutoFitZoom(for: .fitWindow)
        return min(Self.maxZoom, max(min(Self.minZoom, fitAll), raw))
    }

    private func setZoom(_ rawZoom: CGFloat, mode: AutoFitMode = .manual, anchorInWindow: NSPoint? = nil, flashText: String? = nil) {
        guard let sv = scrollView, let live = liveImageView else { return }
        let nextZoom = clampZoom(rawZoom)
        guard abs(nextZoom - zoom) > 0.0005 || fitMode != mode else {
            if let flashText { zoomHUD?.flash(flashText, in: canvasBounds()) }
            return
        }

        let anchorWin = anchorInWindow ?? NSPoint(x: sv.frame.midX, y: sv.frame.midY)
        let ptInImg = live.convert(anchorWin, from: nil), oldImgSz = live.bounds.size
        let fx = min(max(0, ptInImg.x / max(1, oldImgSz.width)), 1)
        let fyFromTop = min(max(0, 1.0 - (ptInImg.y / max(1, oldImgSz.height))), 1)
        let vpPt = sv.contentView.convert(anchorWin, from: nil)
        let dx = vpPt.x - sv.contentView.bounds.minX, dy = vpPt.y - sv.contentView.bounds.minY

        zoom = nextZoom; fitMode = mode
        layoutStage(preservingScrollOrigin: false)

        let newImgRect = live.frame, vp = sv.frame.size, stageSz = stageView?.frame.size ?? vp
        sv.contentView.scroll(to: NSPoint(
            x: min(max(0, round(newImgRect.minX + fx * newImgRect.width - dx)), max(0, stageSz.width - vp.width)),
            y: min(max(0, round(newImgRect.minY + fyFromTop * newImgRect.height - dy)), max(0, stageSz.height - vp.height))
        ))
        sv.reflectScrolledClipView(sv.contentView)
        updateHeader(pixelWidth: currentImage?.width, pixelHeight: currentImage?.height)
        if let flashText { zoomHUD?.flash(flashText, in: canvasBounds()) }
    }

    func multiplyZoom(by factor: CGFloat, anchorInWindow: NSPoint) {
        let next = clampZoom(zoom * factor)
        setZoom(next, mode: .manual, anchorInWindow: anchorInWindow, flashText: "\(Int(round(next * 100)))%")
    }

    func stepZoom(_ direction: Int, flashHUD: Bool = true) {
        let next = clampZoom(zoom * (direction > 0 ? 1.25 : 0.8))
        setZoom(next, mode: .manual, anchorInWindow: nil, flashText: flashHUD ? "\(Int(round(next * 100)))%" : nil)
    }

    func zoomToActualSize(anchorInWindow: NSPoint? = nil, flashHUD: Bool = true) {
        setZoom(1.0, mode: .manual, anchorInWindow: anchorInWindow, flashText: flashHUD ? "100%" : nil)
    }

    func resetOrToggleFitZoom(flashHUD: Bool = true) {
        let fitAll = computeAutoFitZoom(for: .fitWindow)
        if abs(zoom - defaultZoom) > 0.015 {
            setZoom(defaultZoom, mode: defaultFitModeForCurrentImage(), anchorInWindow: nil, flashText: flashHUD ? L("适应窗口") : nil)
            scrollView?.contentView.scroll(to: .zero)
            if let sv = scrollView { sv.reflectScrolledClipView(sv.contentView) }
        } else if abs(zoom - fitAll) > 0.015 {
            setZoom(fitAll, mode: .fitWindow, anchorInWindow: nil, flashText: flashHUD ? L("适应窗口") : nil)
        } else if flashHUD {
            zoomHUD?.flash(L("适应窗口"), in: canvasBounds())
        }
    }

    func toggleFitOrActual(anchorInWindow: NSPoint?, flashHUD: Bool = true) {
        if abs(zoom - defaultZoom) > 0.015 {
            setZoom(defaultZoom, mode: defaultFitModeForCurrentImage(), anchorInWindow: anchorInWindow, flashText: flashHUD ? L("适应窗口") : nil)
        } else {
            let target: CGFloat = (defaultZoom < 0.96) ? 1.0 : 2.0
            setZoom(target, mode: .manual, anchorInWindow: anchorInWindow, flashText: flashHUD ? "\(Int(round(target * 100)))%" : nil)
        }
    }

    private func defaultFitModeForCurrentImage() -> AutoFitMode {
        let fit = usableFitSize()
        if currentLogicalSize.height / max(1, currentLogicalSize.width) > 2.1 && currentLogicalSize.height > fit.height * 1.15 { return .fitWidth }
        if currentLogicalSize.width / max(1, currentLogicalSize.height) > 2.8 && currentLogicalSize.width > fit.width * 1.15 { return .fitHeight }
        return .fitWindow
    }

    func beginCanvasPan() { panStartOrigin = scrollView?.contentView.bounds.origin ?? .zero }

    func applyPanDelta(dx: CGFloat, dy: CGFloat) {
        guard let sv = scrollView, let st = stageView else { return }
        let vp = sv.frame.size
        sv.contentView.scroll(to: NSPoint(
            x: min(max(0, panStartOrigin.x - dx), max(0, st.frame.width - vp.width)),
            y: min(max(0, panStartOrigin.y + dy), max(0, st.frame.height - vp.height))
        ))
        sv.reflectScrolledClipView(sv.contentView)
    }

    func scrollBy(dx: CGFloat, dy: CGFloat) {
        guard let sv = scrollView, let st = stageView else { return }
        let vp = sv.frame.size, cur = sv.contentView.bounds.origin
        sv.contentView.scroll(to: NSPoint(
            x: min(max(0, cur.x + dx), max(0, st.frame.width - vp.width)),
            y: min(max(0, cur.y + dy), max(0, st.frame.height - vp.height))
        ))
        sv.reflectScrolledClipView(sv.contentView)
    }

    // MARK: - 稳态翻页、无损旋转翻转与全功能动作

    func handleHorizontalArrow(_ delta: Int) {
        if sources.count > 1 {
            step(by: delta)
        } else if let sv = scrollView, let st = stageView, st.frame.width > sv.frame.width + 1 {
            scrollBy(dx: CGFloat(delta) * 140, dy: 0)
        }
    }

    private func step(by delta: Int) {
        guard sources.count > 1 else { return }
        for offset in 1..<sources.count {
            let candidate = (currentIndex + delta * offset + sources.count * offset) % sources.count
            if showEntry(at: candidate, sizeWindow: false) { return }
        }
        NSSound.beep()
    }

    @discardableResult
    func showEntry(at idx: Int, sizeWindow: Bool, editing: Bool = false) -> Bool {
        guard sources.indices.contains(idx),
              let cg = transformedImages[idx] ?? sources[idx].loadImage(),
              let win = window, let view = liveImageView else {
            if sizeWindow { NSSound.beep() }
            return false
        }
        let src = sources[idx]
        copyButton.resetCopyFeedback()
        currentIndex = idx; currentImage = cg; currentScale = max(1.0, src.scaleFactor)
        let logical = NSSize(width: max(1, CGFloat(cg.width) / currentScale), height: max(1, CGFloat(cg.height) / currentScale))
        currentLogicalSize = logical

        if sizeWindow {
            let vf = (MSnipUITheme.activeScreen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let maxW = max(720, round(vf.width * 0.84))
            let maxH = max(500, round(vf.height * 0.84))
            let extraH = Self.barHeight + Self.stageInset + Self.dockClearance + filmstripHeight
            let extraW = Self.stageInset * 2
            let targetW = min(maxW, max(editing ? 840 : 720, ceil(logical.width + extraW)))
            let targetH = min(maxH, max(editing ? 540 : 480, ceil(logical.height + extraH)))
            let frameSz = win.frameRect(forContentRect: NSRect(origin: .zero, size: NSSize(width: targetW, height: targetH))).size
            let origin = NSPoint(x: round(vf.midX - frameSz.width * 0.5), y: round(vf.midY - frameSz.height * 0.5))
            isUpdatingWindowFrame = true
            win.setFrame(NSRect(origin: origin, size: frameSz), display: true)
            isUpdatingWindowFrame = false
        }

        layoutPreview()
        fitMode = defaultFitModeForCurrentImage()
        zoom = computeAutoFitZoom(for: fitMode)
        defaultZoom = zoom
        layoutStage(preservingScrollOrigin: false)
        scrollView?.contentView.scroll(to: .zero)
        if let sv = scrollView {
            sv.reflectScrolledClipView(sv.contentView)
            if canPanCanvas { sv.flashScrollers() }
        }
        filmstripView?.updateSelection(to: idx)
        updateHeader(pixelWidth: cg.width, pixelHeight: cg.height)
        view.configure(cgImage: cg, logicalSize: logical, highlightBlocks: false)
        return true
    }

    private func applyTransform(_ fn: (CGImage) -> CGImage?) {
        guard let cur = currentImage, let next = fn(cur) else { NSSound.beep(); return }
        replaceCurrentImage(next, restoringOriginal: false)
    }

    // 只更新改动的这一张，避免重新解码整条缩略图。尺寸相同时保留缩放和阅读位置。
    func replaceCurrentImage(_ next: CGImage, restoringOriginal: Bool) {
        guard let view = liveImageView else { return }
        copyButton.resetCopyFeedback()
        transformedImages[currentIndex] = restoringOriginal ? nil : next
        if sources.count > 1 {
            filmstripView?.updateThumbnail(ImageOrientationLoader.makeThumbnailNSImage(from: next, maxPixelSize: 120), at: currentIndex)
        }
        let sameSize = currentImage?.width == next.width && currentImage?.height == next.height
        currentImage = next
        if sameSize {
            view.configure(cgImage: next, logicalSize: currentLogicalSize, highlightBlocks: false)
            resizePreview()
            return
        }
        layoutPreview()
        let logical = NSSize(width: max(1, CGFloat(next.width) / currentScale), height: max(1, CGFloat(next.height) / currentScale))
        currentLogicalSize = logical
        fitMode = defaultFitModeForCurrentImage()
        zoom = computeAutoFitZoom(for: fitMode)
        defaultZoom = zoom
        layoutStage(preservingScrollOrigin: false)
        scrollView?.contentView.scroll(to: .zero)
        if let sv = scrollView { sv.reflectScrolledClipView(sv.contentView) }
        updateHeader(pixelWidth: next.width, pixelHeight: next.height)
        view.configure(cgImage: next, logicalSize: logical, highlightBlocks: false)
    }

    func rotateCurrent(clockwise: Bool) {
        applyTransform(clockwise ? ImageTransform.rotateClockwise90 : ImageTransform.rotateCounterClockwise90)
    }

    func flipCurrentHorizontal() { applyTransform(ImageTransform.flipHorizontal) }

    func toggleCheckerboard() {
        guard let st = stageView else { return }
        st.showsCheckerboard.toggle()
    }

    func toggleFilmstrip() {
        guard sources.count > 1 else { return }
        showsFilmstrip.toggle()
        layoutPreview()
        if fitMode != .manual {
            zoom = computeAutoFitZoom(for: fitMode)
            defaultZoom = zoom
            updateHeader(pixelWidth: currentImage?.width, pixelHeight: currentImage?.height)
        }
        layoutStage(preservingScrollOrigin: true)
    }

    #if DEBUG
    var debugCopyImage: ((CGImage, CGFloat) -> Bool)?
    #endif

    func copyImage(_ image: CGImage, scale: CGFloat) -> Bool {
        #if DEBUG
        if let debugCopyImage { return debugCopyImage(image, scale) }
        #endif
        return ClipboardAndSave.copyToClipboard(cgImage: image, scaleFactor: scale)
    }

    func copyCurrent(closeAfterCopy: Bool = false) {
        let copied: Bool
        if let view = liveImageView, view.hasSelection {
            let text = view.selectedText
            copied = text.isEmpty ? view.copySelectionIfActive() : ClipboardAndSave.copyText(text)
        } else if let img = currentImage {
            copied = copyImage(img, scale: currentScale)
        } else { return }
        if copied && closeAfterCopy { window?.close() }
        else { copyButton.showCopyFeedback(success: copied) }
    }

    func ocrCurrent() {
        guard let img = currentImage else { return }
        let scale = currentScale; onOCRImage?(img, scale)
    }

    func pinCurrent() {
        guard let img = currentImage else { return }
        let scale = currentScale; window?.close(); onPinImage?(img, scale)
    }

    func quickSaveCurrent() { if let img = currentImage { onQuickSaveImage?(img, currentScale) } }
    func saveCurrentAs() { if let img = currentImage { onSaveImageAs?(img, currentScale) } }

    private func currentDiskURL() -> URL? {
        guard transformedImages[currentIndex] == nil, sources.indices.contains(currentIndex),
              let url = sources[currentIndex].fileURL, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    var sourceCount: Int { sources.count }
    var showsFilmstripSetting: Bool { showsFilmstrip }
    var isCheckerboardEnabled: Bool { stageView?.showsCheckerboard == true }
    var hasDiskFile: Bool { currentDiskURL() != nil }
    var previewContentView: NSView? { window?.contentView }

    func revealInFinder() {
        guard let url = currentDiskURL() else { NSSound.beep(); return }
        ClipboardAndSave.revealInFinder(url)
    }

    func openInSystemPreview() {
        let targetURL: URL?
        if let existing = currentDiskURL() {
            targetURL = existing
        } else if let img = currentImage {
            targetURL = ClipboardAndSave.writeTempPNGFile(cgImage: img, scaleFactor: currentScale, prefix: "MSnip-OpenPreview")
        } else { targetURL = nil }
        guard let url = targetURL else { NSSound.beep(); return }
        let previewApp = URL(fileURLWithPath: "/System/Applications/Preview.app")
        if FileManager.default.fileExists(atPath: previewApp.path) {
            NSWorkspace.shared.open([url], withApplicationAt: previewApp, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    func shareFromDefaultAnchor() {
        if let anchor = bottomDock ?? window?.contentView { shareCurrent(from: anchor) }
    }

    private func shareCurrent(from anchor: NSView) {
        let item: Any?
        if let existing = currentDiskURL() {
            item = existing
        } else if let img = currentImage {
            item = ClipboardAndSave.writeTempPNGFile(cgImage: img, scaleFactor: currentScale, prefix: "MSnip-Share")
                ?? NSImage(cgImage: img, size: currentLogicalSize)
        } else { item = nil }
        guard let item else { return }
        let picker = NSSharingServicePicker(items: [item])
        activeSharingPicker = picker
        picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    func isCanvasInteractionPoint(_ windowPt: NSPoint) -> Bool {
        guard let root = window?.contentView, let hit = root.hitTest(windowPt) else { return false }
        if windowPt.y >= root.bounds.height - Self.barHeight || windowPt.y < filmstripHeight { return false }
        if hit is NSScroller { return false }
        for overlay in [bottomDock as NSView?, filmstripView] {
            if let ov = overlay, !ov.isHidden, hit.isDescendant(of: ov) { return false }
        }
        return true
    }

    func hasLiveTextHit(at pt: NSPoint) -> Bool { liveImageView?.hasInteractiveItemNear(atWindowPoint: pt, radius: 3) ?? false }
    func clearLiveTextSelection() { liveImageView?.clearSelection() }
    func shouldShowCustomMenu(at pt: NSPoint) -> Bool {
        guard let live = liveImageView, live.hasSelection else { return true }
        return !live.hasInteractiveItemNear(atWindowPoint: pt, radius: 4)
    }
    func startFileDrag(with event: NSEvent) {
        if let img = currentImage { stageView?.startPNGFileDrag(with: event, cgImage: img, scaleFactor: currentScale) }
    }

    func windowWillClose(_ notification: Notification) {
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs); appearanceObserver = nil }
        for obs in activationObservers { NotificationCenter.default.removeObserver(obs) }
        activationObservers.removeAll()
        zoomHUD?.cancel()
        inlineEditor?.dismissInline()
        inlineEditor = nil
        liveImageView?.clearAll()
        liveImageView = nil; stageView = nil; scrollView = nil; backdropView = nil
        copyButton.resetCopyFeedback()
        prevButton = nil; nextButton = nil; bottomDock = nil; zoomHUD = nil
        filmstripView = nil; filmstripBtn = nil; alwaysOnTopBtn = nil
        activeSharingPicker = nil; currentImage = nil; transformedImages.removeAll(); sources = []
        window?.owner = nil; window?.delegate = nil; window?.contentView = nil; window = nil
        onWindowClosed?()
    }
}

import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 统一专业大图预览窗口（菜单栏最近截图 `⌥ + 点击`、顶部暂存架右键、拼图工作室高清预览共用）：
/// - 稳态大画布（翻页 `← / →` 窗口外框与按钮位置纹丝不动）、纯净深/浅中性暗房底衬（可一键切透明棋盘格底）；
/// - 切走应用时收起未置顶的普通预览，保留正在编辑或有临时修改的图片；
/// - 单行顶栏负责浏览、缩放和图片操作，底部只在多图时显示可收起的缩略图带。
@MainActor
final class HistoryPreviewController: NSObject, NSWindowDelegate, ReleasableWindowOwner {
    var onWindowClosed: (() -> Void)?
    var onPinImage: ((CGImage, CGFloat) -> Void)?
    var onOCRImage: ((CGImage, CGFloat) -> Void)?
    var onQuickSaveImage: ((CGImage, CGFloat) -> Void)?
    var onSaveImageAs: ((CGImage, CGFloat) -> Void)?
    weak var shelf: ShelfPanelController?
    var isWindowVisible: Bool { window?.isVisible ?? false }

    struct Source {
        let title: String?
        let pixelWidth: Int
        let pixelHeight: Int
        let scaleFactor: CGFloat
        var fileURL: URL? = nil
        var historyID: UUID? = nil
        var shelvedEditID: UUID? = nil
        var thumbnail: (() -> NSImage?)? = nil
        var dragWriter: (() -> NSPasteboardWriting?)? = nil
        var onApplyEditedImage: ((CGImage) -> Void)? = nil
        let loadImage: () -> CGImage?
    }

    private enum AutoFitMode { case fitWindow, fitWidth, fitHeight, manual }

    static let barHeight: CGFloat = 42
    static let editorBarHeight: CGFloat = 38
    private static let stageInset: CGFloat = 16
    private static let minZoom: CGFloat = 0.08, maxZoom: CGFloat = 6.0

    let header = GeekCustomDrawView(flipped: false)
    let heading = ResultWindowChrome.makeLabel(L("最近截图"), size: 13, weight: .semibold, color: ResultTheme.inkPrimary)
    let dimensions = ResultWindowChrome.makeLabel("", size: 11, weight: .regular, color: ResultTheme.inkMuted)
    let position = ResultWindowChrome.makeLabel("", size: 12, weight: .semibold, color: ResultTheme.inkSecondary)
    var prevButton, nextButton: OCRPillButton?
    let alwaysOnTopBtn = GeekButton(title: "", style: .ghost)
    var isPinned = false { didSet { alwaysOnTopBtn.syncWindowPin(isPinned) } }
    let zoomButton = GeekButton(title: "", style: .ghost)
    let ocrButton = GeekButton(title: L("识字"), symbol: "text.viewfinder", style: .ghost)
    let pinButton = GeekButton(title: L("贴图"), symbol: "photo.on.rectangle", style: .ghost)
    let editButton = GeekButton(title: L("编辑"), symbol: "pencil", style: .ghost)
    let saveButton = GeekButton(title: "", symbol: "square.and.arrow.down", style: .ghost)
    let copyButton = GeekButton(title: "", symbol: "doc.on.doc", style: .ghost)
    let moreButton = GeekButton(title: "", symbol: "ellipsis", style: .ghost)

    var window: HistoryPreviewPanel?
    var backdropView: GeekCustomDrawView?
    var scrollView: NSScrollView?
    var stageView: PreviewStageView?
    var liveImageView: LiveTextImageView?
    var zoomHUD: PreviewZoomHUD?
    var filmstripView: PreviewFilmstripView?
    var inlineEditor: ImageInlineEditorView?
    var previewReverted = false
    var sources: [Source] = []
    var transformedImages: [Int: CGImage] = [:]
    var currentIndex: Int = 0
    var currentImage: CGImage?
    var currentScale: CGFloat = 2.0
    var currentLogicalSize = NSSize(width: 320, height: 220)
    private(set) var zoom: CGFloat = 1 {
        didSet {
            // 比例按钮固定宽度，捏合缩放时不用重排整行控件和缩略图。
            if round(zoom * 100) != round(oldValue * 100) {
                zoomButton.setAccessibilityValue(zoomPercentage)
                zoomButton.needsDisplay = true
            }
        }
    }
    private var fitMode: AutoFitMode = .fitWindow
    var showsFilmstrip = true, isUpdatingWindowFrame = false
    private var panStartOrigin: NSPoint = .zero
    private var activeSharingPicker: NSSharingServicePicker?
    private weak var activeSharingService: NSSharingService?
    private var isPresentingMenuOrPanel = false
    private var liveTextDwellWork: DispatchWorkItem?
    private var hasRequestedLiveText = false
    private var usedVisionWorker = false
    let autoClose = AppSwitchAutoClose()
    nonisolated(unsafe) private var appearanceObserver: NSObjectProtocol?

    deinit {
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs) }
    }

    var canPanCanvas: Bool {
        guard let sv = scrollView, let st = stageView else { return false }
        let vp = sv.contentView.bounds.size
        return st.frame.width > vp.width + 1.0 || st.frame.height > vp.height + 1.0
    }

    private var isFilmstripVisible: Bool { showsFilmstrip && sources.count > 1 }
    private var filmstripHeight: CGFloat { isFilmstripVisible ? PreviewFilmstripView.barHeight : 0 }

    static func historySource(_ entry: CaptureHistoryEntry, in ring: CaptureHistoryRing) -> Source {
        Source(title: nil, pixelWidth: entry.pixelWidth, pixelHeight: entry.pixelHeight, scaleFactor: entry.scaleFactor,
               fileURL: ring.plannedFileURL(for: entry), historyID: entry.id,
               thumbnail: { [weak ring] in ring?.shelfThumbnail(for: entry) },
               dragWriter: { [weak ring] in ring?.dragWriter(for: entry) },
               loadImage: { [weak ring] in ring?.loadCGImage(for: entry) })
    }

    func present(entries: [CaptureHistoryEntry], startIndex: Int, historyRing: CaptureHistoryRing) {
        let mapped = entries.map { Self.historySource($0, in: historyRing) }
        present(sources: mapped, startIndex: startIndex)
    }

    func present(sources: [Source], startIndex: Int, editing: Bool = false) {
        guard !sources.isEmpty else { NSSound.beep(); return }
        autoClose.cancel()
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
        autoClose.observe(win, kind: .historyPreview) { [weak self] in self?.canAutoClosePreview == true }

        let root = NSView(frame: NSRect(origin: .zero, size: win.frame.size))
        root.wantsLayer = true; win.contentView = root

        let backdrop = PreviewStageView.makeStudioBackdrop()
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

        // 手势说明只供旁白读取，避免画布的系统提示盖住图片或按钮。
        sv.setAccessibilityHelp(L("双击切换实际大小与适应窗口 · ⌘滚轮或双指缩放 · ⌘拖拽分享文件"))
        configurePreviewHeader()
        root.addSubview(header)

        let hud = PreviewZoomHUD(); root.addSubview(hud.view)
        let strip = PreviewFilmstripView(frame: .zero)
        strip.onSelectIndex = { [weak self] idx in
            guard let self, idx != self.currentIndex else { return }
            _ = self.showEntry(at: idx, sizeWindow: false)
        }
        root.addSubview(strip)

        self.backdropView = backdrop; self.scrollView = sv; self.stageView = stage; self.liveImageView = view
        self.zoomHUD = hud; self.filmstripView = strip; self.window = win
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

    func updateHeader() {
        guard sources.indices.contains(currentIndex) else { return }
        let src = sources[currentIndex]
        let pw = currentImage?.width ?? src.pixelWidth
        let ph = currentImage?.height ?? src.pixelHeight
        heading.stringValue = src.title ?? L("最近截图")
        dimensions.stringValue = "\(pw) × \(ph) px"
        position.stringValue = "\(currentIndex + 1) / \(sources.count)"
        window?.title = "\(heading.stringValue) · \(position.stringValue) · \(dimensions.stringValue)"
        layoutPreview()
    }

    func windowDidResize(_ notification: Notification) { resizePreview() }

    func resizePreview() {
        layoutPreview()
        guard !isUpdatingWindowFrame, !isEditing else { return }
        if fitMode != .manual { zoom = computeAutoFitZoom(for: fitMode) }
        layoutStage(preservingScrollOrigin: true)
    }

    private func canvasBounds() -> NSRect {
        guard let root = window?.contentView else { return .zero }
        let bottom = filmstripHeight
        return NSRect(x: 0, y: bottom, width: max(1, root.bounds.width), height: max(1, root.bounds.height - Self.barHeight - bottom))
    }

    private func usableFitSize() -> NSSize {
        let cb = canvasBounds()
        return NSSize(
            width: max(80, cb.width - Self.stageInset * 2),
            height: max(80, cb.height - Self.stageInset * 2)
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
        ResultWindowChrome.alignTrafficLights(in: window, barHeight: isEditing ? Self.editorBarHeight : Self.barHeight)
        if isEditing {
            syncPreviewEditorChromeVisibility()
            layoutInlineEditorIfActive(in: root)
            return
        }

        let canvas = canvasBounds()
        backdropView?.frame = canvas
        scrollView?.frame = canvas
        filmstripView?.isHidden = !isFilmstripVisible
        if isFilmstripVisible {
            filmstripView?.frame = NSRect(x: 0, y: 0, width: canvas.width, height: filmstripHeight)
            filmstripView?.layoutStrip()
        }

        header.frame = NSRect(x: 0, y: canvas.maxY, width: canvas.width, height: Self.barHeight)
        layoutPreviewHeader()
    }

    func layoutStage(preservingScrollOrigin: Bool) {
        guard let sv = scrollView, let stage = stageView, let live = liveImageView else { return }
        let vp = sv.frame.size
        let prevOrigin = sv.contentView.bounds.origin
        let imgW = max(1, round(currentLogicalSize.width * zoom))
        let imgH = max(1, round(currentLogicalSize.height * zoom))
        // 四边留白相等。长图的原点仍在顶部，放大时整张图片都可以滚到。
        let stageW = max(vp.width, imgW + Self.stageInset * 2)
        let stageH = max(vp.height, imgH + Self.stageInset * 2)
        let imgX = round((stageW - imgW) * 0.5)
        let imgY = round((stageH - imgH) * 0.5)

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

    // 菜单里的「适应窗口」始终显示整图。长图初次打开时仍按可读宽度起读。
    func fitToWindow() {
        setZoom(computeAutoFitZoom(for: .fitWindow), mode: .fitWindow, flashText: L("适应窗口"))
    }

    func resetOrToggleFitZoom() {
        let mode = defaultFitModeForCurrentImage()
        let defaultZoom = computeAutoFitZoom(for: mode)
        if mode != .fitWindow && abs(zoom - defaultZoom) > 0.015 {
            setZoom(defaultZoom, mode: mode, flashText: L("适应窗口"))
            scrollView?.contentView.scroll(to: .zero)
            if let sv = scrollView { sv.reflectScrolledClipView(sv.contentView) }
        } else { fitToWindow() }
    }

    func toggleFitOrActual(anchorInWindow: NSPoint?, flashHUD: Bool = true) {
        let mode = defaultFitModeForCurrentImage()
        let defaultZoom = computeAutoFitZoom(for: mode)
        if abs(zoom - defaultZoom) > 0.015 {
            setZoom(defaultZoom, mode: mode, anchorInWindow: anchorInWindow, flashText: flashHUD ? L("适应窗口") : nil)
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
            let extraW = Self.stageInset * 2
            let extraH = Self.barHeight + extraW + filmstripHeight
            let targetW = min(maxW, max(editing ? 840 : 720, ceil(logical.width + extraW)))
            let targetH = min(maxH, max(editing ? 540 : 480, ceil(logical.height + extraH)))
            let frameSz = win.frameRect(forContentRect: NSRect(origin: .zero, size: NSSize(width: targetW, height: targetH))).size
            let origin = NSPoint(x: round(vf.midX - frameSz.width * 0.5), y: round(vf.midY - frameSz.height * 0.5))
            isUpdatingWindowFrame = true
            win.setFrame(NSRect(origin: origin, size: frameSz), display: true)
            isUpdatingWindowFrame = false
        }

        updateHeader()
        fitMode = defaultFitModeForCurrentImage()
        zoom = computeAutoFitZoom(for: fitMode)
        layoutStage(preservingScrollOrigin: false)
        scrollView?.contentView.scroll(to: .zero)
        if let sv = scrollView {
            sv.reflectScrolledClipView(sv.contentView)
            if canPanCanvas { sv.flashScrollers() }
        }
        filmstripView?.updateSelection(to: idx)
        cancelPendingLiveTextDwell()
        hasRequestedLiveText = false
        view.setPreviewImageOnly(cgImage: cg, logicalSize: logical, highlightBlocks: false)
        if !editing && !isEditing { scheduleLazyLiveTextIfNeeded() }
        return true
    }

    func cancelPendingLiveTextDwell() {
        liveTextDwellWork?.cancel()
        liveTextDwellWork = nil
    }

    /// 只延迟自动划词。工具栏和快捷键的主动识字仍由 ocrCurrent 立即交给识字窗口。
    func scheduleLazyLiveTextIfNeeded() {
        guard !isEditing, !hasRequestedLiveText, currentImage != nil else { return }
        cancelPendingLiveTextDwell()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.ensureLiveTextAnalyzedIfNeeded() }
        }
        liveTextDwellWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    func ensureLiveTextAnalyzedIfNeeded() {
        cancelPendingLiveTextDwell()
        guard !hasRequestedLiveText, !isEditing, let img = currentImage, let view = liveImageView else { return }
        hasRequestedLiveText = true
        usedVisionWorker = true
        view.analyzeLiveText(in: img)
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
        sources[currentIndex].shelvedEditID = nil
        if sources.count > 1 {
            filmstripView?.updateThumbnail(ImageOrientationLoader.makeThumbnailNSImage(from: next, maxPixelSize: 120), at: currentIndex)
        }
        let sameSize = currentImage?.width == next.width && currentImage?.height == next.height
        currentImage = next
        cancelPendingLiveTextDwell()
        hasRequestedLiveText = false
        if sameSize {
            view.setPreviewImageOnly(cgImage: next, logicalSize: currentLogicalSize, highlightBlocks: false)
            if !isEditing { scheduleLazyLiveTextIfNeeded() }
            resizePreview()
            return
        }
        updateHeader()
        let logical = NSSize(width: max(1, CGFloat(next.width) / currentScale), height: max(1, CGFloat(next.height) / currentScale))
        currentLogicalSize = logical
        fitMode = defaultFitModeForCurrentImage()
        zoom = computeAutoFitZoom(for: fitMode)
        layoutStage(preservingScrollOrigin: false)
        scrollView?.contentView.scroll(to: .zero)
        if let sv = scrollView { sv.reflectScrolledClipView(sv.contentView) }
        view.setPreviewImageOnly(cgImage: next, logicalSize: logical, highlightBlocks: false)
        if !isEditing { scheduleLazyLiveTextIfNeeded() }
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
        resizePreview()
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
    func saveCurrentAs() {
        guard let img = currentImage else { return }
        withPreviewPanel { onSaveImageAs?(img, currentScale) }
    }

    private func currentDiskURL() -> URL? {
        guard transformedImages[currentIndex] == nil, sources.indices.contains(currentIndex),
              let url = sources[currentIndex].fileURL, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    var hasDiskFile: Bool { currentDiskURL() != nil }
    var isFittingWindow: Bool { fitMode == .fitWindow }
    var isShowingActualSize: Bool { fitMode == .manual && zoom == 1 }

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
        let item: Any?
        if let existing = currentDiskURL() {
            item = existing
        } else if let img = currentImage {
            item = ClipboardAndSave.writeTempPNGFile(cgImage: img, scaleFactor: currentScale, prefix: "MSnip-Share")
                ?? NSImage(cgImage: img, size: currentLogicalSize)
        } else { item = nil }
        guard let item else { return }
        let picker = NSSharingServicePicker(items: [item])
        picker.delegate = self
        activeSharingPicker = picker
        picker.show(relativeTo: moreButton.bounds, of: moreButton, preferredEdge: .minY)
    }

    func isCanvasInteractionPoint(_ windowPt: NSPoint) -> Bool {
        guard let root = window?.contentView, let sv = scrollView, sv.frame.contains(windowPt),
              let hit = root.hitTest(windowPt), !(hit is NSScroller) else { return false }
        return hit.isDescendant(of: sv)
    }

    func hasLiveTextHit(at pt: NSPoint) -> Bool { liveImageView?.hasInteractiveItemNear(atWindowPoint: pt, radius: 3) ?? false }
    func clearLiveTextSelection() { liveImageView?.clearSelection() }
    func shouldShowCustomMenu(at pt: NSPoint) -> Bool {
        guard let live = liveImageView, live.hasSelection else { return true }
        return !live.hasInteractiveItemNear(atWindowPoint: pt, radius: 4)
    }
    func startFileDrag(with event: NSEvent) {
        guard let img = currentImage, sources.indices.contains(currentIndex) else { return }
        let writer = transformedImages[currentIndex] == nil ? sources[currentIndex].dragWriter?() : nil
        stageView?.startPNGFileDrag(with: event, cgImage: img, scaleFactor: currentScale, writer: writer)
    }

    func windowWillClose(_ notification: Notification) {
        autoClose.stop()
        cancelPendingLiveTextDwell()
        hasRequestedLiveText = false
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs); appearanceObserver = nil }
        zoomHUD?.cancel()
        inlineEditor?.dismissInline()
        inlineEditor = nil
        liveImageView?.clearAll()
        // 翻页只重置当前页的划词状态，上一页用过的子进程仍归本次预览会话回收。
        if usedVisionWorker {
            usedVisionWorker = false
            VisionWorkerClient.shared.releaseWhenIdle()
        }
        liveImageView = nil; stageView = nil; scrollView = nil; backdropView = nil
        copyButton.resetCopyFeedback()
        header.subviews = []
        prevButton = nil; nextButton = nil
        zoomHUD = nil; filmstripView = nil
        activeSharingPicker?.delegate = nil
        activeSharingPicker = nil; activeSharingService = nil
        currentImage = nil; transformedImages.removeAll(); sources = []
        window?.owner = nil; window?.delegate = nil; window?.contentView = nil; window = nil
        onWindowClosed?()
    }
}

// MARK: - 预览的失焦与系统面板

extension HistoryPreviewController: NSSharingServicePickerDelegate, NSSharingServiceDelegate {
    // 任意一页的旋转、翻转和标注都可能只存在于当前会话，翻到别页后仍要保护。
    var canAutoClosePreview: Bool {
        return window != nil && !isPinned && !isEditing && transformedImages.isEmpty &&
            !isPresentingMenuOrPanel && activeSharingPicker == nil && activeSharingService == nil && stageView?.isDraggingFile != true
    }

    // 菜单操作可能嵌套打开另存为对话框。
    func withPreviewPanel(_ body: () -> Void) {
        autoClose.cancel()
        let previous = isPresentingMenuOrPanel
        isPresentingMenuOrPanel = true
        defer { isPresentingMenuOrPanel = previous }
        body()
    }

    nonisolated func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        let id = ObjectIdentifier(picker)
        DispatchQueue.main.async { [weak self] in
            guard let picker = self?.activeSharingPicker, ObjectIdentifier(picker) == id else { return }
            self?.activeSharingPicker = nil
        }
    }

    nonisolated func sharingServicePicker(_ picker: NSSharingServicePicker, delegateFor service: NSSharingService) -> NSSharingServiceDelegate? {
        self
    }

    func sharingService(_ service: NSSharingService, willShareItems items: [Any]) {
        activeSharingService = service
    }

    func sharingService(_ service: NSSharingService, didShareItems items: [Any]) {
        if activeSharingService === service { activeSharingService = nil }
    }

    func sharingService(_ service: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        if activeSharingService === service { activeSharingService = nil }
    }
}

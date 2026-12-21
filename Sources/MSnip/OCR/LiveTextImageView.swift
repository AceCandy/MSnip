import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 轻量自绘实况文本（Live Text）图像容器（彻底移除主进程 `VisionKit` 依赖，零 CoreML/Espresso 堆驻留）：
/// - 消费 `--vision-worker` 子进程返回的逐字符归一化边界与条码框，子进程 25s 闲置退出后内存 100% 归零；
/// - 复用共享 `GeekCustomDrawView` 覆盖层绘制高亮与选区，支持逐字拖选、双击选词、三击选行、`Shift` 扩选、`⌘A`/`⌘C`、`I` 光标、链接/二维码与右键菜单；
/// - 按 `NSImageView` 实际缩放区域（`imageDisplayRect`）精确换算坐标，缩放留白时绝不偏框。
@MainActor
final class LiveTextImageView: NSView, NSUserInterfaceValidations {
    private enum DragMode {
        case none
        case character(LiveTextPosition)
        case word(LiveTextSelection)
        case line(Int)
    }

    let imageView = NSImageView()
    private var overlayView: GeekCustomDrawView?
    private var document = LiveTextDocument(observations: [])
    private var selection: LiveTextSelection?
    private var dragMode: DragMode = .none
    private var mouseDownWindowPoint: NSPoint = .zero
    private var pendingLinkClick: LiveTextLink?
    private var hoveredLink: LiveTextLink?
    private var menuContextLink: LiveTextLink?
    private var menuContextPoint: NSPoint = .zero
    private var trackingAreaRef: NSTrackingArea?
    private var analysisTask: Task<Void, Never>?
    /// 实况文本分析是否已收尾；贴图空白处双击关闭仅在收尾后启用，避免刚贴出文字图时抢跑误关
    private(set) var isAnalysisSettled: Bool = false

    var highlightBlocks: Bool = false {
        didSet { overlayView?.needsDisplay = true }
    }

    /// 原位识字模式开启后隐藏自身 `NSImageView` 绘制（`alphaValue = 0`），仅保留精确坐标追踪与实况划词交互
    var hidesImageContent: Bool = false {
        didSet { imageView.alphaValue = hidesImageContent ? 0.0 : 1.0 }
    }

    var hasSelection: Bool { selection.map { !$0.isEmpty } ?? false }
    var selectedText: String { selection.map { document.selectedText(for: $0) } ?? "" }

    override var acceptsFirstResponder: Bool { !document.isEmpty }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { !document.isEmpty }

    init(scaling: NSImageScaling, reusesPinOverlay: Bool = false) {
        _ = reusesPinOverlay
        super.init(frame: .zero)
        imageView.frame = bounds
        imageView.autoresizingMask = [.width, .height]
        imageView.imageScaling = scaling
        imageView.imageAlignment = .alignCenter
        imageView.isEditable = false
        imageView.allowsCutCopyPaste = false
        addSubview(imageView)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    deinit {
        analysisTask?.cancel()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, bounds.contains(convert(point, from: superview)) else { return nil }
        return self
    }

    @discardableResult
    func copySelectionIfActive() -> Bool {
        guard hasSelection else { return false }
        let text = selectedText
        guard !text.isEmpty else { return false }
        ClipboardAndSave.copyText(text)
        return true
    }

    /// 计算原图在当前容器坐标（AppKit 左下角原点）中的实际显示矩形
    func imageDisplayRect(in containerSize: NSSize) -> CGRect {
        guard containerSize.width > 0, containerSize.height > 0 else { return .zero }
        let imageSize = imageView.image?.size ?? .zero
        let unit: CGRect
        switch imageView.imageScaling {
        case .scaleAxesIndependently:
            unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        case .scaleProportionallyUpOrDown:
            unit = Geometry.aspectFitUnitRect(content: imageSize, container: containerSize)
        default:
            unit = Geometry.aspectFitUnitRect(content: imageSize, container: containerSize, allowUpscale: false)
        }
        return CGRect(
            x: unit.minX * containerSize.width,
            y: unit.minY * containerSize.height,
            width: unit.width * containerSize.width,
            height: unit.height * containerSize.height
        )
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        overlayView?.frame = NSRect(origin: .zero, size: newSize)
        overlayView?.needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.invalidateCursorRects(for: self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingAreaRef { removeTrackingArea(old) }
        guard !document.isEmpty else { trackingAreaRef = nil; return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        guard let imgRect = currentImageRect(), !document.isEmpty else { return }
        for line in document.lines {
            let r = viewRect(for: line.box, in: imgRect).intersection(bounds)
            if !r.isEmpty { addCursorRect(r, cursor: .iBeam) }
        }
        for link in document.links where link.kind == .barcode {
            let r = viewRect(for: link.box, in: imgRect).intersection(bounds)
            if !r.isEmpty { addCursorRect(r, cursor: .pointingHand) }
        }
    }

    func setPreviewImageOnly(cgImage: CGImage, logicalSize: NSSize, highlightBlocks: Bool = false) {
        analysisTask?.cancel()
        analysisTask = nil
        isAnalysisSettled = false
        self.highlightBlocks = highlightBlocks
        imageView.image = NSImage(cgImage: cgImage, size: logicalSize)
        detachOverlay()
    }

    /// 直接挂载已由 `--vision-worker` 算好的实况文本布局，零重复推理开销
    func applyDocument(_ doc: LiveTextDocument?, highlightBlocks: Bool) {
        self.highlightBlocks = highlightBlocks
        isAnalysisSettled = true
        guard let doc, !doc.isEmpty else {
            detachOverlay()
            return
        }
        document = doc
        selection = nil
        dragMode = .none
        hoveredLink = nil
        toolTip = nil
        let ov = ensureOverlay()
        ov.needsDisplay = true
        updateTrackingAreas()
        window?.invalidateCursorRects(for: self)
    }

    /// 异步经 `--vision-worker` 提取逐字坐标与二维码并挂载实况交互层
    func configure(cgImage: CGImage, logicalSize: NSSize, highlightBlocks: Bool = false) {
        setPreviewImageOnly(cgImage: cgImage, logicalSize: logicalSize, highlightBlocks: highlightBlocks)
        analyzeLiveText(in: cgImage)
    }

    /// 预览已显示原图，停留后只补上识别结果，避免重新创建 NSImage 和重绘原图。
    func analyzeLiveText(in cgImage: CGImage) {
        analysisTask = Task { @MainActor [weak self] in
            let result = await VisionTextExtractor.analyzeLiveTextOffMain(cgImage: cgImage, detectBarcodes: true)
            guard !Task.isCancelled, let self else { return }
            self.applyDocument(result.document, highlightBlocks: self.highlightBlocks)
        }
    }

    func hasInteractiveItem(atWindowPoint windowPoint: NSPoint) -> Bool {
        hasInteractiveItemNear(atWindowPoint: windowPoint, radius: 0)
    }

    /// 探测落点及其周围 `radius` pt 缓冲带内是否存在可划选文字、链接或二维码（供贴图空白处双击防误触与预览画布拖拽分流使用）
    func hasInteractiveItemNear(atWindowPoint windowPoint: NSPoint, radius: CGFloat = 6) -> Bool {
        guard !document.isEmpty else { return false }
        let localPt = convert(windowPoint, from: nil)
        guard bounds.insetBy(dx: -radius, dy: -radius).contains(localPt),
              let imgRect = currentImageRect(),
              imgRect.insetBy(dx: -radius, dy: -radius).contains(localPt) else { return false }
        let unitPt = CGPoint(
            x: (localPt.x - imgRect.minX) / imgRect.width,
            y: (localPt.y - imgRect.minY) / imgRect.height
        )
        return document.hasInteractiveItem(
            atUnitPoint: unitPt,
            padX: radius / imgRect.width,
            padY: radius / imgRect.height
        )
    }

    func clearSelection() {
        guard selection != nil else { return }
        selection = nil
        dragMode = .none
        overlayView?.needsDisplay = true
    }

    #if DEBUG
    /// 仅供对位检查：`point` 的 y 从视图顶部量起
    func debugHasText(atPointFromTop point: CGPoint) -> Bool {
        guard overlayView != nil, !document.isEmpty, let imgRect = currentImageRect() else { return false }
        let localY = bounds.height - point.y
        let unitPt = CGPoint(
            x: (point.x - imgRect.minX) / imgRect.width,
            y: (localY - imgRect.minY) / imgRect.height
        )
        return document.hasInteractiveItem(atUnitPoint: unitPt)
    }

    var debugHasOverlay: Bool { overlayView != nil }

    @discardableResult
    func debugSelect(substring: String) -> Bool {
        guard overlayView != nil,
              let sel = document.selection(matching: substring, caseInsensitive: true) else { return false }
        selection = sel
        overlayView?.needsDisplay = true
        return true
    }
    #endif

    func clearAll() {
        analysisTask?.cancel()
        analysisTask = nil
        isAnalysisSettled = false
        highlightBlocks = false
        imageView.image = nil
        detachOverlay()
    }

    // MARK: - 覆盖层绘制

    private func ensureOverlay() -> GeekCustomDrawView {
        if let ov = overlayView { return ov }
        let ov = GeekCustomDrawView(flipped: false, passThrough: true)
        ov.frame = bounds
        ov.autoresizingMask = [.width, .height]
        ov.onDraw = { [weak self] _, ctx, _ in self?.drawOverlay(in: ctx) }
        addSubview(ov)
        overlayView = ov
        return ov
    }

    private func detachOverlay() {
        document = LiveTextDocument(observations: [])
        selection = nil
        dragMode = .none
        hoveredLink = nil
        pendingLinkClick = nil
        menuContextLink = nil
        toolTip = nil
        if let old = trackingAreaRef { removeTrackingArea(old); trackingAreaRef = nil }
        if let ov = overlayView {
            ov.onDraw = nil
            ov.removeFromSuperview()
            overlayView = nil
        }
        window?.invalidateCursorRects(for: self)
    }

    private func drawOverlay(in ctx: CGContext) {
        guard let imgRect = currentImageRect(), !document.isEmpty else { return }
        let accent = NSColor.controlAccentColor
        func clampedRadius(_ r: CGFloat, for rect: CGRect) -> CGFloat {
            min(r, min(rect.width, rect.height) * 0.5)
        }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        if highlightBlocks {
            let fill = accent.withAlphaComponent(0.14).cgColor
            let stroke = accent.withAlphaComponent(0.42).cgColor
            for line in document.lines {
                let vr = viewRect(for: line.box, in: imgRect).insetBy(dx: -1.5, dy: -1)
                if vr.width > 0, vr.height > 0 {
                    ctx.drawRoundedRect(vr, radius: clampedRadius(3, for: vr), fill: fill, stroke: stroke, lineWidth: 0.75)
                }
            }
            for link in document.links where link.kind == .barcode {
                let vr = viewRect(for: link.box, in: imgRect)
                if vr.width > 0, vr.height > 0 {
                    ctx.drawRoundedRect(vr, radius: clampedRadius(5, for: vr), fill: fill, stroke: stroke, lineWidth: 1.0)
                }
            }
        }

        if let link = hoveredLink {
            let vr = viewRect(for: link.box, in: imgRect)
            if link.kind == .barcode {
                let r = vr.insetBy(dx: -2, dy: -2)
                if r.width > 0, r.height > 0 {
                    ctx.drawRoundedRect(r, radius: clampedRadius(6, for: r),
                                        fill: accent.withAlphaComponent(0.12).cgColor,
                                        stroke: accent.withAlphaComponent(0.75).cgColor, lineWidth: 1.5)
                }
            } else {
                let y = max(bounds.minY + 1, vr.minY - 0.5)
                ctx.setStrokeColor(accent.withAlphaComponent(0.85).cgColor)
                ctx.setLineWidth(1.25)
                ctx.move(to: CGPoint(x: vr.minX, y: y))
                ctx.addLine(to: CGPoint(x: vr.maxX, y: y))
                ctx.strokePath()
            }
        }

        if let sel = selection, !sel.isEmpty {
            let isKey = window?.isKeyWindow == true
            let fill = accent.withAlphaComponent(isKey ? 0.36 : 0.28).cgColor
            let clip = imgRect.insetBy(dx: -2, dy: -2)
            for r in document.selectionRects(for: sel) {
                let vr = viewRect(for: r, in: imgRect).insetBy(dx: -0.5, dy: -1).intersection(clip)
                if !vr.isEmpty {
                    ctx.fillRoundedRect(vr, radius: clampedRadius(2.5, for: vr), color: fill)
                }
            }
        }
    }

    // MARK: - 鼠标选字与点击

    override func mouseMoved(with event: NSEvent) {
        guard !document.isEmpty else { return }
        let next: LiveTextLink?
        if let uPt = unitPoint(fromWindowPoint: event.locationInWindow) {
            let pad = unitPadding(points: 2)
            next = document.link(atUnitPoint: uPt, padX: pad.x, padY: pad.y)
        } else {
            next = nil
        }
        if next != hoveredLink {
            hoveredLink = next
            toolTip = next?.value
            overlayView?.needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredLink != nil {
            hoveredLink = nil
            toolTip = nil
            overlayView?.needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard !document.isEmpty, let uPt = unitPoint(fromWindowPoint: event.locationInWindow) else {
            clearSelection(); super.mouseDown(with: event); return
        }
        window?.makeFirstResponder(self)
        mouseDownWindowPoint = event.locationInWindow
        let pad = unitPadding(points: 3)
        pendingLinkClick = document.link(atUnitPoint: uPt, padX: pad.x, padY: pad.y)

        if event.modifierFlags.contains(.shift), let existing = selection,
           let pos = document.nearestPosition(forUnitPoint: uPt) {
            selection = LiveTextSelection(anchor: existing.anchor, head: pos)
            dragMode = .character(existing.anchor)
            overlayView?.needsDisplay = true
            return
        }

        switch document.hitTest(unitPoint: uPt, padX: pad.x, padY: pad.y) {
        case .text(let lineIdx, let charIdx):
            let pos = LiveTextPosition(line: lineIdx, char: charIdx)
            if event.clickCount >= 3, let lineSel = document.lineSelection(atLine: lineIdx) {
                selection = lineSel; dragMode = .line(lineIdx)
            } else if event.clickCount == 2, let wordSel = document.wordSelection(at: pos) {
                selection = wordSel; dragMode = .word(wordSel)
            } else {
                selection = nil; dragMode = .character(pos)
            }
        case .barcode:
            selection = nil; dragMode = .none
        case nil:
            selection = nil
            dragMode = document.nearestPosition(forUnitPoint: uPt).map { .character($0) } ?? .none
        }
        overlayView?.needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard !document.isEmpty,
              let uPt = unitPoint(fromWindowPoint: event.locationInWindow),
              let pos = document.nearestPosition(forUnitPoint: uPt) else { return }
        switch dragMode {
        case .none:
            return
        case .character(let anchor):
            let dist = hypot(event.locationInWindow.x - mouseDownWindowPoint.x,
                             event.locationInWindow.y - mouseDownWindowPoint.y)
            if dist < 2.5 && anchor == pos { return }
            selection = LiveTextSelection(anchor: anchor, head: pos)
        case .word(let base):
            if let cur = document.wordSelection(at: pos) {
                selection = LiveTextSelection(anchor: min(base.start, cur.start), head: max(base.end, cur.end))
            }
        case .line(let anchorLine):
            let loLine = min(anchorLine, pos.line)
            let hiLine = max(anchorLine, pos.line)
            if document.lines.indices.contains(hiLine) {
                selection = LiveTextSelection(
                    anchor: LiveTextPosition(line: loLine, char: 0),
                    head: LiveTextPosition(line: hiLine, char: document.lines[hiLine].charCount)
                )
            }
        }
        overlayView?.needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let dist = hypot(event.locationInWindow.x - mouseDownWindowPoint.x,
                         event.locationInWindow.y - mouseDownWindowPoint.y)
        let clickedLink = pendingLinkClick
        pendingLinkClick = nil
        dragMode = .none

        if dist < 4.0, let link = clickedLink {
            if link.kind == .barcode {
                if let url = link.openURL { NSWorkspace.shared.open(url) }
                else { ClipboardAndSave.copyText(link.value); ToastHUD.show(message: L("已复制")) }
            } else if event.modifierFlags.contains(.command), let url = link.openURL {
                NSWorkspace.shared.open(url)
            }
        }
    }

    // MARK: - 键盘与右键菜单

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 && hasSelection { clearSelection(); return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let mods = event.shortcutModifiers
        let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if mods == .command && ch == "c" && hasSelection { copy(nil); return true }
        if mods == .command && ch == "a" && !document.lines.isEmpty { selectAll(nil); return true }
        return super.performKeyEquivalent(with: event)
    }

    @objc func copy(_ sender: Any?) { _ = copySelectionIfActive() }

    @objc override func selectAll(_ sender: Any?) {
        guard let all = document.selectAll() else { return }
        selection = all
        overlayView?.needsDisplay = true
    }

    func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) { return hasSelection }
        if item.action == #selector(selectAll(_:)) { return !document.lines.isEmpty }
        return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard !document.isEmpty else { return super.menu(for: event) }
        let localPt = convert(event.locationInWindow, from: nil)
        let uPt = unitPoint(fromWindowPoint: event.locationInWindow)
        let pad = unitPadding(points: 4)
        let clickedLink = uPt.flatMap { document.link(atUnitPoint: $0, padX: pad.x, padY: pad.y) }
        let hitText = uPt.map { document.hasInteractiveItem(atUnitPoint: $0, padX: pad.x, padY: pad.y) } ?? false

        if !hasSelection && clickedLink == nil, let hostMenu = self.menu { return hostMenu }
        guard hasSelection || clickedLink != nil || hitText else { return self.menu }

        menuContextLink = clickedLink
        menuContextPoint = localPt

        let m = NSMenu()
        func add(_ title: String, _ action: Selector, _ key: String = "") {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            m.addItem(item)
        }
        if hasSelection {
            add(L("复制选中文字"), #selector(copySelectionFromMenu), "c")
            add(L("查询词典"), #selector(lookUpSelectionFromMenu))
        }
        if let link = clickedLink {
            if !m.items.isEmpty { m.addItem(.separator()) }
            if link.openURL != nil { add(L("打开链接"), #selector(openContextLink)) }
            add(link.kind == .barcode ? L("复制码值") : L("复制链接"), #selector(copyContextLink))
        }
        if !document.lines.isEmpty && self.menu == nil {
            if !m.items.isEmpty { m.addItem(.separator()) }
            add(L("全选"), #selector(selectAll(_:)), "a")
        }
        return m.items.isEmpty ? self.menu : m
    }

    @objc private func copySelectionFromMenu() {
        if copySelectionIfActive() { ToastHUD.show(message: L("已复制选中文字")) }
    }

    @objc private func lookUpSelectionFromMenu() {
        let text = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        showDefinition(for: NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 13)]), at: menuContextPoint)
    }

    @objc private func openContextLink() {
        if let url = menuContextLink?.openURL { NSWorkspace.shared.open(url) }
    }

    @objc private func copyContextLink() {
        guard let value = menuContextLink?.value, !value.isEmpty else { return }
        ClipboardAndSave.copyText(value)
        ToastHUD.show(message: L("已复制"))
    }

    // MARK: - 坐标换算

    private func currentImageRect() -> CGRect? {
        let r = imageDisplayRect(in: bounds.size)
        return (r.width > 1 && r.height > 1) ? r : nil
    }

    private func viewRect(for unitRect: CGRect, in imgRect: CGRect) -> NSRect {
        NSRect(
            x: imgRect.minX + unitRect.minX * imgRect.width,
            y: imgRect.minY + unitRect.minY * imgRect.height,
            width: unitRect.width * imgRect.width,
            height: unitRect.height * imgRect.height
        )
    }

    private func unitPoint(fromWindowPoint windowPt: NSPoint) -> CGPoint? {
        guard let imgRect = currentImageRect() else { return nil }
        let localPt = convert(windowPt, from: nil)
        return CGPoint(
            x: (localPt.x - imgRect.minX) / imgRect.width,
            y: (localPt.y - imgRect.minY) / imgRect.height
        )
    }

    private func unitPadding(points: CGFloat) -> CGPoint {
        guard let imgRect = currentImageRect() else { return .zero }
        return CGPoint(x: points / imgRect.width, y: points / imgRect.height)
    }
}

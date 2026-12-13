import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 选区右侧紧凑三联一体化竖向胶囊（停留在当前页面实时调节圆角比例、快捷水印与整窗对齐）
final class OverlaySidePillsView: GlassOverlayBarView {
    enum PillAction {
        case cycleCorner(optionHeld: Bool)
        case toggleWatermark(optionHeld: Bool)
        case snapWindow(optionHeld: Bool)
    }

    var onAction: ((PillAction) -> Void)?
    var onScrollAdjust: ((Int, CGFloat, Bool) -> Void)?
    private var hoveredIdx: Int?

    override var isFlipped: Bool { true }
    static let barWidth: CGFloat = 28
    static let slotSize: CGFloat = 24
    static let slotGap: CGFloat = 2
    static let padY: CGFloat = 3
    static let viewSize = NSSize(width: barWidth, height: padY * 2 + slotSize * 3 + slotGap * 2)

    static func slotCenterY(_ idx: Int) -> CGFloat {
        padY + CGFloat(idx) * (slotSize + slotGap) + slotSize * 0.5
    }

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.viewSize), cornerRadius: Self.barWidth * 0.5)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor(srgbRed: 0.04, green: 0.08, blue: 0.16, alpha: 1.0).cgColor
        layer?.shadowOpacity = 0.16
        layer?.shadowRadius = 7
        layer?.shadowOffset = CGSize(width: 0, height: 2)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    private func rectForSlot(_ idx: Int) -> CGRect {
        let insetX = (Self.barWidth - Self.slotSize) * 0.5
        return CGRect(x: insetX, y: Self.padY + CGFloat(idx) * (Self.slotSize + Self.slotGap), width: Self.slotSize, height: Self.slotSize)
    }

    override var isHidden: Bool {
        didSet { if isHidden { clearHover() } }
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(atLocalPoint: convert(event.locationInWindow, from: nil))
    }

    func updateHover(atLocalPoint p: CGPoint) {
        let hit = (0..<3).first(where: { rectForSlot($0).contains(p) })
        if hit != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        if hit != hoveredIdx {
            hoveredIdx = hit
            needsDisplay = true
        }
        let tip: String?
        switch hit {
        case 0: tip = L("调节圆角比例（B · 滚轮微调 · ⌥+点击归零）")
        case 1: tip = L("快捷水印（J · 滚轮调大小 · ⌥+滚轮调透明 · ⌥+点击关闭）")
        case 2: tip = L("对齐底层应用窗口（⌥+点击导出独立透明阴影窗口）")
        default: tip = nil
        }
        if let h = hit, let tip {
            FloatingTooltipHUD.show(tip, anchorRectInView: rectForSlot(h), of: self)
        } else {
            FloatingTooltipHUD.hide(for: self)
        }
    }

    func clearHover() {
        FloatingTooltipHUD.hide(for: self)
        if hoveredIdx != nil { hoveredIdx = nil; needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) { clearHover() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { clearHover() }
    }

    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let idx = (0..<2).first(where: { rectForSlot($0).contains(p) }) else { return }
        let delta = event.hasPreciseScrollingDeltas ? (-event.scrollingDeltaY * 0.004) : (event.scrollingDeltaY > 0 ? 0.05 : -0.05)
        guard abs(delta) > 0.0005 else { return }
        onScrollAdjust?(idx, delta, event.modifierFlags.contains(.option))
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let idx = (0..<3).first(where: { rectForSlot($0).contains(p) }) else { return }
        let opt = event.modifierFlags.contains(.option)
        switch idx {
        case 0: onAction?(.cycleCorner(optionHeld: opt))
        case 1: onAction?(.toggleWatermark(optionHeld: opt))
        case 2: onAction?(.snapWindow(optionHeld: opt))
        default: break
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if !glassCompanion.sync(for: self) {
            MSnipUITheme.drawPorcelainBar(ctx: ctx, bounds: bounds, radius: Self.barWidth * 0.5)
        }
        let symbols = ["rectangle.roundedtop", "signature", "macwindow"]
        for (i, sym) in symbols.enumerated() {
            let r = rectForSlot(i).insetBy(dx: 1, dy: 1)
            if hoveredIdx == i {
                ctx.saveGState()
                ctx.setFillColor(MSnipUITheme.hoverFill.cgColor)
                ctx.fillEllipse(in: r)
                ctx.restoreGState()
            }
            let iconSz: CGFloat = (sym == "signature") ? 10.4 : 12.0
            ToolbarView.drawToolbarIcon(sym, in: r, baseSize: iconSz, alpha: 0.96, tint: MSnipUITheme.inkPrimary)
        }
    }
}

/// 选区锁定后的静默/主动扫码、画布二维码原位高亮、水印实时绘制与对齐底层窗口
@MainActor
extension OverlayView {
    /// 选区锁定后后台探测二维码/条码：命中即在每张二维码正上方浮出独立微气泡并高亮码框（未命中零干扰）
    func scheduleSilentBarcodeScan(for rect: CGRect) {
        barcodeScanTask?.cancel()
        barcodeScanTask = nil
        guard !isRecordingMode, quickLaunchMode == .standard,
              rect.width >= 24, rect.height >= 24 else { return }
        let s = max(1.0, snapshot.scaleFactor)
        let pxRect = CGRect(
            x: max(0, round(rect.minX * s)),
            y: max(0, round(rect.minY * s)),
            width: max(1, round(rect.width * s)),
            height: max(1, round(rect.height * s))
        )
        guard let rawCrop = snapshot.cgImage.cropping(to: pxRect) else { return }
        let scanImage = Self.imageWithinWorkerBudget(rawCrop)
        barcodeScanTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard let self, !Task.isCancelled, self.selection == rect, !self.isDraggingSelectionBox else { return }
            let items = await VisionTextExtractor.detectBarcodeItemsOffMain(cgImage: scanImage)
            guard !Task.isCancelled, self.selection == rect, !items.isEmpty else { return }
            self.detectedBarcodes = Array(items.prefix(8))
            self.dismissedBarcodeIndices.removeAll()
            self.hoveredBarcodeIndex = nil
            self.syncQRBannerItems()
            self.updateToolbarLayout()
            self.needsDisplay = true
        }
    }

    private static func imageWithinWorkerBudget(_ image: CGImage) -> CGImage {
        // 只在超出管道上限时缩小。不按长边封顶：实测 3024×1964 的全屏选区缩到 1280 后，70–90px 的二维码就认不出了，
        // 而原图扫码只比缩图多花几毫秒
        let maxBytes = VisionWorkerRequestHeader.maxPayloadBytes - 1024 * 1024
        let pixels = image.width * image.height
        guard pixels > 0, pixels * 4 > maxBytes else { return image }
        let ratio = sqrt(Double(maxBytes) / Double(pixels * 4))
        let nw = max(64, Int((CGFloat(image.width) * ratio).rounded()))
        let nh = max(64, Int((CGFloat(image.height) * ratio).rounded()))
        guard let ctx = CGContext(
            data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: 0,
            space: ColorSpaces.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: nw, height: nh))
        return ctx.makeImage() ?? image
    }

    /// 兼容旧调用方（例如贴图或外部触发单条 Toast）
    static func presentBarcodeToast(_ payload: String) {
        BarcodeResultPresenter.presentSingle(ParsedBarcodePayload.parse(payload))
    }

    /// 估算当前选区底图明暗（同一选区缓存复用，零重复采样）
    func selectionIsDarkForWatermark(sel: CGRect) -> Bool {
        if let cached = cachedSelectionIsDark, cached.rect == sel { return cached.isDark }
        let dark = CaptureWatermarkConfig.estimateIsDark(sampler: snapshot.sampler, selection: sel, scale: snapshot.scaleFactor)
        cachedSelectionIsDark = (sel, dark)
        return dark
    }

    /// 在覆盖层选区内绘制与导出 100% 像素对齐的实时快捷水印（必须在圆角裁剪区域内、标注绘制之后调用）
    func drawLiveWatermarkIfNeeded(in ctx: CGContext, sel: CGRect, cornerRadius: CGFloat) {
        guard activeWatermarkStyle != .none, !isRecordingMode else { return }
        let isDark = selectionIsDarkForWatermark(sel: sel)
        ctx.saveGState()
        ctx.translateBy(x: sel.minX, y: sel.maxY)
        ctx.scaleBy(x: 1.0, y: -1.0)
        CollageOverlaysRenderer.drawWatermark(
            text: watermarkConfig.resolvedText(),
            style: activeWatermarkStyle,
            canvasRect: CGRect(origin: .zero, size: sel.size),
            isDarkBg: isDark,
            opacity: watermarkConfig.opacity,
            sizeScale: watermarkConfig.sizeScale,
            cornerRadius: cornerRadius,
            ctx: ctx
        )
        ctx.restoreGState()
    }

    /// 隐藏全部二维码原位气泡（可选清空绑定数据）
    func hideAllQRBanners(clearItems: Bool = false) {
        for b in qrBanners {
            b.isHidden = true
            if clearItems { b.item = nil }
        }
    }

    /// 将当前选区命中的多张二维码同步到气泡视图池（同域名不同路径时自动补末段路径以区分）
    func syncQRBannerItems() {
        var hostPayloads: [String: Set<String>] = [:]
        for item in detectedBarcodes {
            if case .url(let u, _, let raw) = ParsedBarcodePayload.parse(item.payload),
               let h = u.host?.lowercased(), !h.isEmpty {
                hostPayloads[h, default: []].insert(raw)
            }
        }
        for (i, item) in detectedBarcodes.enumerated() {
            let banner = ensureQRBanner(at: i)
            var disambiguate = false
            if case .url(let u, _, _) = ParsedBarcodePayload.parse(item.payload),
               let h = u.host?.lowercased(), (hostPayloads[h]?.count ?? 0) > 1 {
                disambiguate = true
            }
            banner.disambiguateHost = disambiguate
            banner.item = item
        }
        if qrBanners.count > detectedBarcodes.count {
            for i in detectedBarcodes.count..<qrBanners.count {
                qrBanners[i].isHidden = true
                qrBanners[i].item = nil
            }
        }
    }

    /// 在选区画布内为每张未关闭的二维码/条码绘制原位高亮框（悬停对应气泡时加亮实线边框）
    func drawDetectedBarcodeHighlights(in ctx: CGContext, sel: CGRect) {
        guard !isRecordingMode, !isDraggingSelectionBox, inPlaceTranslateView == nil,
              !detectedBarcodes.isEmpty else { return }

        for (i, item) in detectedBarcodes.enumerated() {
            guard !dismissedBarcodeIndices.contains(i) else { continue }
            let r = item.overlayRect(in: sel)
            guard r.width >= 6, r.height >= 6 else { continue }
            let isHovered = (hoveredBarcodeIndex == i)
            let frameRect = r.insetBy(dx: -2, dy: -2)
            let path = CGPath(roundedRect: frameRect, cornerWidth: 5.0, cornerHeight: 5.0, transform: nil)

            ctx.saveGState()
            ctx.setFillColor(MSnipUITheme.accent.withAlphaComponent(isHovered ? 0.12 : 0.05).cgColor)
            ctx.addPath(path); ctx.fillPath()
            ctx.setStrokeColor(MSnipUITheme.accent.withAlphaComponent(isHovered ? 0.96 : 0.65).cgColor)
            ctx.setLineWidth(isHovered ? 2.0 : 1.25)
            if !isHovered { ctx.setLineDash(phase: 0, lengths: [4, 3]) }
            ctx.addPath(path); ctx.strokePath()
            ctx.restoreGState()
        }
    }

    /// 布局选区右侧快捷水印面板与每个二维码正上方居中的独立微胶囊
    func repositionWatermarkAndQRPanels(sel: CGRect, safeTop: CGFloat, safeBottom: CGFloat) {
        if activeSideSlider == .watermark {
            let wasWatermarkHidden = watermarkPanel.isHidden
            watermarkPanel.activeStyle = activeWatermarkStyle
            watermarkPanel.textValue = watermarkConfig.text
            watermarkPanel.opacityValue = watermarkConfig.opacity
            watermarkPanel.sizeScaleValue = watermarkConfig.sizeScale
            watermarkPanel.includeDate = watermarkConfig.includeDate
            watermarkPanel.isHidden = false
            let wSz = OverlayWatermarkPanelView.panelSize
            let preferRightX = sidePills.frame.maxX + 8
            let altLeftX = sidePills.frame.minX - wSz.width - 8
            let wx = (preferRightX + wSz.width + 6 <= bounds.width)
                ? preferRightX
                : max(6, min(altLeftX, bounds.width - wSz.width - 6))
            let slotCenterY = sidePills.frame.minY + OverlaySidePillsView.slotCenterY(1)
            let wy = min(max(safeTop, slotCenterY - wSz.height * 0.5), safeBottom - wSz.height)
            watermarkPanel.setFrameOrigin(NSPoint(x: round(wx), y: round(wy)))
            if wasWatermarkHidden { MSnipUITheme.animateFloatingReveal(watermarkPanel, dy: 2.0) }
        } else {
            watermarkPanel.isHidden = true
        }

        guard !detectedBarcodes.isEmpty, !isRecordingMode, inPlaceTranslateView == nil else {
            hideAllQRBanners()
            return
        }

        var visibleIndices: [Int] = []
        var qrRects: [CGRect] = []
        var pillSizes: [CGSize] = []
        for (i, item) in detectedBarcodes.enumerated() {
            guard !dismissedBarcodeIndices.contains(i), i < qrBanners.count else {
                if i < qrBanners.count { qrBanners[i].isHidden = true }
                continue
            }
            visibleIndices.append(i)
            qrRects.append(item.overlayRect(in: sel))
            pillSizes.append(qrBanners[i].frame.size)
        }
        if qrBanners.count > detectedBarcodes.count {
            for i in detectedBarcodes.count..<qrBanners.count { qrBanners[i].isHidden = true }
        }
        guard !visibleIndices.isEmpty else { return }

        var obstacles: [CGRect] = []
        if !toolbar.isHidden { obstacles.append(toolbar.frame) }
        if !subbar.isHidden { obstacles.append(subbar.frame) }
        if !sidePills.isHidden { obstacles.append(sidePills.frame) }
        if !cornerSlider.isHidden { obstacles.append(cornerSlider.frame) }
        if !watermarkPanel.isHidden { obstacles.append(watermarkPanel.frame) }
        let hudFrame = hudPillView.isHidden ? nil : hudPillView.frame

        let origins = OverlayQRBannerLayout.place(
            qrRects: qrRects,
            pillSizes: pillSizes,
            selection: sel,
            canvasWidth: bounds.width,
            safeTop: safeTop,
            safeBottom: safeBottom,
            hudPillFrame: hudFrame,
            obstacles: obstacles
        )
        for (slot, idx) in visibleIndices.enumerated() {
            let banner = qrBanners[idx]
            let wasBannerHidden = banner.isHidden
            banner.isHidden = false
            banner.setFrameOrigin(origins[slot])
            if wasBannerHidden { MSnipUITheme.animateFloatingReveal(banner, dy: 3.0) }
        }
    }

    /// 将当前选区直接贴合到底层独立窗口边界，停留在截图页继续标注
    func snapSelectionToUnderlyingWindow() {
        let probe = selection.map { CGPoint(x: $0.midX, y: $0.midY) }
            ?? lastMousePoint
            ?? CGPoint(x: bounds.midX, y: bounds.midY)
        guard let hit = regionDetector.topWindow(at: probe, in: snapshot) else {
            ToastHUD.show(message: L("当前位置下方未检测到独立应用窗口"))
            return
        }
        deactivateInPlaceTranslate()
        selection = hit.localRect
        ToastHUD.show(message: L("已对齐窗口：%@（⌥+点击可直出透明阴影图）", hit.ownerName.isEmpty ? L("当前窗口") : hit.ownerName), logFailure: false)
    }
}

// MARK: - 贴图与快捷扫码共用结果交互器

/// 贴图右键扫码与独立扫码结果的统一语义展示（单码即拷即提，多码弹出原生菜单供点选）
@MainActor
enum BarcodeResultPresenter {
    private static var activeMenuProxy: BarcodeMenuActionProxy?

    static func presentSingle(_ parsed: ParsedBarcodePayload) {
        ClipboardAndSave.copyText(parsed.primaryCopyValue)
        if let url = parsed.openableURL, let openLabel = parsed.openActionLabel {
            ToastHUD.show(
                message: parsed.copiedToastMessage,
                subtitle: OverlayQRBannerView.compactDisplayTitle(for: parsed),
                actionTitle: "\(openLabel) ↗",
                compact: true,
                logFailure: false
            ) {
                NSWorkspace.shared.open(url)
            }
        } else {
            ToastHUD.show(message: parsed.copiedToastMessage, subtitle: parsed.detailText, compact: true, logFailure: false)
        }
    }

    static func presentStandalone(items: [DetectedBarcode], emptyMessage: String) {
        guard !items.isEmpty else {
            ToastHUD.show(message: emptyMessage)
            return
        }
        if items.count == 1 {
            presentSingle(ParsedBarcodePayload.parse(items[0].payload))
            return
        }
        let parsedList = items.map { ParsedBarcodePayload.parse($0.payload) }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let proxy = BarcodeMenuActionProxy()
        activeMenuProxy = proxy

        let header = NSMenuItem(title: L("检测到 %@ 个二维码 / 条形码", parsedList.count), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        for (i, parsed) in parsedList.enumerated() {
            let prefix = "\(i + 1). "
            if let url = parsed.openableURL, let openLabel = parsed.openActionLabel {
                let openItem = NSMenuItem(
                    title: "\(prefix)\(openLabel)：\(parsed.shortTitle)",
                    action: #selector(BarcodeMenuActionProxy.invoke(_:)),
                    keyEquivalent: ""
                )
                openItem.target = proxy
                openItem.image = MSnipUITheme.menuSymbol(parsed.symbolName)
                openItem.tag = proxy.register {
                    ClipboardAndSave.copyText(parsed.primaryCopyValue)
                    NSWorkspace.shared.open(url)
                }
                menu.addItem(openItem)

                let copyItem = NSMenuItem(
                    title: "    \(parsed.primaryCopyLabel)",
                    action: #selector(BarcodeMenuActionProxy.invoke(_:)),
                    keyEquivalent: ""
                )
                copyItem.target = proxy
                copyItem.tag = proxy.register {
                    ClipboardAndSave.copyText(parsed.primaryCopyValue)
                    ToastHUD.show(message: parsed.copiedToastMessage, subtitle: OverlayQRBannerView.compactDisplayTitle(for: parsed), compact: true, logFailure: false)
                }
                menu.addItem(copyItem)
            } else {
                let item = NSMenuItem(
                    title: "\(prefix)\(parsed.primaryCopyLabel)：\(parsed.shortTitle)",
                    action: #selector(BarcodeMenuActionProxy.invoke(_:)),
                    keyEquivalent: ""
                )
                item.target = proxy
                item.image = MSnipUITheme.menuSymbol(parsed.symbolName)
                item.tag = proxy.register {
                    ClipboardAndSave.copyText(parsed.primaryCopyValue)
                    ToastHUD.show(message: parsed.copiedToastMessage, subtitle: parsed.detailText, compact: true, logFailure: false)
                }
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
        let allItem = NSMenuItem(
            title: L("复制全部码值"),
            action: #selector(BarcodeMenuActionProxy.invoke(_:)),
            keyEquivalent: ""
        )
        allItem.target = proxy
        allItem.image = MSnipUITheme.menuSymbol("doc.on.doc")
        allItem.tag = proxy.register {
            ClipboardAndSave.copyText(parsedList.map(\.rawPayload).joined(separator: "\n"))
            ToastHUD.show(message: L("✓ 已复制全部 %@ 项二维码内容", parsedList.count), compact: true)
        }
        menu.addItem(allItem)

        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        activeMenuProxy = nil
    }
}

@MainActor
private final class BarcodeMenuActionProxy: NSObject {
    private var handlers: [() -> Void] = []

    func register(_ block: @escaping () -> Void) -> Int {
        let idx = handlers.count
        handlers.append(block)
        return idx
    }

    @objc func invoke(_ sender: NSMenuItem) {
        guard handlers.indices.contains(sender.tag) else { return }
        handlers[sender.tag]()
    }
}

// MARK: - 选区右侧圆角比例悬浮滑块（可拖拽 / 滚轮 / 数字直输）

/// 选区右侧圆角比例悬浮胶囊（支持点击跳转、丝滑拖拽 0%~100%、滚轮微调与数字直接输入）
final class OverlayCornerSliderView: GlassOverlayBarView, NSTextFieldDelegate {
    var ratio: CGFloat = 0 {
        didSet {
            let clamped = min(1.0, max(0.0, ratio))
            if abs(ratio - clamped) > 0.0001 { ratio = clamped; return }
            if !isSyncingFromField && !isEditingInput { syncFieldText() }
            syncFieldAppearance()
            needsDisplay = true
        }
    }

    var onRatioChanged: ((CGFloat) -> Void)?
    var onRequestClose: (() -> Void)?

    private let percentField = NSTextField()
    private var isSyncingFromField = false
    private var isDraggingThumb = false { didSet { needsDisplay = true } }
    private var hoveredInput = false { didSet { if oldValue != hoveredInput { needsDisplay = true } } }
    private var hoveredTrack = false { didSet { if oldValue != hoveredTrack { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    static let barSize = NSSize(width: 168, height: 32)
    private let trackMinX: CGFloat = 14
    private let trackMaxX: CGFloat = 108
    private var inputWellRect: CGRect { CGRect(x: 120, y: 5, width: 41, height: 22) }

    var isEditingInput: Bool { !isHidden && fieldHasFocus }

    /// 输入框（含编辑中的字段编辑器）是否持有焦点，不管面板是否隐藏：隐藏时要靠它交还焦点
    private var fieldHasFocus: Bool {
        guard let fr = window?.firstResponder as? NSView else { return false }
        return fr === percentField || fr.isDescendant(of: percentField)
    }

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.barSize), cornerRadius: 9.0)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor(srgbRed: 0.04, green: 0.08, blue: 0.16, alpha: 1.0).cgColor
        layer?.shadowOpacity = 0.16
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: 3)
        setupPercentField()
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    private func setupPercentField() {
        percentField.isBordered = false; percentField.isBezeled = false
        percentField.drawsBackground = false; percentField.backgroundColor = .clear
        percentField.focusRingType = .none; percentField.alignment = .right
        percentField.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        percentField.maximumNumberOfLines = 1; percentField.usesSingleLineMode = true
        percentField.cell?.isScrollable = true; percentField.cell?.wraps = false
        percentField.delegate = self; percentField.stringValue = "0"
        let well = inputWellRect
        let fh = ceil(percentField.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 60, height: 30)).height ?? 14)
        // 使用整数点 y，避免 1x 屏首次点击进入编辑态时 AppKit 焦点裁剪层错位导致数字上跳
        percentField.frame = NSRect(x: well.minX + 2, y: well.minY + floor((well.height - fh) * 0.5), width: well.width - 16, height: fh)
        addSubview(percentField)
        syncFieldAppearance()
    }

    private func syncFieldText() {
        let pct = "\(Int((ratio * 100).rounded()))"
        if percentField.stringValue != pct { percentField.stringValue = pct }
    }

    private func syncFieldAppearance() {
        let pct = Int((ratio * 100).rounded())
        percentField.textColor = isEditingInput
            ? MSnipUITheme.inkPrimary
            : (pct > 0 ? MSnipUITheme.accent : MSnipUITheme.inkSecondary)
        percentField.placeholderAttributedString = NSAttributedString(
            string: "0",
            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold), .foregroundColor: MSnipUITheme.inkMuted]
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncFieldAppearance(); needsDisplay = true
    }

    func endTextEditingIfNeeded() {
        guard fieldHasFocus else { return }
        syncFieldText()
        if let parent = superview { window?.makeFirstResponder(parent) }
        syncFieldAppearance(); needsDisplay = true
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
        addCursorRect(CGRect(x: 0, y: 0, width: inputWellRect.minX, height: bounds.height), cursor: .pointingHand)
        addCursorRect(inputWellRect, cursor: .iBeam)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override var isHidden: Bool { didSet { if isHidden { clearHover(); endTextEditingIfNeeded() } } }
    override func mouseMoved(with event: NSEvent) { updateHover(atLocalPoint: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { clearHover() }
    override func viewWillMove(toWindow newWindow: NSWindow?) { super.viewWillMove(toWindow: newWindow); if newWindow == nil { clearHover() } }

    func updateHover(atLocalPoint p: CGPoint) {
        guard !isDraggingThumb else { return }
        let onInput = inputWellRect.contains(p), onTrack = !onInput && bounds.contains(p)
        if onInput { NSCursor.iBeam.set() } else { NSCursor.pointingHand.set() }
        if hoveredInput != onInput { hoveredInput = onInput }
        if hoveredTrack != onTrack { hoveredTrack = onTrack }
        if isEditingInput && onInput { FloatingTooltipHUD.hide(for: self); return }
        let tip = onInput ? L("输入 0–100 圆角百分比（支持 ↑↓ 微调）") : L("左右拖拽或滚轮调节圆角比例（100% 为胶囊/正圆）")
        FloatingTooltipHUD.show(tip, anchorRectInView: onInput ? inputWellRect : bounds, of: self)
    }

    func clearHover() {
        FloatingTooltipHUD.hide(for: self)
        if hoveredInput { hoveredInput = false }
        if hoveredTrack { hoveredTrack = false }
    }

    override func mouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        let p = convert(event.locationInWindow, from: nil)
        if inputWellRect.contains(p) {
            window?.makeFirstResponder(percentField)
            percentField.selectText(nil)
            syncFieldAppearance(); needsDisplay = true
            return
        }
        endTextEditingIfNeeded()
        isDraggingThumb = true
        updateRatio(atX: p.x)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDraggingThumb else { return }
        updateRatio(atX: convert(event.locationInWindow, from: nil).x)
    }

    override func mouseUp(with event: NSEvent) { isDraggingThumb = false }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? (-event.scrollingDeltaY * 0.004) : (event.scrollingDeltaY > 0 ? 0.02 : -0.02)
        guard abs(delta) > 0.0005 else { return }
        endTextEditingIfNeeded()
        applyNewRatio(min(1.0, max(0.0, ratio + delta)))
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidBeginEditing(_ obj: Notification) { FloatingTooltipHUD.hide(for: self); syncFieldAppearance(); needsDisplay = true }
    func controlTextDidEndEditing(_ obj: Notification) { syncFieldText(); syncFieldAppearance(); needsDisplay = true }

    func controlTextDidChange(_ obj: Notification) {
        let raw = percentField.stringValue
        var digits = ""
        for s in raw.unicodeScalars {
            if s.value >= 48 && s.value <= 57 { digits.unicodeScalars.append(s) }
            else if s.value >= 0xFF10 && s.value <= 0xFF19 { digits.unicodeScalars.append(UnicodeScalar(s.value - 0xFF10 + 48)!) }
        }
        if digits.count > 3 { digits = String(digits.prefix(3)) }
        if digits != raw {
            percentField.stringValue = digits
            percentField.currentEditor()?.selectedRange = NSRange(location: digits.count, length: 0)
        }
        guard let v = Int(digits) else { return }
        isSyncingFromField = true
        applyNewRatio(CGFloat(min(100, max(0, v))) / 100.0)
        isSyncingFromField = false
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) { endTextEditingIfNeeded(); return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { endTextEditingIfNeeded(); onRequestClose?(); return true }
        if commandSelector == #selector(NSResponder.moveUp(_:)) || commandSelector == #selector(NSResponder.moveDown(_:)) {
            let step = (commandSelector == #selector(NSResponder.moveUp(_:))) ? 1 : -1
            let next = min(100, max(0, (Int(percentField.stringValue) ?? Int((ratio * 100).rounded())) + step))
            percentField.stringValue = "\(next)"
            textView.selectedRange = NSRange(location: percentField.stringValue.count, length: 0)
            isSyncingFromField = true; applyNewRatio(CGFloat(next) / 100.0); isSyncingFromField = false
            return true
        }
        return false
    }

    private func updateRatio(atX x: CGFloat) {
        var raw = (x - trackMinX) / max(1, trackMaxX - trackMinX)
        if raw < 0.02 { raw = 0.0 } else if raw > 0.98 { raw = 1.0 }
        applyNewRatio(min(1.0, max(0.0, raw)))
    }

    private func applyNewRatio(_ next: CGFloat) { ratio = next; onRatioChanged?(next) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if !glassCompanion.sync(for: self) {
            MSnipUITheme.drawPorcelainBar(ctx: ctx, bounds: bounds, radius: 9.0)
        }

        let cy = bounds.height * 0.5, trackH: CGFloat = 5.0, trackW = trackMaxX - trackMinX
        let trackRect = CGRect(x: trackMinX, y: round(cy - trackH * 0.5), width: trackW, height: trackH)

        ctx.saveGState()
        let bgTrack = CGPath(roundedRect: trackRect, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
        ctx.setFillColor(MSnipUITheme.sidebarBg.cgColor); ctx.addPath(bgTrack); ctx.fillPath()
        ctx.setStrokeColor(MSnipUITheme.borderHairline.cgColor); ctx.setLineWidth(1.0); ctx.addPath(bgTrack); ctx.strokePath()

        let fillW = max(0, min(trackW, trackW * ratio))
        if fillW > 1.0 {
            let fillRect = CGRect(x: trackMinX, y: trackRect.minY, width: fillW, height: trackH)
            ctx.setFillColor(MSnipUITheme.accent.cgColor)
            ctx.addPath(CGPath(roundedRect: fillRect, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)); ctx.fillPath()
        }

        let thumbR: CGFloat = (isDraggingThumb || hoveredTrack) ? 6.8 : 5.8
        let thumbRect = CGRect(x: trackMinX + fillW - thumbR, y: cy - thumbR, width: thumbR * 2, height: thumbR * 2)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 3.0, color: NSColor.black.withAlphaComponent(0.20).cgColor)
        ctx.setFillColor(NSColor.white.cgColor); ctx.fillEllipse(in: thumbRect)
        ctx.restoreGState()
        ctx.setStrokeColor(MSnipUITheme.accent.cgColor); ctx.setLineWidth(1.8); ctx.strokeEllipse(in: thumbRect.insetBy(dx: 0.5, dy: 0.5))

        let well = inputWellRect, focused = isEditingInput
        let wellPath = CGPath(roundedRect: well.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 6.0, cornerHeight: 6.0, transform: nil)
        if focused {
            ctx.setStrokeColor(MSnipUITheme.accent.withAlphaComponent(0.20).cgColor); ctx.setLineWidth(3.0)
            ctx.addPath(wellPath); ctx.strokePath()
        }
        ctx.setFillColor(MSnipUITheme.inputWellBg.cgColor); ctx.addPath(wellPath); ctx.fillPath()
        let borderCol = focused ? MSnipUITheme.accent.withAlphaComponent(0.85)
            : (hoveredInput ? MSnipUITheme.accent.withAlphaComponent(0.45) : MSnipUITheme.borderStrong)
        ctx.setStrokeColor(borderCol.cgColor); ctx.setLineWidth(focused ? 1.2 : 0.9); ctx.addPath(wellPath); ctx.strokePath()
        GeekTheme.drawText("%", in: CGRect(x: well.maxX - 13, y: well.minY, width: 10, height: well.height),
                           font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium), color: MSnipUITheme.inkSecondary, align: .left)
        ctx.restoreGState()
    }
}

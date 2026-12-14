import AppKit
import CoreGraphics
import Foundation
import ImageIO
import MSnipCore
import UniformTypeIdentifiers

/// 精致大画布「拼图」工作室（一体化顶栏浮窗）：
/// 左侧高清大预览画布 + 原窗口内嵌无弹窗图片编辑器（单张素材与合成拼图双阶段裁剪/旋转/11种标注打码）。
@MainActor
final class CollageStudioController: NSObject, NSWindowDelegate, NSTextFieldDelegate, ReleasableWindowOwner {
    static let presets: [(title: String, gap: Int, pad: Int, radius: Int)] = [
        (L("紧贴"), 0, 0, 0),
        (L("适中"), 24, 32, 14),
        (L("展示"), 28, 48, 18)
    ]

    var onCopyCollage: ((CGImage, CGFloat) -> Void)?
    var onPinCollage: ((CGImage, CGFloat) -> Void)?
    var onSaveCollage: ((CGImage, CGFloat) -> Void)?
    var onOptionsChanged: ((CollageOptions) -> Void)?
    var historyRingProvider: (() -> CaptureHistoryRing?)?

    var window: CollageStudioWindow?
    var onWindowClosed: (() -> Void)?
    var isWindowVisible: Bool { window?.isVisible ?? false }
    var rootView, topBarView, topBarDivider: GeekSurfaceView?
    var titleLabel: NSTextField?
    var metaPill: CollageMetaPillView?

    var canvasView: CollagePreviewCanvasView?
    var stripCard: GeekCardView?
    var stripScrollView: ShelfHorizontalScrollView?
    var stripDivider: GeekSurfaceView?
    var stripDocView: GeekFlippedView?
    var addClipBtn, addRecentBtn, clearBtn: GeekButton?

    var inspectorCard: GeekCardView?
    var layoutSeg, colsSeg, alignSeg, aspectSeg, badgeSeg, watermarkSeg: GeekSegmentControl?
    var div1, div2, div3, divExport: GeekSurfaceView?
    var alignLabel, aspectLabel, badgeLabel, watermarkLabel: NSTextField?
    /// 侧栏分组标题（布局 / 样式 / 角标与水印 / 导出）与导出尺寸一行
    var layoutHeader, styleSection, labelsSection, exportSection, exportCaption: NSTextField?
    var exportScaleRow: CollageFineSliderRow?
    var exportQuickBar: CollageInlinePresetBar?
    /// 最近一次合成（或标注后）在 1× 下的导出尺寸，拖动缩放滑条时据此即时更新尺寸，不必重新合成预览
    var lastRawExportSize: (width: Int, height: Int)?
    var quickFillRow: CollageQuickFillRow?
    var customFillBtn: CollageCustomFillButton?
    /// 选了「自定义」时展开间距 / 边距 / 圆角微调；当前数值不属于任何预设时也展开
    var customSpacingExpanded = false
    var showsSpacingSliders: Bool { customSpacingExpanded || Self.presets.firstIndex(where: matchesPreset) == nil }
    var resetStyleBtn: GeekButton?
    /// 侧栏设置区放在可滚动的容器里，窗口缩小时滚动，底部的复制 / 保存按钮始终固定
    var inspectorScroll: NSScrollView?
    var inspectorBody: GeekFlippedView?
    var presetBar: CollageInlinePresetBar?
    var gapRow, padRow, radiusRow: CollageFineSliderRow?
    var shadowPill: CollageMiniTogglePill?
    var watermarkField: NSTextField?
    var watermarkBox: GeekInputBox?
    var copyBtn, annotateBtn, pinBtn, saveBtn: GeekButton?

    var items: [CollageSourceItem] = []
    var options = CollageOptions()
    var dragTargetIndex: Int?

    var editedCollageOverride: CGImage?
    var collageEditorBase: CGImage?
    var collageEditorDoc = AnnotationDocument()
    var collageEditorGeoModified = false
    var lastDiscardedCollageBackup: (override: CGImage, base: CGImage, doc: AnnotationDocument, geoMod: Bool)?
    var backupExpireWork: DispatchWorkItem?
    nonisolated(unsafe) var appearanceObserver: NSObjectProtocol?

    deinit { if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs) } }

    let colorPopover = CollageColorPickerPopover()
    let inlineEditor = CollageInlineEditorView(frame: .zero)
    let quickLook = CollageQuickLook()
    var renderSeq: UInt64 = 0
    var isRenderingPreview = false
    var hasPendingPreviewRender = false

    func present(initialEntries: [CaptureHistoryEntry] = [], initialImages: [(title: String, cgImage: CGImage, scale: CGFloat)] = []) {
        ensureWindowBuilt()
        inlineEditor.dismissInline(); clearDiscardedBackup(); resetCollageEdits(); items.removeAll()
        if !initialImages.isEmpty {
            items = initialImages.map { makeSourceItem(title: $0.title, cgImage: $0.cgImage, scaleFactor: $0.scale) }
        } else if let ring = historyRingProvider?() {
            let src = initialEntries.isEmpty ? Array(ring.originalEntries.prefix(2).reversed()) : initialEntries
            let tf = DateFormatter(); tf.dateFormat = "HH:mm:ss"
            items = src.compactMap { e in ring.loadCGImage(for: e).map { makeSourceItem(title: L("截图 %@", tf.string(from: e.createdAt)), cgImage: $0, scaleFactor: e.scaleFactor) } }
        }
        syncControlsFromOptions(); applyTheme(); layoutUI(); reloadFilmstrip(); schedulePreviewRender()
        NSApp.activate(ignoringOtherApps: true)
        if let win = window {
            if !win.isVisible { MSnipUITheme.centerOnActiveScreen(win) }
            win.makeKeyAndOrderFront(nil)
            layoutTopBarMeta()
        }
    }

    func windowWillClose(_ notification: Notification) {
        renderSeq &+= 1; isRenderingPreview = false; hasPendingPreviewRender = false; dragTargetIndex = nil
        colorPopover.closeIfShown(); inlineEditor.dismissInline(); quickLook.close()
        resetCollageEdits(); clearDiscardedBackup(); items.removeAll()
        canvasView?.previewImage = nil
        stripDocView?.subviews.forEach { $0.removeFromSuperview() }
        onWindowClosed?()
    }

    func windowDidResize(_ notification: Notification) { layoutUI() }
    func windowDidEndLiveResize(_ notification: Notification) { layoutTopBarMeta() }
    func windowDidBecomeKey(_ notification: Notification) { layoutTopBarMeta() }
    func windowDidDeminiaturize(_ notification: Notification) { layoutTopBarMeta() }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === watermarkField else { return }
        options.watermarkText = field.stringValue
        invalidateCollageEditsAndRender()
    }

    @inline(never)
    private func addStudioBtn(in p: NSView, _ title: String, sym: String? = nil, style: GeekButton.Style = .subtle, tip: String? = nil, action: @escaping () -> Void) -> GeekButton {
        let b = GeekButton(title: title, symbol: sym, style: style); b.toolTip = tip; b.onClick = action; p.addSubview(b); return b
    }

    @inline(never)
    private func addStudioDiv(in p: NSView) -> GeekSurfaceView {
        let d = GeekSurfaceView(frame: .zero, fill: GeekTheme.divider); p.addSubview(d); return d
    }

    @inline(never)
    private func addStudioLbl(in p: NSView, _ text: String, size: CGFloat = 11.2, weight: NSFont.Weight = .medium) -> NSTextField {
        let l = NSTextField.msnipLabel(text, size: size, weight: weight, color: GeekTheme.inkSecondary); p.addSubview(l); return l
    }

    @inline(never)
    private func addStudioSeg(in p: NSView, _ items: [String], symbols: [String]? = nil, sel: Int = 0, tip: String? = nil, onSelect: @escaping (Int) -> Void) -> GeekSegmentControl {
        let s = GeekSegmentControl(items: items, symbols: symbols, selectedIndex: sel)
        s.toolTip = tip; s.onSelect = onSelect; p.addSubview(s); return s
    }

    func ensureWindowBuilt() {
        guard window == nil else { return }
        let win = CollageStudioWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        win.title = L("拼图"); win.titleVisibility = .hidden; win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.minSize = NSSize(width: 780, height: 504); win.isReleasedWhenClosed = false
        win.quickLook = quickLook
        win.appearance = GeekTheme.windowAppearance; win.backgroundColor = GeekTheme.windowBg; win.delegate = self
        if appearanceObserver == nil {
            appearanceObserver = NotificationCenter.default.addObserver(forName: .msnipAppearanceDidChange, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.applyTheme() }
            }
        }
        win.onEscapeShortcut = { [weak self] in
            guard let self, self.inlineEditor.isActive else { return false }
            self.inlineEditor.cancelAndExit(); return true
        }
        win.onCopyShortcut = { [weak self] in
            guard let self else { return }
            if self.inlineEditor.isActive {
                if case .stitchedCollage = self.inlineEditor.mode { self.inlineEditor.finishWithExport(.copy) }
            } else { self.exportCollage(action: .copy) }
        }
        win.onPasteShortcut = { [weak self] in if let self, !self.inlineEditor.isActive { self.appendFromClipboard() } }
        win.onSaveShortcut = { [weak self] in
            guard let self else { return }
            if self.inlineEditor.isActive {
                if case .stitchedCollage = self.inlineEditor.mode { self.inlineEditor.finishWithExport(.save) }
                else { self.inlineEditor.commitPrimaryAction() }
            } else { self.exportCollage(action: .save) }
        }

        let root = GeekSurfaceView(frame: NSRect(x: 0, y: 0, width: 920, height: 600), fill: GeekTheme.windowBg)
        let tBar = GeekSurfaceView(frame: .zero, fill: GeekTheme.barBg); root.addSubview(tBar)
        let tDiv = GeekSurfaceView(frame: .zero, fill: GeekTheme.divider); root.addSubview(tDiv)
        let tLbl = NSTextField(labelWithString: L("拼图")); tLbl.font = .systemFont(ofSize: 12.5, weight: .semibold); tBar.addSubview(tLbl)
        let mPill = CollageMetaPillView(frame: .zero); tBar.addSubview(mPill)
        tBar.addSubview(inlineEditor.topControlsView)

        let canvas = CollagePreviewCanvasView(frame: .zero)
        canvas.onDropImageURLs = { [weak self] urls in self?.appendImageURLs(urls) }
        canvas.onDropImages = { [weak self] imgs in self?.appendDroppedCGImages(imgs) }
        canvas.onInspectCollage = { [weak self] in self?.openCollagePreview() }
        canvas.onEditCollage = { [weak self] in self?.openCollageEditor() }
        root.addSubview(canvas)
        root.addSubview(inlineEditor)
        wireInlineEditorCallbacks()


        let sCard = GeekCardView(frame: .zero); root.addSubview(sCard)
        let sv = ShelfHorizontalScrollView(frame: .zero)
        sv.drawsBackground = false; sv.borderType = .noBorder; sv.hasHorizontalScroller = false; sv.hasVerticalScroller = false
        let doc = GeekFlippedView(frame: .zero); sv.documentView = doc; sCard.addSubview(sv)
        let sDiv = addStudioDiv(in: sCard)
        let cBtn = addStudioBtn(in: sCard, L("剪贴板"), sym: "doc.on.clipboard", tip: L("粘贴剪贴板图片或文件 (⌘V)")) { [weak self] in self?.appendFromClipboard() }
        let rBtn = addStudioBtn(in: sCard, L("最近"), sym: "clock", tip: L("从最近截图中挑选添加")) { [weak self] in self?.showRecentCapturesPicker() }
        let clrBtn = addStudioBtn(in: sCard, "", sym: "trash", style: .ghost, tip: L("清空所有素材")) { [weak self] in self?.clearAllItems() }

        let iCard = GeekCardView(frame: .zero); root.addSubview(iCard)
        let iScroll = NSScrollView(frame: .zero)
        iScroll.drawsBackground = false; iScroll.borderType = .noBorder; iScroll.hasHorizontalScroller = false
        iScroll.hasVerticalScroller = true; iScroll.autohidesScrollers = true; iScroll.scrollerStyle = .overlay
        let iBody = GeekFlippedView(frame: .zero); iScroll.documentView = iBody; iCard.addSubview(iScroll)
        let lyHdr = addStudioLbl(in: iBody, L("布局"), size: 11.5, weight: .semibold)
        let lSeg = addStudioSeg(in: iBody, [L("横向"), L("纵向"), L("网格")], symbols: ["rectangle.split.2x1", "rectangle.split.1x2", "square.grid.2x2"]) { [weak self] idx in
            guard let self, CollageLayoutMode.allCases.indices.contains(idx) else { return }
            self.options.layout = CollageLayoutMode.allCases[idx]; self.layoutUI(); self.invalidateCollageEditsAndRender()
        }
        let cSeg = addStudioSeg(in: iBody, [L("2 列"), L("3 列"), L("4 列")]) { [weak self] idx in
            self?.options.gridColumns = idx + 2; self?.invalidateCollageEditsAndRender()
        }
        let d1 = addStudioDiv(in: iBody)

        let stSec = addStudioLbl(in: iBody, L("样式"), size: 11.5, weight: .semibold)
        let pBar = CollageInlinePresetBar(items: Self.presets.map(\.title) + [L("自定义")], selectedIndex: 1)
        pBar.toolTip = L("留白与圆角")
        pBar.onSelect = { [weak self] idx in
            guard let self else { return }
            if Self.presets.indices.contains(idx) {
                let p = Self.presets[idx]; self.options.gapPx = p.gap; self.options.padPx = p.pad; self.options.cornerRadiusPx = CGFloat(p.radius)
                self.customSpacingExpanded = false
                self.syncControlsFromOptions(); self.layoutUI(); self.invalidateCollageEditsAndRender()
            } else {
                self.customSpacingExpanded = true; self.syncPresetHighlight(); self.layoutUI()
            }
        }
        iBody.addSubview(pBar)

        let gRow = CollageFineSliderRow(title: L("间距"), min: 0, max: 80, value: options.gapPx, defaultValue: 24)
        gRow.onChange = { [weak self] v in self?.options.gapPx = v; self?.syncPresetHighlight(); self?.invalidateCollageEditsAndRender() }
        let pRow = CollageFineSliderRow(title: L("边距"), min: 0, max: 100, value: options.padPx, defaultValue: 32)
        pRow.onChange = { [weak self] v in self?.options.padPx = v; self?.syncPresetHighlight(); self?.invalidateCollageEditsAndRender() }
        let rdRow = CollageFineSliderRow(title: L("圆角"), min: 0, max: 40, value: Int(options.cornerRadiusPx), defaultValue: 14)
        rdRow.onChange = { [weak self] v in self?.options.cornerRadiusPx = CGFloat(v); self?.syncPresetHighlight(); self?.invalidateCollageEditsAndRender() }
        [gRow, pRow, rdRow].forEach { iBody.addSubview($0) }

        let qFill = CollageQuickFillRow(frame: .zero)
        qFill.onPick = { [weak self] sel in self?.applyBackgroundSelection(sel) }
        iBody.addSubview(qFill)
        let cFill = CollageCustomFillButton(frame: .zero)
        cFill.toolTip = L("更多颜色：色盘、#HEX、渐变与吸色")
        cFill.onClick = { [weak self] in self?.presentBgColorPopover() }
        iBody.addSubview(cFill)
        let shPill = CollageMiniTogglePill(title: L("柔影"), isOn: options.cardShadow)
        shPill.onToggle = { [weak self] on in self?.options.cardShadow = on; self?.invalidateCollageEditsAndRender() }
        iBody.addSubview(shPill); let d2 = addStudioDiv(in: iBody)

        let alLbl = addStudioLbl(in: iBody, L("对齐"))
        let alSeg = addStudioSeg(in: iBody, [L("齐平"), L("居中"), L("顶齐")]) { [weak self] idx in
            self?.options.scaleAlignment = CollageScaleAlignment(rawValue: idx) ?? .uniformFill; self?.invalidateCollageEditsAndRender()
        }

        let asLbl = addStudioLbl(in: iBody, L("画幅"))
        let asSeg = addStudioSeg(in: iBody, [L("自动"), "16:9", "4:3", "1:1"]) { [weak self] idx in
            self?.options.aspectPreset = CollageAspectPreset(rawValue: idx) ?? .auto; self?.invalidateCollageEditsAndRender()
        }
        let d3 = addStudioDiv(in: iBody)

        let lbSec = addStudioLbl(in: iBody, L("角标与水印"), size: 11.5, weight: .semibold)
        let bLbl = addStudioLbl(in: iBody, L("角标"))
        let bSeg = addStudioSeg(in: iBody, [L("无"), L("序号"), L("对比")]) { [weak self] idx in
            self?.options.badge = CollageBadgeStyle(rawValue: idx) ?? .none; self?.invalidateCollageEditsAndRender()
        }

        let wLbl = addStudioLbl(in: iBody, L("水印"))
        let wSeg = addStudioSeg(in: iBody, [L("关"), L("角落"), L("平铺")]) { [weak self] idx in
            guard let self else { return }
            self.options.watermark = CollageWatermarkStyle(rawValue: idx) ?? .none
            self.layoutUI(); self.invalidateCollageEditsAndRender()
            if self.options.watermark != .none, let f = self.watermarkField, f.stringValue.isEmpty { self.window?.makeFirstResponder(f) }
        }

        let wmField = NSTextField(frame: .zero); wmField.delegate = self; wmField.setAccessibilityLabel(L("水印"))
        let wmBox = GeekInputBox(frame: NSRect(x: 0, y: 0, width: 206, height: 25), field: wmField, placeholder: L("水印文字（留空默认 MSnip）"), mono: false)
        iBody.addSubview(wmBox)

        let exSec = addStudioLbl(in: iBody, L("导出"), size: 11.5, weight: .semibold)
        let exCap = NSTextField(labelWithString: ""); exCap.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        iBody.addSubview(exCap)
        let exQuick = CollageInlinePresetBar(items: CollageExportSizing.quickScales.map { L("%@×", $0 == 0.5 ? "0.5" : String(Int($0))) }, selectedIndex: 1)
        exQuick.toolTip = L("0.5× 即截图在屏幕上看起来的大小，适合发聊天和贴文档；放大只增加像素，不会更清晰")
        exQuick.onSelect = { [weak self] idx in
            guard CollageExportSizing.quickScales.indices.contains(idx) else { return }
            self?.setExportScale(CollageExportSizing.quickScales[idx])
        }
        iBody.addSubview(exQuick)
        let exRow = CollageFineSliderRow(title: L("缩放"), min: 25, max: 200, value: 100, defaultValue: 100, unit: "%")
        exRow.onChange = { [weak self] v in self?.setExportScale(Double(v) / 100) }
        iBody.addSubview(exRow)
        let rsBtn = addStudioBtn(in: iBody, L("恢复默认"), sym: "arrow.counterclockwise", style: .ghost,
                                 tip: L("布局、留白、底色、角标和导出尺寸恢复默认，水印文字保留")) { [weak self] in self?.resetCollageStyle() }
        let dExp = addStudioDiv(in: iCard)

        let cpBtn = addStudioBtn(in: iCard, L("复制拼图 (⌘C)"), sym: "doc.on.doc", style: .accent) { [weak self] in self?.exportCollage(action: .copy) }
        let anBtn = addStudioBtn(in: iCard, L("标注"), sym: "pencil", style: .subtle, tip: L("直接在当前窗口内对合成拼图画箭头/红框/裁剪/打码")) { [weak self] in self?.openCollageEditor() }
        let pnBtn = addStudioBtn(in: iCard, L("贴图"), sym: "pin", style: .subtle, tip: L("将合成拼图贴到桌面")) { [weak self] in self?.exportCollage(action: .pin) }
        let svBtn = addStudioBtn(in: iCard, L("保存"), sym: "square.and.arrow.down", style: .subtle, tip: L("保存高清拼图文件 (⌘S)")) { [weak self] in self?.exportCollage(action: .save) }

        win.contentView = root
        window = win; rootView = root; topBarView = tBar; topBarDivider = tDiv; titleLabel = tLbl; metaPill = mPill
        canvasView = canvas; stripCard = sCard; stripScrollView = sv; stripDocView = doc; stripDivider = sDiv
        addClipBtn = cBtn; addRecentBtn = rBtn; clearBtn = clrBtn; inspectorCard = iCard
        layoutSeg = lSeg; colsSeg = cSeg; div1 = d1; presetBar = pBar
        gapRow = gRow; padRow = pRow; radiusRow = rdRow; shadowPill = shPill; div2 = d2; customFillBtn = cFill
        alignLabel = alLbl; alignSeg = alSeg; aspectLabel = asLbl; aspectSeg = asSeg; div3 = d3
        badgeLabel = bLbl; badgeSeg = bSeg; watermarkLabel = wLbl; watermarkSeg = wSeg
        watermarkField = wmField; watermarkBox = wmBox; divExport = dExp
        inspectorScroll = iScroll; inspectorBody = iBody; quickFillRow = qFill; resetStyleBtn = rsBtn
        layoutHeader = lyHdr; styleSection = stSec; labelsSection = lbSec; exportSection = exSec
        exportCaption = exCap; exportScaleRow = exRow; exportQuickBar = exQuick
        copyBtn = cpBtn; annotateBtn = anBtn; pinBtn = pnBtn; saveBtn = svBtn
        layoutUI()
    }
}

// MARK: - 拼图工作室窗口子类

/// 拼图工作室自定义浮窗（自动兼容内嵌标注画布的 Esc / ⌘Z / ⌘C / ⌘V / ⌘S 快捷键分发）
final class CollageStudioWindow: NSWindow {
    /// 看大图时接管系统快速查看面板（见 CollageQuickLook）
    weak var quickLook: CollageQuickLook?
    var onCopyShortcut: (() -> Void)?
    var onPasteShortcut: (() -> Void)?
    var onSaveShortcut: (() -> Void)?
    var onEscapeShortcut: (() -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == .command && ch == "w" { close(); return true }
        if firstResponder is NSTextView {
            if flags == .command && ch == "s" { onSaveShortcut?(); return true }
            if flags.isEmpty && event.keyCode == 53 && !(firstResponder?.nextResponder is PinAnnotationCanvasView) {
                makeFirstResponder(nil); return true
            }
            return super.performKeyEquivalent(with: event)
        }
        if firstResponder is PinCropOverlayView { return false }
        if let canvas = firstResponder as? PinAnnotationCanvasView {
            if flags == .command && ch == "s" { onSaveShortcut?(); return true }
            if flags == .command && ch == "c" && canvas.selectedIndex == nil { onCopyShortcut?(); return true }
            return canvas.performKeyEquivalent(with: event)
        }
        if flags == .command && ch == "c" { onCopyShortcut?(); return true }
        if flags == .command && ch == "v" { onPasteShortcut?(); return true }
        if flags == .command && ch == "s" { onSaveShortcut?(); return true }
        if flags.isEmpty && event.keyCode == 53 {
            if onEscapeShortcut?() == true { return true }
            close(); return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// 大图查看器无边框窗口（支持 Esc/Space 关闭、←/→ 切图、0/1 适应与 1:1、⌘C 复制）
final class CollageLightboxWindow: NSWindow {
    enum KeyAction { case close, prev, next, fit, actual100, copy }
    var onKeyAction: ((KeyAction) -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53, 49: onKeyAction?(.close)
        case 123:    onKeyAction?(.prev)
        case 124:    onKeyAction?(.next)
        case 29:     onKeyAction?(.fit)
        case 18:     onKeyAction?(.actual100)
        default:     super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == .command && ch == "c" { onKeyAction?(.copy); return true }
        if flags == .command && ch == "0" { onKeyAction?(.fit); return true }
        if flags == .command && ch == "1" { onKeyAction?(.actual100); return true }
        if flags.isEmpty && event.keyCode == 53 { onKeyAction?(.close); return true }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - 右侧参数检查器控件

/// 拼图工作室素材导入与高清拼图导出扩展
extension CollageStudioController {
    enum ExportAction { case copy, pin, save }

    /// 用系统快速查看看素材原图（多张时方向键翻页）
    func openSourcePreview(startIndex: Int) {
        quickLook.show(items.map { .init(title: $0.title, cgImage: $0.cgImage, scaleFactor: $0.scaleFactor) }, startIndex: startIndex)
    }

    /// 用系统快速查看看合成后的高清拼图（已标注时看标注后的版本）
    func openCollagePreview() {
        let refScale = items.last?.scaleFactor ?? 2.0
        if let edited = editedCollageOverride {
            quickLook.show([.init(title: L("已标注拼图预览"), cgImage: edited, scaleFactor: refScale)], startIndex: 0)
            return
        }
        let imgs = items.map(\.cgImage), opts = options
        guard !imgs.isEmpty else { return }
        Task { @MainActor [weak self] in
            let hd = await Task.detached(priority: .userInitiated) { ImageCollageStitcher.stitch(images: imgs, options: opts, maxRefSide: 2400) }.value
            guard let self, let hd else { return }
            self.quickLook.show([.init(title: L("%@拼图预览", opts.layout.title), cgImage: hd, scaleFactor: refScale)], startIndex: 0)
        }
    }

    func layoutTopBarMeta() {
        guard let tBar = topBarView else { return }
        let barH: CGFloat = 38, editing = inlineEditor.isActive
        titleLabel?.isHidden = editing
        metaPill?.isHidden = editing || (metaPill?.text.isEmpty ?? true)
        inlineEditor.topControlsView.isHidden = !editing
        inlineEditor.topControlsView.frame = NSRect(x: 74, y: 0, width: max(200, tBar.bounds.width - 74), height: barH)
        if !editing {
            let titleW = ceil(titleLabel?.intrinsicContentSize.width ?? 0) + 2
            if let tLbl = titleLabel {
                GeekTheme.placeCentered(tLbl, x: 78, width: titleW, centerY: barH * 0.5)
            }
            metaPill?.frame = NSRect(x: 78 + titleW + 8, y: GeekTheme.snap((barH - 20) * 0.5), width: metaPill?.fittingWidth() ?? 0, height: 20)
        }
        ResultWindowChrome.alignTrafficLights(in: window, barHeight: barH, customX: [14, 34, 54])
    }

    func applyTheme() {
        let glass = GeekTheme.usesGlassSurface
        window?.appearance = GeekTheme.windowAppearance
        window?.isOpaque = !glass
        window?.backgroundColor = glass ? .clear : GeekTheme.windowBg
        if let root = rootView {
            root.fillColor = glass ? nil : GeekTheme.windowBg
            MSnipGlassBackdropView.syncWindowBackdrop(in: root, active: glass)
            ResultWindowChrome.invalidateSubtree(root)
        }
        titleLabel?.textColor = GeekTheme.inkPrimary
        [layoutHeader, styleSection, labelsSection, exportSection].forEach { $0?.textColor = GeekTheme.inkPrimary }
        [alignLabel, aspectLabel, badgeLabel, watermarkLabel].forEach { $0?.textColor = GeekTheme.inkSecondary }
        exportCaption?.textColor = GeekTheme.inkMuted; quickFillRow?.needsDisplay = true; customFillBtn?.needsDisplay = true
        [rootView, topBarView, topBarDivider, metaPill, canvasView, stripDivider, div1, div2, div3, divExport].forEach { $0?.needsDisplay = true }
    }

    func syncControlsFromOptions() {
        if let lIdx = CollageLayoutMode.allCases.firstIndex(of: options.layout) { layoutSeg?.selectedIndex = lIdx }
        colsSeg?.selectedIndex = min(2, max(0, options.gridColumns - 2))
        gapRow?.intValue = options.gapPx; padRow?.intValue = options.padPx; radiusRow?.intValue = Int(options.cornerRadiusPx)
        shadowPill?.isOn = options.cardShadow
        alignSeg?.selectedIndex = options.scaleAlignment.rawValue; aspectSeg?.selectedIndex = options.aspectPreset.rawValue
        badgeSeg?.selectedIndex = options.badge.rawValue
        watermarkSeg?.selectedIndex = options.watermark.rawValue; watermarkField?.stringValue = options.watermarkText
        syncExportScaleControls()
        syncFillControls()
        syncPresetHighlight()
    }

    /// 色板高亮当前底色；色板里没有的颜色或渐变显示在「更多颜色」按钮上
    func syncFillControls() {
        let current = currentBackgroundSelection
        quickFillRow?.current = current
        let inQuick = current.map { sel in quickFillRow?.visibleFills.contains { $0.selection == sel } ?? false } ?? false
        customFillBtn?.custom = inQuick ? nil : current
    }

    func presentBgColorPopover() {
        guard let anchor = customFillBtn else { return }
        colorPopover.show(anchoredTo: anchor, options: options) { [weak self] sel in
            self?.applyBackgroundSelection(sel)
        }
    }

    /// 取色弹窗与快捷色板共用：把选中的底色写进拼图选项并重绘
    func applyBackgroundSelection(_ sel: CollageColorPickerPopover.Selection) {
        switch sel {
        case .transparent: options.background = .transparent; options.customBackgroundColor = nil
        case .gradient(let g): options.background = .gradient; options.gradientPreset = g; options.customBackgroundColor = nil
        case .solid(let rgb): options.background = .lightGray; options.customBackgroundColor = rgb
        }
        syncControlsFromOptions(); invalidateCollageEditsAndRender()
    }

    /// 当前底色对应的色板选项（任意自定义色在色板里没有对应项，就不高亮）
    var currentBackgroundSelection: CollageColorPickerPopover.Selection? {
        switch options.background {
        case .transparent: return .transparent
        case .gradient: return .gradient(options.gradientPreset)
        default: return options.effectiveSolidColor.map { .solid($0) }
        }
    }

    /// 导出缩放倍数：只影响导出的像素尺寸，不必重新合成预览，即时更新显示的尺寸并保存设置
    func setExportScale(_ scale: Double) {
        let clamped = min(CollageExportSizing.maxScale, max(CollageExportSizing.minScale, scale))
        options.exportScale = abs(clamped - 1) < 0.001 ? nil : clamped
        syncExportScaleControls(); refreshExportCaption(); onOptionsChanged?(options)
    }

    func syncExportScaleControls() {
        let scale = options.exportScale ?? 1
        exportScaleRow?.intValue = Int((scale * 100).rounded())
        exportQuickBar?.selectedIndex = CollageExportSizing.quickScales.firstIndex { abs($0 - scale) < 0.001 } ?? -1
    }

    /// 顶栏与「导出」分组都显示实际导出的像素尺寸（已按缩放倍数换算）
    func refreshExportCaption() {
        guard let raw = lastRawExportSize, !items.isEmpty else { exportCaption?.stringValue = ""; return }
        let out = CollageExportSizing.scaledSize(width: raw.width, height: raw.height, scale: options.exportScale)
        exportCaption?.stringValue = L("导出 %@ × %@ px", out.width, out.height)
        metaPill?.text = editedCollageOverride == nil ? L("%@ 张 · %@×%@", items.count, out.width, out.height)
            : L("%@ 张 · %@×%@ · 已标注", items.count, out.width, out.height)
        layoutTopBarMeta()
    }

    func resetCollageStyle() {
        options = CollageOptions(watermarkText: options.watermarkText)
        syncControlsFromOptions(); layoutUI(); invalidateCollageEditsAndRender()
    }

    func matchesPreset(_ p: (title: String, gap: Int, pad: Int, radius: Int)) -> Bool {
        p.gap == options.gapPx && p.pad == options.padPx && p.radius == Int(options.cornerRadiusPx)
    }

    func syncPresetHighlight() {
        let match = Self.presets.firstIndex(where: matchesPreset)
        presetBar?.selectedIndex = customSpacingExpanded ? Self.presets.count : (match ?? Self.presets.count)
    }

    func pickImageFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = false; panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK { appendImageURLs(panel.urls) }
    }

    @discardableResult
    func appendImageURLs(_ urls: [URL]) -> Int {
        var added = 0
        for u in urls where u.isFileURL {
            guard let cg = ImageOrientationLoader.loadOrientedCGImage(from: u) else { continue }
            items.append(makeSourceItem(title: u.lastPathComponent, cgImage: cg, scaleFactor: 2.0)); added += 1
        }
        if added > 0 { reloadFilmstrip(); invalidateCollageEditsAndRender() }
        return added
    }

    func appendDroppedCGImages(_ images: [CGImage]) {
        guard !images.isEmpty else { return }
        for cg in images { items.append(makeSourceItem(title: L("网页图片"), cgImage: cg, scaleFactor: 2.0)) }
        reloadFilmstrip(); invalidateCollageEditsAndRender()
    }

    func appendFromClipboard() {
        if let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty, appendImageURLs(urls) > 0 { return }
        guard let ns = ClipboardAndSave.readImageFromClipboard(), let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            ToastHUD.show(message: L("剪贴板暂无图片")); return
        }
        items.append(makeSourceItem(title: L("剪贴板图片"), cgImage: cg, scaleFactor: 2.0))
        reloadFilmstrip(); invalidateCollageEditsAndRender()
    }

    func clearAllItems() {
        guard !items.isEmpty else { return }
        if items.count >= 2 || editedCollageOverride != nil {
            let alert = NSAlert()
            alert.messageText = L("清空当前全部 %@ 张素材？", items.count)
            alert.informativeText = editedCollageOverride != nil ? L("已完成的拼图标注也将一并清除。") : L("清空后可重新拖入图片或从最近截图添加。")
            alert.addButton(withTitle: L("清空")); alert.addButton(withTitle: L("取消"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        items.removeAll(); clearDiscardedBackup(); reloadFilmstrip(); resetCollageEdits(); schedulePreviewRender()
    }

    func showRecentCapturesPicker() {
        guard let ring = historyRingProvider?(), let anchor = addRecentBtn else { return }
        let menu = NSMenu(); let tf = DateFormatter(); tf.dateFormat = "HH:mm:ss"
        if ring.originalEntries.isEmpty {
            let empty = NSMenuItem(title: L("暂无最近截图"), action: nil, keyEquivalent: ""); empty.isEnabled = false; menu.addItem(empty)
        } else {
            for (idx, e) in ring.originalEntries.prefix(10).enumerated() {
                let it = NSMenuItem(title: "\(tf.string(from: e.createdAt)) · \(e.pixelWidth)×\(e.pixelHeight)", action: #selector(pickRecentItem(_:)), keyEquivalent: "")
                it.tag = idx; it.target = self; it.setVisibleImage(ring.menuThumbnail(for: e)); menu.addItem(it)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 2), in: anchor)
    }

    @objc func pickRecentItem(_ sender: NSMenuItem) {
        guard let ring = historyRingProvider?(), ring.originalEntries.indices.contains(sender.tag) else { return }
        let e = ring.originalEntries[sender.tag]
        guard let cg = ring.loadCGImage(for: e) else { return }
        let tf = DateFormatter(); tf.dateFormat = "HH:mm:ss"
        items.append(makeSourceItem(title: L("截图 %@", tf.string(from: e.createdAt)), cgImage: cg, scaleFactor: e.scaleFactor))
        reloadFilmstrip(); invalidateCollageEditsAndRender()
    }

    func exportCollage(action: ExportAction) {
        let refScale = items.last?.scaleFactor ?? 2.0
        if let edited = editedCollageOverride { deliverStitchedExport(edited, scale: refScale, action: action); return }
        let imgs = items.map(\.cgImage), opts = options
        guard !imgs.isEmpty else { return }
        Task { @MainActor [weak self] in
            let hd = await Task.detached(priority: .userInitiated) { ImageCollageStitcher.stitch(images: imgs, options: opts, maxRefSide: 2400) }.value
            guard let self, let hd else { ToastHUD.show(message: L("拼图合成失败")); return }
            self.deliverStitchedExport(hd, scale: refScale, action: action)
        }
    }

    func deliverStitchedExport(_ hd: CGImage, scale: CGFloat, action: ExportAction) {
        let factor = options.exportScale
        let fitted = CollageExportSizing.scaledSize(width: hd.width, height: hd.height, scale: factor)
        guard fitted.width != hd.width || fitted.height != hd.height else { deliverSizedExport(hd, scale: scale, action: action); return }
        Task { @MainActor [weak self] in
            let out = await Task.detached(priority: .userInitiated) { CollageExportSizing.resized(hd, scale: factor) }.value
            self?.deliverSizedExport(out, scale: scale, action: action)
        }
    }

    private func deliverSizedExport(_ hd: CGImage, scale: CGFloat, action: ExportAction) {
        switch action {
        case .copy: onCopyCollage?(hd, scale)
        case .pin:  window?.close(); onPinCollage?(hd, scale)
        case .save: onSaveCollage?(hd, scale)
        }
    }

    func makeSourceItem(title: String, cgImage: CGImage, scaleFactor: CGFloat) -> CollageSourceItem {
        let thumb = ImageOrientationLoader.makeThumbnailNSImage(from: cgImage, maxPixelSize: 240)
        return CollageSourceItem(title: title, cgImage: cgImage, scaleFactor: scaleFactor, thumbnail: thumb)
    }

    func schedulePreviewRender() {
        renderSeq &+= 1
        onOptionsChanged?(options)
        canvasView?.showsCheckerboard = (options.background == .transparent)
        if let edited = editedCollageOverride {
            hasPendingPreviewRender = false
            canvasView?.previewImage = edited
            lastRawExportSize = (edited.width, edited.height); refreshExportCaption()
            layoutTopBarMeta(); return
        }
        if items.isEmpty {
            hasPendingPreviewRender = false
            canvasView?.previewImage = nil; metaPill?.text = ""; lastRawExportSize = nil; exportCaption?.stringValue = ""; layoutTopBarMeta(); return
        }
        if isRenderingPreview { hasPendingPreviewRender = true; return }
        runNextCoalescedPreviewRender()
    }

    /// 单飞合并渲染：滑条或 2D 色盘高频拖动时最多保持 1 个后台 CGContext 合成在途，消除并发内存峰值
    private func runNextCoalescedPreviewRender() {
        hasPendingPreviewRender = false
        let seq = renderSeq, imgs = items.map(\.cgImage), opts = options
        guard !imgs.isEmpty, editedCollageOverride == nil else {
            isRenderingPreview = false; return
        }
        isRenderingPreview = true
        Task { @MainActor [weak self] in
            let preview = await Task.detached(priority: .userInitiated) {
                ImageCollageStitcher.stitch(images: imgs, options: opts, maxRefSide: 1440)
            }.value
            guard let self else { return }
            if self.renderSeq == seq {
                self.canvasView?.previewImage = preview
                self.lastRawExportSize = ImageCollageStitcher.estimatedCanvasSize(images: imgs, options: opts, maxRefSide: 2400)
                self.refreshExportCaption()
            }
            if self.hasPendingPreviewRender {
                self.runNextCoalescedPreviewRender()
            } else {
                self.isRenderingPreview = false
            }
        }
    }
}

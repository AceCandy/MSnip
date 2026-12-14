import AppKit
import Foundation
import MSnipCore

/// 完全穿透鼠标事件的占位文本标签（避免空输入框第一行点击被占位文本拦截为窗口拖动）
final class PassThroughLabel: NSTextField {
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 穿透鼠标事件的图标视图（让并行卡片标题栏整体作为折叠点击热区）
private final class PassThroughImageView: NSImageView {
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 可选透传滚轮事件的滚动容器：多引擎并行卡片启用透传后不拦截滚轮/触控板手势，全部交由外层单一主滚动条顺滑滚动
final class PassThroughScrollView: NSScrollView {
    var forwardsScrollWheelToParent = false

    override func scrollWheel(with event: NSEvent) {
        if forwardsScrollWheelToParent {
            nextResponder?.scrollWheel(with: event)
            return
        }
        super.scrollWheel(with: event)
    }
}

/// 译文卡片内嵌文本视图：点击聚焦时同步选中当前引擎卡，手动编辑行数变化时通知外层重算卡片高度
final class ResultCardTextView: NSTextView {
    var onFocused: (() -> Void)?
    var onContentChanged: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocused?() }
        return ok
    }

    override func didChangeText() {
        super.didChangeText()
        onContentChanged?()
    }
}

/// 文本编辑卡片容器：禁止卡片内部误触窗口拖动，点击正文区域任意空白或边距均立即聚焦输入框
final class TextCardView: NSView {
    weak var targetTextView: NSTextView?
    var bodyMaxY: CGFloat = 0 { didSet { window?.invalidateCursorRects(for: self) } }
    var onBodyActivated: (() -> Void)?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(cornerRadius: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard bodyMaxY > 0 else { return }
        addCursorRect(NSRect(x: 0, y: 0, width: bounds.width, height: bodyMaxY), cursor: .iBeam)
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if pt.y <= bodyMaxY, let tv = targetTextView {
            onBodyActivated?()
            window?.makeFirstResponder(tv)
            let end = (tv.string as NSString).length
            tv.setSelectedRange(NSRange(location: end, length: 0))
            return
        }
        super.mouseDown(with: event)
    }
}

/// 顶栏内嵌超紧凑四态任务模式分段条（翻译 / 润色 / 纠错 / 解释），按各文字实测宽度自适应分槽，0 垂直高度增量
final class TextTranslateModeBar: NSView {
    var selectedMode: TranslationTaskMode = .translate { didSet { needsDisplay = true } }
    var onSelectMode: ((TranslationTaskMode) -> Void)?

    private var hoveredIndex: Int? { didSet { needsDisplay = true } }
    private var slotRects: [CGRect] = []
    private let modes = TranslationTaskMode.allCases

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override var intrinsicContentSize: NSSize {
        let font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        let total = modes.reduce(CGFloat(4)) { acc, mode in
            acc + ceil(GeekTheme.measureTextWidth(mode.title, font: font)) + 14
        }
        return NSSize(width: total, height: 20)
    }

    override func layout() {
        super.layout()
        recomputeSlots()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        hoveredIndex = nil
        FloatingTooltipHUD.hide(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        recomputeSlots()
        let pt = convert(event.locationInWindow, from: nil)
        if let idx = slotRects.firstIndex(where: { $0.contains(pt) }), modes.indices.contains(idx) {
            let next = modes[idx]
            if next != selectedMode {
                selectedMode = next
                onSelectMode?(next)
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { hoveredIndex = nil; FloatingTooltipHUD.hide(for: self) }
    }

    private func updateHover(at pt: NSPoint) {
        recomputeSlots()
        let next = slotRects.firstIndex(where: { $0.contains(pt) })
        hoveredIndex = next
        if let idx = next, modes.indices.contains(idx) {
            FloatingTooltipHUD.show(modes[idx].toolTip, anchorRectInView: slotRects[idx], of: self)
        } else {
            FloatingTooltipHUD.hide(for: self)
        }
    }

    private func recomputeSlots() {
        let font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        let rawWidths = modes.map { ceil(GeekTheme.measureTextWidth($0.title, font: font)) + 14 }
        let rawSum = max(1, rawWidths.reduce(0, +))
        let avail = max(40, bounds.width - 4)
        var x: CGFloat = 2
        var rects: [CGRect] = []
        for (i, rw) in rawWidths.enumerated() {
            let w = (i == rawWidths.count - 1) ? max(16, bounds.width - 2 - x) : round(avail * (rw / rawSum))
            rects.append(CGRect(x: x, y: 2, width: w, height: max(12, bounds.height - 4)))
            x += w
        }
        slotRects = rects
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if slotRects.count != modes.count { recomputeSlots() }
        let outer = bounds.insetBy(dx: 0.5, dy: 0.5)
        let outerPath = CGPath(roundedRect: outer, cornerWidth: 5.5, cornerHeight: 5.5, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(ResultTheme.subtleFill.cgColor)
        ctx.addPath(outerPath); ctx.fillPath()
        ctx.setStrokeColor(ResultTheme.borderHairline.cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(outerPath); ctx.strokePath()

        for (i, mode) in modes.enumerated() {
            let rect = slotRects[i]
            let active = (mode == selectedMode)
            if active {
                let pill = CGPath(roundedRect: rect, cornerWidth: 4.0, cornerHeight: 4.0, transform: nil)
                ctx.setFillColor(ResultTheme.cardSolid.cgColor)
                ctx.addPath(pill); ctx.fillPath()
                ctx.setStrokeColor(ResultTheme.borderStrong.cgColor)
                ctx.setLineWidth(0.75)
                ctx.addPath(pill); ctx.strokePath()
            } else if hoveredIndex == i {
                let pill = CGPath(roundedRect: rect, cornerWidth: 4.0, cornerHeight: 4.0, transform: nil)
                ctx.setFillColor(ResultTheme.activeSoftFill.withAlphaComponent(0.35).cgColor)
                ctx.addPath(pill); ctx.fillPath()
            }
            GeekTheme.drawText(
                mode.title,
                in: rect.insetBy(dx: 2, dy: 0),
                font: .systemFont(ofSize: 10.5, weight: active ? .semibold : .medium),
                color: active ? ResultTheme.accent : ResultTheme.inkSecondary,
                align: .center
            )
        }
        ctx.restoreGState()
    }
}

/// 零依赖 macOS 系统内建词典释义卡片（单词/短语毫秒展示音标与简明释义，支持一键发音与收起）
@MainActor
final class DictionaryCardView: NSView {
    var onSpeak: ((String) -> Void)?
    var onDismiss: (() -> Void)?

    private var currentEntry: SystemDictionaryEntry?
    private let divider = NSView()
    private let headwordLabel: NSTextField
    private let phoneticLabel: NSTextField
    private let speakBtn: OCRPillButton
    private let dismissBtn: OCRPillButton
    private let scrollView: NSScrollView
    private let textView: NSTextView

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        headwordLabel = ResultWindowChrome.makeLabel("", size: 11, weight: .semibold, color: ResultTheme.inkPrimary)
        headwordLabel.lineBreakMode = .byTruncatingTail
        phoneticLabel = ResultWindowChrome.makeLabel("", size: 10.5, weight: .regular, color: ResultTheme.accent)
        phoneticLabel.lineBreakMode = .byTruncatingTail
        speakBtn = OCRPillButton(title: "", symbol: "speaker.wave.2", height: 18)
        dismissBtn = OCRPillButton(title: "", symbol: "xmark", height: 18)

        let (sc, tv) = Self.makeReadOnlyEditor()
        scrollView = sc
        textView = tv
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0

        divider.wantsLayer = true
        addSubview(divider)
        addSubview(headwordLabel)
        addSubview(phoneticLabel)

        speakBtn.toolTip = L("朗读词条发音")
        speakBtn.setAccessibilityLabel(L("朗读词条发音"))
        speakBtn.onClick = { [weak self] in
            if let word = self?.currentEntry?.headword { self?.onSpeak?(word) }
        }
        addSubview(speakBtn)

        dismissBtn.toolTip = L("收起词典卡片")
        dismissBtn.setAccessibilityLabel(L("收起词典卡片"))
        dismissBtn.onClick = { [weak self] in self?.onDismiss?() }
        addSubview(dismissBtn)
        addSubview(scrollView)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    func configure(entry: SystemDictionaryEntry) {
        currentEntry = entry
        headwordLabel.stringValue = entry.headword
        phoneticLabel.stringValue = entry.phonetic ?? ""
        textView.string = entry.definition
        layoutCard()
    }

    func setSpeaking(_ active: Bool) {
        speakBtn.isToggledOn = active
        speakBtn.symbolName = active ? "stop.circle" : "speaker.wave.2"
    }

    func applyTheme(dark: Bool) {
        ResultWindowChrome.styleCardLayer(self, dark: dark)
        divider.layer?.backgroundColor = ResultTheme.cgColor(ResultTheme.borderHairline, dark: dark)
    }

    func measuredTextHeight(forCardWidth width: CGFloat) -> CGFloat {
        TextCardMetrics.measureTextViewHeight(textView, forCardWidth: width, fallbackFontSize: 12, fallbackLineSpacing: 3.5)
    }

    func layoutCard() {
        let W = bounds.width, H = bounds.height
        let hdrH: CGFloat = 24
        let hdrY = H - hdrH
        divider.frame = NSRect(x: 0, y: hdrY, width: W, height: 1)

        let btnY = round(hdrY + (hdrH - 18) * 0.5)
        dismissBtn.frame = NSRect(x: W - 5 - 18, y: btnY, width: 18, height: 18)
        speakBtn.frame = NSRect(x: dismissBtn.frame.minX - 3 - 18, y: btnY, width: 18, height: 18)
        let rightLimit = speakBtn.frame.minX - 6

        headwordLabel.sizeToFit()
        let hwW = min(headwordLabel.frame.width + 2, max(40, rightLimit - 12))
        ResultWindowChrome.placeCenteredNonFlipped(headwordLabel, x: 12, width: hwW, centerY: hdrY + hdrH * 0.5)

        phoneticLabel.sizeToFit()
        let phX = headwordLabel.frame.maxX + 6
        let phW = max(0, min(phoneticLabel.frame.width + 2, rightLimit - phX))
        ResultWindowChrome.placeCenteredNonFlipped(phoneticLabel, x: phX, width: phW, centerY: hdrY + hdrH * 0.5)

        scrollView.frame = NSRect(x: 4, y: 2, width: max(20, W - 8), height: max(24, hdrY - 3))
        TextCardMetrics.syncTextViewBounds(textView, in: scrollView)
    }

    private static func makeReadOnlyEditor() -> (NSScrollView, NSTextView) {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 60))
        scroll.drawsBackground = false; scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true; scroll.scrollerStyle = .overlay; scroll.horizontalScrollElasticity = .none
        let tv = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        tv.minSize = NSSize(width: 0, height: 24)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true; tv.isHorizontallyResizable = false; tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true; tv.textContainer?.lineFragmentPadding = 5; tv.drawsBackground = false
        tv.isEditable = false; tv.isSelectable = true; tv.isRichText = false
        tv.font = .systemFont(ofSize: 12); tv.textColor = ResultTheme.inkSecondary
        tv.textContainerInset = NSSize(width: 3, height: 6)
        let para = NSMutableParagraphStyle(); para.lineSpacing = 3.5; tv.defaultParagraphStyle = para
        scroll.documentView = tv
        return (scroll, tv)
    }
}

/// 单引擎与多引擎并行对照共用的译文卡片（单引擎卡内单滚；多引擎按真实高度完整展开且透传滚轮给外层统一滚动，点击标题栏可折叠）
@MainActor
final class TranslationResultCardView: NSView, NSViewToolTipOwner {
    let cardKey: String
    let profileID: UUID?
    var isParallelCard: Bool
    var isSelectedCard: Bool = false { didSet { applyTheme(dark: ResultWindowChrome.prefersDarkAppearance) } }
    var isCollapsed: Bool = false { didSet { syncCollapseVisualState() } }
    /// 这张卡片显示的是完整译文（不是占位、流式中途或错误信息）；只有这时才能复制或回填
    var hasFinishedResult = false

    var onSelectCard: (() -> Void)?
    var onToggleCollapse: (() -> Void)?
    var onContentHeightChanged: (() -> Void)?
    var onSpeak: ((String) -> Void)?
    var onCopy: ((String) -> Void)?
    var onRetranslate: (() -> Void)?

    private let divider = NSView()
    private let collapseChevron = PassThroughImageView()
    private var headerClickRect: NSRect = .zero
    private var headerToolTipTag: NSView.ToolTipTag?
    let titleLabel: NSTextField
    let badgeLabel: NSTextField
    private let speakBtn: OCRPillButton
    private let copyBtn: OCRPillButton
    private let retranslateBtn: OCRPillButton
    let scrollView: PassThroughScrollView
    let textView: ResultCardTextView

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(cardKey: String, profileID: UUID?, title: String, isParallel: Bool, fontSize: CGFloat) {
        self.cardKey = cardKey
        self.profileID = profileID
        self.isParallelCard = isParallel

        titleLabel = Self.makeHeaderLabel(title, size: 10.5, weight: .semibold, color: ResultTheme.accent)
        badgeLabel = Self.makeHeaderLabel("", size: 10, weight: .medium, color: ResultTheme.inkMuted)

        speakBtn = OCRPillButton(title: "", symbol: "speaker.wave.2", height: 18)
        copyBtn = OCRPillButton(title: "", symbol: "doc.on.doc", height: 18)
        retranslateBtn = OCRPillButton(title: "", symbol: "arrow.clockwise", height: 18)

        let scroll = PassThroughScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 80))
        scroll.drawsBackground = false; scroll.borderType = .noBorder
        scroll.hasVerticalScroller = !isParallel
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true; scroll.scrollerStyle = .overlay
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = isParallel ? .none : .automatic
        scroll.forwardsScrollWheelToParent = isParallel

        let tv = ResultCardTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        tv.minSize = NSSize(width: 0, height: isParallel ? 28 : 40)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true; tv.isHorizontallyResizable = false; tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true; tv.textContainer?.lineFragmentPadding = 5; tv.drawsBackground = false
        tv.isEditable = true; tv.isSelectable = true; tv.isRichText = false; tv.allowsUndo = true
        tv.font = .systemFont(ofSize: fontSize); tv.textColor = ResultTheme.inkTrans
        tv.insertionPointColor = ResultTheme.accent
        tv.textContainerInset = NSSize(width: 3, height: isParallel ? 6 : 7)
        let para = NSMutableParagraphStyle(); para.lineSpacing = 4.0; tv.defaultParagraphStyle = para
        tv.typingAttributes = [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: ResultTheme.inkTrans, .paragraphStyle: para]
        scroll.documentView = tv

        scrollView = scroll
        textView = tv
        super.init(frame: .zero)

        tv.onFocused = { [weak self] in self?.onSelectCard?() }
        tv.onContentChanged = { [weak self] in
            guard let self, self.isParallelCard else { return }
            self.onContentHeightChanged?()
        }

        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0

        divider.wantsLayer = true
        addSubview(divider)

        collapseChevron.imageScaling = .scaleProportionallyDown
        collapseChevron.isHidden = !isParallel
        addSubview(collapseChevron)
        addSubview(titleLabel)
        addSubview(badgeLabel)

        speakBtn.toolTip = L("朗读译文")
        speakBtn.setAccessibilityLabel(L("朗读译文"))
        speakBtn.onClick = { [weak self] in
            guard let self else { return }
            self.onSpeak?(self.textView.string)
        }
        addSubview(speakBtn)

        copyBtn.toolTip = L("复制此条译文")
        copyBtn.setAccessibilityLabel(L("复制此条译文"))
        copyBtn.onClick = { [weak self] in
            guard let self else { return }
            self.onCopy?(self.textView.string)
        }
        addSubview(copyBtn)

        retranslateBtn.toolTip = L("重新请求此引擎")
        retranslateBtn.setAccessibilityLabel(L("重新请求此引擎"))
        retranslateBtn.onClick = { [weak self] in self?.onRetranslate?() }
        retranslateBtn.isHidden = !isParallel
        addSubview(retranslateBtn)

        addSubview(scrollView)
        syncCollapseVisualState()
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    private static func makeHeaderLabel(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> PassThroughLabel {
        let lbl = PassThroughLabel(labelWithString: text)
        lbl.font = .systemFont(ofSize: size, weight: weight)
        lbl.textColor = color
        lbl.lineBreakMode = .byTruncatingTail
        return lbl
    }

    private func syncCollapseVisualState() {
        let symbol = isCollapsed ? "chevron.right" : "chevron.down"
        let cfg = NSImage.SymbolConfiguration(pointSize: 9.0, weight: .semibold)
        collapseChevron.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        collapseChevron.contentTintColor = ResultTheme.inkMuted
        divider.isHidden = isParallelCard && isCollapsed
        scrollView.isHidden = isParallelCard && isCollapsed
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isParallelCard, headerClickRect.width > 1, headerClickRect.height > 1 {
            addCursorRect(headerClickRect, cursor: .pointingHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if isParallelCard, headerClickRect.contains(pt) {
            isCollapsed.toggle()
            if !isCollapsed { onSelectCard?() }
            onToggleCollapse?()
            return
        }
        onSelectCard?()
        if !isCollapsed, pt.y <= bounds.height - 24 {
            window?.makeFirstResponder(textView)
        }
        super.mouseDown(with: event)
    }

    func setSpeaking(_ active: Bool) {
        speakBtn.isToggledOn = active
        speakBtn.symbolName = active ? "stop.circle" : "speaker.wave.2"
    }

    func applyFontSize(_ size: CGFloat) {
        let font = NSFont.systemFont(ofSize: size)
        textView.font = font
        if let para = textView.defaultParagraphStyle {
            textView.typingAttributes = [.font: font, .foregroundColor: ResultTheme.inkTrans, .paragraphStyle: para]
        }
    }

    func applyTheme(dark: Bool) {
        layer?.backgroundColor = ResultTheme.cgColor(ResultTheme.transWellFill, dark: dark)
        let border = (isParallelCard && isSelectedCard) ? ResultTheme.accent.withAlphaComponent(0.55) : ResultTheme.borderHairline
        layer?.borderColor = ResultTheme.cgColor(border, dark: dark)
        divider.layer?.backgroundColor = ResultTheme.cgColor(ResultTheme.borderHairline, dark: dark)
        collapseChevron.contentTintColor = ResultTheme.inkMuted
    }

    func measuredTextHeight(forCardWidth width: CGFloat) -> CGFloat {
        TextCardMetrics.measureTextViewHeight(
            textView,
            forCardWidth: width,
            fallbackFontSize: textView.font?.pointSize ?? 13.5,
            fallbackLineSpacing: 4.0
        )
    }

    func layoutCard() {
        let W = bounds.width, H = bounds.height
        let collapsed = isParallelCard && isCollapsed
        let hdrH: CGFloat = collapsed ? H : 24
        let hdrY: CGFloat = collapsed ? 0 : (H - hdrH)
        let hdrCenterY = hdrY + hdrH * 0.5
        divider.isHidden = collapsed
        divider.frame = NSRect(x: 0, y: hdrY, width: W, height: 1)

        var rightX = W - 5
        let btnY = round(hdrY + (hdrH - 18) * 0.5)
        let btns: [OCRPillButton] = retranslateBtn.isHidden ? [copyBtn, speakBtn] : [retranslateBtn, copyBtn, speakBtn]
        for b in btns {
            rightX -= 18
            b.frame = NSRect(x: rightX, y: btnY, width: 18, height: 18)
            rightX -= 3
        }
        let rightLimit = rightX - 3

        let titleX: CGFloat
        if isParallelCard {
            collapseChevron.isHidden = false
            collapseChevron.frame = NSRect(x: 8, y: round(hdrCenterY - 5), width: 10, height: 10)
            titleX = 21
        } else {
            collapseChevron.isHidden = true
            titleX = 12
        }

        titleLabel.sizeToFit()
        let titleW = min(titleLabel.frame.width + 2, max(36, rightLimit - titleX))
        ResultWindowChrome.placeCenteredNonFlipped(titleLabel, x: titleX, width: titleW, centerY: hdrCenterY)

        badgeLabel.sizeToFit()
        let bx = titleLabel.frame.maxX + 6
        let bw = max(0, min(badgeLabel.frame.width + 2, rightLimit - bx))
        ResultWindowChrome.placeCenteredNonFlipped(badgeLabel, x: bx, width: bw, centerY: hdrCenterY)

        let nextHeaderRect = isParallelCard ? NSRect(x: 0, y: hdrY, width: max(0, rightLimit), height: hdrH) : .zero
        if nextHeaderRect != headerClickRect {
            headerClickRect = nextHeaderRect
            if let oldTag = headerToolTipTag { removeToolTip(oldTag); headerToolTipTag = nil }
            if isParallelCard, headerClickRect.width > 1, headerClickRect.height > 1 {
                headerToolTipTag = addToolTip(headerClickRect, owner: self, userData: nil)
            }
            window?.invalidateCursorRects(for: self)
        }

        scrollView.isHidden = collapsed
        if !collapsed {
            scrollView.frame = NSRect(x: 4, y: 2, width: max(20, W - 8), height: max(28, hdrY - 3))
            TextCardMetrics.syncTextViewBounds(textView, in: scrollView)
            if isParallelCard, scrollView.contentView.bounds.origin != .zero {
                scrollView.contentView.scroll(to: .zero)
            }
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        isCollapsed ? L("点击展开此引擎译文") : L("点击折叠此引擎译文")
    }
}

/// 文本卡片高度测算与滚动边界同步工具（优先使用 `NSTextView` 实际排版高度，与真实行宽和行距严丝合缝）
@MainActor
enum TextCardMetrics {
    static func syncTextViewBounds(_ tv: NSTextView, in scroll: NSScrollView) {
        let cs = scroll.contentSize
        tv.minSize = NSSize(width: 0, height: max(28, cs.height))
        var frame = tv.frame
        frame.size.width = cs.width
        if frame.size.height < cs.height { frame.size.height = cs.height }
        tv.frame = frame
    }

    static func measureTextViewHeight(
        _ tv: NSTextView,
        forCardWidth cardWidth: CGFloat,
        fallbackFontSize: CGFloat = 13.5,
        fallbackLineSpacing: CGFloat = 4.0
    ) -> CGFloat {
        let raw = tv.string
        guard !raw.isEmpty, !raw.allSatisfy(\.isWhitespace) else { return 24 }
        let scrollW = max(20, cardWidth - 8)
        let containerW = max(80, scrollW - tv.textContainerInset.width * 2)
        guard let lm = tv.layoutManager, let tc = tv.textContainer else {
            return measureTextHeight(
                tv.string,
                font: tv.font ?? .systemFont(ofSize: fallbackFontSize),
                lineSpacing: fallbackLineSpacing,
                width: max(80, containerW - tcPadding(tv))
            )
        }
        if abs(tc.containerSize.width - containerW) > 0.5 {
            tc.containerSize = NSSize(width: containerW, height: CGFloat.greatestFiniteMagnitude)
        }
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc)
        let extra = lm.extraLineFragmentRect
        let textH = max(used.height, extra.height > 0 ? extra.maxY : 0)
        return max(24, ceil(textH) + 4)
    }

    private static func tcPadding(_ tv: NSTextView) -> CGFloat {
        (tv.textContainer?.lineFragmentPadding ?? 5) * 2
    }

    static func measureTextHeight(_ text: String, font: NSFont, lineSpacing: CGFloat, width: CGFloat) -> CGFloat {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 24 }
        let para = NSMutableParagraphStyle()
        para.lineSpacing = lineSpacing
        let attr = NSAttributedString(string: trimmed, attributes: [.font: font, .paragraphStyle: para])
        let rect = attr.boundingRect(
            with: NSSize(width: max(80, width), height: 4000),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        return max(24, ceil(rect.height) + 4)
    }
}

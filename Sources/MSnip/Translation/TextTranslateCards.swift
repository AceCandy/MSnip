import AppKit
import Foundation
import MSnipCore

/// 完全穿透鼠标事件的占位文本标签（避免空输入框第一行点击被占位文本拦截为窗口拖动）
final class PassThroughLabel: NSTextField {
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

/// 顶栏保留分段胶囊。带标签的润色风格直接画在引擎底板上，标签和分隔线不参与选项命中。
final class TextTranslateSegmentBar: GeekSegmentedView {
    struct Option {
        let title: String
        let toolTip: String
    }

    private let titles: [String]
    private let toolTips: [String]
    override var segmentTitles: [String] { titles }
    override var selectedIndex: Int { didSet { if oldValue != selectedIndex { needsDisplay = true } } }
    private let inlineLabel: String?
    private let labelWidth: CGFloat
    private let optionWidths: [CGFloat]
    private let optionsWidth: CGFloat
    private var dividerWidth: CGFloat { inlineLabel == nil ? 0 : 10 }
    private let barHeight: CGFloat
    private var slotSize: NSSize = .zero
    private var slots: [CGRect] = []

    private var hoveredIndex: Int? { didSet { if oldValue != hoveredIndex { needsDisplay = true } } }
    private var optionsRect: CGRect {
        CGRect(x: labelWidth, y: 0, width: max(0, bounds.width - labelWidth - dividerWidth), height: bounds.height)
    }

    override var isFlipped: Bool { true }
    override var focusRingMaskBounds: NSRect { optionsRect }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(optionsRect, cursor: .pointingHand) }

    init(options: [Option], height: CGFloat = 20, inlineLabel: String? = nil) {
        titles = options.map(\.title)
        toolTips = options.map(\.toolTip)
        self.barHeight = height
        self.inlineLabel = inlineLabel
        labelWidth = inlineLabel.map { max(40, ceil(GeekTheme.measureTextWidth($0, font: .systemFont(ofSize: 10.5))) + 14) } ?? 0
        let font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        optionWidths = options.map { ceil(GeekTheme.measureTextWidth($0.title, font: font)) + 14 }
        optionsWidth = optionWidths.reduce(0, +)
        super.init(selectedIndex: 0)
        setAccessibilityLabel(inlineLabel ?? L("文本翻译"))
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let width = inlineLabel == nil ? optionsWidth + 4 : max(124, optionsWidth + 4)
        return NSSize(width: labelWidth + width + dividerWidth, height: barHeight)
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

    override func viewDidHide() {
        super.viewDidHide()
        hoveredIndex = nil
        FloatingTooltipHUD.hide(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        let pt = convert(event.locationInWindow, from: nil)
        if let idx = segmentRects().firstIndex(where: { $0.contains(pt) }) { selectSegment(idx) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { hoveredIndex = nil; FloatingTooltipHUD.hide(for: self) }
    }

    private func updateHover(at pt: NSPoint) {
        let slots = segmentRects()
        hoveredIndex = slots.firstIndex(where: { $0.contains(pt) })
        if let idx = hoveredIndex {
            FloatingTooltipHUD.show(toolTips[idx], anchorRectInView: slots[idx], of: self)
        } else {
            FloatingTooltipHUD.hide(for: self)
        }
    }

    override func segmentRects() -> [CGRect] {
        // 标题在创建后不变。尺寸没变时，悬停、绘制与旁白直接复用同一组位置。
        if slotSize == bounds.size { return slots }
        slotSize = bounds.size
        let area = optionsRect
        let avail = max(0, area.width - 4)
        var x = area.minX + 2
        slots.removeAll(keepingCapacity: true)
        for (i, rw) in optionWidths.enumerated() {
            let w = (i == optionWidths.count - 1) ? max(0, area.maxX - 2 - x) : round(avail * (rw / optionsWidth))
            slots.append(CGRect(x: x, y: 2, width: w, height: max(0, bounds.height - 4)))
            x += w
        }
        return slots
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        if let inlineLabel {
            GeekTheme.drawText(inlineLabel, in: CGRect(x: 11, y: 0, width: labelWidth - 14, height: bounds.height),
                               font: .systemFont(ofSize: 10.5), color: ResultTheme.inkMuted.withAlphaComponent(0.94), align: .center)
            ctx.setFillColor(ResultTheme.borderStrong.cgColor)
            ctx.fill(CGRect(x: bounds.maxX - 3, y: bounds.midY - 6, width: 1, height: 12))
        } else {
            ctx.drawRoundedRect(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 5.5, fill: ResultTheme.subtleFill.cgColor, stroke: ResultTheme.borderHairline.cgColor)
        }

        for (i, rect) in segmentRects().enumerated() {
            let active = (i == selectedIndex)
            if inlineLabel != nil && (active || hoveredIndex == i) {
                let fill = active ? ResultTheme.accent.withAlphaComponent(0.12) : ResultTheme.inkPrimary.withAlphaComponent(0.06)
                ctx.fillRoundedRect(rect, radius: 5, color: fill.cgColor)
            } else if active {
                ctx.drawRoundedRect(rect, radius: 4.0, fill: ResultTheme.cardSolid.cgColor, stroke: ResultTheme.borderStrong.cgColor, lineWidth: 0.75)
            } else if hoveredIndex == i {
                ctx.fillRoundedRect(rect, radius: 4.0, color: ResultTheme.activeSoftFill.withAlphaComponent(0.35).cgColor)
            }
            GeekTheme.drawText(
                titles[i],
                in: rect.insetBy(dx: 2, dy: 0),
                font: .systemFont(ofSize: 10.5, weight: active ? .semibold : .medium),
                color: active ? ResultTheme.accent : ResultTheme.inkSecondary,
                align: .center
            )
        }
        ctx.restoreGState()
    }
}

/// 将 `ResultMarkdownParser` 解析结果渲染为适配明暗主题的原生 `NSAttributedString`
@MainActor
enum ResultMarkdownRenderer {
    static func render(_ raw: String, fontSize: CGFloat) -> NSAttributedString {
        guard !raw.isEmpty else { return NSAttributedString() }
        let lines = ResultMarkdownParser.parse(raw)
        let out = NSMutableAttributedString()
        let baseFont = NSFont.systemFont(ofSize: fontSize)
        let boldFont = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let headFont = NSFont.systemFont(ofSize: fontSize + 0.5, weight: .semibold)
        let codeFont = NSFont.monospacedSystemFont(ofSize: max(11, fontSize - 0.8), weight: .medium)
        let blockCodeFont = NSFont.monospacedSystemFont(ofSize: max(11, fontSize - 1.0), weight: .regular)
        let textCol = ResultTheme.text
        let strongCol = ResultTheme.inkPrimary
        let accentCol = ResultTheme.accent
        let codeBg = ResultTheme.subtleFill

        func paraStyle(lineSpacing: CGFloat = 4.0, before: CGFloat = 0, after: CGFloat = 2.5, firstIndent: CGFloat = 0, headIndent: CGFloat = 0) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.lineSpacing = lineSpacing; p.paragraphSpacingBefore = before; p.paragraphSpacing = after
            p.firstLineHeadIndent = firstIndent; p.headIndent = headIndent
            return p
        }

        func appendSpans(_ spans: [ResultMarkdownParser.Span], defaultFont: NSFont, defaultColor: NSColor, para: NSParagraphStyle) {
            for span in spans {
                var attrs: [NSAttributedString.Key: Any] = [.paragraphStyle: para]
                switch span.kind {
                case .plain:
                    attrs[.font] = defaultFont; attrs[.foregroundColor] = defaultColor
                case .bold:
                    attrs[.font] = boldFont; attrs[.foregroundColor] = strongCol
                case .inlineCode:
                    attrs[.font] = codeFont; attrs[.foregroundColor] = accentCol; attrs[.backgroundColor] = codeBg
                }
                out.append(NSAttributedString(string: span.text, attributes: attrs))
            }
        }

        for (idx, line) in lines.enumerated() {
            if idx > 0 {
                let nlFont = (line == .blank) ? NSFont.systemFont(ofSize: max(6, fontSize * 0.45)) : baseFont
                out.append(NSAttributedString(string: "\n", attributes: [.font: nlFont]))
            }
            switch line {
            case .blank:
                break
            case .heading(let spans):
                let p = paraStyle(lineSpacing: 3.5, before: idx == 0 ? 0 : 4, after: 2.5)
                appendSpans(spans, defaultFont: headFont, defaultColor: strongCol, para: p)
            case .bullet(let indent, let spans):
                let lead = CGFloat(indent) * 12
                let p = paraStyle(lineSpacing: 4.0, after: 2.0, firstIndent: lead, headIndent: lead + 12)
                out.append(NSAttributedString(string: "• ", attributes: [.font: boldFont, .foregroundColor: accentCol, .paragraphStyle: p]))
                appendSpans(spans, defaultFont: baseFont, defaultColor: textCol, para: p)
            case .codeLine(let code):
                let p = paraStyle(lineSpacing: 3.0, after: 1.5, firstIndent: 6, headIndent: 6)
                out.append(NSAttributedString(string: code, attributes: [.font: blockCodeFont, .foregroundColor: strongCol, .backgroundColor: codeBg, .paragraphStyle: p]))
            case .paragraph(let spans):
                let p = paraStyle(lineSpacing: 4.0, after: 2.5)
                appendSpans(spans, defaultFont: baseFont, defaultColor: textCol, para: p)
            }
        }
        return out
    }
}

/// 零依赖 macOS 系统内建词典释义卡片（单词/短语毫秒展示音标与简明释义，支持一键发音与收起）
@MainActor
final class DictionaryCardView: NSView {
    var onSpeak: ((String) -> Void)?
    var onDismiss: (() -> Void)?

    private var currentEntry: SystemDictionaryEntry?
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

        speakBtn.isBorderless = true
        dismissBtn.isBorderless = true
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
    }

    func measuredTextHeight(forCardWidth width: CGFloat) -> CGFloat {
        TextCardMetrics.measureTextViewHeight(textView, forCardWidth: width, fallbackFontSize: 12, fallbackLineSpacing: 3.5)
    }

    func layoutCard() {
        let W = bounds.width, H = bounds.height
        let hdrH: CGFloat = 24
        let hdrY = H - hdrH

        let centerY = hdrY + hdrH * 0.5 - 2
        let btnY = round(centerY - 9)
        dismissBtn.frame = NSRect(x: W - 5 - 18, y: btnY, width: 18, height: 18)
        speakBtn.frame = NSRect(x: dismissBtn.frame.minX - ResultControlSpacing.tools - 18, y: btnY, width: 18, height: 18)
        let rightLimit = speakBtn.frame.minX - 6

        headwordLabel.sizeToFit()
        let hwW = min(headwordLabel.frame.width + 2, max(40, rightLimit - 12))
        ResultWindowChrome.placeCenteredNonFlipped(headwordLabel, x: 12, width: hwW, centerY: centerY)

        phoneticLabel.sizeToFit()
        let phX = headwordLabel.frame.maxX + 6
        let phW = max(0, min(phoneticLabel.frame.width + 2, rightLimit - phX))
        ResultWindowChrome.placeCenteredNonFlipped(phoneticLabel, x: phX, width: phW, centerY: centerY)

        scrollView.frame = NSRect(x: 4, y: 2, width: max(20, W - 8), height: max(24, hdrY - 3))
        TextCardMetrics.syncTextViewBounds(textView, in: scrollView)
    }

    private static func makeReadOnlyEditor() -> (NSScrollView, NSTextView) {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 60))
        scroll.configureOverlayScroll()
        let tv = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        tv.configurePlainEditor(
            minHeight: 24, editable: false, font: .systemFont(ofSize: 12), textColor: ResultTheme.inkSecondary,
            inset: NSSize(width: 3, height: 6), lineSpacing: 3.5
        )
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
    var isSelectedCard = false
    var isCollapsed: Bool = false { didSet { syncCollapseVisualState() } }
    /// 这张卡片显示的是完整译文（不是占位、流式中途或错误信息）；只有这时才能复制或回填
    var hasFinishedResult = false

    var onSelectCard: (() -> Void)?
    var onToggleCollapse: (() -> Void)?
    var onContentHeightChanged: (() -> Void)?
    var onSpeak: ((String) -> Void)?
    var onCopy: ((String) -> Void)?
    var onRetranslate: (() -> Void)?

    private let collapseChevron = GeekCustomDrawView(passThrough: true, allowWindowDrag: false)
    private var headerClickRect: NSRect = .zero
    private var headerToolTipTag: NSView.ToolTipTag?
    private var rawRichMarkdownText: String?
    private var currentFontSize: CGFloat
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
        self.currentFontSize = fontSize

        titleLabel = Self.makeHeaderLabel(title, size: 11, weight: .semibold, color: ResultTheme.selectedInk)
        badgeLabel = Self.makeHeaderLabel("", size: 10, weight: .medium, color: ResultTheme.inkMuted)

        speakBtn = OCRPillButton(title: "", symbol: "speaker.wave.2", height: 18)
        copyBtn = OCRPillButton(title: "", symbol: "doc.on.doc", height: 18)
        retranslateBtn = OCRPillButton(title: "", symbol: "arrow.clockwise", height: 18)

        let scroll = PassThroughScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 80))
        scroll.configureOverlayScroll(vertical: !isParallel)
        scroll.verticalScrollElasticity = isParallel ? .none : .automatic
        scroll.forwardsScrollWheelToParent = isParallel

        let tv = ResultCardTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        tv.configurePlainEditor(
            minHeight: isParallel ? 28 : 40, font: .systemFont(ofSize: fontSize), textColor: ResultTheme.text,
            inset: NSSize(width: 3, height: isParallel ? 6 : 7), lineSpacing: 4.0
        )
        scroll.documentView = tv

        scrollView = scroll
        textView = tv
        super.init(frame: .zero)

        tv.onFocused = { [weak self] in self?.onSelectCard?() }
        tv.onContentChanged = { [weak self] in
            guard let self, self.isParallelCard else { return }
            self.onContentHeightChanged?()
        }

        speakBtn.isBorderless = true
        copyBtn.isBorderless = true
        retranslateBtn.isBorderless = true

        collapseChevron.onDraw = { [weak self] _, _, b in
            guard let self else { return }
            GeekTheme.drawSymbol(self.isCollapsed ? "chevron.right" : "chevron.down", pointSize: 9.0, weight: .semibold, in: b, alpha: 1.0, tint: ResultTheme.inkMuted)
        }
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
        collapseChevron.needsDisplay = true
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

    func setBadge(_ text: String, color: NSColor) {
        ResultWindowChrome.setStatus(badgeLabel, text: text, color: color)
    }

    func setContentText(_ text: String, richMarkdown: Bool) {
        if richMarkdown, !text.isEmpty {
            rawRichMarkdownText = text
            textView.textStorage?.setAttributedString(ResultMarkdownRenderer.render(text, fontSize: currentFontSize))
        } else {
            rawRichMarkdownText = nil
            let font = NSFont.systemFont(ofSize: currentFontSize)
            let para = textView.defaultParagraphStyle ?? {
                let p = NSMutableParagraphStyle(); p.lineSpacing = 4.0; return p
            }()
            textView.textStorage?.setAttributedString(
                NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ResultTheme.text, .paragraphStyle: para])
            )
        }
    }

    func applyFontSize(_ size: CGFloat) {
        currentFontSize = size
        let font = NSFont.systemFont(ofSize: size)
        textView.font = font
        if let para = textView.defaultParagraphStyle {
            textView.typingAttributes = [.font: font, .foregroundColor: ResultTheme.text, .paragraphStyle: para]
        }
        if let raw = rawRichMarkdownText {
            textView.textStorage?.setAttributedString(ResultMarkdownRenderer.render(raw, fontSize: size))
        }
    }

    func applyTheme(dark: Bool) {
        let selected = isParallelCard && isSelectedCard
        ResultWindowChrome.styleCardLayer(self, dark: dark, selected: selected)
        titleLabel.textColor = selected ? ResultTheme.selectedInk : ResultTheme.text
        collapseChevron.needsDisplay = true
        if let raw = rawRichMarkdownText {
            textView.textStorage?.setAttributedString(ResultMarkdownRenderer.render(raw, fontSize: currentFontSize))
        }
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
        let hdrCenterY = hdrY + hdrH * 0.5 - (collapsed ? 0 : 2)
        var rightX = W - 5
        let btnY = round(hdrCenterY - 9)
        for b in [retranslateBtn, copyBtn, speakBtn] {
            rightX -= 18
            b.frame = NSRect(x: rightX, y: btnY, width: 18, height: 18)
            rightX -= ResultControlSpacing.tools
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

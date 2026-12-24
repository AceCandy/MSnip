import AppKit
import CoreGraphics
import Foundation
#if MSNIP_COMPRESSED_LATEX_HTML
import MachO
#endif
import MSnipCore
import WebKit

/// 商业级双栏 LaTeX 数学公式识别与实时预览浮窗控制器
@MainActor
final class LatexResultController: NSObject, NSWindowDelegate, NSTextViewDelegate, WKNavigationDelegate, ReleasableWindowOwner {
    var onWindowClosed: (() -> Void)?
    var isWindowVisible: Bool { window?.isVisible ?? false }
    var onPinImage: ((CGImage, CGFloat, NSScreen) -> Void)?
    var onOpenLatexSettings: (() -> Void)?
    var onFontSizeChanged: ((CGFloat) -> Void)?

    var window: OCRFloatingWindow?
    var titleLabel: NSTextField!
    var statusBadgeLabel: NSTextField!
    var enginePill: LightDropdownPill!
    var retryButton: OCRPillButton!
    var configButton: OCRPillButton!
    var themeButton: OCRPillButton!
    var pinTopButton: OCRPillButton!

    var leftCard: NSView!
    var imgWell: NSView!
    var imageView: NSImageView!
    var imageTitleLabel: NSTextField!

    var previewCard: NSView!
    var previewTitleLabel: NSTextField!
    var previewView: NSView!
    private var previewWebView: WKWebView?
    private var isPreviewPageLoaded = false
    private var pendingPreviewLatex: String = ""
    private var isPreviewDarkMode = false
    var noticeBanner: NSView!
    var noticeLabel: NSTextField!
    var noticeActionBtn: OCRPillButton!
    var codeCard: NSView!
    var codeTitleLabel: NSTextField!
    var copyAsLabel: NSTextField!
    var formatButtons: [OCRPillButton] = []
    var codeScrollView: NSScrollView!
    var codeTextView: NSTextView!

    var statsLabel: NSTextField!
    var pinButton: OCRPillButton!
    var copyButton: OCRPillButton!

    lazy var config = LatexRecognitionConfig.load()
    nonisolated(unsafe) var configObserver: NSObjectProtocol?
    nonisolated(unsafe) var appearanceObserver: NSObjectProtocol?
    nonisolated(unsafe) var activationObservers: [NSObjectProtocol] = []
    var codeFontSize: CGFloat = 13.5
    var currentImage: CGImage?
    var currentScale: CGFloat = 2.0
    var currentScreen: NSScreen?
    private var recognitionTask: Task<Void, Never>?
    private var renderDebounceWork: DispatchWorkItem?

    deinit {
        if let obs = configObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs) }
        activationObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func present(cgImage: CGImage, scaleFactor: CGFloat, screen: NSScreen) {
        config = LatexRecognitionConfig.load()
        currentImage = cgImage
        currentScale = max(1.0, scaleFactor)
        currentScreen = screen
        ensureWindowCreated()
        guard let win = window else { return }

        let logical = NSSize(width: CGFloat(cgImage.width) / currentScale, height: CGFloat(cgImage.height) / currentScale)
        imageView.image = NSImage(cgImage: cgImage, size: logical)
        enginePill.selectedIndex = LatexEngineKind.allCases.firstIndex(of: config.engineKind) ?? 0
        syncFormatPills()
        noticeBanner.isHidden = true
        codeTextView.string = ""
        previewRender(latex: "")
        updateStatsLabel()
        relayout()

        ResultWindowKind.latex.place(win, defaultSize: NSSize(width: 840, height: 540), on: screen)
        let pinned = ResultWindowKind.latex.isAlwaysOnTop
        ResultWindowChrome.applyWindowLevel(to: win, alwaysOnTop: pinned)
        if let pinTopButton { ResultWindowChrome.syncPinButton(pinTopButton, alwaysOnTop: pinned) }
        applyWindowTheme(dark: ResultWindowChrome.prefersDarkAppearance)
        NSApp.activate(ignoringOtherApps: true)
        win.orderFrontRegardless()
        win.makeKeyAndOrderFront(nil)
        ResultWindowChrome.alignTrafficLights(in: win, barHeight: ResultPaneLayout.top)
        runRecognition()
    }

    func runRecognition() {
        guard let img = currentImage else { return }
        recognitionTask?.cancel()
        statusBadgeLabel.stringValue = L("正在识别 LaTeX 公式…")
        statusBadgeLabel.textColor = MSnipUITheme.accent
        noticeBanner.isHidden = true
        relayout()

        let cfg = self.config
        let activeID = TranslationService.shared.settings.activeProfileID
        let profiles = LatexRecognitionService.availableVisionLLMProfiles()
        recognitionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let res = try await LatexRecognitionService.recognize(image: img, config: cfg, activeProfileID: activeID, visionProfiles: profiles)
                guard !Task.isCancelled else { return }
                self.codeTextView.string = res.rawLatex
                self.previewRender(latex: res.rawLatex)
                self.updateStatsLabel()

                if let note = res.notice {
                    self.noticeLabel.stringValue = note
                    self.noticeLabel.toolTip = note
                    self.noticeBanner.isHidden = false
                } else {
                    self.noticeLabel.toolTip = nil
                    self.noticeBanner.isHidden = true
                }

                if res.rawLatex.isEmpty {
                    self.statusBadgeLabel.stringValue = L("未识别到公式内容")
                    self.statusBadgeLabel.textColor = MSnipUITheme.warning
                } else {
                    let elapsed = TextTranslationPipeline.elapsedText(milliseconds: res.elapsedMs)
                    ResultWindowChrome.setStatus(self.statusBadgeLabel, text: "✓ \(res.providerName) · \(elapsed)", color: MSnipUITheme.success)
                }
                self.relayout()
            } catch {
                guard !Task.isCancelled else { return }
                self.statusBadgeLabel.stringValue = "⚠ \(error.localizedDescription)"
                self.statusBadgeLabel.textColor = MSnipUITheme.danger
                self.noticeLabel.stringValue = error.localizedDescription
                self.noticeLabel.toolTip = error.localizedDescription
                self.noticeBanner.isHidden = false
                self.relayout()
            }
        }
    }

    func copyFormula(as format: LatexWrapFormat) {
        let raw = codeTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        config.preferredWrap = format
        config.save()
        syncFormatPills()
        ClipboardAndSave.copyText(format.wrap(raw))
        // 复制即完成：关窗并用 Toast 提示。这里的「置顶」只管窗口层级（默认开），不表示要留着窗口
        ToastHUD.show(message: L("✓ 已复制（%@）", format.shortTitle))
        window?.close()
    }

    func syncFormatPills() {
        for (idx, fmt) in LatexWrapFormat.allCases.enumerated() where formatButtons.indices.contains(idx) {
            formatButtons[idx].isToggledOn = (fmt == config.preferredWrap)
        }
        copyButton?.title = L("复制 %@", config.preferredWrap.shortTitle)
    }

    func adjustCodeFontSize(step: Int) {
        codeFontSize = (step == 0) ? 13.5 : min(24.0, max(11.0, codeFontSize + CGFloat(step)))
        onFontSizeChanged?(codeFontSize)
        let font = NSFont.monospacedSystemFont(ofSize: codeFontSize, weight: .regular)
        codeTextView?.font = font
        if var attrs = codeTextView?.typingAttributes { attrs[.font] = font; codeTextView?.typingAttributes = attrs }
    }

    func updateStatsLabel() {
        let len = codeTextView?.string.count ?? 0
        statsLabel?.stringValue = L("%@ 字符 · 编辑源码实时预览", len)
        statsLabel?.toolTip = statsLabel?.stringValue
    }

    func windowDidResize(_ notification: Notification) { relayout() }

    func windowDidEndLiveResize(_ notification: Notification) {
        ResultWindowChrome.alignTrafficLights(in: window, barHeight: ResultPaneLayout.top)
        if let f = window?.frame { ResultWindowKind.latex.saveFrame(f) }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        ResultWindowChrome.alignTrafficLights(in: window, barHeight: ResultPaneLayout.top)
        if let win = window { ResultWindowChrome.applyWindowLevel(to: win, alwaysOnTop: ResultWindowKind.latex.isAlwaysOnTop) }
    }

    func windowDidMove(_ notification: Notification) {
        if let f = window?.frame { ResultWindowKind.latex.saveFrame(f) }
    }

    func windowWillClose(_ notification: Notification) {
        MSnipOptionPopover.shared.closeIfShown()
        if let f = window?.frame { ResultWindowKind.latex.saveFrame(f) }
        recognitionTask?.cancel()
        recognitionTask = nil
        renderDebounceWork?.cancel()
        renderDebounceWork = nil
        if let obs = configObserver { NotificationCenter.default.removeObserver(obs); configObserver = nil }
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs); appearanceObserver = nil }
        activationObservers.forEach { NotificationCenter.default.removeObserver($0) }; activationObservers = []
        teardownPreviewWebView()
        previewView = nil
        imageView?.image = nil
        imageView = nil
        currentImage = nil
        currentScreen = nil
        codeTextView?.string = ""
        codeTextView = nil; leftCard = nil; previewCard = nil; codeCard = nil
        formatButtons.removeAll()
        window?.delegate = nil; window?.contentView = nil; window = nil
        onWindowClosed?()
    }

    func textDidChange(_ notification: Notification) {
        updateStatsLabel()
        renderDebounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let tv = self.codeTextView else { return }
                self.previewRender(latex: tv.string)
            }
        }
        renderDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }
}

// MARK: - 视图树组装与自适应布局

/// 双栏 LaTeX 数学公式浮窗视图树组装与自适应布局扩展
extension LatexResultController {
    func ensureWindowCreated() {
        if window != nil { return }
        let win = OCRFloatingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 540),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        win.title = ""
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        ResultWindowChrome.applyWindowLevel(to: win, alwaysOnTop: ResultWindowKind.latex.isAlwaysOnTop)
        win.minSize = NSSize(width: 720, height: 440)
        win.delegate = self
        win.onEscape = { [weak win] in win?.close() }
        win.onQuickCopy = { [weak self] in
            guard let self else { return }
            self.copyFormula(as: self.config.preferredWrap)
        }
        win.onFontZoom = { [weak self] step in self?.adjustCodeFontSize(step: step) }

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 840, height: 540))
        root.wantsLayer = true
        root.autoresizingMask = [.width, .height]
        win.contentView = root
        buildUI(in: root)
        self.window = win
        applyWindowTheme(dark: ResultWindowChrome.prefersDarkAppearance)
        configObserver = NotificationCenter.default.addObserver(forName: .msnipOCRLatexConfigChanged, object: nil, queue: .main) { [weak self] _ in
            runOnMain { [weak self] in
                guard let self else { return }
                self.config = LatexRecognitionConfig.load()
                self.enginePill?.selectedIndex = LatexEngineKind.allCases.firstIndex(of: self.config.engineKind) ?? 0
                self.syncFormatPills()
                self.relayout()
            }
        }
        activationObservers = ResultWindowChrome.observeAppActivation(of: win, kind: .latex)
        appearanceObserver = NotificationCenter.default.addObserver(forName: .msnipAppearanceDidChange, object: nil, queue: .main) { [weak self] _ in
            runOnMain { [weak self] in self?.applyWindowTheme(dark: ResultWindowChrome.prefersDarkAppearance) }
        }
    }

    func applyWindowTheme(dark: Bool) {
        guard let win = window, let root = win.contentView else { return }
        ResultWindowChrome.applyAppearance(to: win, dark: dark)
        if let themeButton { ResultWindowChrome.syncThemeButton(themeButton, dark: dark) }
        for card in [leftCard!, previewCard!, codeCard!] { ResultWindowChrome.styleCardLayer(card, dark: dark) }
        let fill = ResultTheme.cgColor(ResultTheme.well, dark: dark)
        imgWell.layer?.backgroundColor = fill
        noticeBanner.layer?.backgroundColor = ResultTheme.cgColor(ResultTheme.activeSoftFill, dark: dark)
        codeScrollView.layer?.backgroundColor = fill
        setPreviewDarkMode(dark)
        ResultWindowChrome.invalidateSubtree(root)
    }

    private func buildUI(in root: NSView) {
        titleLabel = ResultWindowChrome.makeLabel(L("LaTeX 公式识别"), size: 13, weight: .semibold, color: ResultTheme.text)
        root.addSubview(titleLabel)
        statusBadgeLabel = ResultWindowChrome.makeLabel("", size: 11, weight: .medium, color: ResultTheme.inkMuted)
        statusBadgeLabel.lineBreakMode = .byTruncatingTail
        root.addSubview(statusBadgeLabel)

        enginePill = GeekDropdownPill(symbol: "function", items: LatexEngineKind.allCases.map(\.shortName), style: .result)
        enginePill.fontSize = 11.5
        enginePill.isBorderless = true
        enginePill.setAccessibilityLabel(L("公式识别引擎"))
        enginePill.onSelect = { [weak self] idx in
            guard let self, LatexEngineKind.allCases.indices.contains(idx) else { return }
            self.config.engineKind = LatexEngineKind.allCases[idx]
            self.config.save()
            NotificationCenter.default.post(name: .msnipOCRLatexConfigChanged, object: nil)
            self.runRecognition()
        }
        root.addSubview(enginePill)

        retryButton = ResultWindowChrome.addPill(L("重识"), symbol: "arrow.clockwise", height: 24, fontSize: 11.5, in: root) { [weak self] in self?.runRecognition() }

        configButton = ResultWindowChrome.addPill(
            symbol: "slider.horizontal.3", height: 24,
            tip: L("前往「设置 → 识字与翻译」配置公式引擎与密钥"), a11y: L("设置"), in: root
        ) { [weak self] in self?.onOpenLatexSettings?() }

        themeButton = ResultWindowChrome.makeThemeButton { [weak self] dark in self?.applyWindowTheme(dark: dark) }
        themeButton.pillHeight = 24
        root.addSubview(themeButton)

        pinTopButton = ResultWindowChrome.makePinButton(kind: .latex) { [weak self] in self?.window }
        pinTopButton.pillHeight = 24
        root.addSubview(pinTopButton)

        leftCard = NSView()
        imgWell = NSView(); imgWell.styleRoundedLayer(radius: 8)
        leftCard.addSubview(imgWell)
        imageView = NSImageView(); imageView.imageScaling = .scaleProportionallyDown
        leftCard.addSubview(imageView)
        imageTitleLabel = ResultWindowChrome.makeLabel(L("原图"), size: 11.5, weight: .semibold, color: ResultTheme.inkMuted)
        leftCard.addSubview(imageTitleLabel)
        root.addSubview(leftCard)

        previewCard = NSView()
        previewTitleLabel = ResultWindowChrome.makeLabel(L("公式预览"), size: 11.5, weight: .semibold, color: ResultTheme.selectedInk)
        previewCard.addSubview(previewTitleLabel)
        previewView = makePreviewHostView()
        previewCard.addSubview(previewView)

        noticeBanner = NSView(); noticeBanner.styleRoundedLayer(radius: 7)
        noticeLabel = ResultWindowChrome.makeLabel("", size: 11, weight: .medium, color: ResultTheme.inkPrimary)
        noticeLabel.lineBreakMode = .byTruncatingTail
        noticeBanner.addSubview(noticeLabel)
        noticeActionBtn = ResultWindowChrome.addPill(L("去设置"), height: 24, fontSize: 11, in: noticeBanner) { [weak self] in self?.onOpenLatexSettings?() }
        noticeBanner.isHidden = true
        previewCard.addSubview(noticeBanner)

        root.addSubview(previewCard)

        codeCard = NSView()
        codeTitleLabel = ResultWindowChrome.makeLabel(L("LaTeX 源码"), size: 11.5, weight: .semibold, color: ResultTheme.inkMuted)
        copyAsLabel = ResultWindowChrome.makeLabel(L("复制为"), size: 10.5, weight: .medium, color: ResultTheme.inkMuted)
        codeCard.addSubview(codeTitleLabel)
        codeCard.addSubview(copyAsLabel)
        formatButtons = LatexWrapFormat.allCases.map { fmt in
            ResultWindowChrome.addPill(fmt.shortTitle, height: 22, fontSize: 11.5,
                                       a11y: L("复制 %@", fmt.shortTitle), in: codeCard) { [weak self] in
                self?.copyFormula(as: fmt)
            }
        }

        codeScrollView = NSScrollView(); codeScrollView.configureOverlayScroll()
        codeScrollView.styleRoundedLayer(radius: 8)
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 380, height: 180))
        tv.configurePlainEditor(
            font: .monospacedSystemFont(ofSize: codeFontSize, weight: .regular), textColor: ResultTheme.text,
            inset: NSSize(width: 10, height: 10), lineFragmentPadding: nil
        )
        tv.delegate = self
        codeScrollView.documentView = tv; self.codeTextView = tv
        codeCard.addSubview(codeScrollView)
        root.addSubview(codeCard)

        statsLabel = ResultWindowChrome.makeLabel(L("0 字符"), size: 11, weight: .medium, color: ResultTheme.inkMuted)
        statsLabel.lineBreakMode = .byTruncatingTail
        root.addSubview(statsLabel)
        pinButton = ResultWindowChrome.addPill(L("贴原图到桌面"), symbol: "pin", height: 26, fontSize: 11.5, in: root) { [weak self] in
            guard let self, let img = self.currentImage, let scr = self.currentScreen ?? NSScreen.main ?? NSScreen.screens.first else { return }
            self.onPinImage?(img, self.currentScale, scr)
        }
        copyButton = ResultWindowChrome.addPill(L("复制 %@", config.preferredWrap.shortTitle), primary: true, height: 26, fontSize: 11.5, in: root) { [weak self] in
            guard let self else { return }
            self.copyFormula(as: self.config.preferredWrap)
        }
        copyButton.shortcutHint = "⌘↩"
        for button in [retryButton!, configButton!, themeButton!, pinTopButton!, pinButton!] + formatButtons {
            button.isBorderless = true
        }
    }

    func relayout() {
        guard let root = window?.contentView else { return }
        let size = root.bounds.size
        let panes = ResultPaneLayout(size: size)
        let pad = ResultPaneLayout.padding, top = ResultPaneLayout.top
        ResultWindowChrome.alignTrafficLights(in: window, barHeight: top)
        let center = size.height - top / 2
        var x = size.width - pad
        for button in [pinTopButton!, themeButton!, configButton!, retryButton!] {
            let sz = button.intrinsicContentSize
            button.frame = NSRect(x: x - sz.width, y: round(center - sz.height / 2), width: sz.width, height: sz.height)
            x = button.frame.minX - ResultControlSpacing.tools
        }
        let engineWidth: CGFloat = MSnipL10n.usesEnglish ? 138 : 112
        enginePill.frame = NSRect(x: x - engineWidth, y: center - 11, width: engineWidth, height: 22)
        titleLabel.sizeToFit()
        titleLabel.frame.origin = NSPoint(x: 76, y: round(center - titleLabel.frame.height / 2))
        let statusX = titleLabel.frame.maxX + 10
        statusBadgeLabel.toolTip = statusBadgeLabel.stringValue
        ResultWindowChrome.placeCenteredNonFlipped(statusBadgeLabel, x: statusX,
            width: max(0, enginePill.frame.minX - statusX - 8), centerY: center)

        leftCard.frame = panes.left
        let bodyH = panes.left.height
        ResultWindowChrome.placeCenteredNonFlipped(imageTitleLabel, x: 12, width: panes.left.width - 24, centerY: bodyH - 14)
        imgWell.frame = NSRect(x: 6, y: 6, width: panes.left.width - 12, height: bodyH - 36)
        imageView.frame = imgWell.frame.insetBy(dx: 7, dy: 7)

        // 提示条只占上方预览卡的空间，下面的复制格式和源码输入区不跟着跳动。
        let width = panes.right.width
        let available = bodyH - ResultPaneLayout.cardGap
        let previewH = round(available * 0.44)
        previewCard.frame = NSRect(x: panes.right.minX, y: panes.right.maxY - previewH, width: width, height: previewH)
        ResultWindowChrome.placeCenteredNonFlipped(previewTitleLabel, x: 12, width: width - 24, centerY: previewH - 15)
        var previewTop = previewH - 30
        if !noticeBanner.isHidden {
            previewTop -= 32
            noticeBanner.frame = NSRect(x: 8, y: previewTop, width: width - 16, height: 32)
            let actSz = noticeActionBtn.intrinsicContentSize
            noticeActionBtn.frame = NSRect(x: noticeBanner.bounds.width - actSz.width - 5,
                                            y: 4, width: actSz.width, height: actSz.height)
            ResultWindowChrome.placeCenteredNonFlipped(noticeLabel, x: 10, width: noticeActionBtn.frame.minX - 16, centerY: 16)
            previewTop -= 4
        }
        previewView.frame = NSRect(x: 8, y: 8, width: width - 16, height: max(48, previewTop - 8))

        let codeH = available - previewH
        codeCard.frame = NSRect(x: panes.right.minX, y: panes.right.minY, width: width, height: codeH)
        codeTitleLabel.sizeToFit()
        copyAsLabel.sizeToFit()
        let formatWidth = formatButtons.reduce(CGFloat.zero) { $0 + $1.intrinsicContentSize.width + ResultControlSpacing.tools }
        let wraps = codeTitleLabel.frame.width + copyAsLabel.frame.width + formatWidth + 34 > width
        let copyCenter = codeH - (wraps ? 40 : 17)
        ResultWindowChrome.placeCenteredNonFlipped(codeTitleLabel, x: 12, width: codeTitleLabel.frame.width + 2, centerY: codeH - 17)
        var right = width - 6
        for button in formatButtons.reversed() {
            let bw = button.intrinsicContentSize.width
            button.frame = NSRect(x: right - bw, y: copyCenter - 11, width: bw, height: 22)
            right -= bw + ResultControlSpacing.tools
        }
        let labelW = copyAsLabel.frame.width + 2
        ResultWindowChrome.placeCenteredNonFlipped(copyAsLabel, x: right - 5 - labelW, width: labelW, centerY: copyCenter)
        codeScrollView.frame = NSRect(x: 6, y: 6, width: width - 12, height: max(64, copyCenter - 23))

        let pinSz = pinButton.intrinsicContentSize, cpSz = copyButton.intrinsicContentSize
        pinButton.frame = NSRect(origin: NSPoint(x: pad, y: 8), size: pinSz)
        copyButton.frame = NSRect(origin: NSPoint(x: size.width - pad - cpSz.width, y: 8), size: cpSz)
        let statsX = pinButton.frame.maxX + 14
        ResultWindowChrome.placeCenteredNonFlipped(statsLabel, x: statsX, width: max(0, copyButton.frame.minX - statsX - 8),
                                                   centerY: ResultPaneLayout.bottom / 2)
    }
}

// MARK: - 实时公式渲染预览视图（离线 MathML + 在线渐进增强 KaTeX）

extension LatexResultController {
    func makePreviewHostView() -> NSView {
        let host = NSView(frame: .zero)
        host.styleRoundedLayer(radius: 8, borderWidth: 0)
        host.layer?.masksToBounds = true
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.setValue(false, forKey: "drawsBackground")
        wv.navigationDelegate = self
        wv.autoresizingMask = [.width, .height]
        wv.frame = host.bounds
        host.addSubview(wv)
        previewWebView = wv
        isPreviewPageLoaded = false
        pendingPreviewLatex = ""
        #if DEBUG
        // 离屏界面审计只检查原生布局，避免为示例公式加载在线资源。
        if CommandLine.arguments.contains("--debug-render-settings") { return host }
        #endif
        wv.loadHTMLString(Self.previewShellHTML, baseURL: nil)
        return host
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isPreviewPageLoaded = true
        setPreviewDarkMode(isPreviewDarkMode)
        previewRender(latex: pendingPreviewLatex)
    }

    func setPreviewDarkMode(_ dark: Bool) {
        isPreviewDarkMode = dark
        if isPreviewPageLoaded { previewWebView?.evaluateJavaScript("document.documentElement.dataset.theme='\(dark ? "dark" : "light")';", completionHandler: nil) }
    }

    /// 彻底销毁 WKWebView 渲染内容并断开代理，触发系统立即回收 WebKit XPC 子进程
    func teardownPreviewWebView() {
        isPreviewPageLoaded = false
        pendingPreviewLatex = ""
        previewWebView?.stopLoading()
        previewWebView?.navigationDelegate = nil
        previewWebView?.loadHTMLString("", baseURL: nil)
        previewWebView?.removeFromSuperview()
        previewWebView = nil
    }

    func previewRender(latex: String) {
        pendingPreviewLatex = latex
        guard isPreviewPageLoaded, let webView = previewWebView else { return }
        let clean = LatexPostProcessor.stripFencesAndDelimiters(latex)
        guard let jsonData = try? JSONSerialization.data(withJSONObject: [clean]),
              let arrStr = String(data: jsonData, encoding: .utf8),
              arrStr.count >= 2 else { return }
        let jsLiteral = String(arrStr.dropFirst().dropLast())
        webView.evaluateJavaScript("window.renderMSnipLatex(\(jsLiteral));", completionHandler: nil)
    }

    /// 预览网页：占位文字随界面语言（模板里写的是中文原文）
    private static var previewShellHTML: String {
        let placeholder = L("公式渲染预览")
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "'", with: "&#39;")
        return shellTemplate.replacingOccurrences(of: "公式渲染预览", with: placeholder)
    }

    // 离线本地壳 0ms 直出原生 MathML，再后台异步按需注入 KaTeX（SRI 取自 npm 官方 katex-0.16.11.tgz）；
    // 样式表、脚本与公式用到的字体全部就绪后才切换为 KaTeX，防止字体下载期间公式整块隐形。
    #if MSNIP_COMPRESSED_LATEX_HTML
    private static let shellTemplate: String = {
        let header = #dsohandle.assumingMemoryBound(to: mach_header_64.self)
        var size: UInt = 0
        guard let raw = getsectiondata(header, "__TEXT", "__msnip_latex", &size), size > 0,
              let plain = try? (Data(bytes: raw, count: Int(size)) as NSData).decompressed(using: .lzma) as Data,
              let html = String(data: plain, encoding: .utf8) else { return "" }
        return html
    }()
    #else
    private static let shellTemplate = #"""
<!doctype html><html><head><meta charset="utf-8"><style>*{box-sizing:border-box;margin:0;padding:0}html,body{width:100%;height:100%;background:transparent;font-family:-apple-system,BlinkMacSystemFont,sans-serif;overflow:auto}#wrap{min-height:100%;display:flex;align-items:center;justify-content:center;padding:12px 16px;color:#141923}.katex-display{margin:0!important}.katex,math{font-size:1.36em}.empty{font-size:12px;color:#798395}html[data-theme="dark"] #wrap{color:#eef2f7}html[data-theme="dark"] .empty{color:#8b95a5}#stage{position:absolute;left:-9999px;top:0;visibility:hidden}</style></head><body><div id="wrap"><span class="empty">公式渲染预览</span></div><div id="stage" aria-hidden="true"></div><script>(function(){
function rerender(){if(window.katex&&window._katexCSS&&window._last!==undefined)window.renderMSnipLatex(window._last);}
setTimeout(function(){
var css=document.createElement('link');css.rel='stylesheet';css.href='https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.css';css.integrity='sha384-nB0miv6/jRmo5UMMR1wu3Gz6NLsoTkbqJghGIsx//Rlm+ZU03BU6SQNC66uf4l5+';css.crossOrigin='anonymous';css.onload=function(){window._katexCSS=true;rerender();};document.head.appendChild(css);
var js=document.createElement('script');js.src='https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.js';js.async=true;js.integrity='sha384-7zkQWkzuo3B5mTepMUcHkMB5jZaolc2xDwL6VFqjFALcbeS9Ggm/Yr2r3Dy4lfFg';js.crossOrigin='anonymous';js.onload=rerender;document.head.appendChild(js);
},0);
const SYM={},ACC={};
'alpha:α beta:β gamma:γ delta:δ epsilon:ϵ varepsilon:ε zeta:ζ eta:η theta:θ vartheta:ϑ iota:ι kappa:κ lambda:λ mu:μ nu:ν xi:ξ pi:π rho:ρ sigma:σ tau:τ upsilon:υ phi:ϕ varphi:φ chi:χ psi:ψ omega:ω Gamma:Γ Delta:Δ Theta:Θ Lambda:Λ Xi:Ξ Pi:Π Sigma:Σ Upsilon:Υ Phi:Φ Psi:Ψ Omega:Ω infty:∞ partial:∂ nabla:∇ pm:± mp:∓ times:× div:÷ cdot:⋅ cdots:⋯ ldots:… dots:… vdots:⋮ ddots:⋱ leq:≤ le:≤ geq:≥ ge:≥ neq:≠ ne:≠ approx:≈ equiv:≡ sim:∼ simeq:≃ propto:∝ in:∈ notin:∉ subset:⊂ subseteq:⊆ supset:⊃ supseteq:⊇ cup:∪ cap:∩ emptyset:∅ forall:∀ exists:∃ neg:¬ land:∧ lor:∨ to:→ rightarrow:→ leftarrow:← leftrightarrow:↔ Rightarrow:⇒ Leftarrow:⇐ Leftrightarrow:⇔ mapsto:↦ sum:∑ prod:∏ coprod:∐ int:∫ iint:∬ iiint:∭ oint:∮ prime:′ angle:∠ perp:⊥ parallel:∥ triangle:△ star:⋆ circ:∘ bullet:∙ oplus:⊕ otimes:⊗'.split(' ').forEach(function(p){var a=p.split(':');SYM[a[0]]=a[1];});
'hat:^ widehat:^ bar:¯ overline:¯ vec:→ overrightarrow:→ tilde:~ widetilde:~ dot:˙ ddot:¨'.split(' ').forEach(function(p){var a=p.split(':');ACC[a[0]]=a[1];});
const BIG=new Set('sum prod coprod lim sup inf max min'.split(' '));
const FN=new Set('sin cos tan cot sec csc arcsin arccos arctan sinh cosh tanh ln log exp lim max min sup inf det gcd deg dim ker arg mod'.split(' '));
function esc(s){return s.replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;');}
function texToMathML(src){
let i=0,n=src.length;
function skip(){while(i<n&&/\s/.test(src[i]))i++;}
function grp(){skip();if(i>=n)return '<mrow></mrow>';if(src[i]==='{'){i++;let r=seq('}');if(src[i]==='}')i++;return '<mrow>'+r+'</mrow>';}return atom(false);}
function brk(){skip();if(src[i]!=='[')return null;i++;let s='';while(i<n&&src[i]!==']')s+=src[i++];if(src[i]===']')i++;return '<mrow>'+texInner(s)+'</mrow>';}
function env(name){
const tag='\\end{'+name+'}',idx=src.indexOf(tag,i),body=idx>=0?src.slice(i,idx):src.slice(i);
i=idx>=0?idx+tag.length:n;
const rows=body.split(/\\\\/).filter(r=>r.trim().length>0).map(r=>'<mtr>'+r.split('&').map(c=>'<mtd>'+texInner(c)+'</mtd>').join('')+'</mtr>').join('');
const tbl='<mtable>'+rows+'</mtable>';
if(name==='pmatrix')return '<mrow><mo>(</mo>'+tbl+'<mo>)</mo></mrow>';
if(name==='bmatrix')return '<mrow><mo>[</mo>'+tbl+'<mo>]</mo></mrow>';
if(name==='vmatrix')return '<mrow><mo>|</mo>'+tbl+'<mo>|</mo></mrow>';
if(name==='cases')return '<mrow><mo>{</mo>'+tbl+'</mrow>';
return tbl;
}
function atom(withScripts){
skip();if(i>=n)return '';
let base='',isBig=false,c=src[i];
if(c==='{'){base=grp();}
else if(c==='\\'){
i++;if(i>=n)return '';
if(!/[a-zA-Z]/.test(src[i])){const ch=src[i++];base=(ch===' '||ch===','||ch===';'||ch===':')?'<mspace width="0.22em"/>':(ch==='{'||ch==='}'||ch==='|')?'<mo>'+esc(ch)+'</mo>':'<mtext>'+esc(ch)+'</mtext>';}
else{
let cmd='';while(i<n&&/[a-zA-Z]/.test(src[i]))cmd+=src[i++];
if(cmd==='left'||cmd==='right'){skip();let d=i<n?src[i++]:'';if(d==='\\'&&i<n)d=src[i++];base=(d==='.')?'':'<mo stretchy="true">'+esc(d)+'</mo>';}
else if(cmd==='frac'||cmd==='dfrac'||cmd==='tfrac'){let a=grp(),b=grp();base='<mfrac>'+a+b+'</mfrac>';}
else if(cmd==='binom'){let a=grp(),b=grp();base='<mrow><mo>(</mo><mfrac linethickness="0">'+a+b+'</mfrac><mo>)</mo></mrow>';}
else if(cmd==='sqrt'){let deg=brk(),rad=grp();base=deg?'<mroot>'+rad+deg+'</mroot>':'<msqrt>'+rad+'</msqrt>';}
else if(cmd==='text'||cmd==='mathrm'||cmd==='operatorname'){skip();if(src[i]==='{'){i++;let t='';while(i<n&&src[i]!=='}')t+=src[i++];if(src[i]==='}')i++;base='<mtext>'+esc(t)+'</mtext>';}else base=grp();}
else if(cmd==='mathbf'||cmd==='boldsymbol'||cmd==='mathbb'||cmd==='mathcal'){base='<mstyle mathvariant="'+(cmd==='mathbb'?'double-struck':cmd==='mathcal'?'script':'bold')+'">'+grp()+'</mstyle>';}
else if(cmd==='begin'){skip();let en='';if(src[i]==='{'){i++;while(i<n&&src[i]!=='}')en+=src[i++];if(src[i]==='}')i++;}base=env(en);}
else if(ACC[cmd]){base='<mover accent="true">'+grp()+'<mo>'+ACC[cmd]+'</mo></mover>';}
else if(FN.has(cmd)){isBig=BIG.has(cmd);base='<mo movablelimits="false">'+cmd+'</mo>';}
else if(SYM[cmd]){isBig=BIG.has(cmd);const v=SYM[cmd];base=/[α-ωΑ-Ω∂∇∞]/.test(v)?'<mi>'+v+'</mi>':'<mo>'+v+'</mo>';}
else base='<mi>'+esc(cmd)+'</mi>';
}
}else if(/[0-9]/.test(c)){let num='';while(i<n&&/[0-9.]/.test(src[i]))num+=src[i++];base='<mn>'+num+'</mn>';}
else if(/[a-zA-Z]/.test(c)){i++;base='<mi>'+c+'</mi>';}
else{i++;base='<mo>'+esc(c)+'</mo>';}
if(!withScripts)return base;
let sub=null,sup=null;
for(let k=0;k<2;k++){skip();if(src[i]==='_'&&!sub){i++;sub=grp();}else if(src[i]==='^'&&!sup){i++;sup=grp();}else if(src[i]==="'"&&!sup){let p='';while(src[i]==="'"){p+='′';i++;}sup='<mo>'+p+'</mo>';}}
if(sub&&sup)return isBig?'<munderover>'+base+sub+sup+'</munderover>':'<msubsup>'+base+sub+sup+'</msubsup>';
if(sub)return isBig?'<munder>'+base+sub+'</munder>':'<msub>'+base+sub+'</msub>';
if(sup)return isBig?'<mover>'+base+sup+'</mover>':'<msup>'+base+sup+'</msup>';
return base;
}
function seq(stop){let out='';while(i<n){skip();if(i>=n||(stop&&src[i]===stop))break;out+=atom(true);}return out;}
return seq(null);
}
function texInner(s){return texToMathML(s);}
function showMathML(el,tex){try{el.innerHTML='<math xmlns="http://www.w3.org/1998/Math/MathML" display="block"><mrow>'+texToMathML(tex)+'</mrow></math>';}catch(e){el.textContent=tex;}}
function fontsUsedIn(root){const used={};root.querySelectorAll('span').forEach(function(s){let t='';s.childNodes.forEach(function(n){if(n.nodeType===3)t+=n.nodeValue;});if(!t.trim())return;const cs=getComputedStyle(s);const f=cs.fontStyle+' '+cs.fontWeight+' '+cs.fontSize+' '+cs.fontFamily;used[f]=(used[f]||'')+t;});return used;}
let renderSeq=0;
window.renderMSnipLatex=function(tex){
window._last=tex;const seq=++renderSeq;const el=document.getElementById('wrap'),stage=document.getElementById('stage');stage.innerHTML='';
if(!tex||!tex.trim()){el.innerHTML='<span class="empty">公式渲染预览</span>';return;}
let html=null;if(window.katex&&window._katexCSS){try{html=window.katex.renderToString(tex,{displayMode:true,throwOnError:false,strict:false});}catch(e){}}
if(html===null){showMathML(el,tex);return;}
stage.innerHTML=html;const used=fontsUsedIn(stage),fonts=Object.keys(used);
if(fonts.every(function(f){try{return document.fonts.check(f,used[f]);}catch(e){return true;}})){stage.innerHTML='';el.innerHTML=html;return;}
showMathML(el,tex);
Promise.all(fonts.map(function(f){return document.fonts.load(f,used[f]);})).then(function(faces){if(seq!==renderSeq)return;stage.innerHTML='';const failed=faces.some(function(list){return list.some(function(face){return face.status==='error';});});if(!failed)el.innerHTML=html;},function(){if(seq===renderSeq)stage.innerHTML='';});
};
})();</script></body></html>
"""#
    #endif
}

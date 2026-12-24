import AppKit
import CoreGraphics
import Foundation
import QuartzCore

/// 专用于全屏覆盖层 / 录屏控制条 / 长截图条 / 贴图悬浮条与设置顶栏胶囊的轻量提示气泡：
/// 解决 macOS 原生 `NSView.toolTip` 响应慢、高层级窗口被遮挡及样式不统一的问题，并支持「标题 + 多行要点」的更新摘要卡片。
@MainActor
enum FloatingTooltipHUD {
    /// 普通悬停、带指向的快捷操作、向下展开并靠左对齐的版本说明。
    enum Style { case standard, callout, version }

    private static var panel: NSPanel?
    private static var bubbleView: GeekCustomDrawView?
    private static var bubbleMaxWidth: CGFloat = 560
    private static var bubbleTip: CGPoint?
    private static weak var ownerView: NSView?
    private static var pendingWork: DispatchWorkItem?
    private static var lastVisibleAt: TimeInterval = 0
    private static var currentText: String = ""
    private static var currentAnchor: NSRect = .zero
    private static var currentAnchorInView: CGRect = .zero
    private static var currentStyle: Style = .standard
    private static var currentPreferBelow = false
    private static var localEventMonitor: Any?
    private static var dismissObservers: [NSObjectProtocol] = []
    private static var watchdogTimer: Timer?

    static func show(
        _ text: String?,
        anchorRectInView: CGRect,
        of view: NSView,
        style: Style = .standard,
        preferBelow: Bool = false
    ) {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let win = view.window, win.isVisible, !view.isHiddenOrHasHiddenAncestor else {
            hide(for: view)
            return
        }
        let visibleAnchor = view.visibleRect.intersection(anchorRectInView)
        guard !visibleAnchor.isEmpty else {
            hide(for: view)
            return
        }
        let visibleScreen = win.convertToScreen(view.convert(visibleAnchor, to: nil))
        guard visibleScreen.insetBy(dx: -4, dy: -4).contains(NSEvent.mouseLocation) else {
            hide(for: view)
            return
        }
        let screenAnchor = win.convertToScreen(view.convert(anchorRectInView, to: nil))
        if ownerView === view, currentText == raw, currentStyle == style, currentPreferBelow == preferBelow,
           (panel?.isVisible == true || pendingWork != nil),
           abs(currentAnchor.midX - screenAnchor.midX) < 1, abs(currentAnchor.midY - screenAnchor.midY) < 1 {
            return
        }
        ownerView = view
        currentText = raw
        currentStyle = style
        currentPreferBelow = preferBelow
        currentAnchor = screenAnchor
        currentAnchorInView = anchorRectInView
        pendingWork?.cancel()
        pendingWork = nil
        installDismissGuards(for: view, window: win)

        let now = CACurrentMediaTime()
        let isWarm = (panel?.isVisible == true) || (now - lastVisibleAt < 0.28)
        if isWarm {
            present(animated: panel?.isVisible != true)
        } else {
            let work = DispatchWorkItem { [weak view] in
                MainActor.assumeIsolated {
                    pendingWork = nil
                    guard let view, ownerView === view, isPointerInsideOwnerAnchor() else {
                        hideAll()
                        return
                    }
                    present(animated: true)
                }
            }
            pendingWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
        }
    }

    static func hide(for view: NSView) {
        guard ownerView == nil || ownerView === view else { return }
        hideAll()
    }

    static func hideAll() {
        pendingWork?.cancel()
        pendingWork = nil
        teardownDismissGuards()
        if panel?.isVisible == true { lastVisibleAt = CACurrentMediaTime() }
        panel?.orderOut(nil)
        ownerView = nil
        currentText = ""
        currentStyle = .standard
        currentPreferBelow = false
        bubbleTip = nil
        currentAnchor = .zero
        currentAnchorInView = .zero
    }

    private static func isPointerInsideOwnerAnchor() -> Bool {
        guard let view = ownerView, let win = view.window,
              win.isVisible, !view.isHiddenOrHasHiddenAncestor else { return false }
        let visibleAnchor = view.visibleRect.intersection(currentAnchorInView)
        guard !visibleAnchor.isEmpty else { return false }
        let fullScreen = win.convertToScreen(view.convert(currentAnchorInView, to: nil))
        if abs(fullScreen.midX - currentAnchor.midX) > 3 || abs(fullScreen.midY - currentAnchor.midY) > 3 {
            return false
        }
        let visibleScreen = win.convertToScreen(view.convert(visibleAnchor, to: nil))
        return visibleScreen.insetBy(dx: -4, dy: -4).contains(NSEvent.mouseLocation)
    }

    private static func installDismissGuards(for view: NSView, window win: NSWindow) {
        teardownDismissGuards()
        localEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        ) { event in
            MainActor.assumeIsolated { Self.hideAll() }
            return event
        }
        let nc = NotificationCenter.default
        let dismiss: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated { Self.hideAll() }
        }
        for name: Notification.Name in [
            NSWindow.willCloseNotification,
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
            NSWindow.didMiniaturizeNotification
        ] {
            dismissObservers.append(nc.addObserver(forName: name, object: win, queue: .main, using: dismiss))
        }
        if !win.styleMask.contains(.nonactivatingPanel) {
            dismissObservers.append(nc.addObserver(forName: NSWindow.didResignKeyNotification, object: win, queue: .main, using: dismiss))
            dismissObservers.append(nc.addObserver(forName: NSApplication.didResignActiveNotification, object: NSApp, queue: .main, using: dismiss))
        }
        if let scroll = view.enclosingScrollView {
            scroll.contentView.postsBoundsChangedNotifications = true
            dismissObservers.append(nc.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main, using: dismiss))
            dismissObservers.append(nc.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scroll, queue: .main, using: dismiss))
        }
    }

    private static func startWatchdogTimer() {
        watchdogTimer?.invalidate()
        let timer = Timer(timeInterval: 0.15, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard panel?.isVisible == true else { hideAll(); return }
                if !isPointerInsideOwnerAnchor() { hideAll() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdogTimer = timer
    }

    private static func teardownDismissGuards() {
        watchdogTimer?.invalidate()
        watchdogTimer = nil
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }
        if !dismissObservers.isEmpty {
            let nc = NotificationCenter.default
            for obs in dismissObservers { nc.removeObserver(obs) }
            dismissObservers.removeAll()
        }
    }

    /// 面板按屏幕坐标放置。尖角在翻转后的内容视图中绘制，贴边时仍对准原按钮。
    static func placement(size: CGSize, anchor: CGRect, visibleFrame: CGRect, style: Style, preferBelow: Bool = false) -> (frame: CGRect, tip: CGPoint?) {
        let pad = shadowPad
        let gap: CGFloat = style == .callout ? 9 : 6
        let cardW = size.width - pad * 2
        let cardH = size.height - pad * 2
        let idealCardX = style == .version ? round(anchor.minX - 4) : round(anchor.midX - cardW * 0.5)
        let maxCardX = max(visibleFrame.minX + 8, visibleFrame.maxX - cardW - 8)
        let clampedCardX = min(max(visibleFrame.minX + 8, idealCardX), maxCardX)
        let aboveCardY = round(anchor.maxY + gap)
        let belowCardY = round(anchor.minY - gap - cardH)
        let cardY: CGFloat
        if style == .version || preferBelow {
            cardY = (belowCardY >= visibleFrame.minY + 6) ? belowCardY : min(visibleFrame.maxY - 6 - cardH, aboveCardY)
        } else {
            cardY = (aboveCardY + cardH <= visibleFrame.maxY - 6) ? aboveCardY : max(visibleFrame.minY + 6, belowCardY)
        }
        let frame = NSRect(x: clampedCardX - pad, y: cardY - pad, width: size.width, height: size.height)
        guard style == .callout else { return (frame, nil) }
        let inset = pad + pointedCorner + 7
        let x = min(max(inset, anchor.midX - frame.minX), size.width - inset)
        let y = frame.midY > anchor.midY ? size.height - pad + 5 : pad - 5
        return (frame, CGPoint(x: x, y: y))
    }

    private static func present(animated: Bool) {
        let anchorScreenRect = currentAnchor
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: anchorScreenRect.midX, y: anchorScreenRect.midY)) })
            ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let bv = bubbleView ?? GeekCustomDrawView(flipped: true) { _, ctx, b in
            Self.drawBubble(text: currentText, maxCardWidth: bubbleMaxWidth, overGlass: true,
                            tip: bubbleTip, in: ctx, bounds: b)
        }
        bubbleView = bv
        bubbleMaxWidth = min(currentStyle == .version ? 380 : 560, max(240, vf.width - 24))
        let sz = Self.fittingPanelSize(for: currentText, maxCardWidth: bubbleMaxWidth, overGlass: true)
        let (frame, tip) = placement(size: sz, anchor: anchorScreenRect, visibleFrame: vf, style: currentStyle, preferBelow: currentPreferBelow)
        bubbleTip = tip

        let p: NSPanel
        if let existing = panel {
            p = existing
        } else {
            bv.frame = NSRect(origin: .zero, size: sz)
            let np = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false
            )
            np.animationBehavior = .none
            np.isFloatingPanel = true
            // CGShieldingWindowLevel (2147483628) 上方 +2 为光标层、+3 为最大合法层；固定在 +1 确保严格高于全屏覆盖层且不遮挡软件光标
            let safeTipMax = Int(CGWindowLevelForKey(.maximumWindow)) - 2
            np.level = NSWindow.Level(rawValue: min(safeTipMax, max(
                NSWindow.Level.screenSaver.rawValue + 1,
                Int(CGShieldingWindowLevel()) + 1
            )))
            np.hidesOnDeactivate = false
            np.ignoresMouseEvents = true
            np.isOpaque = false
            np.backgroundColor = .clear
            np.hasShadow = false
            np.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            AppAppearanceCoordinator.bindFloatingPanelAppearance(np)
            np.contentView = MSnipGlassPanelHostView(
                frame: NSRect(origin: .zero, size: sz),
                content: bv,
                role: .floatingReadable,
                isInteractiveGlass: false,
                cardRectProvider: { [weak bv] in (bv?.bounds ?? .zero).insetBy(dx: Self.shadowPad, dy: Self.shadowPad) },
                radiusProvider: { Self.currentStyle == .callout ? Self.pointedCorner : (Self.currentText.contains("\n\n") ? 9.0 : 7.5) }
            )
            panel = np
            p = np
        }
        p.appearance = GeekTheme.windowAppearance
        p.setFrame(frame, display: true)
        p.contentView?.frame = NSRect(origin: .zero, size: frame.size)
        bv.frame = NSRect(origin: .zero, size: frame.size)
        if let host = p.contentView as? MSnipGlassPanelHostView {
            host.usesCustomBackdrop = (tip != nil) && !GeekTheme.usesGlassSurface
            host.refreshSurfaceAppearance()
        }
        bv.needsDisplay = true
        if animated && !p.isVisible {
            p.alphaValue = 0.0
            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.09
                p.animator().alphaValue = 1.0
            }
        } else {
            p.alphaValue = 1.0
            p.orderFrontRegardless()
        }
        lastVisibleAt = CACurrentMediaTime()
        startWatchdogTimer()
    }

    #if DEBUG
    static func debugMakeBubbleView(text: String, maxCardWidth: CGFloat = 560, style: Style = .standard,
                                    below: Bool = false) -> NSView {
        let sz = fittingPanelSize(for: text, maxCardWidth: maxCardWidth, overGlass: false)
        let anchor = CGRect(x: 480, y: below ? 972 : 480, width: 40, height: 28)
        let tip = placement(size: sz, anchor: anchor, visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 1000),
                            style: style).tip
        return GeekCustomDrawView(frame: NSRect(origin: .zero, size: sz), flipped: true) { _, ctx, b in
            Self.drawBubble(text: text, maxCardWidth: maxCardWidth, overGlass: tip != nil, tip: tip, in: ctx, bounds: b)
        }
    }
    #endif

    private static let shadowPad: CGFloat = 8
    private static let pointedCorner: CGFloat = 9
    private static let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    private static let titleFont = NSFont.systemFont(ofSize: 12.0, weight: .semibold)
    private static let bodyFont = NSFont.systemFont(ofSize: 11.5, weight: .regular)
    private static let textColor = MSnipUITheme.rgba(0xF5F7FCFF)
    private static let bodyColor = MSnipUITheme.rgba(0xD9E0F0FF)

    private static func activePrimaryColor(overGlass: Bool) -> NSColor {
        let lightCard = !GeekTheme.isDark && (currentStyle == .callout || (overGlass && GeekTheme.usesGlassSurface))
        return lightCard ? MSnipUITheme.inkPrimary : textColor
    }

    private static func activeBodyColor(overGlass: Bool) -> NSColor {
        let lightCard = !GeekTheme.isDark && (currentStyle == .callout || (overGlass && GeekTheme.usesGlassSurface))
        return lightCard ? MSnipUITheme.inkSecondary : bodyColor
    }

    private static func buildRichAttributedString(for text: String, overGlass: Bool) -> NSAttributedString {
        // 支持「首行标题 + 空行 + 多行更新要点」的层次排版
        if let split = text.range(of: "\n\n") {
            let head = String(text[..<split.lowerBound])
            let body = String(text[split.upperBound...])
            let out = NSMutableAttributedString()
            let headPara = NSMutableParagraphStyle()
            headPara.lineBreakMode = .byWordWrapping
            headPara.paragraphSpacing = 5.5
            out.append(NSAttributedString(string: head + "\n", attributes: [
                .font: titleFont,
                .foregroundColor: activePrimaryColor(overGlass: overGlass),
                .paragraphStyle: headPara
            ]))
            let bodyPara = NSMutableParagraphStyle()
            bodyPara.lineBreakMode = .byWordWrapping
            bodyPara.lineSpacing = 3.0
            bodyPara.paragraphSpacing = 2.5
            bodyPara.headIndent = 9.0
            out.append(NSAttributedString(string: body, attributes: [
                .font: bodyFont,
                .foregroundColor: activeBodyColor(overGlass: overGlass),
                .paragraphStyle: bodyPara
            ]))
            return out
        }
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byWordWrapping
        para.lineSpacing = 2.5
        return NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: activePrimaryColor(overGlass: overGlass),
            .paragraphStyle: para
        ])
    }

    private static func layoutMetrics(for text: String, maxCardWidth: CGFloat, overGlass: Bool) -> (cardSize: CGSize, isMultiline: Bool, textSize: CGSize, padX: CGFloat, padY: CGFloat, rich: NSAttributedString?) {
        let singlePadX: CGFloat = 10, singlePadY: CGFloat = 5
        let maxSingleTextW = max(120, maxCardWidth - singlePadX * 2)
        if !text.contains("\n") {
            let singleW = GeekTheme.measureTextWidth(text, font: font)
            if ceil(singleW) + 2 <= maxSingleTextW {
                let lineH = ceil(font.ascender - font.descender)
                let cardW = ceil(singleW) + singlePadX * 2 + 2
                let cardH = max(24, lineH + singlePadY * 2)
                return (CGSize(width: cardW, height: cardH), false, CGSize(width: ceil(singleW), height: lineH), singlePadX, singlePadY, nil)
            }
        }
        let hasSectionSplit = text.contains("\n\n")
        let padX: CGFloat = hasSectionSplit ? 12 : 10
        let padY: CGFloat = hasSectionSplit ? 9 : 6
        let maxTextW = max(120, maxCardWidth - padX * 2)
        let rich = buildRichAttributedString(for: text, overGlass: overGlass)
        let br = rich.boundingRect(
            with: NSSize(width: maxTextW, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let textW = min(maxTextW, ceil(br.width) + 2)
        let textH = ceil(br.height)
        return (CGSize(width: textW + padX * 2, height: max(24, textH + padY * 2)), true, CGSize(width: textW, height: textH), padX, padY, rich)
    }

    private static func fittingPanelSize(for text: String, maxCardWidth: CGFloat, overGlass: Bool) -> NSSize {
        let c = layoutMetrics(for: text, maxCardWidth: maxCardWidth, overGlass: overGlass).cardSize
        return NSSize(width: c.width + shadowPad * 2, height: c.height + shadowPad * 2)
    }

    /// 两段曲线和四个圆角共用一条轮廓，描边与投影不会横穿尖角。
    private static func drawCallout(_ r: CGRect, tip: CGPoint, in ctx: CGContext) {
        let y = tip.y < r.midY ? r.minY : r.maxY
        let farY = r.minY + r.maxY - y
        let path = CGMutablePath()
        path.move(to: CGPoint(x: tip.x - 7, y: y))
        path.addCurve(to: tip, control1: CGPoint(x: tip.x - 4, y: y), control2: CGPoint(x: tip.x - 2, y: tip.y))
        path.addCurve(to: CGPoint(x: tip.x + 7, y: y), control1: CGPoint(x: tip.x + 2, y: tip.y),
                      control2: CGPoint(x: tip.x + 4, y: y))
        let a = CGPoint(x: r.maxX, y: y), b = CGPoint(x: r.maxX, y: farY)
        let c = CGPoint(x: r.minX, y: farY), d = CGPoint(x: r.minX, y: y)
        path.addArc(tangent1End: a, tangent2End: b, radius: pointedCorner)
        path.addArc(tangent1End: b, tangent2End: c, radius: pointedCorner)
        path.addArc(tangent1End: c, tangent2End: d, radius: pointedCorner)
        path.addArc(tangent1End: d, tangent2End: a, radius: pointedCorner)
        path.closeSubpath()

        let light = !GeekTheme.isDark
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 5, color: MSnipUITheme.rgba(0x00000038).cgColor)
        ctx.setFillColor(MSnipUITheme.rgba(light ? 0xFDFDFFF7 : 0x1A1F29F7).cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.setLineWidth(0.75)
        ctx.setStrokeColor(MSnipUITheme.rgba(light ? 0x141F3324 : 0xFFFFFF29).cgColor)
        ctx.addPath(path)
        ctx.strokePath()
    }

    private static func drawBubble(text: String, maxCardWidth: CGFloat, overGlass: Bool, tip: CGPoint?, in ctx: CGContext, bounds: CGRect) {
        guard !text.isEmpty else { return }
        let r = bounds.insetBy(dx: shadowPad, dy: shadowPad)
        let corner: CGFloat = text.contains("\n\n") ? 9.0 : 7.5
        if let tip, !(overGlass && GeekTheme.usesGlassSurface) {
            drawCallout(r, tip: tip, in: ctx)
        } else if !(overGlass && GeekTheme.usesGlassSurface) {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 8, color: MSnipUITheme.rgba(0x00000047).cgColor)
            ctx.fillRoundedRect(r, radius: corner, color: MSnipUITheme.rgba(0x1A1F29F2).cgColor)
            ctx.restoreGState()
            ctx.strokeRoundedRect(r.insetBy(dx: 0.4, dy: 0.4), radius: corner, color: MSnipUITheme.rgba(0xFFFFFF29).cgColor, lineWidth: 0.75)
        }

        let (_, isMultiline, textSz, padX, _, rich) = layoutMetrics(for: text, maxCardWidth: maxCardWidth, overGlass: overGlass)
        if !isMultiline {
            // 单行提示直绘 CTLine（绝不截断成省略号），水平与垂直均按字形真实光学中心对齐
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: activePrimaryColor(overGlass: overGlass)]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
            let drawW = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let drawX = GeekTheme.snap(r.midX - drawW * 0.5)
            ctx.saveGState()
            ctx.textMatrix = .identity
            ctx.translateBy(x: 0, y: r.minY + r.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textPosition = CGPoint(x: drawX, y: GeekTheme.snap(r.midY - font.capHeight * 0.5))
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        } else if let rich {
            let drawW = max(10, r.width - padX * 2 + 1)
            let tr = CGRect(
                x: r.minX + padX,
                y: round(r.midY - textSz.height * 0.5),
                width: drawW,
                height: textSz.height + 4
            )
            rich.draw(with: tr, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
    }
}

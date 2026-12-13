import AppKit
import CoreGraphics
import Foundation
import QuartzCore

/// 专用于全屏覆盖层 / 录屏控制条 / 长截图条 / 贴图悬浮条与设置顶栏胶囊的轻量提示气泡：
/// 解决 macOS 原生 `NSView.toolTip` 响应慢、高层级窗口被遮挡及样式不统一的问题，并支持「标题 + 多行要点」的更新摘要卡片。
@MainActor
enum FloatingTooltipHUD {
    private static var panel: NSPanel?
    private static var bubbleView: TooltipBubbleView?
    private static weak var ownerView: NSView?
    private static var pendingWork: DispatchWorkItem?
    private static var lastVisibleAt: TimeInterval = 0
    private static var currentText: String = ""
    private static var currentAnchor: NSRect = .zero

    static func show(
        _ text: String?,
        anchorRectInView: CGRect,
        of view: NSView,
        preferBelow: Bool = false,
        alignLeading: Bool = false,
        maxCardWidth: CGFloat? = nil
    ) {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let win = view.window, win.isVisible else {
            hide(for: view)
            return
        }
        let screenAnchor = win.convertToScreen(view.convert(anchorRectInView, to: nil))
        if ownerView === view, currentText == raw,
           (panel?.isVisible == true || pendingWork != nil),
           abs(currentAnchor.midX - screenAnchor.midX) < 1, abs(currentAnchor.midY - screenAnchor.midY) < 1 {
            return
        }
        ownerView = view
        currentText = raw
        currentAnchor = screenAnchor
        pendingWork?.cancel()
        pendingWork = nil

        let now = CACurrentMediaTime()
        let isWarm = (panel?.isVisible == true) || (now - lastVisibleAt < 0.28)
        if isWarm {
            present(
                text: raw, anchorScreenRect: screenAnchor, animated: panel?.isVisible != true,
                preferBelow: preferBelow, alignLeading: alignLeading, maxCardWidth: maxCardWidth
            )
        } else {
            let work = DispatchWorkItem { [weak view] in
                MainActor.assumeIsolated {
                    pendingWork = nil
                    guard let view, ownerView === view, view.window?.isVisible == true, !view.isHiddenOrHasHiddenAncestor else { return }
                    present(
                        text: raw, anchorScreenRect: screenAnchor, animated: true,
                        preferBelow: preferBelow, alignLeading: alignLeading, maxCardWidth: maxCardWidth
                    )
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
        if panel?.isVisible == true { lastVisibleAt = CACurrentMediaTime() }
        panel?.orderOut(nil)
        ownerView = nil
        currentText = ""
    }

    private static func present(
        text: String,
        anchorScreenRect: NSRect,
        animated: Bool,
        preferBelow: Bool,
        alignLeading: Bool,
        maxCardWidth: CGFloat?
    ) {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: anchorScreenRect.midX, y: anchorScreenRect.midY)) })
            ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let pad = TooltipBubbleView.shadowPad
        let gap: CGFloat = 6

        let bv = bubbleView ?? TooltipBubbleView()
        bubbleView = bv
        bv.text = text
        bv.maxCardWidth = min(maxCardWidth ?? 560, max(240, vf.width - 24))
        let sz = bv.fittingPanelSize

        let cardW = sz.width - pad * 2
        let cardH = sz.height - pad * 2
        let idealCardX = alignLeading ? round(anchorScreenRect.minX - 4) : round(anchorScreenRect.midX - cardW * 0.5)
        let maxCardX = max(vf.minX + 8, vf.maxX - cardW - 8)
        let clampedCardX = min(max(vf.minX + 8, idealCardX), maxCardX)
        let aboveCardY = round(anchorScreenRect.maxY + gap)
        let belowCardY = round(anchorScreenRect.minY - gap - cardH)
        let cardY: CGFloat
        if preferBelow {
            cardY = (belowCardY >= vf.minY + 6) ? belowCardY : min(vf.maxY - 6 - cardH, aboveCardY)
        } else {
            cardY = (aboveCardY + cardH <= vf.maxY - 6) ? aboveCardY : max(vf.minY + 6, belowCardY)
        }
        let frame = NSRect(x: clampedCardX - pad, y: cardY - pad, width: sz.width, height: sz.height)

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
            bv.isHostedOverGlassBackdrop = true
            np.contentView = MSnipGlassPanelHostView(
                frame: NSRect(origin: .zero, size: sz),
                content: bv,
                role: .floatingReadable,
                isInteractiveGlass: false,
                cardRectProvider: { [weak bv] in (bv?.bounds ?? .zero).insetBy(dx: TooltipBubbleView.shadowPad, dy: TooltipBubbleView.shadowPad) },
                radiusProvider: { [weak bv] in (bv?.text.contains("\n\n") == true) ? 9.0 : 7.5 }
            )
            panel = np
            p = np
        }
        p.appearance = GeekTheme.windowAppearance
        p.setFrame(frame, display: true)
        p.contentView?.frame = NSRect(origin: .zero, size: frame.size)
        bv.frame = NSRect(origin: .zero, size: frame.size)
        (p.contentView as? SurfaceRefreshable)?.refreshSurfaceAppearance()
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
    }

    #if DEBUG
    static func debugMakeBubbleView(text: String, maxCardWidth: CGFloat = 560) -> NSView {
        let bv = TooltipBubbleView()
        bv.text = text
        bv.maxCardWidth = maxCardWidth
        bv.frame = NSRect(origin: .zero, size: bv.fittingPanelSize)
        return bv
    }
    #endif
}

private final class TooltipBubbleView: NSView {
    static let shadowPad: CGFloat = 8
    private static let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
    private static let titleFont = NSFont.systemFont(ofSize: 12.0, weight: .semibold)
    private static let bodyFont = NSFont.systemFont(ofSize: 11.5, weight: .regular)
    private static let textColor = NSColor(srgbRed: 0.96, green: 0.97, blue: 0.99, alpha: 1.0)
    private static let bodyColor = NSColor(srgbRed: 0.85, green: 0.88, blue: 0.94, alpha: 1.0)

    var text: String = ""
    var maxCardWidth: CGFloat = 560
    var isHostedOverGlassBackdrop = false
    override var isFlipped: Bool { true }

    private var activePrimaryColor: NSColor {
        if isHostedOverGlassBackdrop && GeekTheme.usesGlassSurface {
            return GeekTheme.isDark ? Self.textColor : MSnipUITheme.inkPrimary
        }
        return Self.textColor
    }

    private var activeBodyColor: NSColor {
        if isHostedOverGlassBackdrop && GeekTheme.usesGlassSurface {
            return GeekTheme.isDark ? Self.bodyColor : MSnipUITheme.inkSecondary
        }
        return Self.bodyColor
    }

    private func buildRichAttributedString() -> NSAttributedString {
        // 支持「首行标题 + 空行 + 多行更新要点」的层次排版
        if let split = text.range(of: "\n\n") {
            let head = String(text[..<split.lowerBound])
            let body = String(text[split.upperBound...])
            let out = NSMutableAttributedString()
            let headPara = NSMutableParagraphStyle()
            headPara.lineBreakMode = .byWordWrapping
            headPara.paragraphSpacing = 5.5
            out.append(NSAttributedString(string: head + "\n", attributes: [
                .font: Self.titleFont,
                .foregroundColor: activePrimaryColor,
                .paragraphStyle: headPara
            ]))
            let bodyPara = NSMutableParagraphStyle()
            bodyPara.lineBreakMode = .byWordWrapping
            bodyPara.lineSpacing = 3.0
            bodyPara.paragraphSpacing = 2.5
            bodyPara.headIndent = 9.0
            out.append(NSAttributedString(string: body, attributes: [
                .font: Self.bodyFont,
                .foregroundColor: activeBodyColor,
                .paragraphStyle: bodyPara
            ]))
            return out
        }
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byWordWrapping
        para.lineSpacing = 2.5
        return NSAttributedString(string: text, attributes: [
            .font: Self.font,
            .foregroundColor: activePrimaryColor,
            .paragraphStyle: para
        ])
    }

    private func layoutMetrics() -> (cardSize: CGSize, isMultiline: Bool, textSize: CGSize, padX: CGFloat, padY: CGFloat, rich: NSAttributedString?) {
        let singlePadX: CGFloat = 10, singlePadY: CGFloat = 5
        let maxSingleTextW = max(120, maxCardWidth - singlePadX * 2)
        if !text.contains("\n") {
            let singleW = GeekTheme.measureTextWidth(text, font: Self.font)
            if ceil(singleW) + 2 <= maxSingleTextW {
                let lineH = ceil(Self.font.ascender - Self.font.descender)
                let cardW = ceil(singleW) + singlePadX * 2 + 2
                let cardH = max(24, lineH + singlePadY * 2)
                return (CGSize(width: cardW, height: cardH), false, CGSize(width: ceil(singleW), height: lineH), singlePadX, singlePadY, nil)
            }
        }
        let hasSectionSplit = text.contains("\n\n")
        let padX: CGFloat = hasSectionSplit ? 12 : 10
        let padY: CGFloat = hasSectionSplit ? 9 : 6
        let maxTextW = max(120, maxCardWidth - padX * 2)
        let rich = buildRichAttributedString()
        let br = rich.boundingRect(
            with: NSSize(width: maxTextW, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let textW = min(maxTextW, ceil(br.width) + 2)
        let textH = ceil(br.height)
        return (
            CGSize(width: textW + padX * 2, height: max(24, textH + padY * 2)),
            true,
            CGSize(width: textW, height: textH),
            padX,
            padY,
            rich
        )
    }

    var fittingPanelSize: NSSize {
        let c = layoutMetrics().cardSize
        return NSSize(width: c.width + Self.shadowPad * 2, height: c.height + Self.shadowPad * 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, !text.isEmpty else { return }
        let r = bounds.insetBy(dx: Self.shadowPad, dy: Self.shadowPad)
        let corner: CGFloat = text.contains("\n\n") ? 9.0 : 7.5
        if !(isHostedOverGlassBackdrop && GeekTheme.usesGlassSurface) {
            let path = CGPath(roundedRect: r, cornerWidth: corner, cornerHeight: corner, transform: nil)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 8, color: NSColor.black.withAlphaComponent(0.28).cgColor)
            ctx.setFillColor(NSColor(srgbRed: 0.10, green: 0.12, blue: 0.16, alpha: 0.95).cgColor)
            ctx.addPath(path); ctx.fillPath()
            ctx.restoreGState()

            ctx.saveGState()
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
            ctx.setLineWidth(0.75)
            ctx.addPath(CGPath(roundedRect: r.insetBy(dx: 0.4, dy: 0.4), cornerWidth: corner, cornerHeight: corner, transform: nil))
            ctx.strokePath()
            ctx.restoreGState()
        }

        let (_, isMultiline, textSz, padX, _, rich) = layoutMetrics()
        if !isMultiline {
            // 单行提示直绘 CTLine（绝不截断成省略号），水平与垂直均按字形真实光学中心对齐
            let attrs: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: activePrimaryColor]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
            let drawW = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let drawX = GeekTheme.snap(r.midX - drawW * 0.5)
            ctx.saveGState()
            ctx.textMatrix = .identity
            ctx.translateBy(x: 0, y: r.minY + r.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textPosition = CGPoint(x: drawX, y: GeekTheme.snap(r.midY - Self.font.capHeight * 0.5))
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

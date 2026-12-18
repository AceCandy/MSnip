import AppKit
import CoreGraphics
import Foundation
import MSnipCore
import QuartzCore

/// 独立 120Hz 透明 GPU 图层承载的四向像素卡尺视图（零主画布重绘，@1x / @2x 均像素级锐利）
final class OverlayCaliperLayerView: NSView {
    weak var ownerOverlay: OverlayView?
    var measurement: PixelCaliperResult? { didSet { if oldValue != measurement { needsDisplay = true } } }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext,
              let owner = ownerOverlay,
              let m = measurement else { return }

        let s = max(1.0, owner.snapshot.scaleFactor)
        let cx = (CGFloat(m.originX) + 0.5) / s
        let cy = (CGFloat(m.originY) + 0.5) / s
        let leftX = CGFloat(m.leftPx) / s
        let rightX = CGFloat(m.rightPx + 1) / s
        let topY = CGFloat(m.topPx) / s
        let bottomY = CGFloat(m.bottomPx + 1) / s

        let coral = MSnipUITheme.rgba(0xF64160FF) // #F64160
        let halo = MSnipUITheme.rgba(0x0000008C)

        // 1) 淡珊瑚色测距区间微提示框（仅四边均命中有效 UI 边界且非整屏时轻柔描出轮廓）
        let rectW = rightX - leftX
        let rectH = bottomY - topY
        if m.hitLeft && m.hitRight && m.hitTop && m.hitBottom,
           rectW >= 4, rectH >= 4,
           rectW < bounds.width * 0.95 || rectH < bounds.height * 0.95 {
            let box = CGRect(x: leftX, y: topY, width: rectW, height: rectH)
            ctx.saveGState()
            ctx.setFillColor(coral.withAlphaComponent(0.06).cgColor)
            ctx.fill(box)
            ctx.setStrokeColor(coral.withAlphaComponent(0.32).cgColor)
            ctx.setLineWidth(1.0)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.stroke(box.insetBy(dx: 0.5, dy: 0.5))
            ctx.restoreGState()
        }

        // 2) 四向 1px 清晰珊瑚红测距射线 + 端帽（双层暗描边保底，亮/暗背景均高对比）
        let capHalf: CGFloat = 4.5
        let drawRays: (CGColor, CGFloat) -> Void = { color, width in
            ctx.saveGState()
            ctx.setStrokeColor(color)
            ctx.setLineWidth(width)
            // 水平射线 + 左右端帽
            ctx.move(to: CGPoint(x: leftX, y: cy)); ctx.addLine(to: CGPoint(x: rightX, y: cy))
            if m.hitLeft {
                ctx.move(to: CGPoint(x: leftX + 0.5, y: cy - capHalf)); ctx.addLine(to: CGPoint(x: leftX + 0.5, y: cy + capHalf))
            }
            if m.hitRight {
                ctx.move(to: CGPoint(x: rightX - 0.5, y: cy - capHalf)); ctx.addLine(to: CGPoint(x: rightX - 0.5, y: cy + capHalf))
            }
            // 垂直射线 + 上下端帽
            ctx.move(to: CGPoint(x: cx, y: topY)); ctx.addLine(to: CGPoint(x: cx, y: bottomY))
            if m.hitTop {
                ctx.move(to: CGPoint(x: cx - capHalf, y: topY + 0.5)); ctx.addLine(to: CGPoint(x: cx + capHalf, y: topY + 0.5))
            }
            if m.hitBottom {
                ctx.move(to: CGPoint(x: cx - capHalf, y: bottomY - 0.5)); ctx.addLine(to: CGPoint(x: cx + capHalf, y: bottomY - 0.5))
            }
            ctx.strokePath()
            ctx.restoreGState()
        }
        drawRays(halo.cgColor, 2.5)
        drawRays(coral.cgColor, 1.2)

        // 3) 水平与垂直像素净距读数胶囊（自动避开十字中心与屏幕边界，零重叠）
        let hText = "\(m.widthPx) px"
        let vText = "\(m.heightPx) px"
        let hSz = Self.measureBadge(hText)
        let vSz = Self.measureBadge(vText)

        // 水平读数放在较宽一侧线段中点上方（避开十字中心与放大镜）
        let leftSegW = cx - leftX
        let rightSegW = rightX - cx
        let hAnchorX: CGFloat = (leftSegW >= rightSegW)
            ? (leftSegW >= hSz.width + 12 ? (leftX + leftSegW * 0.5) : (leftX + rectW * 0.5))
            : (rightSegW >= hSz.width + 12 ? (cx + rightSegW * 0.5) : (leftX + rectW * 0.5))
        let hY = (cy - hSz.height - 6 >= 8) ? (cy - hSz.height - 6) : (cy + 7)
        let hRect = CGRect(
            x: round(min(max(8, hAnchorX - hSz.width * 0.5), bounds.width - hSz.width - 8)),
            y: round(hY),
            width: hSz.width,
            height: hSz.height
        )

        // 垂直读数放在较长一侧线段中点右侧（与水平读数防碰撞）
        let topSegH = cy - topY
        let bottomSegH = bottomY - cy
        let vAnchorY: CGFloat = (topSegH >= bottomSegH)
            ? (topSegH >= vSz.height + 12 ? (topY + topSegH * 0.5) : (topY + rectH * 0.5))
            : (bottomSegH >= vSz.height + 12 ? (cy + bottomSegH * 0.5) : (topY + rectH * 0.5))
        let vX = (cx + 8 + vSz.width <= bounds.width - 8) ? (cx + 8) : (cx - vSz.width - 8)
        var vRect = CGRect(
            x: round(min(max(8, vX), bounds.width - vSz.width - 8)),
            y: round(min(max(8, vAnchorY - vSz.height * 0.5), bounds.height - vSz.height - 8)),
            width: vSz.width,
            height: vSz.height
        )
        if vRect.intersects(hRect.insetBy(dx: -4, dy: -4)) {
            let shiftedY = (cy + 10 + vSz.height <= bounds.height - 8) ? (cy + 10) : max(8, hRect.minY - vSz.height - 6)
            vRect.origin.y = round(shiftedY)
        }

        Self.drawBadge(ctx: ctx, rect: hRect, text: hText, bg: coral)
        Self.drawBadge(ctx: ctx, rect: vRect, text: vText, bg: coral)
    }

    private static let badgeAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 11.0, weight: .bold),
        .foregroundColor: NSColor.white
    ]

    private static func measureBadge(_ text: String) -> CGSize {
        let sz = (text as NSString).size(withAttributes: badgeAttrs)
        return CGSize(width: ceil(sz.width + 12), height: 19)
    }

    private static func drawBadge(ctx: CGContext, rect: CGRect, text: String, bg: NSColor) {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 4, color: MSnipUITheme.rgba(0x00000052).cgColor)
        ctx.fillRoundedRect(rect, radius: 5.0, color: bg.cgColor)
        ctx.restoreGState()

        GeekTheme.drawText(
            text,
            in: rect.insetBy(dx: 2, dy: 0),
            font: .monospacedDigitSystemFont(ofSize: 11.0, weight: .bold),
            color: .white,
            align: .center
        )
    }
}

extension OverlayView {
    /// 同步 120Hz 四向像素卡尺图层状态与实时测距结果
    func syncCaliperView() {
        guard caliperActive, !isDraggingSelectionBox, !isEditingText,
              let sample = samplePixelAtCursor(),
              let res = PixelCaliper.measure(atX: sample.px, y: sample.py, in: snapshot.sampler) else {
            if !caliperView.isHidden { caliperView.isHidden = true }
            caliperView.measurement = nil
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if caliperView.frame != bounds { caliperView.frame = bounds }
        if caliperView.isHidden { caliperView.isHidden = false }
        CATransaction.commit()
        caliperView.measurement = res
    }
}

// MARK: - 画布快捷键提示浮层

/// 独立 GPU 快捷键提示卡布局调度 + 锁定选区描边与手柄绘制扩展（零全屏 `blur: 22` CPU 重绘）
extension OverlayView {
    /// 计算当前屏幕安全内边距（贴近可见区角落留白，自动避让底部/侧边 Dock 与顶部菜单栏）
    private func safeOverlayMargins() -> (left: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat) {
        let sf = snapshot.screen.frame
        let vf = snapshot.screen.visibleFrame
        let dockLeft = max(0, vf.minX - sf.minX)
        let dockRight = max(0, sf.maxX - vf.maxX)
        let menuTop = max(0, sf.maxY - vf.maxY)
        let dockBottom = max(0, vf.minY - sf.minY)
        return (
            left: round(dockLeft + 20),
            right: round(dockRight + 20),
            top: round(menuTop + 20),
            bottom: round(dockBottom + 24)
        )
    }

    private var autoSnapTipRow: (key: String, desc: String) {
        (keyUpper(.toggleAutoSnap), autoSnapEnabled ? L("关闭自动识别") : L("开启自动识别"))
    }

    private func currentShortcutTipRows() -> [(key: String, desc: String)] {
        if isRecordingMode {
            let cancelKey = "\(L("Esc · 右键")) / \(keyUpper(.cancel))"
            return selection == nil
                ? [autoSnapEnabled ? (L("单击 / 拖拽"), L("吸附窗口 / 框选录屏区")) : (L("拖拽"), L("框选录屏区")),
                   (L("滚轮 / 方向键"), L("切窗口层级 / 1px 微调")), autoSnapTipRow, (keyUpper(.record), L("切换回截图模式")), (cancelKey, L("退出录屏"))]
                : [(L("↩ / 双击"), L("开始 3-2-1 倒计时录屏")), (L("方向键"), L("1px 微调录屏选区")), ("\(keyUpper(.snapWindow)) / \(keyUpper(.eraser))", L("对齐窗口 / 上次选区")), (keyUpper(.record), L("切换回截图模式")), (cancelKey, L("重选区域 / 直接退出"))]
        }
        // 原位译文显示时只列翻译相关的键：放在键帽里比挤在 Toast 一行字里清楚
        if inPlaceTranslationReady {
            return [
                ("↩", L("复制带译文的截图")),
                ("⇧ + ↩", L("只复制译文文字")),
                // 截图里的单键与全局「桌面贴图」热键做的是同一件事，一起列出免得以为是两个功能
                (activePinCombo.map { "\(keyUpper(.pin)) / \($0.displayString)" } ?? keyUpper(.pin), L("贴到桌面")),
                (L("按住鼠标"), L("对比原文")),
                (L("右键"), L("切换目标语种")),
                ("\(keyUpper(.translate)) / Esc", L("收起译文"))
            ]
        }
        if selection == nil {
            return [
                ("\(keyUpper(.copy)) / Tab", L("复制色值 / 切格式")),
                ("\(keyUpper(.caliper)) / \(keyUpper(.copyCoord))", L("像素测距 / 复制坐标")),
                ("\(keyUpper(.backdropOrCoord)) / \(keyUpper(.toggleMagnifier))", L("相对坐标 / 显隐放大镜")),
                ("\(keyUpper(.pin)) / \(keyUpper(.quickSave))", L("直接贴图 / 一键快存")),
                ("\(keyUpper(.ocr)) / \(keyUpper(.translate))", L("识字 / 原位翻译")),
                ("\(keyUpper(.longShot)) / \(keyUpper(.record))", L("长截图 / 录视频")),
                ("\(keyUpper(.eraser)) / \(keyUpper(.snapWindow))", L("上次选区 / 对齐窗口")),
                (L("滚轮 / 方向键"), L("切层级 / 1px 微调")),
                autoSnapTipRow
            ]
        }
        let tools = [keyUpper(.rect), keyUpper(.arrow), keyUpper(.pen), keyUpper(.text), keyUpper(.mosaic), keyUpper(.eraser)].joined(separator: " ")
        return [
            ("\(keyUpper(.copy)) / ↩", L("复制截图并退出")),
            ("\(keyUpper(.pin)) / \(keyUpper(.quickSave))", L("贴图 / 一键快存")),
            (tools, L("框 箭 笔 字 马赛克 橡皮")),
            ("↑↓←→ / ⌘Z", L("调工具大小 / 撤销")),
            ("\(keyUpper(.ocr)) / ⇧\(keyUpper(.ocr)) / \(keyUpper(.translate))", L("识字 / 公式 / 翻译")),
            ("\(keyUpper(.longShot)) / \(keyUpper(.record))", L("长截图 / 录制视频")),
            ("\(L("Esc · 右键")) / \(keyUpper(.cancel))", L("逐层退回 / 直接退出"))
        ]
    }

    /// 更新独立 GPU 快捷键提示卡内容与自适应避让位置（内容缓存零重复绘制，避开工具栏、选区与光标）
    func syncShortcutTipsView() {
        guard showShortcutTips, !isEditingText else {
            if !shortcutTipsView.isHidden { shortcutTipsView.isHidden = true }
            cachedTipsTriggerZones = []
            return
        }

        let hideKey = keyUpper(.toggleTips)
        let sig = "\(isRecordingMode)|\(selection != nil)|\(inPlaceTranslationReady)|\(activePinCombo?.displayString ?? "")|\(autoSnapEnabled)|\(keyUpper(.toggleAutoSnap))|\(hideKey)|\(keyUpper(.copy))\(keyUpper(.caliper))\(keyUpper(.copyCoord))\(keyUpper(.backdropOrCoord))\(keyUpper(.toggleMagnifier))\(keyUpper(.pin))\(keyUpper(.quickSave))\(keyUpper(.ocr))\(keyUpper(.translate))\(keyUpper(.longShot))\(keyUpper(.record))\(keyUpper(.eraser))\(keyUpper(.snapWindow))\(keyUpper(.rect))\(keyUpper(.arrow))\(keyUpper(.pen))\(keyUpper(.text))\(keyUpper(.mosaic))"
        let cardSize = shortcutTipsView.updateContentIfNeeded(signature: sig, rows: { currentShortcutTipRows() }, hideKey: hideKey)
        let m = safeOverlayMargins()
        let safeBounds = CGRect(
            x: m.left,
            y: m.top,
            width: max(0, bounds.width - m.left - m.right),
            height: max(0, bounds.height - m.top - m.bottom)
        )
        // 提示卡回落到选区内部四角时，与框内主工具栏使用一致的 12pt 屏幕边缘/Dock 安全界，保证底边完全齐平
        let sf = snapshot.screen.frame
        let vf = snapshot.screen.visibleFrame
        let inLeft = round(max(0, vf.minX - sf.minX) + 12)
        let inRight = round(max(0, sf.maxX - vf.maxX) + 12)
        let inTop = round(max(12, max(0, sf.maxY - vf.maxY) + 12))
        let inBottom = round(max(12, max(0, vf.minY - sf.minY) + 12))
        let innerSafeBounds = CGRect(
            x: inLeft,
            y: inTop,
            width: max(0, bounds.width - inLeft - inRight),
            height: max(0, bounds.height - inTop - inBottom)
        )

        var obstacles: [CGRect] = []
        if !toolbar.isHidden { obstacles.append(toolbar.frame) }
        if !subbar.isHidden { obstacles.append(subbar.frame) }
        if !sidePills.isHidden { obstacles.append(sidePills.frame) }
        if !cornerSlider.isHidden { obstacles.append(cornerSlider.frame) }
        if !watermarkPanel.isHidden { obstacles.append(watermarkPanel.frame) }
        if !saveMenu.isHidden { obstacles.append(saveMenu.frame) }
        if !hudPillView.isHidden { obstacles.append(hudPillView.frame) }
        for b in qrBanners where !b.isHidden { obstacles.append(b.frame) }

        let prevOrigin = shortcutTipsView.isHidden ? nil : shortcutTipsView.frame.origin
        // 没有别处可放时也保留光标占用的区域，离开任一候选位即重新布局。
        let placement = OverlayShortcutTipsLayout.placement(
            cardSize: cardSize,
            safeBounds: safeBounds,
            innerSafeBounds: innerSafeBounds,
            selection: selection,
            hardObstacles: obstacles,
            cursorPoint: lastMousePoint,
            previousOrigin: prevOrigin
        )
        cachedTipsTriggerZones = placement.triggerZones
        guard let origin = placement.origin else {
            if !shortcutTipsView.isHidden { shortcutTipsView.isHidden = true }
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if shortcutTipsView.frame.origin != origin { shortcutTipsView.setFrameOrigin(origin) }
        if shortcutTipsView.isHidden { shortcutTipsView.isHidden = false }
        CATransaction.commit()
    }

    func selectionHudText(for sel: CGRect, cornerRadius: CGFloat) -> (primary: String, detail: String?) {
        let s = snapshot.scaleFactor
        let pxW = Int((sel.width * s).rounded()), pxH = Int((sel.height * s).rounded())
        let sizeText = "\(pxW) × \(pxH)"
        let primary = isRecordingMode ? "\(L("录屏 · "))\(sizeText)" : sizeText
        var parts: [String] = []
        if isRecordingMode {
            parts.append(toolbar.recordingFormat.badgeTitle)
        } else {
            if cornerRadius > 0.5 { parts.append(L("圆角 %@%", Int((cornerRadiusRatio * 100).rounded()))) }
            if let trTag = inPlaceTranslateHUDTag { parts.append(trTag) }
        }
        return (primary, parts.isEmpty ? nil : "· " + parts.joined(separator: " · "))
    }

    func drawSelectionChrome(ctx: CGContext, sel: CGRect, cornerRadius: CGFloat) {
        ctx.saveGState()
        let borderCol = isRecordingMode ? MSnipUITheme.danger : MSnipUITheme.rgba(0x2994FFFF)
        ctx.setStrokeColor(borderCol.cgColor)
        ctx.setLineWidth(2.0)
        if cornerRadius > 0.5 {
            ctx.addPath(CGPath(roundedRect: sel, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
            ctx.strokePath()
        } else {
            ctx.stroke(sel)
        }

        Self.drawSelectionHandles(ctx: ctx, sel: sel, cornerRadius: cornerRadius, borderCol: borderCol)
        ctx.restoreGState()
    }

    static func drawSelectionHandles(ctx: CGContext, sel: CGRect, cornerRadius: CGFloat, borderCol: NSColor) {
        ctx.saveGState()
        for handle in ResizeHandle.allCases {
            let p = handle.point(in: sel, cornerRadius: cornerRadius)
            let hr = CGRect(x: p.x - 4.75, y: p.y - 4.75, width: 9.5, height: 9.5)
            ctx.setFillColor(borderCol.cgColor)
            ctx.fillEllipse(in: hr)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(2.0)
            ctx.strokeEllipse(in: hr)
        }
        ctx.restoreGState()
    }
}

// MARK: - 快存目标目录弹出菜单

/// 截图工具栏「下载保存」按钮的悬浮快捷目录选择弹层（渲染在 OverlayView 内部，零层级遮挡、点击目录秒存）
final class OverlaySaveMenuView: GlassOverlayBarView {
    enum Choice {
        case folder(String)
        case saveAsPanel
    }

    private final class Row {
        let title: String
        let subtitle: String?
        let symbol: String
        let tint: NSColor
        let choice: Choice
        let rect: CGRect

        init(title: String, subtitle: String?, symbol: String, tint: NSColor, choice: Choice, rect: CGRect) {
            self.title = title; self.subtitle = subtitle; self.symbol = symbol
            self.tint = tint; self.choice = choice; self.rect = rect
        }
    }

    var onChoice: ((Choice) -> Void)?

    private var rows: [Row] = []
    private var sepY: CGFloat = 0
    private var hoveredIdx: Int? { didSet { if oldValue != hoveredIdx { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    static let menuWidth: CGFloat = 204
    private static let rowH: CGFloat = 28

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.menuWidth, height: 180), cornerRadius: 9.5)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = MSnipUITheme.rgba(0x0A1429FF).cgColor
        layer?.shadowOpacity = 0.22
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: 4)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    func reload(folders: [QuickSaveFolder]) {
        var built: [Row] = []
        var y: CGFloat = 6
        let w = Self.menuWidth - 10

        for f in folders {
            let shortPath = f.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            built.append(Row(
                title: f.title,
                subtitle: shortPath,
                symbol: f.symbol,
                tint: f.isDefault ? MSnipUITheme.accent : MSnipUITheme.inkSecondary,
                choice: .folder(f.path),
                rect: CGRect(x: 5, y: y, width: w, height: Self.rowH)
            ))
            y += Self.rowH
        }

        sepY = y + 3
        y += 7

        built.append(Row(
            title: L("另存为 / 其他位置…"),
            subtitle: L("自由选择文件夹或修改文件名 (⌘S / ⇧S)"),
            symbol: "folder.badge.plus",
            tint: MSnipUITheme.accent,
            choice: .saveAsPanel,
            rect: CGRect(x: 5, y: y, width: w, height: Self.rowH)
        ))
        y += Self.rowH + 6

        rows = built
        hoveredIdx = nil
        setFrameSize(NSSize(width: Self.menuWidth, height: y))
        needsDisplay = true
    }

    override var isHidden: Bool {
        didSet { if isHidden { clearHover() } }
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(atLocalPoint: convert(event.locationInWindow, from: nil))
    }

    func updateHover(atLocalPoint p: CGPoint) {
        let idx = rows.firstIndex(where: { $0.rect.contains(p) })
        if idx != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        if hoveredIdx != idx { hoveredIdx = idx }
        if let i = idx, rows.indices.contains(i), let sub = rows[i].subtitle {
            FloatingTooltipHUD.show(sub, anchorRectInView: rows[i].rect, of: self)
        } else {
            FloatingTooltipHUD.hide(for: self)
        }
    }

    func clearHover() {
        FloatingTooltipHUD.hide(for: self)
        if hoveredIdx != nil { hoveredIdx = nil }
    }

    override func mouseExited(with event: NSEvent) { clearHover() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { clearHover() }
    }

    override func mouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        let p = convert(event.locationInWindow, from: nil)
        guard let hit = rows.first(where: { $0.rect.contains(p) }) else { return }
        onChoice?(hit.choice)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if !glassCompanion.sync(for: self) {
            MSnipUITheme.drawPorcelainBar(ctx: ctx, bounds: bounds, radius: 9.5)
        }

        ctx.saveGState()
        ctx.setFillColor(MSnipUITheme.borderHairline.cgColor)
        ctx.fill(CGRect(x: 10, y: sepY, width: bounds.width - 20, height: 1))
        ctx.restoreGState()

        for (i, row) in rows.enumerated() {
            let hov = (hoveredIdx == i)
            if hov {
                ToolbarView.drawButtonBg(ctx: ctx, rect: row.rect, active: false, hovered: true)
            }
            let iconRect = CGRect(x: row.rect.minX + 7, y: row.rect.minY, width: 16, height: row.rect.height)
            ToolbarView.drawSymbol(row.symbol, in: iconRect, alpha: 0.94, tint: hov ? MSnipUITheme.accent : row.tint)

            GeekTheme.drawText(
                row.title,
                in: CGRect(
                    x: round(iconRect.maxX + 6),
                    y: row.rect.minY,
                    width: max(24, row.rect.maxX - iconRect.maxX - 14),
                    height: row.rect.height
                ),
                font: .systemFont(ofSize: 12.0, weight: hov ? .semibold : .medium),
                color: hov ? MSnipUITheme.accent : MSnipUITheme.inkPrimary
            )
        }
    }
}

/// 独立缓存的尺寸/状态胶囊视图（主次分色 + 四向外部避让 + 静态 `shadowPath`，过渡滑行期间仅 GPU 移动坐标，零文本重绘）
final class OverlayHudPillView: GlassOverlayBarView {
    private static let primaryFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
    private static let detailFont = NSFont.monospacedDigitSystemFont(ofSize: 11.0, weight: .medium)
    private static let primaryAttrs: [NSAttributedString.Key: Any] = [.font: primaryFont]
    private static let detailAttrs: [NSAttributedString.Key: Any] = [.font: detailFont]

    private var currentPrimary: String = ""
    private var currentDetail: String = ""
    private var primaryW: CGFloat = 0
    private var detailW: CGFloat = 0

    override var isFlipped: Bool { true }

    init(frame frameRect: NSRect = .zero) {
        super.init(frame: frameRect, cornerRadius: 5.5)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.14
        layer?.shadowRadius = 5
        layer?.shadowOffset = CGSize(width: 0, height: -1.5)
        isHidden = true
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(
        primary: String?,
        detail: String? = nil,
        anchorRect: CGRect?,
        containerBounds: CGRect,
        avoidRects: [CGRect] = [],
        topMargin: CGFloat = 8
    ) {
        guard let primary, !primary.isEmpty, let anchor = anchorRect else {
            if !isHidden { isHidden = true }
            return
        }
        let nextDetail = detail ?? ""
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if primary != currentPrimary || nextDetail != currentDetail {
            currentPrimary = primary
            currentDetail = nextDetail
            primaryW = ceil((primary as NSString).size(withAttributes: Self.primaryAttrs).width)
            detailW = nextDetail.isEmpty ? 0 : ceil((nextDetail as NSString).size(withAttributes: Self.detailAttrs).width)
            let w = primaryW + (detailW > 0 ? (5 + detailW) : 0) + 14
            let h: CGFloat = 21
            if frame.size != NSSize(width: w, height: h) {
                setFrameSize(NSSize(width: w, height: h))
                layer?.shadowPath = CGPath(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerWidth: 5.5, cornerHeight: 5.5, transform: nil)
            }
            needsDisplay = true
        }
        let origin = Geometry.hudPillOrigin(
            pillSize: frame.size, anchor: anchor, containerBounds: containerBounds,
            avoidRects: avoidRects, topMargin: topMargin
        )
        if frame.origin != origin { setFrameOrigin(origin) }
        if isHidden { isHidden = false }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !currentPrimary.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        if !glassCompanion.sync(for: self) {
            let pill = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 5.5, cornerHeight: 5.5, transform: nil)
            ctx.setFillColor(MSnipUITheme.cardBg.withAlphaComponent(0.95).cgColor)
            ctx.addPath(pill); ctx.fillPath()
            ctx.setStrokeColor(MSnipUITheme.borderStrong.cgColor)
            ctx.setLineWidth(1.0)
            ctx.addPath(pill); ctx.strokePath()
        }
        let x: CGFloat = 7
        GeekTheme.drawText(currentPrimary, in: CGRect(x: x, y: 0, width: primaryW + 1, height: bounds.height),
                           font: Self.primaryFont, color: MSnipUITheme.inkPrimary, align: .left)
        if !currentDetail.isEmpty {
            GeekTheme.drawText(currentDetail, in: CGRect(x: x + primaryW + 5, y: 0, width: detailW + 1, height: bounds.height),
                               font: Self.detailFont, color: MSnipUITheme.inkSecondary, align: .left)
        }
    }
}

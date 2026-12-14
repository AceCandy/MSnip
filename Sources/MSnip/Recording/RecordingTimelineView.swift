import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 剪映式磁吸单轨片段时间轴：
/// - 每个保留片段独立呈现为圆角胶片卡片，切口缝隙清晰可见，删除后前后自动磁吸拼紧
/// - 单击任意片段卡片选中，选中块左右带粗白/蓝边缘手柄，可无损向内缩进或向外拉回源画面
/// - 全高播放指针贯穿轨道，点击或拖动即可精准追帧定位，拖拽时顶部浮现实时时间气泡
final class RecordingTimelineView: NSView {
    var totalSourceDuration: Double = 1.0 { didSet { needsDisplay = true } }
    var clips: [MediaTimeRange] = [] { didSet { needsDisplay = true } }
    var speedMultiplier: Double = 1.0 { didSet { needsDisplay = true } }
    var selectedClipIndex: Int = 0 { didSet { needsDisplay = true } }
    /// 当前指针在磁吸轨道上的时间（单位：未折算倍速的源保留秒数 `0...keptDuration`）
    var playheadTimelineSec: Double = 0.0 { didSet { needsDisplay = true } }
    /// 按源视频全长均匀采样的缩略图池（拆分/删段/微调边缘时自动按片段起止时间重新映射帧图）
    var sourceThumbnails: [CGImage?] = [] { didSet { needsDisplay = true } }
    var isInteractive: Bool = true { didSet { if !isInteractive { dragging = nil } } }

    var onSelectClip: ((Int) -> Void)?
    var onScrubTimeline: ((Double, Int) -> Void)?
    var onBeginEdgeTrim: (() -> Void)?
    var onEdgeTrimChanged: ((Int, Bool, Double) -> Void)?
    var onEndEdgeTrim: (() -> Void)?

    private enum DragTarget: Equatable {
        case clipStart(Int, anchorX: CGFloat, anchorStartSec: Double, secPerPt: Double)
        case clipEnd(Int, anchorX: CGFloat, anchorEndSec: Double, secPerPt: Double)
        case playhead
    }

    private var dragging: DragTarget? { didSet { needsDisplay = true } }
    private var hoveredClipIndex: Int? { didSet { if oldValue != hoveredClipIndex { needsDisplay = true } } }
    private var activeEdgeCallout: (x: CGFloat, text: String)? { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private static let seamGap: CGFloat = 4
    private var trackRect: CGRect { CGRect(x: 12, y: 24, width: max(40, bounds.width - 24), height: 38) }

    private var keptDuration: Double { max(0.08, clips.reduce(0.0) { $0 + $1.duration }) }

    /// 计算每张磁吸片段卡片在轨道上的像素矩形（自动留出切口缝隙并保证短片段最小可见宽度）
    private func clipCardRects() -> [CGRect] {
        guard !clips.isEmpty else { return [] }
        let tr = trackRect
        let totalGap = CGFloat(max(0, clips.count - 1)) * Self.seamGap
        let availW = max(20, tr.width - totalGap)
        let dur = keptDuration
        var widths = clips.map { max(18, CGFloat($0.duration / dur) * availW) }
        let sumW = widths.reduce(0, +)
        if sumW > availW + 0.5 {
            let scale = availW / sumW
            widths = widths.map { max(10, $0 * scale) }
        }
        var x = tr.minX
        return widths.map { w in
            defer { x += w + Self.seamGap }
            return CGRect(x: x, y: tr.minY, width: w, height: tr.height)
        }
    }

    private func xPosition(forTimelineSec t: Double) -> CGFloat {
        let rects = clipCardRects()
        guard !rects.isEmpty else { return trackRect.minX }
        let clamped = max(0, min(keptDuration, t))
        var acc = 0.0
        for (i, clip) in clips.enumerated() {
            let nextAcc = acc + clip.duration
            if clamped <= nextAcc + 0.0001 || i == clips.count - 1 {
                let frac = clip.duration > 0.0001 ? min(1, max(0, (clamped - acc) / clip.duration)) : 0
                return rects[i].minX + CGFloat(frac) * rects[i].width
            }
            acc = nextAcc
        }
        return rects.last?.maxX ?? trackRect.maxX
    }

    private func timelinePosition(forX x: CGFloat) -> (timelineSec: Double, clipIndex: Int) {
        let rects = clipCardRects()
        guard !rects.isEmpty else { return (0, 0) }
        var acc = 0.0
        for (i, rect) in rects.enumerated() {
            let nextMinX = (i + 1 < rects.count) ? rects[i + 1].minX : rect.maxX
            let splitMid = (i + 1 < rects.count) ? (rect.maxX + nextMinX) * 0.5 : CGFloat.greatestFiniteMagnitude
            if x <= splitMid || i == rects.count - 1 {
                let frac = rect.width > 1 ? Double(min(1, max(0, (x - rect.minX) / rect.width))) : 0
                return (acc + frac * clips[i].duration, i)
            }
            acc += clips[i].duration
        }
        return (keptDuration, max(0, clips.count - 1))
    }

    private func hitEdgeHandle(at p: CGPoint) -> (clipIndex: Int, isStart: Bool)? {
        let rects = clipCardRects()
        guard !rects.isEmpty else { return nil }
        // 优先检测已选中片段的左右白边手柄，其次允许直接拖拽任意卡片边缘（零排序、零临时数组分配）
        func checkIndex(_ idx: Int) -> (clipIndex: Int, isStart: Bool)? {
            let r = rects[idx]
            let hitR: CGFloat = (idx == selectedClipIndex) ? 10 : 7
            let dl = abs(p.x - r.minX)
            let dr = abs(p.x - r.maxX)
            if p.y >= r.minY - 4 && p.y <= r.maxY + 4 {
                if dl <= hitR && dl <= dr { return (idx, true) }
                if dr <= hitR { return (idx, false) }
            }
            return nil
        }
        if rects.indices.contains(selectedClipIndex), let hit = checkIndex(selectedClipIndex) { return hit }
        for idx in rects.indices where idx != selectedClipIndex {
            if let hit = checkIndex(idx) { return hit }
        }
        return nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    override func mouseMoved(with event: NSEvent) {
        guard isInteractive else { hoveredClipIndex = nil; NSCursor.arrow.set(); return }
        let p = convert(event.locationInWindow, from: nil)
        guard trackRect.insetBy(dx: -10, dy: -6).contains(p) else {
            hoveredClipIndex = nil; NSCursor.arrow.set(); return
        }
        if hitEdgeHandle(at: p) != nil {
            NSCursor.resizeLeftRight.set()
            return
        }
        let rects = clipCardRects()
        hoveredClipIndex = rects.firstIndex(where: { $0.contains(p) })
        NSCursor.pointingHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        hoveredClipIndex = nil
        if dragging == nil { NSCursor.arrow.set() }
    }

    override func mouseDown(with event: NSEvent) {
        guard isInteractive, !clips.isEmpty else { return }
        let p = convert(event.locationInWindow, from: nil)
        if let edge = hitEdgeHandle(at: p), clips.indices.contains(edge.clipIndex) {
            selectedClipIndex = edge.clipIndex
            onSelectClip?(edge.clipIndex)
            let secPerPt = max(0.002, keptDuration / Double(max(40, trackRect.width)))
            let clip = clips[edge.clipIndex]
            dragging = edge.isStart
                ? .clipStart(edge.clipIndex, anchorX: p.x, anchorStartSec: clip.start, secPerPt: secPerPt)
                : .clipEnd(edge.clipIndex, anchorX: p.x, anchorEndSec: clip.end, secPerPt: secPerPt)
            NSCursor.resizeLeftRight.set()
            onBeginEdgeTrim?()
            updateDrag(at: p.x)
            return
        }

        dragging = .playhead
        let hit = timelinePosition(forX: p.x)
        selectedClipIndex = hit.clipIndex
        playheadTimelineSec = hit.timelineSec
        onSelectClip?(hit.clipIndex)
        onScrubTimeline?(hit.timelineSec, hit.clipIndex)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isInteractive else { return }
        updateDrag(at: convert(event.locationInWindow, from: nil).x)
    }

    override func mouseUp(with event: NSEvent) {
        let wasEdge: Bool
        switch dragging {
        case .clipStart, .clipEnd: wasEdge = true
        default:                   wasEdge = false
        }
        dragging = nil
        activeEdgeCallout = nil
        NSCursor.arrow.set()
        if wasEdge { onEndEdgeTrim?() }
    }

    private func updateDrag(at x: CGFloat) {
        guard let target = dragging else { return }
        switch target {
        case .clipStart(let idx, let anchorX, let anchorStart, let secPerPt):
            let rawSec = anchorStart + Double(x - anchorX) * secPerPt
            onEdgeTrimChanged?(idx, true, rawSec)
            if clips.indices.contains(idx) {
                let rects = clipCardRects()
                let rx = rects.indices.contains(idx) ? rects[idx].minX : x
                activeEdgeCallout = (rx, L("入点 %@", String(format: "%.1fs", clips[idx].start)))
            }
        case .clipEnd(let idx, let anchorX, let anchorEnd, let secPerPt):
            let rawSec = anchorEnd + Double(x - anchorX) * secPerPt
            onEdgeTrimChanged?(idx, false, rawSec)
            if clips.indices.contains(idx) {
                let rects = clipCardRects()
                let rx = rects.indices.contains(idx) ? rects[idx].maxX : x
                activeEdgeCallout = (rx, L("出点 %@", String(format: "%.1fs", clips[idx].end)))
            }
        case .playhead:
            let hit = timelinePosition(forX: x)
            playheadTimelineSec = hit.timelineSec
            selectedClipIndex = hit.clipIndex
            onScrubTimeline?(hit.timelineSec, hit.clipIndex)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let tr = trackRect
        let rects = clipCardRects()

        // 1) 轻柔轨道底座槽（显示磁吸切口缝隙）
        ctx.fillRoundedRect(tr.insetBy(dx: -2, dy: -2), radius: 8,
                            color: (GeekTheme.isDark ? MSnipUITheme.rgba(0xFFFFFF0D) : MSnipUITheme.rgba(0x0000000F)).cgColor)

        // 2) 逐张渲染独立圆角胶片片段卡片
        let srcDur = max(0.1, totalSourceDuration)
        for (i, card) in rects.enumerated() {
            guard clips.indices.contains(i) else { continue }
            let clip = clips[i]
            let isSelected = (i == selectedClipIndex)
            let isHovered = (i == hoveredClipIndex)
            let cardPath = CGPath(roundedRect: card, cornerWidth: 6, cornerHeight: 6, transform: nil)

            ctx.saveGState()
            ctx.addPath(cardPath); ctx.clip()
            ctx.setFillColor(MSnipUITheme.rgba(0x1C212BFF).cgColor)
            ctx.fill(card)

            // 按当前卡片自己的 [clip.start, clip.end] 映射源缩略图
            if !sourceThumbnails.isEmpty {
                let tileCount = max(1, Int(ceil(card.width / 54.0)))
                let tileW = card.width / CGFloat(tileCount)
                for t in 0..<tileCount {
                    let frac = (Double(t) + 0.5) / Double(tileCount)
                    let sampleSec = clip.start + frac * clip.duration
                    let thumbIdx = min(sourceThumbnails.count - 1, max(0, Int((sampleSec / srcDur) * Double(sourceThumbnails.count))))
                    guard let cg = sourceThumbnails[thumbIdx] else { continue }
                    let tile = CGRect(x: card.minX + CGFloat(t) * tileW, y: card.minY, width: ceil(tileW) + 0.5, height: card.height)
                    ctx.saveGState(); ctx.clip(to: tile)
                    let iw = max(1, CGFloat(cg.width)), ih = max(1, CGFloat(cg.height))
                    let sc = max(tile.width / iw, tile.height / ih)
                    let dst = CGRect(x: tile.midX - iw * sc * 0.5, y: tile.midY - ih * sc * 0.5, width: iw * sc, height: ih * sc)
                    ctx.translateBy(x: 0, y: dst.minY + dst.maxY); ctx.scaleBy(x: 1, y: -1)
                    ctx.interpolationQuality = .medium
                    ctx.draw(cg, in: dst)
                    ctx.restoreGState()
                }
            }

            // 未选中片段轻微压暗以突出当前选中块（多段时层次清晰）
            if clips.count > 1 && !isSelected {
                ctx.setFillColor(NSColor.black.withAlphaComponent(isHovered ? 0.12 : 0.28).cgColor)
                ctx.fill(card)
            }

            // 片段左上角微型时长标签（卡片够宽时展示）
            let durLabel = String(format: "%.1fs", clip.duration / max(0.25, speedMultiplier))
            let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
            let bw = ceil(GeekTheme.measureTextWidth(durLabel, font: badgeFont)) + 8
            if card.width >= bw + 22 {
                let br = CGRect(x: card.minX + (isSelected ? 10 : 4), y: card.minY + 4, width: bw, height: 14)
                ctx.fillRoundedRect(br, radius: 3.5, color: MSnipUITheme.rgba(0x0000009E).cgColor)
                GeekTheme.drawText(durLabel, in: br, font: badgeFont, color: .white, align: .center)
            }
            ctx.restoreGState()

            // 卡片描边与选中态左右粗边缘拖柄（剪映式标志交互）
            if isSelected {
                ctx.saveGState()
                ctx.strokeRoundedRect(card.insetBy(dx: 0.5, dy: 0.5), radius: 6, color: MSnipUITheme.accent.cgColor, lineWidth: 2.2)

                let handleW: CGFloat = min(9, card.width * 0.24)
                let leftHandle = CGRect(x: card.minX, y: card.minY, width: handleW, height: card.height)
                let rightHandle = CGRect(x: card.maxX - handleW, y: card.minY, width: handleW, height: card.height)
                for hr in [leftHandle, rightHandle] {
                    ctx.fillRoundedRect(hr, radius: 3.5, color: MSnipUITheme.accent.cgColor)
                    ctx.setFillColor(MSnipUITheme.rgba(0xFFFFFFEB).cgColor)
                    ctx.fill(CGRect(x: round(hr.midX - 0.8), y: round(hr.midY - 6), width: 1.6, height: 12))
                }
                ctx.restoreGState()
            } else {
                ctx.strokeRoundedRect(card.insetBy(dx: 0.5, dy: 0.5), radius: 6,
                                      color: MSnipUITheme.rgba(isHovered ? 0xFFFFFF73 : 0xFFFFFF2E).cgColor)
            }
        }

        // 3) 贯穿全轨的白色播放指针（顶部带清晰圆角帽，易看易抓）
        let px = xPosition(forTimelineSec: playheadTimelineSec)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 3.5, color: MSnipUITheme.rgba(0x000000A6).cgColor)
        ctx.fillRoundedRect(CGRect(x: round(px - 4.5), y: tr.minY - 6, width: 9, height: 6), radius: 2.5, color: NSColor.white.cgColor)
        ctx.fillRoundedRect(CGRect(x: round(px - 1.15), y: tr.minY - 1, width: 2.3, height: tr.height + 3), radius: 1.15, color: NSColor.white.cgColor)
        ctx.restoreGState()

        // 4) 顶部实时时间气泡（拖动边缘或拖擦指针时显示）
        let callout: (x: CGFloat, text: String)? = {
            if let edge = activeEdgeCallout { return edge }
            if case .playhead = dragging {
                let outSec = playheadTimelineSec / max(0.25, speedMultiplier)
                return (px, String(format: "%.1fs", outSec))
            }
            return nil
        }()
        if let info = callout {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let sz = (info.text as NSString).size(withAttributes: attrs)
            let pw = ceil(sz.width) + 12, ph: CGFloat = 17
            let pillX = min(max(tr.minX, round(info.x - pw * 0.5)), tr.maxX - pw)
            let pillR = CGRect(x: pillX, y: 1, width: pw, height: ph)
            ctx.fillRoundedRect(pillR, radius: 5, color: MSnipUITheme.accent.cgColor)
            (info.text as NSString).draw(
                at: NSPoint(x: round(pillR.midX - sz.width * 0.5), y: round(pillR.midY - sz.height * 0.5)),
                withAttributes: attrs
            )
        }
    }
}

/// 支持剪映级高频快捷键（`⌘Z` 撤销、`⇧⌘Z` 重做、`⌘B`/S 分割、`⌫` 删块、`←/→` 逐帧、`Space` 播放、`Esc`/`↩`）的剪辑浮窗面板
final class TrimPanel: NSPanel {
    var onEscapePressed: (() -> Bool)?
    var onSpacePressed: (() -> Void)?
    var onSplitPressed: (() -> Void)?
    var onDeletePressed: (() -> Void)?
    var onUndoPressed: (() -> Void)?
    var onRedoPressed: (() -> Void)?
    var onReturnPressed: (() -> Void)?
    var onStepFrame: ((Int, Bool) -> Void)?

    override func cancelOperation(_ sender: Any?) {
        if onEscapePressed?() == true { return }
        performClose(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == .command && ch == "w" { performClose(nil); return true }
        if flags == .command && ch == "z" { onUndoPressed?(); return true }
        if flags == [.command, .shift] && ch == "z" { onRedoPressed?(); return true }
        if flags == .command && ch == "b" { onSplitPressed?(); return true }
        if flags == .command && (event.keyCode == 36 || event.keyCode == 76) { onReturnPressed?(); return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags.isEmpty || flags == .shift {
            if event.keyCode == 123 { onStepFrame?(-1, flags == .shift); return }
            if event.keyCode == 124 { onStepFrame?(1, flags == .shift); return }
        }
        if flags.isEmpty {
            if event.keyCode == 49 { onSpacePressed?(); return }
            if event.keyCode == 51 || event.keyCode == 117 { onDeletePressed?(); return }
            if event.keyCode == 36 || event.keyCode == 76 { onReturnPressed?(); return }
            if ch == "s" { onSplitPressed?(); return }
        }
        super.keyDown(with: event)
    }
}

/// 剪辑预览舞台容器（深色哑光画布 + 单击切换播放/暂停）
final class EditorPreviewStageView: NSView {
    var onClickTogglePlay: (() -> Void)?
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = MSnipUITheme.rgba(0x0E1116FF).cgColor
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = MSnipUITheme.rgba(0xFFFFFF14).cgColor
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func mouseDown(with event: NSEvent) { onClickTogglePlay?() }
}

/// 舞台右上角半透明参数微标（格式 · 实时像素 · 帧数 · 倍速 · 静音 · 转 GIF）
final class EditorStageMetaPill: NSView {
    var text: String = "" { didSet { updateSizeAndRedraw() } }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private func updateSizeAndRedraw() {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        let w = ceil(GeekTheme.measureTextWidth(text, font: font)) + 16
        if let parent = superview {
            frame = NSRect(x: parent.bounds.width - w - 10, y: parent.bounds.height - 30, width: w, height: 22)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let p = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.setFillColor(MSnipUITheme.rgba(0x141A24C7).cgColor)
        ctx.addPath(p); ctx.fillPath()
        ctx.setStrokeColor(MSnipUITheme.rgba(0xFFFFFF29).cgColor)
        ctx.setLineWidth(1); ctx.addPath(p); ctx.strokePath()
        GeekTheme.drawText(
            text,
            in: bounds.insetBy(dx: 6, dy: 0),
            font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
            color: MSnipUITheme.rgba(0xFFFFFFEB),
            align: .center
        )
    }
}

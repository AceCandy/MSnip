import AppKit
import CoreGraphics
import Foundation
import MSnipCore
import QuartzCore

/// 覆盖层的悬停吸附、后台探测与手动切层过渡。
extension OverlayView {
    func refreshAutoSnapAtCurrentMouse() {
        guard let win = window else { return }
        let winPt = win.convertPoint(fromScreen: NSEvent.mouseLocation)
        let localPt = convert(winPt, from: nil)
        if bounds.contains(localPt) {
            lastMousePoint = localPt
            updateAutoSnap(at: localPt, immediate: true)
        }
    }

    /// 首帧、跨窗、系统栏及已预索引/已缓存的精确控件 0ms 直接上屏；未预索引区域低延迟并行精查补齐。
    func updateAutoSnap(at localPoint: CGPoint, previousPoint: CGPoint? = nil, immediate: Bool = false, fastWindowOnly: Bool? = nil) {
        guard selection == nil else { return }
        // 仅窗口与手动 F 共用冻结时的窗口顺序，前窗移出后立即命中后窗，不进入控件探测或全屏兜底。
        guard autoSnapMode == .windowAndControls else {
            if autoSnapEnabled, let frame = regionDetector.topWindow(at: localPoint, in: snapshot)?.localRect {
                if hoveredAutoRect == frame && (autoSnap.isGliding || autoSnap.displayedRect == frame) { return }
                autoSnap.activeWindowRect = frame
                autoSnap.stack = [frame]
                autoSnap.index = 0
                glideDisplayedSnap(to: frame, kind: autoSnap.displayedRect == nil ? nil : .hover)
            } else if !autoSnap.stack.isEmpty || autoSnap.displayedRect != nil {
                autoSnap.clearTargets()
                syncGPUChromeLayers()
            }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if previousPoint != nil && !immediate {
            let dist = previousPoint.map { hypot(localPoint.x - $0.x, localPoint.y - $0.y) } ?? 0
            let dtMove = max(0.004, min(0.12, now - autoSnap.lastMoveUptime))
            let instSpeed = dist / CGFloat(dtMove)
            autoSnap.smoothedSpeed = (dtMove > 0.06) ? instSpeed : (autoSnap.smoothedSpeed * 0.55 + instSpeed * 0.45)
        } else {
            autoSnap.smoothedSpeed = 0
        }
        autoSnap.lastMoveUptime = now

        let fast = regionDetector.fastMemoryHierarchy(at: localPoint, in: snapshot, windowOnly: fastWindowOnly == true, panelsOnly: false)
        let crossedWindow: Bool = {
            switch (autoSnap.activeWindowRect, fast.winRect) {
            case (nil, nil): return false
            case (let a?, let b?): return !Self.isSameRegion(a, b, tol: 8)
            default: return true
            }
        }()
        if let anchor = autoSnap.tierAnchorPoint {
            if !crossedWindow, hoveredAutoRect?.contains(localPoint) == true,
               hypot(localPoint.x - anchor.x, localPoint.y - anchor.y) <= 14 { return }
            autoSnap.tierAnchorPoint = nil
            autoSnap.manualTierIndex = nil
        }

        // 鼠标进入尚未建立空间预索引的外部窗口时，立即在后台建表（完成后自动刷新，后续 120Hz 纯内存命中）
        if snapshot.isSamplerReady && !fast.isComplete && !fast.isIndexed && fastWindowOnly != true {
            regionDetector.prepareWindowIndex(at: localPoint, in: snapshot, onReady: makePreindexRefreshHandler())
        }

        let hadBox = (autoSnap.displayedRect != nil)
        if fast.isComplete || hoveredAutoRect == nil || crossedWindow {
            autoSnap.discardHoverProbe()
            autoSnap.activeWindowRect = fast.winRect
            autoSnap.confirmedPoint = (fast.isComplete || (fast.isIndexed && fast.hasLeafHit)) ? localPoint : nil
            autoSnap.stickyTrail.reset(to: fast.hierarchy.preferredRect)
            // 除首帧出框外，跨窗口与快扫全部启用连续临界阻尼弹簧过渡，杜绝生硬瞬移
            applyDetectedSnapStack(fast.hierarchy, animated: hadBox)
        } else if fastWindowOnly != true, fast.hasFineHit || fast.isIndexed {
            // 内存空间表/预索引命中：切入子控件或相邻兄弟项时当帧 0ms 切换目标并由弹簧平滑追赶；
            // 若是从小控件滑进 4px 缝隙退回外层大容器，交由下方短暂防闪保护，扫过一排按钮时绝不闪出外层大框。
            var trail = autoSnap.stickyTrail
            let resolved = trail.resolve(fast.hierarchy, at: localPoint)
            if let nextRect = resolved.preferredRect {
                let steppingOutToEnclosing = hoveredAutoRect.map { AutoSnapPolicy.isStrictlyInside($0, nextRect) } ?? false
                if !steppingOutToEnclosing,
                   AutoSnapPolicy.fastCacheMayReplace(current: hoveredAutoRect, fastInnermost: nextRect, point: localPoint) {
                    autoSnap.stickyTrail = trail
                    if fast.isIndexed && fast.hasLeafHit {
                        autoSnap.confirmedPoint = localPoint
                        autoSnap.discardHoverProbe()
                    } else {
                        autoSnap.confirmedPoint = nil
                    }
                    applyDetectedSnapStack(resolved, animated: true)
                }
            }
        }

        if fast.isComplete || fastWindowOnly == true { return }
        if fast.isIndexed && fast.hasLeafHit {
            if hoveredAutoRect?.contains(localPoint) == true { autoSnap.confirmedPoint = localPoint }
            return
        }
        let current = hoveredAutoRect
        autoSnap.hoverDwell.moved(to: localPoint, current: current)

        let minInterval: TimeInterval = 0.008
        let elapsed = now - autoSnap.lastQueryDispatchUptime
        if immediate || elapsed >= minInterval {
            dispatchRefinedSnapQuery(at: localPoint)
        } else {
            scheduleTrailingSnapSettle(after: max(0.008, minInterval - elapsed))
        }
    }

    private func dispatchRefinedSnapQuery(at localPoint: CGPoint) {
        autoSnap.settleTimer?.invalidate(); autoSnap.settleTimer = nil
        autoSnap.lastQueryDispatchUptime = ProcessInfo.processInfo.systemUptime
        autoSnap.querySeq &+= 1
        let seq = autoSnap.querySeq
        let token = autoSnap.cancelToken
        regionDetector.requestLatestHierarchy(at: localPoint, in: snapshot) { [weak self] refined, winRect in
            guard let self, self.selection == nil, self.dragOp == nil, self.autoSnap.tierAnchorPoint == nil,
                  self.autoSnap.cancelToken == token, seq > self.autoSnap.appliedSeq,
                  let live = self.lastMousePoint else { return }
            let current = self.autoSnap.confirmedPoint == nil ? nil : self.hoveredAutoRect
            let sameWindow = self.isSameSnapWindow(winRect)
            // 同一窗口里光标还在当前框内时不换成更大的外层框（见 AutoSnapStickyTrail）；真正落位后才记下
            var trail = self.autoSnap.stickyTrail
            if !sameWindow { trail.reset() }
            let stable = trail.resolve(refined.stabilizingBoundary(keeping: current, at: live), at: live)
            guard let target = stable.preferredRect,
                  AutoSnapPolicy.refinedResultMayApply(target: target, queryPoint: localPoint, livePoint: live, current: current) else { return }
            self.autoSnap.appliedSeq = seq
            // 仅在极慢移动从小控件退回外层大容器时做短暂防闪缝保护；常规与快扫 0ms 立即落位
            if let current, self.autoSnap.smoothedSpeed <= 320, AutoSnapPolicy.isStrictlyInside(current, target) {
                let delay = self.autoSnap.hoverDwell.remainingDelay(for: target, current: current, point: live,
                                                                    now: ProcessInfo.processInfo.systemUptime)
                if delay > 0 {
                    self.scheduleTrailingSnapSettle(after: delay)
                    return
                }
            } else {
                self.autoSnap.hoverDwell.reset()
            }
            self.autoSnap.stickyTrail = trail
            self.autoSnap.confirmedPoint = localPoint
            self.autoSnap.activeWindowRect = winRect
            self.applyDetectedSnapStack(stable, animated: self.autoSnap.displayedRect != nil)
        }
    }

    /// 探测结果所在窗口是否就是当前高亮所在的窗口
    func isSameSnapWindow(_ winRect: CGRect?) -> Bool {
        switch (autoSnap.activeWindowRect, winRect) {
        case (nil, nil): return true
        case (let a?, let b?): return Self.isSameRegion(a, b, tol: 8)
        default: return false
        }
    }

    private func scheduleTrailingSnapSettle(after delay: TimeInterval) {
        if let timer = autoSnap.settleTimer {
            if timer.fireDate.timeIntervalSinceNow <= delay { return }
            timer.invalidate()
        }
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.autoSnap.settleTimer = nil
                self.autoSnap.smoothedSpeed = 0
                guard self.selection == nil, self.dragOp == nil, let pt = self.lastMousePoint, self.bounds.contains(pt) else { return }
                self.dispatchRefinedSnapQuery(at: pt)
            }
        }
        RunLoop.main.add(t, forMode: .common)
        autoSnap.settleTimer = t
    }

    /// `animated` 为 false（首帧、跨窗口、系统栏）时直接到位
    private func applyDetectedSnapStack(_ hierarchy: AutoSnapHierarchy, animated: Bool) {
        guard let target = hierarchy.preferredRect else { return }
        if hoveredAutoRect != target { autoSnap.scrollAccumulator = 0 }
        autoSnap.stack = hierarchy.rects
        autoSnap.index = hierarchy.preferredIndex
        glideDisplayedSnap(to: target, kind: animated ? .hover : nil)
    }

    /// 真实目标已立即生效（点击、尺寸标注与截取都用它），这里让画面上的框通过连续二阶临界阻尼弹簧丝滑追过去：
    /// 无论快扫、跨窗口还是大面积缩放，中途换目标都完整继承当前速度（C¹ 连续），彻底杜绝瞬移与折角卡顿。
    private func glideDisplayedSnap(to target: CGRect, kind: SnapGlide.Kind?) {
        let previous = autoSnap.displayedRect
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let from = previous, let kind, !reduceMotion, !from.isEmpty, !target.isEmpty {
            let maxDiff = max(abs(target.minX - from.minX), abs(target.minY - from.minY),
                              abs(target.maxX - from.maxX), abs(target.maxY - from.maxY))
            if maxDiff < 0.75 && !autoSnap.isGliding {
                stopSnapGlide(cancelPendingQuery: false)
                autoSnap.spring.reset(to: target)
                autoSnap.displayedRect = target
                invalidateAutoSnapTransition(from: previous, to: target)
                return
            }
            if !autoSnap.isGliding {
                autoSnap.spring.reset(to: from)
                // 首帧置 0，让当帧 VSync 立即按 1 帧步长起步，零启动停顿
                autoSnap.lastSpringTick = 0
            }
            autoSnap.springOmega = (kind == .tierChange) ? 40.0 : 52.0
            autoSnap.isGliding = true
            if !isOverlayVSyncActive { startOverlayVSync() }
            // 立即刷新 HUD 尺寸与边框颜色，画面框位置交由 120Hz VSync 弹簧平滑推进
            invalidateAutoSnapTransition(from: previous, to: autoSnap.displayedRect)
        } else {
            stopSnapGlide(cancelPendingQuery: false)
            autoSnap.spring.reset(to: target)
            autoSnap.displayedRect = target
            invalidateAutoSnapTransition(from: previous, to: target)
        }
    }

    func stepAutoSnapTier(by step: Int) {
        guard autoSnap.stack.count > 1 else { return }
        let nextIdx = min(max(0, autoSnap.index + step), autoSnap.stack.count - 1)
        guard nextIdx != autoSnap.index else { return }
        autoSnap.discardHoverProbe()
        autoSnap.confirmedPoint = nil
        autoSnap.index = nextIdx
        autoSnap.manualTierIndex = nextIdx
        autoSnap.tierAnchorPoint = lastMousePoint
        if let target = hoveredAutoRect {
            autoSnap.stickyTrail.reset(to: target)
            glideDisplayedSnap(to: target, kind: .tierChange)
        }
    }

    /// 启动统一 VSync 驱动循环（`CADisplayLink` 锁定屏幕最高刷新率，每帧直读实时硬件指针 `NSEvent.mouseLocation`，消除非激活面板事件队列拖尾）
    func startOverlayVSync() {
        guard autoSnap.vsyncLink == nil else { return }
        let link = self.displayLink(target: self, selector: #selector(onOverlayVSyncTick(_:)))
        let maxFPS = Float(max(60, snapshot.screen.maximumFramesPerSecond))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: maxFPS, maximum: maxFPS, preferred: maxFPS)
        link.add(to: .main, forMode: .common)
        autoSnap.vsyncLink = link
    }

    func stopOverlayVSync() {
        stopSnapGlide(cancelPendingQuery: true)
        autoSnap.vsyncLink?.invalidate()
        autoSnap.vsyncLink = nil
        autoSnap.lastPolledScreenPoint = nil
    }

    var isOverlayVSyncActive: Bool { autoSnap.vsyncLink != nil }

    func stopSnapGlide(cancelPendingQuery: Bool = true) {
        if cancelPendingQuery {
            autoSnap.cancelToken &+= 1
            autoSnap.discardHoverProbe()
        }
        autoSnap.isGliding = false
    }

    func autoSnapHudText(for targetRect: CGRect) -> (primary: String, detail: String?) {
        let pxW = Int((targetRect.width * snapshot.scaleFactor).rounded())
        let pxH = Int((targetRect.height * snapshot.scaleFactor).rounded())
        let prefix = isRecordingMode ? L("录屏 · ") : quickLaunchMode.hudPrefix
        let primary = "\(prefix)\(pxW) × \(pxH)"
        let detail: String? = autoSnap.stack.count > 1
            ? L("· %@ %@/%@ · 滚轮", semanticTierLabel(for: targetRect), autoSnap.index + 1, autoSnap.stack.count)
            : nil
        return (primary, detail)
    }

    private func semanticTierLabel(for rect: CGRect) -> String {
        if Self.isSameRegion(rect, bounds, tol: 4) { return L("全屏") }
        if let winRect = autoSnap.activeWindowRect, Self.isSameRegion(rect, winRect, tol: 6) { return L("窗口") }
        if rect.width <= 160 && rect.height <= 72 { return L("控件") }
        return L("区域")
    }

    private func makePreindexRefreshHandler() -> @MainActor () -> Void {
        { [weak self] in
            guard let self, self.selection == nil, self.dragOp == nil else { return }
            self.refreshAutoSnapAtCurrentMouse()
        }
    }

    @objc private func onOverlayVSyncTick(_ link: CADisplayLink) {
        stepOverlayVSync()
    }

    private func stepOverlayVSync() {
        let screenPt = NSEvent.mouseLocation
        let sf = snapshot.screen.frame
        if sf.contains(screenPt) {
            if !snapshot.isSamplerReady {
                snapshot.preheatSamplerInBackground { [weak self] in
                    guard let self else { return }
                    if self.selection == nil && self.autoSnapMode == .windowAndControls {
                        self.regionDetector.prepareVisibleWindows(in: self.snapshot, onReady: self.makePreindexRefreshHandler())
                        self.refreshAutoSnapAtCurrentMouse()
                    }
                    self.syncMagnifierView()
                }
            }
            let localPt = CGPoint(x: screenPt.x - sf.minX, y: sf.maxY - screenPt.y)
            if autoSnap.lastPolledScreenPoint != screenPt {
                autoSnap.lastPolledScreenPoint = screenPt
                if dragOp == nil && NSEvent.pressedMouseButtons == 0 {
                    processLiveHoverPoint(localPt)
                } else {
                    lastMousePoint = localPt
                    syncMagnifierView()
                }
            }
        } else if autoSnap.lastPolledScreenPoint != nil {
            autoSnap.lastPolledScreenPoint = nil
            clearAllChromeHover()
        }
        if autoSnap.isGliding {
            advanceSnapGlide()
        }
    }

    private func advanceSnapGlide() {
        guard selection == nil, let target = hoveredAutoRect else {
            stopSnapGlide(cancelPendingQuery: false)
            return
        }
        let previous = autoSnap.displayedRect
        let now = CACurrentMediaTime()
        let fallbackDt = 1.0 / Double(max(60, snapshot.screen.maximumFramesPerSecond))
        let dt = autoSnap.lastSpringTick > 0 ? (now - autoSnap.lastSpringTick) : fallbackDt
        autoSnap.lastSpringTick = now
        let stillMoving = autoSnap.spring.step(toward: target, dt: dt, omega: autoSnap.springOmega)
        autoSnap.displayedRect = autoSnap.spring.rect
        if !stillMoving { stopSnapGlide(cancelPendingQuery: false) }
        invalidateAutoSnapTransition(from: previous, to: autoSnap.displayedRect)
    }

    private static func isSameRegion(_ a: CGRect, _ b: CGRect, tol: CGFloat) -> Bool {
        abs(a.minX - b.minX) <= tol &&
        abs(a.minY - b.minY) <= tol &&
        abs(a.maxX - b.maxX) <= tol &&
        abs(a.maxY - b.maxY) <= tol
    }
}

// MARK: - GPU 图层合成与选区遮罩更新

/// 覆盖层光标形态去重枚举（杜绝 `mouseMoved` 每次触发都发起同步 WindowServer `NSCursor.set()` IPC）
enum OverlayCursorKind: Equatable {
    case crosshair
    case arrow
    case openHand
    case closedHand
    case iBeam
    case pointingHand
    case resizeLeftRight
    case resizeUpDown
    case resizeDiagonalNWSE
    case resizeDiagonalNESW

    func apply() {
        switch self {
        case .crosshair:       NSCursor.crosshair.set()
        case .arrow:           NSCursor.arrow.set()
        case .openHand:        NSCursor.openHand.set()
        case .closedHand:      NSCursor.closedHand.set()
        case .iBeam:           NSCursor.iBeam.set()
        case .pointingHand:    NSCursor.pointingHand.set()
        case .resizeLeftRight: NSCursor.resizeLeftRight.set()
        case .resizeUpDown:    NSCursor.resizeUpDown.set()
        case .resizeDiagonalNWSE:
            if #available(macOS 15.0, *) {
                NSCursor.frameResize(position: .topLeft, directions: .all).set()
            } else {
                NSCursor.pointingHand.set()
            }
        case .resizeDiagonalNESW:
            if #available(macOS 15.0, *) {
                NSCursor.frameResize(position: .topRight, directions: .all).set()
            } else {
                NSCursor.pointingHand.set()
            }
        }
    }

    static func forAnnotationHandle(_ handle: AnnotationHandle) -> OverlayCursorKind {
        switch handle {
        case .left, .right:               return .resizeLeftRight
        case .top, .bottom:               return .resizeUpDown
        case .topLeft, .bottomRight:      return .resizeDiagonalNWSE
        case .topRight, .bottomLeft:      return .resizeDiagonalNESW
        case .stepRadius:                 return .resizeDiagonalNWSE
        case .startPoint, .endPoint, .curveAnchor, .curveInsert, .stepTail, .textTail: return .pointingHand
        }
    }

    static func forSelectionHandle(_ handle: ResizeHandle) -> OverlayCursorKind {
        switch handle {
        case .left, .right:          return .resizeLeftRight
        case .top, .bottom:          return .resizeUpDown
        case .topLeft, .bottomRight: return .resizeDiagonalNWSE
        case .topRight, .bottomLeft: return .resizeDiagonalNESW
        }
    }
}

/// 标注编辑态共享视觉装饰（悬停可抓预览、选中虚线/圆环、悬停放大控制柄与实时缩放读数胶囊，供全屏覆盖层与贴图/拼图画布共用）
enum AnnotationEditChrome {
    /// 绘制未选中但可直接抓取标注的轻柔悬停外框预览
    static func drawHoverPreview(for obj: Annotation, in ctx: CGContext, zoom: CGFloat = 1.0) {
        let z = max(0.05, zoom)
        ctx.saveGState()
        let accent = MSnipUITheme.accent.withAlphaComponent(0.72).cgColor
        if let outline = obj.selectionOutlineRect {
            ctx.setStrokeColor(MSnipUITheme.rgba(0xFFFFFFA6).cgColor)
            ctx.setLineWidth(2.2 / z)
            ctx.setLineDash(phase: 0, lengths: [4.0 / z, 3.0 / z])
            ctx.stroke(outline)
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1.25 / z)
            ctx.stroke(outline)
        } else if case .step(let center, _, _) = obj.payload {
            let r = obj.style.stepBadgeRadius + 3.0
            let circle = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1.5 / z)
            ctx.setLineDash(phase: 0, lengths: [4.0 / z, 3.0 / z])
            ctx.strokeEllipse(in: circle)
        } else {
            let hr = 3.2 / z
            for hp in obj.editableHandles() where !hp.handle.isGhostHandle {
                let r = CGRect(x: hp.point.x - hr, y: hp.point.y - hr, width: hr * 2, height: hr * 2)
                ctx.setFillColor(MSnipUITheme.rgba(0xFFFFFFEB).cgColor)
                ctx.fillEllipse(in: r)
                ctx.setStrokeColor(accent)
                ctx.setLineWidth(1.3 / z)
                ctx.strokeEllipse(in: r)
            }
        }
        ctx.restoreGState()
    }

    /// 绘制已选中标注的虚线框/圆环与可悬停高亮的控制柄
    static func drawSelection(
        for obj: Annotation,
        hoveredHandle: AnnotationHandle?,
        activeHandle: AnnotationHandle?,
        in ctx: CGContext,
        zoom: CGFloat = 1.0
    ) {
        let z = max(0.05, zoom)
        ctx.saveGState()
        if let outline = obj.selectionOutlineRect {
            ctx.setStrokeColor(MSnipUITheme.rgba(0x0000005C).cgColor)
            ctx.setLineWidth(2.2 / z)
            ctx.setLineDash(phase: 0, lengths: [4.0 / z, 3.0 / z])
            ctx.stroke(outline)
            ctx.setStrokeColor(NSColor.systemCyan.cgColor)
            ctx.setLineWidth(1.25 / z)
            ctx.stroke(outline)
            ctx.setLineDash(phase: 0, lengths: [])
        } else if case .step(let center, _, _) = obj.payload {
            let r = obj.style.stepBadgeRadius + 3.0
            let circle = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            ctx.setStrokeColor(MSnipUITheme.rgba(0x0000005C).cgColor)
            ctx.setLineWidth(2.2 / z)
            ctx.setLineDash(phase: 0, lengths: [4.0 / z, 3.0 / z])
            ctx.strokeEllipse(in: circle)
            ctx.setStrokeColor(NSColor.systemCyan.cgColor)
            ctx.setLineWidth(1.25 / z)
            ctx.strokeEllipse(in: circle)
            ctx.setLineDash(phase: 0, lengths: [])
        }

        for hp in obj.editableHandles() {
            let isHot = (activeHandle == hp.handle || hoveredHandle == hp.handle)
            if hp.handle.isGhostHandle {
                let hr = (isHot ? 5.0 : 3.7) / z
                let r = CGRect(x: hp.point.x - hr, y: hp.point.y - hr, width: hr * 2, height: hr * 2)
                ctx.setFillColor((isHot ? MSnipUITheme.accent : NSColor.white.withAlphaComponent(0.76)).cgColor)
                ctx.fillEllipse(in: r)
                ctx.setStrokeColor((isHot ? NSColor.white : MSnipUITheme.accent.withAlphaComponent(0.78)).cgColor)
                ctx.setLineWidth((isHot ? 1.5 : 1.25) / z)
                ctx.strokeEllipse(in: r)
                let arm = (isHot ? 2.4 : 1.9) / z
                ctx.setStrokeColor((isHot ? NSColor.white : MSnipUITheme.accent).cgColor)
                ctx.setLineWidth(1.2 / z)
                ctx.move(to: CGPoint(x: hp.point.x - arm, y: hp.point.y)); ctx.addLine(to: CGPoint(x: hp.point.x + arm, y: hp.point.y))
                ctx.move(to: CGPoint(x: hp.point.x, y: hp.point.y - arm)); ctx.addLine(to: CGPoint(x: hp.point.x, y: hp.point.y + arm))
                ctx.strokePath()
                continue
            }
            let hr = (isHot ? 5.6 : 4.6) / z
            let r = CGRect(x: hp.point.x - hr, y: hp.point.y - hr, width: hr * 2, height: hr * 2)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 2.5, color: MSnipUITheme.rgba(0x00000061).cgColor)
            ctx.setFillColor((isHot ? MSnipUITheme.accent : NSColor.white).cgColor)
            ctx.fillEllipse(in: r)
            ctx.restoreGState()
            ctx.setStrokeColor((isHot ? NSColor.white : MSnipUITheme.accent).cgColor)
            ctx.setLineWidth((isHot ? 1.8 : 1.65) / z)
            ctx.strokeEllipse(in: r)
        }
        ctx.restoreGState()
    }

    /// 缩放标注时在附近绘制轻巧实时尺寸/字号/角度胶囊
    static func drawResizeBadge(
        _ text: String,
        near anchorBox: CGRect,
        containerBounds: CGRect,
        in ctx: CGContext,
        zoom: CGFloat = 1.0
    ) {
        let z = max(0.05, zoom)
        let fontPt = 11.0 / z
        let font = NSFont.monospacedDigitSystemFont(ofSize: fontPt, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let textSz = (text as NSString).size(withAttributes: attrs)
        let padX = 7.0 / z, padY = 3.0 / z
        let w = ceil(textSz.width) + padX * 2
        let h = ceil(textSz.height) + padY * 2
        let gap = 8.0 / z
        let margin = 6.0 / z

        let prefY = anchorBox.minY - h - gap
        let y = (prefY >= containerBounds.minY + margin)
            ? prefY
            : min(containerBounds.maxY - h - margin, anchorBox.maxY + gap)
        let x = min(max(containerBounds.minX + margin, anchorBox.midX - w * 0.5), containerBounds.maxX - w - margin)
        let pill = CGRect(x: x, y: y, width: w, height: h)

        ctx.saveGState()
        ctx.drawRoundedRect(pill, radius: 5.5 / z, fill: MSnipUITheme.rgba(0x141A24DB).cgColor,
                            stroke: MSnipUITheme.rgba(0xFFFFFF2E).cgColor, lineWidth: 1.0 / z)
        let prev = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (text as NSString).draw(at: CGPoint(x: pill.minX + padX, y: pill.minY + (h - textSz.height) * 0.5), withAttributes: attrs)
        NSGraphicsContext.current = prev
        ctx.restoreGState()
    }
}

/// 纯 GPU 硬件合成的四边暗化遮罩 + 四角圆角补片 + 自动吸附高亮框（零 CPU 全屏位图重绘、复用 `GeekCustomDrawView` 免独立类元数据）
@MainActor
struct OverlayDimAndSnapLayers {
    let view = GeekCustomDrawView(flipped: true, passThrough: true)
    private let dims: [CALayer]
    private let corners: [CAShapeLayer]
    private let snapBorder = CALayer()
    private var cachedCornerParams: (radius: CGFloat, box: CGFloat, scale: CGFloat)?

    private static let dimColor = MSnipUITheme.rgba(0x00000075).cgColor

    init() {
        dims = (0..<4).map { _ in CALayer() }
        corners = (0..<4).map { _ in CAShapeLayer() }
        view.wantsLayer = true
        guard let root = view.layer else { return }
        root.isGeometryFlipped = true
        for l in dims {
            l.backgroundColor = Self.dimColor
            l.isOpaque = false
            root.addSublayer(l)
        }
        for c in corners {
            c.fillColor = Self.dimColor
            c.isOpaque = false
            c.isHidden = true
            root.addSublayer(c)
        }
        snapBorder.backgroundColor = nil
        snapBorder.borderWidth = 2.0
        snapBorder.isHidden = true
        root.addSublayer(snapBorder)
    }

    private static func makeCornerSpandrelPath(corner: CGPoint, p1: CGPoint, p2: CGPoint, radius: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.move(to: corner)
        p.addLine(to: p1)
        p.addArc(tangent1End: corner, tangent2End: p2, radius: radius)
        p.closeSubpath()
        return p
    }

    private func hideCorners() {
        for c in corners { c.isHidden = true }
    }

    private mutating func updateCorners(in hl: CGRect, radius: CGFloat, scale s: CGFloat) {
        let r = radius > 0.5 ? min(radius, min(hl.width, hl.height) * 0.5) : 0
        guard r > 0.5 else { hideCorners(); return }
        let b = min(ceil(r * s) / s, min(hl.width, hl.height))
        let needsRebuild = cachedCornerParams.map {
            abs($0.radius - r) > 0.001 || abs($0.box - b) > 0.001 || abs($0.scale - s) > 0.001
        } ?? true
        if needsRebuild {
            cachedCornerParams = (r, b, s)
            for c in corners { c.contentsScale = s }
            corners[0].path = Self.makeCornerSpandrelPath(corner: .zero, p1: CGPoint(x: r, y: 0), p2: CGPoint(x: 0, y: r), radius: r)
            corners[1].path = Self.makeCornerSpandrelPath(corner: CGPoint(x: b, y: 0), p1: CGPoint(x: b - r, y: 0), p2: CGPoint(x: b, y: r), radius: r)
            corners[2].path = Self.makeCornerSpandrelPath(corner: CGPoint(x: 0, y: b), p1: CGPoint(x: r, y: b), p2: CGPoint(x: 0, y: b - r), radius: r)
            corners[3].path = Self.makeCornerSpandrelPath(corner: CGPoint(x: b, y: b), p1: CGPoint(x: b - r, y: b), p2: CGPoint(x: b, y: b - r), radius: r)
        }
        let frames = [
            CGRect(x: hl.minX, y: hl.minY, width: b, height: b),
            CGRect(x: hl.maxX - b, y: hl.minY, width: b, height: b),
            CGRect(x: hl.minX, y: hl.maxY - b, width: b, height: b),
            CGRect(x: hl.maxX - b, y: hl.maxY - b, width: b, height: b)
        ]
        for (i, c) in corners.enumerated() { c.frame = frames[i]; c.isHidden = false }
    }

    mutating func update(highlightRect: CGRect?, showDim: Bool, cornerRadius: CGFloat = 0, showSnapBorder: Bool, borderColor: CGColor, scale: CGFloat = 2.0) {
        let bounds = view.bounds
        let w = bounds.width, h = bounds.height
        let s = max(1.0, scale)
        func snapPx(_ v: CGFloat) -> CGFloat { (v * s).rounded() / s }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let aligned: CGRect? = highlightRect.flatMap { raw in
            guard raw.width > 0, raw.height > 0 else { return nil }
            let clamped = raw.intersection(bounds)
            guard !clamped.isNull, clamped.width > 0, clamped.height > 0 else { return nil }
            let x0 = snapPx(clamped.minX), y0 = snapPx(clamped.minY)
            let x1 = snapPx(clamped.maxX), y1 = snapPx(clamped.maxY)
            guard x1 > x0, y1 > y0 else { return nil }
            return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }

        if !showDim {
            for l in dims { l.isHidden = true }
            hideCorners()
        } else if let hl = aligned {
            let rects = [
                CGRect(x: 0, y: 0, width: w, height: max(0, hl.minY)),
                CGRect(x: 0, y: hl.maxY, width: w, height: max(0, h - hl.maxY)),
                CGRect(x: 0, y: hl.minY, width: max(0, hl.minX), height: hl.height),
                CGRect(x: hl.maxX, y: hl.minY, width: max(0, w - hl.maxX), height: hl.height)
            ]
            for (i, l) in dims.enumerated() {
                l.isHidden = (i < 2 ? rects[i].height : rects[i].width) <= 0
                l.frame = rects[i]
            }
            updateCorners(in: hl, radius: cornerRadius, scale: s)
        } else {
            dims[0].isHidden = false; dims[0].frame = bounds
            for i in 1..<4 { dims[i].isHidden = true }
            hideCorners()
        }

        if showSnapBorder, let hl = aligned {
            snapBorder.isHidden = false
            snapBorder.borderColor = borderColor
            snapBorder.frame = hl.insetBy(dx: -0.5, dy: -0.5)
        } else {
            snapBorder.isHidden = true
        }
    }
}

/// 独立 GPU 缓存的快捷键提示卡（内容仅在模式切换时绘制一次，避让移动零 `blur: 22` 重绘）
final class OverlayShortcutTipsView: GlassOverlayBarView {
    private static let keyFont = NSFont.systemFont(ofSize: 11.5, weight: .bold)
    private static let descFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    private static let hdrTitleFont = NSFont.systemFont(ofSize: 11.5, weight: .bold)
    private static let hdrHintFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)
    private static let keycapKeyAttrs: [NSAttributedString.Key: Any] = [
        .font: keyFont,
        .foregroundColor: MSnipUITheme.inkPrimary
    ]
    private static let keycapDescAttrs: [NSAttributedString.Key: Any] = [
        .font: descFont,
        .foregroundColor: MSnipUITheme.inkPrimary
    ]
    private static var textSizeCache: [String: CGSize] = [:]

    struct ContentState: Equatable {
        let recording: Bool
        let hasSelection: Bool
        let translationReady: Bool
        let snapMode: AutoSnapMode
    }

    private(set) var rows: [(key: String, desc: String)] = []
    private var hideKey: String = "H"
    private var maxKeyCapW: CGFloat = 0
    private var contentState: ContentState?

    func invalidateContent() { contentState = nil }

    override var isFlipped: Bool { true }

    init(frame frameRect: NSRect = .zero) {
        super.init(frame: frameRect, cornerRadius: 12)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.28
        layer?.shadowRadius = 18
        layer?.shadowOffset = CGSize(width: 0, height: -8)
        isHidden = true
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static func cachedSize(_ str: String, isKey: Bool) -> CGSize {
        let token = isKey ? "K:\(str)" : "D:\(str)"
        if let hit = textSizeCache[token] { return hit }
        let sz = (str as NSString).size(withAttributes: isKey ? keycapKeyAttrs : keycapDescAttrs)
        textSizeCache[token] = sz
        return sz
    }

    func updateContentIfNeeded(state: ContentState, rows: () -> [(key: String, desc: String)], hideKey: @autoclosure () -> String) -> CGSize {
        if state == contentState, frame.width > 10, frame.height > 10 { return frame.size }
        contentState = state
        self.rows = rows()
        self.hideKey = hideKey()
        let padX: CGFloat = 14, colGap: CGFloat = 10, rowStep: CGFloat = 28
        var maxCap: CGFloat = 0, maxDesc: CGFloat = 0
        for row in self.rows {
            maxCap = max(maxCap, max(24, ceil(Self.cachedSize(row.key, isKey: true).width + 12)))
            maxDesc = max(maxDesc, ceil(Self.cachedSize(row.desc, isKey: false).width))
        }
        self.maxKeyCapW = maxCap
        let hdrLeftW = ceil((L("快捷键操作") as NSString).size(withAttributes: [.font: Self.hdrTitleFont]).width)
        let hdrRightW = ceil((L("按 %@ 隐藏", self.hideKey) as NSString).size(withAttributes: [.font: Self.hdrHintFont]).width)
        let hdrMinW = padX * 2 + hdrLeftW + 16 + hdrRightW
        let sz = CGSize(
            width: max(204, max(hdrMinW, ceil(padX * 2 + maxCap + colGap + maxDesc))),
            height: ceil(38 + CGFloat(self.rows.count) * rowStep - 6 + 12)
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setFrameSize(sz)
        layer?.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: sz), cornerWidth: 12, cornerHeight: 12, transform: nil)
        CATransaction.commit()
        needsDisplay = true
        return sz
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !rows.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds
        let useGlass = glassCompanion.sync(for: self)
        if !useGlass {
            ctx.drawRoundedRect(rect.insetBy(dx: 0.5, dy: 0.5), radius: 12, fill: MSnipUITheme.cardBg.cgColor, stroke: MSnipUITheme.borderStrong.cgColor)
        }

        let padX: CGFloat = 14
        let hdrH: CGFloat = 29
        GeekTheme.drawText(L("快捷键操作"), in: CGRect(x: padX, y: 0, width: rect.width * 0.55, height: hdrH), font: Self.hdrTitleFont, color: MSnipUITheme.accent)
        GeekTheme.drawText(L("按 %@ 隐藏", hideKey), in: CGRect(x: padX, y: 0, width: rect.width - padX * 2, height: hdrH), font: Self.hdrHintFont, color: MSnipUITheme.inkMuted, align: .right)
        ctx.setFillColor(MSnipUITheme.borderHairline.cgColor)
        ctx.fill(CGRect(x: padX, y: hdrH, width: rect.width - padX * 2, height: 1))

        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let capFill = useGlass
            ? (isDark ? MSnipUITheme.rgba(0xFFFFFF24) : MSnipUITheme.rgba(0x00000011))
            : MSnipUITheme.subtleFill
        let keySpineRightX = round(padX + maxKeyCapW), descLeftX = round(keySpineRightX + 10)
        for (idx, row) in rows.enumerated() {
            let rowTopY = round(38 + CGFloat(idx) * 28)
            let kSz = Self.cachedSize(row.key, isKey: true)
            let capW = max(24, ceil(kSz.width + 12))
            let capRect = CGRect(x: keySpineRightX - capW, y: rowTopY, width: capW, height: 22)
            ctx.drawRoundedRect(capRect.insetBy(dx: 0.5, dy: 0.5), radius: 5.5, fill: capFill.cgColor, stroke: MSnipUITheme.borderStrong.cgColor)
            GeekTheme.drawText(row.key, in: capRect.insetBy(dx: 3, dy: 0), font: Self.keyFont, color: MSnipUITheme.inkPrimary, align: .center)
            GeekTheme.drawText(row.desc, in: CGRect(x: descLeftX, y: rowTopY, width: max(40, rect.width - descLeftX - padX), height: 22), font: Self.descFont, color: MSnipUITheme.inkPrimary)
        }
    }
}

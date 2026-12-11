import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 长截图实时滚动拼接会话控制器：
/// 管理穿透取景框、实时预览栏（标出当前截到的位置）、底部非抢焦操作栏、`SCStream` 采样流与自动滚轮。
/// 从开始位置往上、往下滚都能拼接（双向拼接器）
@MainActor
final class LongShotSession {
    enum Outcome {
        case copied(CGImage, CGFloat)
        case quickSaved(CGImage, CGFloat)
        case saved(CGImage, CGFloat)
        case pinned(CGImage, CGFloat, CGPoint, NSScreen)
        case pinAndAnnotate(CGImage, CGFloat, CGPoint, NSScreen)
        case extractText(CGImage, CGFloat, NSScreen)
        case translateText(CGImage, CGFloat, NSScreen)
        case cancelled
    }

    var onComplete: ((Outcome) -> Void)?

    let stitcher = ScrollContextStitcher()
    let previewSpec = LongShotPreviewSpec()
    let sampler = RegionStreamSampler()
    let autoScroller = AutoScroller()
    /// 用户闲置时页面自己的变化（广告撑开、收到新消息）不写进长图
    let inputGate = LongShotInputGate()

    var borderPanel: NSPanel?
    var previewPanel: NSPanel?
    var controlPanel: NSPanel?
    var borderView: LongShotBorderView?
    var previewView: LongShotPreviewView?
    var controlView: LongShotControlBarView?

    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var wheelMonitor: Any?
    /// 用户往长图一端外推的这一阵（atEnd：往下）：开头取的标记、开始与最近一次滚动的时间、累计滚动量（点）
    private var edgePush: (atEnd: Bool, mark: ScrollContextStitcher.EdgeMark, since: TimeInterval, last: TimeInterval, amount: CGFloat)?
    /// 最近一次没取到标记（画面不在这一端附近）的方向与时间
    private var edgeMarkMissed: (atEnd: Bool, at: TimeInterval)?
    private var edgeCheckPending = false
    /// 刚往外推过就要导出：等这次判定有了结果再导出
    private var exportAfterEdge: (mode: ExportMode, deadline: TimeInterval)?
    private var waitingForOverlap = false
    /// 最近一次接上的是长图开头一端（往上、往左滚）还是末尾；跟丢时据此提示往哪边滚回去
    private var extendingStart = false
    private var lastPrependPx = 0
    /// 跟丢后重新接上，「已接上」在状态里保留一会儿再换回进度
    private var reconnectedUntil: TimeInterval = 0
    /// 采集帧高（像素）与按拼接结果缓存的长图长度：自动滚动每 1/60 s 读一次，不在主线程等拼接器的锁
    private var captureHeightPx = 0
    private var latestTotalPx = 0
    private var autoScrollStartPrependPx: Int = 0
    private var autoScrollDirectionChecked = false

    var targetScreen: NSScreen!
    var captureLocalRect: CGRect = .zero
    var scaleFactor: CGFloat = 2.0
    private var fallbackInitialFrame: CGImage?
    private enum Phase { case capturing, exporting, finished }
    private var phase: Phase = .capturing

    func start(
        screen: NSScreen,
        selectionLocalTopLeft: CGRect,
        initialCroppedFrame: CGImage?,
        pinHint: String
    ) {
        self.targetScreen = screen
        self.scaleFactor = max(1.0, screen.backingScaleFactor)
        let rounded = CGRect(
            x: round(selectionLocalTopLeft.minX),
            y: round(selectionLocalTopLeft.minY),
            width: max(48, round(selectionLocalTopLeft.width)),
            height: max(64, round(selectionLocalTopLeft.height))
        ).intersection(CGRect(origin: .zero, size: screen.frame.size))
        self.captureLocalRect = rounded

        setupPanels(screen: screen, localRect: rounded, pinHint: pinHint)
        setupKeyboardMonitors()

        autoScroller.onStateChanged = { [weak self] running in
            guard let self else { return }
            self.controlView?.isAutoScrolling = running
            self.inputGate.setAutoScrolling(running)
            if running {
                self.autoScrollStartPrependPx = self.stitcher.prependedLengthPx
                self.autoScrollDirectionChecked = false
            }
        }
        autoScroller.progress = { [weak self] in self?.latestTotalPx ?? 0 }
        autoScroller.onFinished = { [weak self] end in self?.autoScrollFinished(end) }

        self.fallbackInitialFrame = initialCroppedFrame
        if let initImg = initialCroppedFrame {
            previewView?.placeholderImage = initImg
            previewView?.pixelSize = (initImg.width, initImg.height)
            setStatus(.ready, L("长截图 · 在框内上下滚动 (%@ × %@)", initImg.width, initImg.height))
        }

        // 选区很矮时多截一段上下文用来对齐。长图按选区裁剪，只在滚到页顶或页底的一端补上框外随正文移动的行
        let capture = Self.contextRect(around: rounded, screen: screen)
        captureHeightPx = Int((capture.captureRect.height * scaleFactor).rounded())
        stitcher.setSelection(rows: capture.selectionRows)
        // 监听滚轮看用户是否已推到页端：补上框外的行，也去掉触控板回弹时多接的一截
        let local = capture.window ?? rounded
        let area = CGRect(x: screen.frame.minX + local.minX, y: screen.frame.maxY - local.maxY, width: local.width, height: local.height)
        wheelMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] ev in
            // 逐格滚轮按每格约 40 点计
            let dy = ev.scrollingDeltaY, amount = abs(dy) * (ev.hasPreciseScrollingDeltas ? 1 : 40)
            guard amount > 0, area.contains(NSEvent.mouseLocation) else { return }
            Task { @MainActor [weak self] in self?.noteEdgePush(atEnd: dy < 0, amount: amount) }
        }
        let stitcherRef = self.stitcher, specRef = self.previewSpec, gateRef = self.inputGate
        inputGate.begin()
        let previewGate = PreviewThrottleGate(minInterval: 0.075)
        sampler.start(
            screen: screen,
            localTopLeftRect: capture.captureRect,
            fps: 36,
            losslessBGRA: true,
            onFrameBackground: { [weak self] frame in
                let step = stitcherRef.ingest(frame: frame, userScrolling: gateRef.userScrolling)
                // 往回滚时画面位置也在变，预览框要跟着移动
                guard step != .unchanged else { return }
                let dims = specRef.dims
                let preview = previewGate.shouldRender(step)
                    ? stitcherRef.renderPreview(crossPx: dims.crossPx, longPx: dims.longPx)
                    : nil
                Task { @MainActor [weak self] in
                    self?.applyStitchResult(step, preview: preview)
                }
            },
            onError: { [weak self] msg in
                guard let self, self.phase == .capturing else { return }
                ToastHUD.show(message: msg)
                self.finish(.cancelled)
            }
        )
    }

    func pinCurrentIfPossible() -> Bool {
        finishWithExport(mode: .pin)
        return true
    }

    func cancel() { finish(.cancelled) }

    // MARK: - Actions & Stitch Updates

    private enum ExportMode { case copy, quickSave, save, pin, pinAndAnnotate, extractText, translateText }

    func handleControlAction(_ action: LongShotControlBarView.Action) {
        guard phase == .capturing else { return }
        switch action {
        case .toggleAutoScroll:
            if stitcher.axis == .horizontal {
                ToastHUD.show(message: L("横向长截图请手动按住 ⇧+滚轮 或双指横向滑动"))
                return
            }
            let primaryH = NSScreen.screens.first?.frame.height ?? targetScreen.frame.height
            let quartzOriginY = primaryH - targetScreen.frame.maxY + captureLocalRect.minY
            // 优先落在右侧内容页边距（避开左侧固定侧边栏、右侧 16pt 滚动条与中央正文 Hover 高亮区）
            let insetRight = min(32.0, max(18.0, captureLocalRect.width * 0.08))
            let safeX = captureLocalRect.width >= 120 ? (captureLocalRect.maxX - insetRight) : captureLocalRect.midX
            let targetQuartz = CGPoint(
                x: targetScreen.frame.minX + safeX,
                y: quartzOriginY + captureLocalRect.height * 0.62
            )
            autoScroller.toggle(targetQuartzPoint: targetQuartz, windowPx: captureHeightPx, pxPerUnit: Double(scaleFactor)) {
                // 只提示不调起系统授权框：系统框会和这条提示同时出现，还可能被拼进长图
                ToastHUD.show(message: L("开启「辅助功能」后可用自动滚动，当前可直接手动滚轮"))
            }
        case .toggleAxis:
            autoScroller.stop()
            let nextAxis: ScrollStitchAxis = (stitcher.axis == .vertical) ? .horizontal : .vertical
            stitcher.reset(axis: nextAxis)
            controlView?.axis = nextAxis
            controlView?.canUndoLast = false
            layoutPreviewPanel(axis: nextAxis)
            setStatus(.ready, nextAxis == .horizontal
                ? L("横向长截图 · 在框内左右滑动页面拼接")
                : L("纵向长截图 · 在框内上下滚动拼接"))
            previewView?.preview = nil
            if let initImg = fallbackInitialFrame {
                previewView?.placeholderImage = initImg
                previewView?.pixelSize = (initImg.width, initImg.height)
            }
        case .undoLast:
            performUndoLastAppend()
        case .annotate:      finishWithExport(mode: .pinAndAnnotate)
        case .extractText:   finishWithExport(mode: .extractText)
        case .translateText: finishWithExport(mode: .translateText)
        case .pin:           finishWithExport(mode: .pin)
        case .save:          finishWithExport(mode: .quickSave)
        case .saveAs:        finishWithExport(mode: .save)
        case .cancel:        finish(.cancelled)
        case .finishCopy:    finishWithExport(mode: .copy)
        }
    }

    private func performUndoLastAppend() {
        guard phase == .capturing else { return }
        autoScroller.stop()
        guard stitcher.undoLastAppend() else {
            ToastHUD.show(message: L("暂无可撤回的上一段拼接"))
            return
        }
        latestTotalPx = stitcher.totalHeightPx
        lastPrependPx = stitcher.prependedLengthPx
        let sz = stitcher.outputSizePx, dims = previewSpec.dims
        previewView?.preview = stitcher.renderPreview(crossPx: dims.crossPx, longPx: dims.longPx)
        previewView?.pixelSize = (sz.width, sz.height)
        controlView?.canUndoLast = stitcher.canUndoAppend
        setStatus(.ready, L("已撤回上一段 · %@ × %@ px · 可继续滚动", sz.width, sz.height))
    }

    /// 取景框状态与预览里的当前画面框同色，一眼能对上。`paused` 时取景框中央提示往哪边滚回去，预览标出停在哪一端
    private func setStatus(_ style: LongShotBorderView.StatusStyle, _ text: String, paused: Bool = false) {
        borderView?.statusStyle = style
        borderView?.statusText = text
        previewView?.accent = LongShotBorderView.accent(for: style)
        let vertical = stitcher.axis == .vertical
        borderView?.pauseArrow = !paused ? nil : vertical ? (extendingStart ? .down : .up) : (extendingStart ? .right : .left)
        previewView?.pausedEdge = paused ? (extendingStart ? .start : .end) : nil
    }

    private func showPaused() {
        setStatus(.warning, L("拼接已暂停 · 如有弹窗先关闭，再往回滚"), paused: true)
    }

    private func applyStitchResult(_ step: ScrollStitcher.StepResult, preview: ScrollStitchPreview?) {
        guard phase == .capturing else { return }
        if let preview { previewView?.preview = preview }
        let sz = stitcher.outputSizePx
        previewView?.pixelSize = (sz.width, sz.height)
        controlView?.canUndoLast = stitcher.canUndoAppend

        switch step {
        case .initialized(let w, let h):
            waitingForOverlap = false
            extendingStart = false; lastPrependPx = stitcher.prependedLengthPx
            latestTotalPx = stitcher.axis == .horizontal ? w : h
            setStatus(.ready, stitcher.axis == .horizontal
                ? L("横向长截图 · 在框内左右滚动 (%@ × %@)", w, h)
                : L("长截图 · 在框内上下滚动 (%@ × %@)", w, h))
        case .appended(_, let total):
            latestTotalPx = total
            let prepend = stitcher.prependedLengthPx
            if prepend != lastPrependPx { extendingStart = prepend > lastPrependPx; lastPrependPx = prepend }
            else { extendingStart = false }
            autoScroller.note(waitingForOverlap ? .realigned : .moved)
            let now = ProcessInfo.processInfo.systemUptime
            if waitingForOverlap { reconnectedUntil = now + 1.5 }
            waitingForOverlap = false
            correctAutoScrollDirectionIfNeeded()
            setStatus(.stitching, now < reconnectedUntil
                ? L("已接上 · %@ × %@ px · ⌘Z 撤回 · ⌘↩ 完成", sz.width, sz.height)
                : L("正在拼接 · %@ × %@ px · ⌘Z 撤回 · ⌘↩ 完成", sz.width, sz.height))
        case .mismatchLostOverlap, .lostWhileScrollingBack:
            waitingForOverlap = true
            if autoScroller.isRunning {
                // 自动滚动先停下等画面稳定（出场动画演完常能自己对齐），仍对不上再往回找，两次找不回才交给用户（见 autoScrollFinished）
                autoScroller.note(.lost)
                MSnipLog.info(.capture, "Auto-scroll lost overlap, waiting to realign")
                setStatus(.warning, L("自动滚动 · 往回对齐"))
            } else {
                showPaused()
            }
        case .reachedHeightLimit:
            if autoScroller.isRunning { MSnipLog.info(.capture, "Auto-scroll finished: heightLimit") }
            autoScroller.stop()
            setStatus(.finishedBottom, L("已达最大拼接长度 (%@ × %@ px)，请点击完成", sz.width, sz.height))
        case .scrolledBackward:
            autoScroller.note(waitingForOverlap ? .realigned : .moved)
            if waitingForOverlap {
                waitingForOverlap = false
                setStatus(.ready, autoScroller.isRunning ? L("已接上 · 继续自动滚动") : L("已接上 · 可继续滚动"))
            }
        case .unchanged:
            break
        }
    }

    /// 自动滚动只往下滚。开始后第一次拼接若接在开头，说明滚动方向被别的滚轮工具翻转了，立即反向
    private func correctAutoScrollDirectionIfNeeded() {
        guard autoScroller.isRunning, !autoScrollDirectionChecked else { return }
        autoScrollDirectionChecked = true
        guard stitcher.prependedLengthPx > autoScrollStartPrependPx else { return }
        autoScroller.reverseDirection()
        MSnipLog.info(.capture, "Auto-scroll moved up; another scroll tool flips synthetic wheel events, reversed direction")
    }

    /// 节奏控制器结束自动滚动：连续两步没有进展（到底或页面没动），或跟丢后两次往回都没对齐
    private func autoScrollFinished(_ end: ScrollAutoPilot.End) {
        guard phase == .capturing else { return }
        MSnipLog.info(.capture, "Auto-scroll finished: \(end)")
        switch end {
        case .bottom:
            // 自动滚动已经停了 1.5 秒没有进展；滚动方向被别的工具翻转时，到头的是开头一端
            let atEnd = stitcher.prependedLengthPx <= autoScrollStartPrependPx
            if case .reached(let new) = stitcher.confirmEdge(atEnd: atEnd) {
                edgeReached(atEnd: atEnd, new: new)
                return
            }
            let size = stitcher.outputSizePx
            setStatus(.finishedBottom, L("✓ 已滚动到底部 · %@ × %@ px", size.width, size.height))
        case .notScrolling:
            setStatus(.warning, L("⚠ 未检测到页面滚动：请确认窗口焦点或手动在框内滚轮"))
        case .lost:
            showPaused()
        }
    }

    // MARK: - 滚到页顶 / 页底

    /// 页面到头时继续往外推，画面不再移动。每一阵滚动只在开头取一次标记：标记要等采集队列处理完手上那一帧，
    /// 触控板每秒上百个事件都去取会卡住主线程
    private func noteEdgePush(atEnd: Bool, amount: CGFloat) {
        guard phase == .capturing else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let p = edgePush, p.atEnd == atEnd, now - p.last < 0.6 {
            edgePush?.amount += amount; edgePush?.last = now
            return
        }
        edgePush = nil
        if let miss = edgeMarkMissed, miss.atEnd == atEnd, now - miss.at < 0.2 { return }
        guard let mark = stitcher.edgeMark(atEnd: atEnd) else { edgeMarkMissed = (atEnd, now); return }
        edgeMarkMissed = nil
        edgePush = (atEnd, mark, now, now, amount)
        scheduleEdgeCheck(after: 0.4)
    }

    private func scheduleEdgeCheck(after delay: TimeInterval) {
        guard !edgeCheckPending else { return }
        edgeCheckPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.edgeCheckPending = false
            self.checkEdgePush()
        }
    }

    /// 惯性滚动末尾只有零星小量，累计不到 24 点不算。第一下之后至少等 0.35 秒，采集帧要在这段时间里送到；
    /// 回弹的画面要等它弹回原处，最多等到最后一次滚动后 1.5 秒
    private func checkEdgePush() {
        guard phase == .capturing else { return }
        guard let p = edgePush else { exportIfDeferred(); return }
        let now = ProcessInfo.processInfo.systemUptime
        if now >= min(exportAfterEdge?.deadline ?? .infinity, p.last + 1.5) { edgePush = nil; exportIfDeferred(); return }
        guard p.amount >= 24 else {
            if now - p.last >= 0.6 { edgePush = nil; exportIfDeferred() } else { scheduleEdgeCheck(after: 0.15) }
            return
        }
        guard now - p.since >= 0.35 else { scheduleEdgeCheck(after: 0.37 - (now - p.since)); return }
        switch stitcher.checkEdge(p.mark) {
        case .waiting:
            scheduleEdgeCheck(after: 0.15)
            return
        case .reached(let new):
            edgePush = nil
            if new { edgeReached(atEnd: p.atEnd, new: true) }
        case .stale:
            edgePush = nil
        }
        exportIfDeferred()
    }

    private func exportIfDeferred() {
        guard let pending = exportAfterEdge else { return }
        exportAfterEdge = nil
        finishWithExport(mode: pending.mode)
    }

    private func edgeReached(atEnd: Bool, new: Bool) {
        if new { MSnipLog.info(.capture, "Long screenshot reached the page \(atEnd ? "bottom" : "top"), trimmed to that frame") }
        let sz = stitcher.outputSizePx, dims = previewSpec.dims
        previewView?.preview = stitcher.renderPreview(crossPx: dims.crossPx, longPx: dims.longPx)
        previewView?.pixelSize = (sz.width, sz.height)
        setStatus(.finishedBottom, atEnd
            ? L("✓ 已滚动到底部 · %@ × %@ px", sz.width, sz.height)
            : L("✓ 已滚动到顶部 · %@ × %@ px", sz.width, sz.height))
    }

    private func setupKeyboardMonitors() {
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            let flags = ev.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let ch = ev.charactersIgnoringModifiers?.lowercased() ?? ""
            if ev.keyCode == 53 {
                Task { @MainActor [weak self] in self?.finish(.cancelled) }
            } else if flags == .command && (ev.keyCode == 36 || ev.keyCode == 76) {
                Task { @MainActor [weak self] in self?.finishWithExport(mode: .copy) }
            } else if flags == .command && ch == "z" {
                Task { @MainActor [weak self] in self?.performUndoLastAppend() }
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            guard let self else { return ev }
            let flags = ev.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let ch = ev.charactersIgnoringModifiers?.lowercased() ?? ""
            if ev.keyCode == 53 { self.finish(.cancelled); return nil }
            if ev.keyCode == 36 || ev.keyCode == 76 { self.finishWithExport(mode: .copy); return nil }
            if flags == .command && ch == "z" { self.performUndoLastAppend(); return nil }
            return ev
        }
    }

    private func finishWithExport(mode: ExportMode) {
        guard phase == .capturing, exportAfterEdge == nil else { return }
        if let p = edgePush, p.amount >= 24 {
            // 至多再等 0.8 秒，否则刚推到页端就按完成，这一端来不及补上框外的行
            exportAfterEdge = (mode, ProcessInfo.processInfo.systemUptime + 0.8)
            scheduleEdgeCheck(after: 0.05)
            return
        }
        phase = .exporting
        autoScroller.stop()
        FloatingTooltipHUD.hideAll()
        borderPanel?.orderOut(nil); previewPanel?.orderOut(nil); controlPanel?.orderOut(nil)
        previewView?.preview = nil; previewView?.placeholderImage = nil
        sampler.stop { [weak self, stitcher] in
            let image = stitcher.finishAndRender()
            Task { @MainActor [weak self] in self?.deliverExport(image, mode: mode) }
        }
    }

    private func deliverExport(_ image: CGImage?, mode: ExportMode) {
        guard phase == .exporting else { return }
        guard let finalImg = image ?? fallbackInitialFrame else {
            finish(.cancelled)
            return
        }
        switch mode {
        case .copy:           finish(.copied(finalImg, scaleFactor))
        case .quickSave:      finish(.quickSaved(finalImg, scaleFactor))
        case .save:           finish(.saved(finalImg, scaleFactor))
        case .pin:            finish(.pinned(finalImg, scaleFactor, captureLocalRect.origin, targetScreen))
        case .pinAndAnnotate: finish(.pinAndAnnotate(finalImg, scaleFactor, captureLocalRect.origin, targetScreen))
        case .extractText:    finish(.extractText(finalImg, scaleFactor, targetScreen))
        case .translateText:  finish(.translateText(finalImg, scaleFactor, targetScreen))
        }
    }

    private func finish(_ outcome: Outcome) {
        guard phase != .finished else { return }
        phase = .finished
        FloatingTooltipHUD.hideAll()
        autoScroller.stop()
        sampler.stop()
        if let gm = globalKeyMonitor { NSEvent.removeMonitor(gm); globalKeyMonitor = nil }
        if let lm = localKeyMonitor { NSEvent.removeMonitor(lm); localKeyMonitor = nil }
        if let wm = wheelMonitor { NSEvent.removeMonitor(wm); wheelMonitor = nil }
        edgePush = nil; exportAfterEdge = nil

        borderPanel?.orderOut(nil); previewPanel?.orderOut(nil); controlPanel?.orderOut(nil)
        borderPanel = nil; previewPanel = nil; controlPanel = nil
        borderView = nil; previewView = nil; controlView = nil; fallbackInitialFrame = nil
        MemoryRelief.schedule()
        onComplete?(outcome)
    }

    // MARK: - 矮选区的上下文

    /// 采集范围限于同一屏幕、同一窗口。没有可靠窗口边界时只采选区。
    private static func contextRect(around selection: CGRect, screen: NSScreen)
        -> (captureRect: CGRect, selectionRows: Range<Int>?, window: CGRect?) {
        let visible = CGRect(origin: .zero, size: screen.frame.size), scale = screen.backingScaleFactor
        guard ScrollContextGeometry.plan(selection: selection, within: visible, scale: scale).selectionRows != nil else {
            return (selection, nil, nil)
        }
        guard let window = windowFrame(containing: selection, screen: screen) else {
            MSnipLog.info(.capture, "Long screenshot context skipped: no window under the selection")
            return (selection, nil, nil)
        }
        let bounds = visible.intersection(window)
        let plan = ScrollContextGeometry.plan(selection: selection, within: bounds, scale: scale)
        if plan.selectionRows == nil {
            func box(_ r: CGRect) -> String { "\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))×\(Int(r.height))" }
            MSnipLog.info(.capture, "Long screenshot context skipped: selection \(box(selection)) outside window \(box(bounds))")
        }
        return (plan.captureRect, plan.selectionRows, bounds)
    }

    /// 选区中心所在的普通窗口（不含 MSnip 自己），屏幕局部坐标
    private static func windowFrame(containing sel: CGRect, screen: NSScreen) -> CGRect? {
        let primaryH = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let originY = primaryH - screen.frame.maxY
        let center = CGPoint(x: screen.frame.minX + sel.midX, y: originY + sel.midY)
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for entry in list {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pid != selfPID,
                  entry[kCGWindowLayer as String] as? Int == 0,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let dict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict), bounds.contains(center) else { continue }
            return CGRect(x: bounds.minX - screen.frame.minX, y: bounds.minY - originY, width: bounds.width, height: bounds.height)
        }
        return nil
    }
}

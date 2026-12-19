import AppKit
import CoreGraphics
import Foundation
import MSnipCore
import QuartzCore

enum RecordingAutoStopReason {
    case lowDisk
    case systemSleep
    case streamInterrupted

    func savedNotice(for format: RecordingFormat) -> String {
        switch self {
        case .lowDisk:           return L("磁盘空间不足，已自动保存 %@", format.badgeTitle)
        case .systemSleep:       return L("系统即将休眠，已自动保存 %@", format.badgeTitle)
        case .streamInterrupted: return L("录屏中断，已自动保存 %@", format.badgeTitle)
        }
    }
}

struct RecordingGuardState {
    var sleepActivity: NSObjectProtocol?
    var willSleepObserver: NSObjectProtocol?
    var lastDiskCheckAt: TimeInterval = 0
    var activeFPSTag: String = ""
}

/// 选区录屏扩展：长录屏防休眠/磁盘守卫/异常抢救落盘、录前微调选区交互、麦克风权限切换与后期剪辑交接
extension RegionRecordingSession {
    func beginRecordingGuards(fpsTag: String) {
        endRecordingGuards()
        guardState.activeFPSTag = fpsTag
        guardState.lastDiskCheckAt = CACurrentMediaTime()
        guardState.sleepActivity = ProcessInfo.processInfo.beginActivity(
            options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled, .userInitiated],
            reason: "MSnip screen recording"
        )
        guardState.willSleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.closed, self.controlBar.isRecording, !self.controlBar.isEncoding else { return }
                MSnipLog.warning(.recording, "System will sleep during recording; auto-saving captured clip")
                self.stopForAutoReason(.systemSleep)
            }
        }
    }

    func endRecordingGuards() {
        if let act = guardState.sleepActivity {
            ProcessInfo.processInfo.endActivity(act)
            guardState.sleepActivity = nil
        }
        if let obs = guardState.willSleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            guardState.willSleepObserver = nil
        }
    }

    func activeRecordingStatusText() -> String {
        L("正在录制 %@%@ · 框内可直接点击操作", controlBar.format.badgeTitle, guardState.activeFPSTag)
    }

    func checkRecordingLimitsAndDisk(duration: TimeInterval) {
        let fmt = controlBar.format
        if let limit = recordingOptions.maxDurationSeconds(for: fmt), duration >= limit {
            finalizeRecording(saveMode: .copy)
            return
        }
        guard fmt == .mp4, let enc = encoder else { return }
        let now = CACurrentMediaTime()
        guard now - guardState.lastDiskCheckAt >= 5.0 else { return }
        guardState.lastDiskCheckAt = now
        let curBytes = Int64((try? FileManager.default.attributesOfItem(atPath: enc.outputURL.path)[.size] as? NSNumber)?.int64Value ?? 0)
        let needsMix = enc.options.mp4AudioTrackMode == .mixed && enc.options.captureSystemAudio && enc.options.captureMicrophone
        let tempDir = enc.outputURL.deletingLastPathComponent()
        let saveDir = ClipboardAndSave.resolveQuickSaveDirectory(preferred: saveDirHint)
        let lowTemp = RecordingDiskGuard.availableBytes(for: tempDir).map {
            RecordingDiskGuard.shouldStopForLowDisk(availableBytes: $0, currentFileBytes: curBytes, needsMixRemux: needsMix)
        } ?? false
        var lowSave = false
        let tempVol = (try? tempDir.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        let saveVol = (try? saveDir.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        if tempVol == nil || saveVol == nil || tempVol != saveVol {
            lowSave = RecordingDiskGuard.availableBytes(for: saveDir).map {
                RecordingDiskGuard.shouldStopForLowDisk(availableBytes: $0, currentFileBytes: curBytes, needsMixRemux: true)
            } ?? false
        }
        if lowTemp || lowSave {
            MSnipLog.warning(.recording, "Auto-stopping MP4 due to low disk space (cur=\(curBytes))")
            stopForAutoReason(.lowDisk)
        }
    }

    func handleStreamError(_ message: String) {
        // 采集队列发出的错误到达主线程时，手动结束或系统休眠可能已开始封装。
        guard !closed, controlBar.isRecording, !controlBar.isEncoding, let enc = encoder else { return }
        if enc.capturedFrameCount > 0 {
            stopForAutoReason(.streamInterrupted)
            return
        }
        ToastHUD.show(message: message, logFailure: false, essential: true)
        cancel()
    }

    func stopForAutoReason(_ reason: RecordingAutoStopReason) {
        guard controlBar.isRecording else { return }
        finalizeRecording(saveMode: .quickSave, autoStop: reason)
    }

    /// 只有目标写入成功后才生成自动保存通知。异常录屏保留在恢复目录，不覆盖剪贴板。
    func deliverRecording(_ url: URL, format: RecordingFormat, mode: RecordingSaveMode,
                          autoStop: RecordingAutoStopReason? = nil, mixResult: MP4AudioTrackMixer.Result = .notNeeded) {
        let warning = mixResult == .keptOriginal ? L("混音失败，已保留独立音轨") : nil
        func complete(_ file: URL, _ destination: Destination, _ message: String? = nil) {
            var notice = message
            if let warning {
                let status = message ?? (destination == .copied ? L("已复制") : L("已保存"))
                notice = status + " · " + warning
            }
            finishSession(.finished(file, format, destination, notice: notice))
        }
        switch mode {
        case .trim:
            presentTrimSheet(videoURL: url, format: format)
            if let warning { ToastHUD.show(message: warning, essential: true) }
            return
        case .quickSave:
            if let saved = quickSaveMedia(tempURL: url, format: format) {
                complete(saved, .saved, autoStop?.savedNotice(for: format))
                return
            }
            if autoStop != nil {
                let recovered = recoverRecording(url)
                let message = recovered == url
                    ? L("自动保存失败，%@ 仍在临时目录，请尽快另存", format.badgeTitle)
                    : L("自动保存失败，请另存 %@", format.badgeTitle)
                complete(recovered, .recovered, message)
                return
            }
        case .saveAs:
            if let saved = Self.promptSaveMedia(tempURL: url, format: format, preferred: saveDirHint) {
                complete(saved, .saved)
                return
            }
        case .copy: break
        }
        ClipboardAndSave.copyMediaFileToClipboard(fileURL: url)
        complete(url, .copied)
    }

    private static let retainedClipsKey = "MSnipRetainedTemporaryRecordings"

    private func recoverRecording(_ url: URL) -> URL {
        let fm = FileManager.default
        let target = recoveryDirectory.appendingPathComponent(url.lastPathComponent)
        do {
            try fm.createDirectory(at: recoveryDirectory, withIntermediateDirectories: true)
            try fm.moveItem(at: url, to: target)
            return target
        } catch {
            MSnipLog.warning(.recording, "Cannot move recording into recovery folder", error: error)
            // 原目录也可能无法改名。只记下程序生成的文件名，重启后清理时仍跳过原片。
            var retained = recoveryDefaults.stringArray(forKey: Self.retainedClipsKey) ?? []
            retained.append(url.lastPathComponent)
            recoveryDefaults.set(retained, forKey: Self.retainedClipsKey)
            return url
        }
    }

    /// 清理超过 2 小时的历史临时录屏文件，避免仅复制不另存的 GIF/MP4 长期堆积
    func pruneStaleTempClips(in dir: URL, maxAgeSeconds: TimeInterval = 7200) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]) else {
            return
        }
        let retained = recoveryDefaults.stringArray(forKey: Self.retainedClipsKey) ?? []
        let remaining = retained.filter { name in urls.contains { $0.lastPathComponent == name } }
        if remaining.count != retained.count { recoveryDefaults.set(remaining, forKey: Self.retainedClipsKey) }
        let cutoff = Date().addingTimeInterval(-maxAgeSeconds)
        for url in urls {
            let name = url.lastPathComponent
            guard name.hasPrefix("MSnip-") || name.hasPrefix(".msnip-"), !remaining.contains(name),
                  let file = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  file.isRegularFile == true, let mtime = file.contentModificationDate, mtime < cutoff else { continue }
            try? fm.removeItem(at: url)
        }
    }

    /// 暂停 3-2-1 倒计时进入「录前微调模式」：边框 8 向手柄可拖拽缩放/移动选区，同时可改 GIF/MP4 与开关麦克风
    func enterPreRecordAdjustMode() {
        guard !controlBar.isRecording, !controlBar.isEncoding, let screen = targetScreen else { return }
        countdownTimer?.invalidate(); countdownTimer = nil
        countdownRemaining = 0
        borderView.countdownNumber = nil
        borderView.countdownProgress = 1.0
        controlBar.countdownNumber = nil
        isAdjustingFrame = true
        borderView.statusStyle = .ready
        borderView.statusText = L("拖动选区或 8 向手柄微调范围 · 按 ↩ 开始录制")
        installFrameAdjustOverlay()
        let screenRect = Self.toAppKitScreenRect(localTopLeft: localCaptureRect, on: screen)
        repositionControlWindow(around: screenRect, on: screen)
    }

    func exitPreRecordAdjustMode() {
        isAdjustingFrame = false
        frameAdjustView = nil
        adjustPanel?.orderOut(nil)
        adjustPanel = nil
        borderWindow?.ignoresMouseEvents = true
        borderWindow?.acceptsMouseMovedEvents = false
    }

    private func installFrameAdjustOverlay() {
        guard let bWin = borderWindow else { return }
        exitPreRecordAdjustMode()
        isAdjustingFrame = true

        let panel = RecordingDrawPanel(
            contentRect: bWin.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.animationBehavior = .none
        panel.isFloatingPanel = true
        panel.allowKey = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = false
        panel.acceptsMouseMovedEvents = true
        AppAppearanceCoordinator.bindFloatingPanelAppearance(panel)

        let overlay = RecordingFrameAdjustView(frame: NSRect(origin: .zero, size: bWin.frame.size))
        overlay.autoresizingMask = [.width, .height]
        overlay.pixelScale = max(1.0, targetScreen?.backingScaleFactor ?? 2.0)
        overlay.onBeginDrag = { [weak self] in
            self?.adjustStartLocalRect = self?.localCaptureRect ?? .zero
        }
        overlay.onApplyDelta = { [weak self] mode, screenDelta in
            self?.applyFrameAdjustDelta(mode: mode, screenDelta: screenDelta)
        }
        overlay.onStartRecording = { [weak self] in
            self?.startCountdownThenRecord()
        }
        panel.contentView = overlay
        self.adjustPanel = panel
        self.frameAdjustView = overlay
        controlWindow?.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
        panel.makeKeyAndOrderFront(nil)
        controlWindow?.orderFrontRegardless()
    }

    private func applyFrameAdjustDelta(mode: RecordingFrameAdjustView.DragMode, screenDelta: CGPoint) {
        guard let screen = targetScreen else { return }
        let start = adjustStartLocalRect
        guard start.width >= 60, start.height >= 60 else { return }
        // screenDelta 使用 AppKit 屏幕坐标（y 向上），转换为 localTopLeft（y 向下）
        let dx = screenDelta.x
        let dy = -screenDelta.y
        let boundsW = screen.frame.width
        let boundsH = screen.frame.height
        let minW: CGFloat = 120, minH: CGFloat = 90

        var next: CGRect
        switch mode {
        case .move:
            let nx = min(max(0, round(start.minX + dx)), max(0, boundsW - start.width))
            let ny = min(max(0, round(start.minY + dy)), max(0, boundsH - start.height))
            next = CGRect(x: nx, y: ny, width: start.width, height: start.height)
        case .handle(let handle):
            var r = handle.resizedRect(from: start, delta: CGPoint(x: dx, y: dy), preserveAspect: false)
            r = CGRect(x: round(r.minX), y: round(r.minY), width: round(r.width), height: round(r.height))
            let left = max(0, min(r.minX, boundsW - minW))
            let top = max(0, min(r.minY, boundsH - minH))
            let right = min(boundsW, max(left + minW, r.maxX))
            let bottom = min(boundsH, max(top + minH, r.maxY))
            next = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        }

        localCaptureRect = next
        initialFrame = nil
        overlayCompositor.setLogicalSize(next.size)
        let screenRect = Self.toAppKitScreenRect(localTopLeft: next, on: screen)
        borderView.pinPillInsideTop = (screenRect.maxY + LongShotBorderView.topBadgeSpace > screen.visibleFrame.maxY)
        let bFrame = NSRect(
            x: screenRect.minX - LongShotBorderView.sidePad,
            y: screenRect.minY - LongShotBorderView.sidePad,
            width: screenRect.width + LongShotBorderView.sidePad * 2,
            height: screenRect.height + LongShotBorderView.sidePad + LongShotBorderView.topBadgeSpace
        )
        borderWindow?.setFrame(bFrame, display: true)
        adjustPanel?.setFrame(bFrame, display: true)
        drawWindow?.setFrame(screenRect, display: true)
        repositionControlWindow(around: screenRect, on: screen)
        frameAdjustView?.needsDisplay = true
    }

    func toggleMicrophonePref() {
        guard !controlBar.isRecording, !controlBar.isEncoding else { return }
        if recordingOptions.captureMicrophone && controlBar.format == .mp4 {
            recordingOptions.captureMicrophone = false
            controlBar.microphoneEnabled = false
            onMicPrefChanged?(false)
            if let scr = targetScreen {
                repositionControlWindow(around: Self.toAppKitScreenRect(localTopLeft: localCaptureRect, on: scr), on: scr)
            }
            return
        }
        if !MicrophoneCapture.isAuthorized, countdownTimer != nil {
            // 首次弹系统麦克风授权框时先暂停 3-2-1 倒计时，避免用户还没点「允许」就提前开录并丢掉本次开关结果
            enterPreRecordAdjustMode()
        }
        let persistMicPref = self.onMicPrefChanged
        Task { @MainActor [weak self] in
            let granted = await MicrophoneCapture.requestPermissionIfNeeded()
            if granted, (self == nil || self?.closed == true) {
                persistMicPref?(true)
                return
            }
            guard let self, !self.closed, !self.controlBar.isRecording else { return }
            guard granted else {
                ToastHUD.show(
                    message: L("未获得麦克风权限"),
                    subtitle: L("请在「系统设置 › 隐私与安全性 › 麦克风」中允许 MSnip"),
                    actionTitle: L("打开设置 ›"),
                    onAction: {
                        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                            NSWorkspace.shared.open(u)
                        }
                    }
                )
                return
            }
            let switchedFormat = (self.controlBar.format != .mp4)
            if switchedFormat {
                self.controlBar.format = .mp4
                self.onFormatChanged?(.mp4)
                ToastHUD.show(message: L("已切换为 MP4 并开启麦克风旁白收音"))
            }
            self.recordingOptions.captureMicrophone = true
            self.controlBar.microphoneEnabled = true
            self.onMicPrefChanged?(true)
            if let scr = self.targetScreen {
                self.repositionControlWindow(around: Self.toAppKitScreenRect(localTopLeft: self.localCaptureRect, on: scr), on: scr)
            }
        }
    }

    /// 打开统一录后剪辑窗口（同时支持 MP4 与 GIF，支持格式互转与当前帧抽帧/贴图）
    func presentTrimSheet(videoURL: URL, format: RecordingFormat) {
        FloatingTooltipHUD.hideAll()
        exitPreRecordAdjustMode()
        borderWindow?.orderOut(nil); drawWindow?.orderOut(nil); controlWindow?.orderOut(nil); annotationBarWindow?.orderOut(nil)
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
        if let g = globalKeyMonitor { NSEvent.removeMonitor(g); globalKeyMonitor = nil }
        if let gm = globalMouseMonitor { NSEvent.removeMonitor(gm); globalMouseMonitor = nil }
        let trimmer = RecordingTrimWindowController()
        let scale = max(1.0, targetScreen?.backingScaleFactor ?? 2.0)
        trimmer.onCopySnapshotFrame = { [weak self] cg in
            self?.onSnapshotCopy?(cg, scale)
        }
        trimmer.onPinSnapshotFrame = { [weak self] cg, scr in
            self?.onSnapshotPin?(cg, scale, scr)
        }
        self.trimController = trimmer
        onCaptureStopped?()
        trimmer.present(mediaURL: videoURL, format: format, gifOptions: recordingOptions, on: targetScreen) { [weak self] res in
            guard let self else { return }
            self.trimController = nil
            switch res {
            case .copy(let u, let outFmt): self.deliverRecording(u, format: outFmt, mode: .copy)
            case .quickSave(let u, let outFmt): self.deliverRecording(u, format: outFmt, mode: .quickSave)
            case .saveAs(let u, let outFmt): self.deliverRecording(u, format: outFmt, mode: .saveAs)
            case .cancel:
                try? FileManager.default.removeItem(at: videoURL)
                self.finishSession(.cancelled)
            }
        }
    }
}

extension AppController {
    func presentRecording(_ url: URL, format: RecordingFormat, destination: RegionRecordingSession.Destination,
                          notice: String? = nil) {
        shelfController.recordMediaFile(url)
        if destination == .saved {
            config.recordSaveDirectory(url.deletingLastPathComponent().path)
            config.save()
        }
        let copied = destination == .copied
        if notice == nil, destination != .recovered, config.quickAccessMode.shouldShow(for: .fileOrRecording) {
            quickAccessOverlay.presentMediaFile(url: url, format: format, statusPrefix: copied ? L("已复制") : L("已保存"))
            return
        }
        if copied, notice == nil {
            let kb = ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) / 1024
            ToastHUD.show(message: L("%@ 已复制到剪贴板 (%@ KB) · 可直接粘贴发送", format.badgeTitle, max(1, kb)))
            return
        }
        let recover = destination == .recovered
        ToastHUD.show(
            message: notice ?? L("✓ 已保存 %@ 录屏文件", format.badgeTitle),
            subtitle: url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
            actionTitle: recover ? L("另存为…") : L("在访达中显示 ›"),
            logFailure: false, essential: notice != nil
        ) { [weak self] in
            guard recover, let self else { ClipboardAndSave.revealInFinder(url); return }
            if let saved = RegionRecordingSession.promptSaveMedia(tempURL: url, format: format, preferred: nil) {
                self.presentRecording(saved, format: format, destination: .saved)
            } else {
                ClipboardAndSave.revealInFinder(url)
            }
        }
    }
}

/// 录前选区微调透明覆盖层：在 `LongShotBorderView` 之上绘制 8 向缩放控制柄与实时尺寸徽标，录制开始后即刻销毁
final class RecordingFrameAdjustView: NSView {
    enum DragMode {
        case move
        case handle(ResizeHandle)
    }

    var pixelScale: CGFloat = 2.0
    var onBeginDrag: (() -> Void)?
    var onApplyDelta: ((DragMode, CGPoint) -> Void)?
    var onStartRecording: (() -> Void)?

    private var activeDrag: DragMode?
    private var dragOriginScreen: CGPoint = .zero
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var captureRectInSelf: CGRect {
        CGRect(
            x: LongShotBorderView.sidePad,
            y: LongShotBorderView.topBadgeSpace,
            width: max(8, bounds.width - LongShotBorderView.sidePad * 2),
            height: max(8, bounds.height - LongShotBorderView.topBadgeSpace - LongShotBorderView.sidePad)
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    private func hitMode(at p: CGPoint) -> DragMode? {
        let r = captureRectInSelf
        for h in ResizeHandle.allCases {
            let c = h.point(in: r)
            if hypot(p.x - c.x, p.y - c.y) <= 12 {
                return .handle(h)
            }
        }
        if r.contains(p) { return .move }
        return nil
    }

    private func cursor(for mode: DragMode?) -> NSCursor {
        guard let mode else { return .arrow }
        switch mode {
        case .move: return .openHand
        case .handle(let h):
            switch h {
            case .left, .right: return .resizeLeftRight
            case .top, .bottom: return .resizeUpDown
            default:            return .crosshair
            }
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        cursor(for: hitMode(at: p)).set()
    }

    override func mouseExited(with event: NSEvent) {
        if activeDrag == nil { NSCursor.arrow.set() }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, captureRectInSelf.contains(p) {
            onStartRecording?()
            return
        }
        guard let mode = hitMode(at: p) else { return }
        activeDrag = mode
        dragOriginScreen = NSEvent.mouseLocation
        if case .move = mode { NSCursor.closedHand.set() } else { cursor(for: mode).set() }
        onBeginDrag?()

        // 同步事件追踪循环：非激活透明浮窗缩放/平移期间也能 100% 连续捕获拖拽事件不丢帧
        guard let win = window else { return }
        win.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .greatestFiniteMagnitude, mode: .eventTracking) { [weak self] ev, stop in
            guard let self, let ev else { stop.pointee = true; return }
            let cur = NSEvent.mouseLocation
            let delta = CGPoint(x: cur.x - self.dragOriginScreen.x, y: cur.y - self.dragOriginScreen.y)
            self.onApplyDelta?(mode, delta)
            if ev.type == .leftMouseUp {
                self.activeDrag = nil
                NSCursor.arrow.set()
                stop.pointee = true
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let mode = activeDrag else { return }
        let cur = NSEvent.mouseLocation
        let delta = CGPoint(x: cur.x - dragOriginScreen.x, y: cur.y - dragOriginScreen.y)
        onApplyDelta?(mode, delta)
    }

    override func mouseUp(with event: NSEvent) {
        activeDrag = nil
        let p = convert(event.locationInWindow, from: nil)
        cursor(for: hitMode(at: p)).set()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = captureRectInSelf
        guard r.width > 12, r.height > 12 else { return }

        // 1) 轻柔内部蓝色高亮（alpha=0.08 高于 WindowServer 0.051 点击穿透阈值，确保框内任意处可直接拖拽平移）
        ctx.saveGState()
        ctx.setFillColor(MSnipUITheme.accent.withAlphaComponent(0.08).cgColor)
        ctx.fill(r)

        // 2) 8 向白芯蓝边控制柄（外圈垫 0.08 透明命中区，边缘偏 2–3pt 也能稳稳抓起）
        for h in ResizeHandle.allCases {
            let c = h.point(in: r)
            ctx.setFillColor(MSnipUITheme.accent.withAlphaComponent(0.08).cgColor)
            ctx.fill(CGRect(x: round(c.x - 6), y: round(c.y - 6), width: 12, height: 12))
            let hr = CGRect(x: round(c.x - 4.5), y: round(c.y - 4.5), width: 9, height: 9)
            ctx.drawRoundedRect(hr, radius: 2.5, fill: NSColor.white.cgColor, stroke: MSnipUITheme.accent.cgColor, lineWidth: 1.6)
        }

        // 3) 左下角实时物理像素尺寸微标
        let pxW = Int((r.width * pixelScale).rounded())
        let pxH = Int((r.height * pixelScale).rounded())
        let text = "\(pxW) × \(pxH)"
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        let tw = ceil(GeekTheme.measureTextWidth(text, font: font)) + 14
        if r.width > tw + 20 && r.height > 40 {
            let badge = CGRect(x: r.minX + 8, y: r.maxY - 26, width: tw, height: 18)
            ctx.fillRoundedRect(badge, radius: 5, color: MSnipUITheme.rgba(0x141A26CC).cgColor)
            GeekTheme.drawText(text, in: badge, font: font, color: .white, align: .center)
        }
        ctx.restoreGState()
    }
}

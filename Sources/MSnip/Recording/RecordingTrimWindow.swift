import AppKit
import AVFoundation
import CoreMedia
import Foundation
import ImageIO
import MSnipCore

/// MP4 与 GIF 统一录后剪映式轻量剪辑浮窗：
/// - 磁吸单轨片段卡片（`⌘B`/`S` 分割、`⌫` 删除自动拼紧、拖拽选中块左右白边无损微调）
/// - 全链路 `⌘Z` / `⇧⌘Z` 撤销重做栈（覆盖分割、删段、边沿裁切、画面裁剪、倍速与静音）
/// - 剪映式画面空间裁剪（14pt 安全边距 + 四角粗白 L 手柄 + 自由/16:9/4:3/1:1 + 裁后净图所见即所得预览）
/// - `←/→` 逐帧步进、倍速、静音、MP4→GIF 互转、GIF 画质挡位与当前帧抽帧/贴图
@MainActor
final class RecordingTrimWindowController: NSObject, NSWindowDelegate {
    enum Result {
        case copy(URL, RecordingFormat)
        case quickSave(URL, RecordingFormat)
        case saveAs(URL, RecordingFormat)
        case cancel
    }

    var onCopySnapshotFrame: ((CGImage) -> Void)?
    var onPinSnapshotFrame: ((CGImage, NSScreen?) -> Void)?

    var window: NSPanel?
    var sourceURL: URL?
    var sourceFormat: RecordingFormat = .mp4
    private var gifOptions = RecordingOptions()
    var targetScreen: NSScreen?
    var history = MediaClipEditHistory(initial: MediaClipEditPlan(totalDuration: 1.0, sourceFormat: .mp4))
    var plan: MediaClipEditPlan {
        get { history.current }
        set { history.current = newValue }
    }
    var hasAudioTrack = false
    var mediaPixelSize = CGSize.zero
    var selectedClipIndex: Int = 0
    var playheadTimelineSec: Double = 0
    var activePlaybackClipIndex: Int = 0

    // 画面裁剪编辑态草稿（点「取消」或 Esc 时回退，点「确定裁剪」才压入撤销栈）
    var isEditingCrop = false
    var cropDraftRect: CGRect?
    var cropBeforeEdit: CGRect?

    // MP4 播放资源
    var player: AVPlayer?
    var playerLayer: AVPlayerLayer?
    var timeObserver: Any?
    var imageGenerator: AVAssetImageGenerator?
    var isSeekInProgress = false
    var pendingSeekSeconds: Double?
    var playAfterSeek = false

    // GIF 播放资源
    var gifImageView: NSImageView?
    var gifSource: CGImageSource?
    var gifTrack: GIFFrameTrack?
    var gifTimer: Timer?
    var gifLastTickAt: TimeInterval = 0
    var gifDisplayedFrameIndex: Int = -1
    var gifDisplayedCropRect: CGRect?
    var isPlaying = false

    // 预览舞台与裁剪覆盖层
    var stageView: EditorPreviewStageView?
    var previewViewport: NSView?
    var cropOverlay: EditorCropOverlayView?
    var metaPill: EditorStageMetaPill?

    // 时间轴与常规编辑条
    var appearanceObserver: NSObjectProtocol?
    var timelineView: RecordingTimelineView?
    var undoBtn: GeekButton?
    var redoBtn: GeekButton?
    var splitBtn: GeekButton?
    var deleteClipBtn: GeekButton?
    var cropBtn: GeekButton?
    var snapshotBtn: GeekButton?
    var speedSeg: GeekSegmentControl?
    var muteBtn: GeekButton?
    var gifQualitySeg: GeekSegmentControl?
    var formatSeg: GeekSegmentControl?

    // 裁剪态专属浮条（替换常规编辑条，闭环清晰）
    var cropRatioSeg: GeekSegmentControl?
    var resetCropBtn: GeekButton?
    var cancelCropBtn: GeekButton?
    var confirmCropBtn: GeekButton?

    // 底部播放与导出栏
    var playBtn: GeekButton?
    var stepBackBtn: GeekButton?
    var stepFwdBtn: GeekButton?
    var timeLabel: NSTextField?
    var resetAllBtn: GeekButton?
    var saveBtn: GeekButton?
    var copyBtn: GeekButton?

    var onComplete: ((Result) -> Void)?
    var exportTask: Task<Void, Never>?
    var thumbTask: Task<Void, Never>?
    var isExporting = false
    var completed = false

    static let winW: CGFloat = 840
    static let winH: CGFloat = 536

    deinit {
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs) }
    }

    func present(
        mediaURL: URL,
        format: RecordingFormat,
        gifOptions: RecordingOptions = RecordingOptions(),
        on screen: NSScreen?,
        completion: @escaping (Result) -> Void
    ) {
        self.sourceURL = mediaURL
        self.sourceFormat = format
        self.gifOptions = gifOptions
        self.targetScreen = screen
        self.onComplete = completion

        let defaultQuality: GIFExportQuality = gifOptions.gifMaxLongSide <= 760 ? .compact
            : (gifOptions.gifMaxLongSide >= 1080 ? .crisp : .balanced)

        switch format {
        case .mp4:
            let asset = AVURLAsset(url: mediaURL)
            Task { @MainActor [weak self] in
                guard let self, !self.completed else { return }
                let dur = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 1.0
                let audio = await MediaClipExporter.hasAudioTrack(url: mediaURL)
                let size = await MediaClipExporter.videoPixelSize(url: mediaURL) ?? .zero
                self.hasAudioTrack = audio
                self.mediaPixelSize = size
                self.history = MediaClipEditHistory(initial: MediaClipEditPlan(totalDuration: dur, sourceFormat: .mp4, gifQuality: defaultQuality))
                self.buildEditorWindow(mp4Asset: asset, on: screen)
            }
        case .gif:
            Task { @MainActor [weak self] in
                guard let self, !self.completed else { return }
                let loaded = await Task.detached(priority: .userInitiated) {
                    (MediaClipExporter.loadGIFTrack(from: mediaURL), CGImageSourceCreateWithURL(mediaURL as CFURL, nil))
                }.value
                guard !self.completed, let track = loaded.0, let src = loaded.1 else {
                    self.finishWith(.cancel)
                    return
                }
                self.gifTrack = track
                self.gifSource = src
                self.mediaPixelSize = track.pixelSize
                self.hasAudioTrack = false
                self.history = MediaClipEditHistory(initial: MediaClipEditPlan(totalDuration: track.totalDuration, sourceFormat: .gif, gifQuality: defaultQuality))
                self.buildEditorWindow(mp4Asset: nil, on: screen)
            }
        }
    }

    private func buildEditorWindow(mp4Asset: AVURLAsset?, on screen: NSScreen?) {
        let W = Self.winW, H = Self.winH
        let vf = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(x: round(vf.midX - W * 0.5), y: round(vf.midY - H * 0.5), width: W, height: H)
        let win = TrimPanel(contentRect: frame, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        win.title = sourceFormat == .mp4 ? L("编辑录屏 MP4") : L("编辑动图 GIF")
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.hidesOnDeactivate = false
        win.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        win.appearance = GeekTheme.windowAppearance
        win.backgroundColor = GeekTheme.windowBg
        win.level = .floating
        win.delegate = self
        win.onEscapePressed = { [weak self] in self?.handleEscapePriority() ?? false }
        win.onSpacePressed = { [weak self] in self?.togglePlay() }
        win.onSplitPressed = { [weak self] in self?.splitAtPlayhead() }
        win.onDeletePressed = { [weak self] in self?.deleteSelectedClip() }
        win.onUndoPressed = { [weak self] in self?.performUndo() }
        win.onRedoPressed = { [weak self] in self?.performRedo() }
        win.onReturnPressed = { [weak self] in self?.handleReturnKey() }
        win.onStepFrame = { [weak self] dir, large in self?.stepPlayhead(direction: dir, largeStep: large) }

        let root = NSView(frame: NSRect(origin: .zero, size: frame.size))
        root.wantsLayer = true
        win.contentView = root
        self.window = win
        applyWindowSurfaceAppearance()

        // 1) 预览舞台 + 所见即所得裁切视口 + 剪映式 L 型手柄裁剪覆盖层
        let stageFrame = NSRect(x: 16, y: 178, width: W - 32, height: H - 214)
        let stage = EditorPreviewStageView(frame: stageFrame)
        stage.onClickTogglePlay = { [weak self] in self?.togglePlay() }
        root.addSubview(stage)
        self.stageView = stage

        let viewport = NSView(frame: stage.bounds)
        viewport.wantsLayer = true
        viewport.layer?.masksToBounds = true
        stage.addSubview(viewport)
        self.previewViewport = viewport

        if let asset = mp4Asset {
            let avPlayer = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            avPlayer.actionAtItemEnd = .pause
            let layer = AVPlayerLayer(player: avPlayer)
            layer.frame = viewport.bounds
            layer.videoGravity = .resizeAspect
            viewport.layer?.addSublayer(layer)
            self.player = avPlayer
            self.playerLayer = layer
        } else {
            let iv = NSImageView(frame: viewport.bounds)
            iv.imageScaling = .scaleProportionallyUpOrDown
            iv.imageAlignment = .alignCenter
            viewport.addSubview(iv)
            self.gifImageView = iv
        }

        let cropView = EditorCropOverlayView(frame: stage.bounds)
        cropView.mediaPixelSize = mediaPixelSize
        cropView.isEditingCrop = false
        cropView.onCropChanged = { [weak self] norm in
            guard let self else { return }
            self.cropDraftRect = norm
            self.syncMetaBadge()
        }
        stage.addSubview(cropView)
        self.cropOverlay = cropView

        let pill = EditorStageMetaPill(frame: NSRect(x: stage.bounds.width - 180, y: stage.bounds.height - 30, width: 170, height: 22))
        stage.addSubview(pill)
        self.metaPill = pill

        // 2) 剪映式时间轴顶部操作条（紧贴时间轴上方 y = 138）
        let undo = GeekButton(title: "", symbol: "arrow.uturn.backward", style: .ghost)
        undo.setAccessibilityLabel(L("撤销"))
        undo.toolTip = L("撤销上一步编辑 (⌘Z)")
        undo.onClick = { [weak self] in self?.performUndo() }
        root.addSubview(undo)

        let redo = GeekButton(title: "", symbol: "arrow.uturn.forward", style: .ghost)
        redo.setAccessibilityLabel(L("重做"))
        redo.toolTip = L("重做上一步撤销 (⇧⌘Z)")
        redo.onClick = { [weak self] in self?.performRedo() }
        root.addSubview(redo)

        let split = GeekButton(title: L("分割"), symbol: "scissors", style: .subtle)
        split.toolTip = L("在当前指针处将片段切开，随后可点选任意块按 ⌫ 删除 (⌘B / S)")
        split.onClick = { [weak self] in self?.splitAtPlayhead() }
        root.addSubview(split)

        let del = GeekButton(title: "", symbol: "trash", style: .subtle)
        del.setAccessibilityLabel(L("删除片段"))
        del.toolTip = L("删除当前选中的片段，前后片段自动磁吸拼接 (⌫)")
        del.onClick = { [weak self] in self?.deleteSelectedClip() }
        root.addSubview(del)

        let crop = GeekButton(title: L("裁剪画面"), symbol: "crop", style: .subtle)
        crop.toolTip = L("裁切画面多余边缘，支持比例锁定与裁后所见即所得预览")
        crop.onClick = { [weak self] in self?.enterCropMode() }
        root.addSubview(crop)

        let snap = GeekButton(title: L("截当前帧"), symbol: "camera", style: .subtle)
        snap.toolTip = L("复制当前画面为 PNG 静图（按住 ⌥ 点击直接贴图到桌面）")
        snap.onClick = { [weak self] in self?.captureCurrentFrameSnapshot() }
        root.addSubview(snap)

        let speed = GeekSegmentControl(items: MediaEditSpeed.allCases.map(\.label), selectedIndex: 1, mono: true)
        speed.setAccessibilityLabel(L("播放倍速"))
        speed.toolTip = L("调整预览与导出倍速")
        speed.onSelect = { [weak self] idx in self?.handleSpeedSelected(index: idx) }
        root.addSubview(speed)

        let qIdx = GIFExportQuality.allCases.firstIndex(of: plan.gifQuality) ?? 1
        let gifQ = GeekSegmentControl(items: GIFExportQuality.allCases.map(\.title), selectedIndex: qIdx)
        gifQ.setAccessibilityLabel(L("GIF 清晰度"))
        gifQ.toolTip = L("控制导出 GIF 的尺寸与帧率（轻巧 ≤640px · 标准 ≤960px · 清晰 ≤1280px）")
        gifQ.onSelect = { [weak self] idx in self?.handleGIFQualitySelected(index: idx) }
        root.addSubview(gifQ)

        var mute: GeekButton?
        var fmtSeg: GeekSegmentControl?
        if sourceFormat == .mp4 {
            let m = GeekButton(title: L("静音"), symbol: "speaker.wave.2", style: .subtle)
            m.onClick = { [weak self] in self?.toggleMute() }
            root.addSubview(m)
            mute = m

            let fs = GeekSegmentControl(items: ["MP4", "GIF"], selectedIndex: 0, mono: true)
            fs.setAccessibilityLabel(L("导出格式"))
            fs.toolTip = L("切换导出格式：保留 MP4 或直接转换为动图 GIF")
            fs.onSelect = { [weak self] idx in self?.handleOutputFormatSelected(index: idx) }
            root.addSubview(fs)
            fmtSeg = fs
        }

        // 裁剪模式专属条（进入裁剪模式时替换常规编辑条）
        let ratioSeg = GeekSegmentControl(items: CropAspectPreset.allCases.map(\.title), selectedIndex: 0)
        ratioSeg.setAccessibilityLabel(L("裁剪比例"))
        ratioSeg.toolTip = L("切换自由裁剪或常用画面比例")
        ratioSeg.onSelect = { [weak self] idx in self?.handleCropAspectSelected(index: idx) }
        root.addSubview(ratioSeg)

        let resetCrop = GeekButton(title: L("还原全画面"), symbol: "arrow.counterclockwise", style: .subtle)
        resetCrop.onClick = { [weak self] in self?.resetDraftCrop() }
        root.addSubview(resetCrop)

        let cancelCrop = GeekButton(title: L("取消"), style: .subtle)
        cancelCrop.toolTip = L("放弃本次画面裁切修改 (Esc)")
        cancelCrop.onClick = { [weak self] in self?.exitCropMode(commit: false) }
        root.addSubview(cancelCrop)

        let confirmCrop = GeekButton(title: L("确定裁剪"), symbol: "checkmark", style: .accent)
        confirmCrop.toolTip = L("确认裁剪并直接预览裁后画面 (↩)")
        confirmCrop.onClick = { [weak self] in self?.exitCropMode(commit: true) }
        root.addSubview(confirmCrop)

        // 3) 剪映式磁吸片段时间轴（y = 62, h = 68）
        let bar = RecordingTimelineView(frame: NSRect(x: 16, y: 62, width: W - 32, height: 68))
        bar.totalSourceDuration = plan.totalDuration
        bar.onSelectClip = { [weak self] idx in
            guard let self else { return }
            self.selectedClipIndex = idx
            self.syncEditingControlsState()
        }
        bar.onScrubTimeline = { [weak self] tlSec, clipIdx in
            self?.handleScrubTimeline(seconds: tlSec, clipIndex: clipIdx)
        }
        bar.onBeginEdgeTrim = { [weak self] in
            self?.pausePlayback()
            self?.history.beginTransaction()
        }
        bar.onEdgeTrimChanged = { [weak self] idx, isStart, rawSourceSec in
            self?.handleClipEdgeTrim(clipIndex: idx, isStart: isStart, rawSourceSec: rawSourceSec)
        }
        bar.onEndEdgeTrim = { [weak self] in
            guard let self else { return }
            self.history.commitTransaction()
            self.syncTimelineAndReadouts()
            self.syncEditingControlsState()
        }
        root.addSubview(bar)
        self.timelineView = bar

        // 4) 底部播放、逐帧微调、重置与导出行（y = 16, h = 30）
        let play = GeekButton(title: L("暂停"), symbol: "pause.fill", style: .subtle)
        play.toolTip = L("播放 / 暂停 (Space)")
        play.onClick = { [weak self] in self?.togglePlay() }
        root.addSubview(play)

        let back = GeekButton(title: "", symbol: "chevron.left", style: .ghost)
        back.setAccessibilityLabel(L("后退一帧"))
        back.toolTip = L("后退一帧 / 0.1s（← 键，按住 ⇧ 步进 1s）")
        back.onClick = { [weak self] in self?.stepPlayhead(direction: -1, largeStep: NSEvent.modifierFlags.contains(.shift)) }
        root.addSubview(back)

        let fwd = GeekButton(title: "", symbol: "chevron.right", style: .ghost)
        fwd.setAccessibilityLabel(L("前进一帧"))
        fwd.toolTip = L("前进一帧 / 0.1s（→ 键，按住 ⇧ 步进 1s）")
        fwd.onClick = { [weak self] in self?.stepPlayhead(direction: 1, largeStep: NSEvent.modifierFlags.contains(.shift)) }
        root.addSubview(fwd)

        let lbl = NSTextField(labelWithString: "")
        lbl.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        lbl.textColor = .secondaryLabelColor
        lbl.lineBreakMode = .byTruncatingTail
        root.addSubview(lbl)

        let resetAll = GeekButton(title: L("重置"), style: .ghost)
        resetAll.toolTip = L("恢复为原始未剪辑状态（可 ⌘Z 撤回）")
        resetAll.onClick = { [weak self] in self?.performResetAll() }
        root.addSubview(resetAll)

        let save = GeekButton(title: L("保存"), symbol: "square.and.arrow.down", style: .subtle)
        save.toolTip = L("保存成品到默认目录（按住 ⌥ 点击另存为）")
        save.onClick = { [weak self] in self?.exportSave() }
        root.addSubview(save)

        let copy = GeekButton(title: L("复制成品"), symbol: "checkmark", style: .accent)
        copy.toolTip = L("导出并复制到剪贴板 (↩)")
        copy.onClick = { [weak self] in self?.exportCopy() }
        root.addSubview(copy)

        self.window = win
        self.undoBtn = undo; self.redoBtn = redo; self.splitBtn = split; self.deleteClipBtn = del
        self.cropBtn = crop; self.snapshotBtn = snap
        self.speedSeg = speed; self.muteBtn = mute; self.gifQualitySeg = gifQ; self.formatSeg = fmtSeg
        self.cropRatioSeg = ratioSeg; self.resetCropBtn = resetCrop; self.cancelCropBtn = cancelCrop; self.confirmCropBtn = confirmCrop
        self.playBtn = play; self.stepBackBtn = back; self.stepFwdBtn = fwd
        self.timeLabel = lbl; self.resetAllBtn = resetAll; self.saveBtn = save; self.copyBtn = copy

        layoutControlRows()
        updatePreviewViewportLayout()
        syncTimelineAndReadouts()
        syncEditingControlsState()
        installAppearanceObserver()

        if let asset = mp4Asset {
            installMP4TimeObserver()
            loadMP4Filmstrip(from: asset, count: 16)
        } else {
            renderGIFFrame(atSourceSeconds: 0, force: true)
            loadGIFFilmstrip(count: 16)
        }

        if sourceURL != nil {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            startPlayback()
        }
    }

    func layoutControlRows() {
        let W = Self.winW, pad: CGFloat = 16, gap: CGFloat = 6, rowH: CGFloat = 30
        let barY: CGFloat = 138
        let cropMode = isEditingCrop

        // 常规编辑条与裁剪专属条按当前模式切换可见性
        let normalLeft: [NSView?] = [undoBtn, redoBtn, splitBtn, deleteClipBtn, cropBtn, snapshotBtn]
        normalLeft.forEach { $0?.isHidden = cropMode }
        speedSeg?.isHidden = cropMode
        formatSeg?.isHidden = cropMode || sourceFormat != .mp4
        let showGIFQuality = !cropMode && (plan.outputFormat == .gif)
        gifQualitySeg?.isHidden = !showGIFQuality
        muteBtn?.isHidden = cropMode || showGIFQuality || sourceFormat != .mp4

        [cropRatioSeg, resetCropBtn, cancelCropBtn, confirmCropBtn].forEach { $0?.isHidden = !cropMode }

        if cropMode {
            var lx = pad
            if let r = cropRatioSeg {
                let w = max(172, r.proportionalFittingWidth)
                r.frame = NSRect(x: lx, y: barY, width: w, height: rowH)
                lx += w + 8
            }
            if let rc = resetCropBtn {
                let w = rc.widthFitting(atLeast: 96)
                rc.frame = NSRect(x: lx, y: barY, width: w, height: rowH)
            }
            var rx = W - pad
            if let ok = confirmCropBtn {
                let w = ok.widthFitting(atLeast: 94)
                rx -= w
                ok.frame = NSRect(x: rx, y: barY, width: w, height: rowH)
                rx -= gap
            }
            if let cc = cancelCropBtn {
                let w = cc.widthFitting(atLeast: 68)
                rx -= w
                cc.frame = NSRect(x: rx, y: barY, width: w, height: rowH)
            }
        } else {
            var lx = pad
            if let u = undoBtn { u.frame = NSRect(x: lx, y: barY, width: 28, height: rowH); lx += 30 }
            if let r = redoBtn { r.frame = NSRect(x: lx, y: barY, width: 28, height: rowH); lx += 36 }
            if let s = splitBtn {
                let w = s.widthFitting(atLeast: 68)
                s.frame = NSRect(x: lx, y: barY, width: w, height: rowH)
                lx += w + gap
            }
            if let d = deleteClipBtn { d.frame = NSRect(x: lx, y: barY, width: 30, height: rowH); lx += 30 + 10 }
            if let c = cropBtn {
                let w = c.widthFitting(atLeast: 80)
                c.frame = NSRect(x: lx, y: barY, width: w, height: rowH)
                lx += w + gap
            }
            if let sn = snapshotBtn {
                let w = sn.widthFitting(atLeast: 80)
                sn.frame = NSRect(x: lx, y: barY, width: w, height: rowH)
            }

            var rx = W - pad
            if let fs = formatSeg {
                let w = max(84, fs.fittingWidth)
                rx -= w
                fs.frame = NSRect(x: rx, y: barY, width: w, height: rowH)
                rx -= gap
            }
            if showGIFQuality, let gq = gifQualitySeg {
                let w = max(124, gq.proportionalFittingWidth)
                rx -= w
                gq.frame = NSRect(x: rx, y: barY, width: w, height: rowH)
                rx -= gap
            } else if let m = muteBtn {
                let w = m.widthFitting(atLeast: 66)
                rx -= w
                m.frame = NSRect(x: rx, y: barY, width: w, height: rowH)
                rx -= gap
            }
            if let sp = speedSeg {
                let w = max(148, sp.proportionalFittingWidth)
                rx -= w
                sp.frame = NSRect(x: rx, y: barY, width: w, height: rowH)
            }
        }

        // 底部播放与导出行
        let footY: CGFloat = 16
        var flx = pad
        if let p = playBtn {
            let orig = p.title
            p.title = L("播放"); let w1 = p.fittingWidth
            p.title = L("暂停"); let w2 = p.fittingWidth
            p.title = orig
            let playW = max(74, max(w1, w2))
            p.frame = NSRect(x: flx, y: footY, width: playW, height: rowH)
            flx += playW + 4
        }
        if let back = stepBackBtn { back.frame = NSRect(x: flx, y: footY, width: 26, height: rowH); flx += 28 }
        if let fwd = stepFwdBtn { fwd.frame = NSRect(x: flx, y: footY, width: 26, height: rowH); flx += 34 }

        var rightX = W - pad
        if let c = copyBtn {
            let orig = c.title
            c.title = L("复制成品"); let w1 = c.fittingWidth
            c.title = L("转 GIF 并复制"); let w2 = c.fittingWidth
            c.title = orig
            let w = max(100, sourceFormat == .mp4 ? max(w1, w2) : w1)
            rightX -= w
            c.frame = NSRect(x: rightX, y: footY, width: w, height: rowH)
            rightX -= gap
        }
        if let s = saveBtn {
            let w = s.widthFitting(atLeast: 76)
            rightX -= w
            s.frame = NSRect(x: rightX, y: footY, width: w, height: rowH)
            rightX -= gap
        }
        if let ra = resetAllBtn {
            let w = ra.widthFitting(atLeast: 54)
            rightX -= w
            ra.frame = NSRect(x: rightX, y: footY, width: w, height: rowH)
            rightX -= 10
        }
        if let lbl = timeLabel {
            ResultWindowChrome.placeCenteredNonFlipped(lbl, x: flx, width: max(120, rightX - flx), centerY: footY + rowH * 0.5)
        }
    }

    /// 预览视口布局：裁剪编辑态按 14pt 留白展示原画面；普通态按裁剪框所见即所得放大居中显示净图
    func updatePreviewViewportLayout() {
        guard let stage = stageView, let viewport = previewViewport else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if isEditingCrop {
            let mr = cropOverlay?.fittedMediaRect ?? stage.bounds.insetBy(dx: EditorCropOverlayView.editStageInset, dy: EditorCropOverlayView.editStageInset)
            // stage 是非翻转视图（原点左下），cropOverlay 是翻转视图（原点左上），需做 y 翻转对齐
            let nonFlippedY = stage.bounds.height - mr.maxY
            viewport.frame = CGRect(x: mr.minX, y: nonFlippedY, width: mr.width, height: mr.height)
            if let layer = playerLayer {
                layer.videoGravity = .resize
                layer.frame = viewport.bounds
            }
            gifImageView?.frame = viewport.bounds
        } else if let crop = MediaClipEditPlan.sanitizedCropRect(plan.normalizedCropRect),
                  mediaPixelSize.width >= 2, mediaPixelSize.height >= 2 {
            let croppedSize = CGSize(width: crop.width * mediaPixelSize.width, height: crop.height * mediaPixelSize.height)
            let unit = Geometry.aspectFitUnitRect(content: croppedSize, container: stage.bounds.size)
            let vp = CGRect(
                x: round(unit.minX * stage.bounds.width),
                y: round(unit.minY * stage.bounds.height),
                width: round(unit.width * stage.bounds.width),
                height: round(unit.height * stage.bounds.height)
            )
            viewport.frame = vp
            if let layer = playerLayer {
                let fullW = vp.width / crop.width
                let fullH = vp.height / crop.height
                let lx = -crop.minX * fullW
                let ly = -(1.0 - crop.maxY) * fullH
                layer.videoGravity = .resize
                layer.frame = CGRect(x: lx, y: ly, width: fullW, height: fullH)
            }
            gifImageView?.frame = viewport.bounds
        } else {
            viewport.frame = stage.bounds
            if let layer = playerLayer {
                layer.videoGravity = .resizeAspect
                layer.frame = viewport.bounds
            }
            gifImageView?.frame = viewport.bounds
        }

        if sourceFormat == .gif {
            let pos = plan.sourcePosition(forTimelineSeconds: playheadTimelineSec)
            renderGIFFrame(atSourceSeconds: pos.sourceTime, force: true)
        }
    }

    private func applyWindowSurfaceAppearance() {
        guard let win = window, let root = win.contentView else { return }
        let glass = GeekTheme.usesGlassSurface
        win.appearance = GeekTheme.windowAppearance
        win.isOpaque = !glass
        win.backgroundColor = glass ? .clear : GeekTheme.windowBg
        MSnipGlassBackdropView.syncWindowBackdrop(in: root, active: glass)
        ResultWindowChrome.invalidateSubtree(root)
        timelineView?.needsDisplay = true
        cropOverlay?.needsDisplay = true
        metaPill?.needsDisplay = true
    }

    private func installAppearanceObserver() {
        guard appearanceObserver == nil else { return }
        appearanceObserver = NotificationCenter.default.addObserver(forName: .msnipAppearanceDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.applyWindowSurfaceAppearance()
            }
        }
    }

    func bringToFront() {
        guard let win = window else { return }
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func cancelAndClose() { finishWith(.cancel) }

    func windowWillClose(_ notification: Notification) {
        if !completed { finishWith(.cancel) }
    }

    #if DEBUG
    func debugPrepareForAudit(format: RecordingFormat, sampleImage: CGImage, enterCrop: Bool = false) {
        self.sourceURL = nil
        self.sourceFormat = format
        self.hasAudioTrack = (format == .mp4)
        self.mediaPixelSize = CGSize(width: sampleImage.width, height: sampleImage.height)
        self.history = MediaClipEditHistory(initial: MediaClipEditPlan(totalDuration: 6.4, sourceFormat: format))
        _ = self.history.commit { p in
            p.setOuterTrim(start: 0.4, end: 5.8)
            _ = p.split(atTimelineSeconds: 2.2)
            _ = p.split(atTimelineSeconds: 3.4)
            _ = p.deleteClip(at: 1)
            if format == .gif {
                p.speed = .fast15
                p.normalizedCropRect = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
            }
            return true
        }
        self.selectedClipIndex = 1
        self.playheadTimelineSec = 1.6
        self.buildEditorWindow(mp4Asset: nil, on: nil)
        self.gifImageView?.image = NSImage(cgImage: sampleImage, size: NSSize(width: sampleImage.width, height: sampleImage.height))
        self.timelineView?.sourceThumbnails = Array(repeating: sampleImage, count: 16)
        self.speedSeg?.selectedIndex = MediaEditSpeed.allCases.firstIndex(of: plan.speed) ?? 1
        if enterCrop { self.enterCropMode() }
        self.layoutControlRows()
        self.updatePreviewViewportLayout()
        self.syncPlayButton()
        self.syncTimelineAndReadouts()
        self.syncEditingControlsState()
    }
    #endif
}

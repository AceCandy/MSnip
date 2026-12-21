import AppKit
import MSnipCore

/// 使用合成帧和独立目录，走真实编码、封装和文件交付。无需抓屏、麦克风或休眠。
@MainActor
enum ReleaseRecordingTests {
    /// 真实倒计时面板，仅在应用内派发按键，截住开始动作，不启动采集。
    private static func checkPreRecordControls() {
        guard let screen = NSScreen.main else { ReleaseTranslationTests.fail("录屏测试缺少屏幕") }
        let offscreen = NSRect(x: -24000, y: -24000, width: 360, height: 240)
        func key(_ code: UInt16, repeated: Bool = false) {
            let ch = code == 53 ? "\u{1B}" : (code == 36 ? "\r" : "\u{03}")
            guard let window = NSApp.keyWindow,
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: code == 76 ? .numericPad : [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: ch, charactersIgnoringModifiers: ch, isARepeat: repeated, keyCode: code)
            else { ReleaseTranslationTests.fail("录屏没有窗口接收按键") }
            NSApp.sendEvent(event)
        }

        for format in RecordingFormat.allCases {
            let session = RegionRecordingSession()
            defer { session.cancel() }
            let area = CGRect(x: 40, y: 60, width: 320, height: 180)
            session.targetScreen = screen
            session.localCaptureRect = area
            let bar = session.controlBar
            bar.format = format
            let control = RegionRecordingSession.makeBarPanel(bar, pad: RecordingControlBarView.shadowPad, radius: 12)
            let draw = RegionRecordingSession.makeDrawPanel(frame: offscreen, contentView: session.drawOverlayView)
            control.alphaValue = 0; draw.alphaValue = 0
            session.controlWindow = control; session.drawWindow = draw
            var starts = 0, outcomes: [RegionRecordingSession.Outcome] = []
            session.onComplete = { outcomes.append($0) }
            bar.onAction = { [weak session] action in
                if case .startRecording = action { starts += 1; session?.endCountdown() }
                if case .cancel = action { session?.cancel() }
            }
            session.installLocalKeyMonitor()
            session.startCountdownThenRecord()
            guard draw.isKeyWindow, draw.ignoresMouseEvents, bar.frame == control.contentView?.bounds,
                  session.borderView.statusText == L("Esc 返回调整 · ↩ 立即开始")
            else { ReleaseTranslationTests.fail("倒计时焦点、按钮布局或按键提示错误") }
            key(36, repeated: true)
            guard starts == 0 else { ReleaseTranslationTests.fail("长按回车跳过倒计时") }
            key(format == .gif ? 36 : 76)
            guard starts == 1, session.countdownTimer == nil, !draw.allowKey, !draw.isKeyWindow
            else { ReleaseTranslationTests.fail("主键盘或小键盘回车没有立即开始并释放焦点") }

            session.startCountdownThenRecord()
            if format == .gif {
                key(53, repeated: true)
                guard !session.closed else { ReleaseTranslationTests.fail("长按 Esc 重复返回") }
                key(53)
                guard case .adjustSelection? = outcomes.first, session.localCaptureRect == area
                else { ReleaseTranslationTests.fail("Esc 未按原选区返回准备栏") }
            } else {
                let point = NSPoint(x: bar.bounds.maxX - RecordingControlBarView.shadowPad - 22, y: bar.bounds.midY)
                bar.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: bar.convert(point, to: nil),
                    modifierFlags: [], timestamp: 0, windowNumber: control.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1)!)
                guard case .cancelled? = outcomes.first else { ReleaseTranslationTests.fail("倒计时关闭按钮没有直接取消") }
            }
            guard outcomes.count == 1, session.closed, session.countdownTimer == nil, session.localKeyMonitor == nil,
                  !draw.isKeyWindow, session.controlWindow == nil, session.drawWindow == nil
            else { ReleaseTranslationTests.fail("倒计时退出没有清理旧会话") }
        }
        print("  ✓ 倒计时 Esc 返回、× 直接取消、回车和小键盘 Enter 立即开始")
    }

    private static func checkCleanup(in root: URL, suite: String, board: NSPasteboard) throws {
        final class FilePromise: NSObject, NSPasteboardItemDataProvider {
            var requested = false
            func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
                requested = true
            }
        }
        let fm = FileManager.default
        let defaults = UserDefaults(suiteName: suite)!
        func sample(_ type: TemporaryMedia, _ name: String) throws -> URL {
            let folder = type.directory(in: root)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(name)
            try Data([1]).write(to: url)
            return url
        }
        func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
        func prune(after hours: Int, launch: Bool) {
            ClipboardAndSave.pruneTemporaryMedia(in: root, atLaunch: launch, board: board,
                defaults: UserDefaults(suiteName: suite)!, now: Date(timeIntervalSinceNow: Double(hours * 3600)))
        }
        let original = try sample(.recordings, "MSnip-1700000000000.mp4")
        let edited = try sample(.recordings, "MSnip-edit-1700000000001.gif")
        let terminal = try sample(.clipboard, "MSnip-20261221-110000-100.png")
        let dragged = try sample(.drag, "MSnip-Preview-110000-200.png")
        prune(after: 3, launch: false)
        guard exists(original), exists(edited), exists(terminal), exists(dragged)
        else { ReleaseTranslationTests.fail("新录屏不应清理 3 小时的旧视频或扫描其他目录") }
        ClipboardAndSave.copyMediaFileToClipboard(fileURL: original, board: board, defaults: defaults, root: root)
        let count = board.changeCount
        prune(after: 25, launch: true)
        guard board.changeCount == count, board.types?.contains(.fileURL) == true,
              exists(original), !exists(edited), !exists(terminal), !exists(dragged)
        else { ReleaseTranslationTests.fail("启动清理应保留剪贴板中的录屏，回收其他过期临时文件") }
        let promise = FilePromise(), item = NSPasteboardItem()
        item.setDataProvider(promise, forTypes: [.fileURL, .string])
        board.clearContents()
        board.writeObjects([item])
        prune(after: 26, launch: false)
        guard exists(original), !promise.requested else { ReleaseTranslationTests.fail("清理不能读取其他应用的文件或文字") }
        board.clearContents()
        board.setString("text", forType: .string)
        prune(after: 26, launch: false)
        guard !exists(original), board.string(forType: .string) == "text"
        else { ReleaseTranslationTests.fail("剪贴板变化后应回收已过期录屏，保留新内容") }
        print("  ✓ 启动清理、24 小时录屏保留、剪贴板文件保护及再次回收")
    }

    static func run() async throws {
        checkPreRecordControls()
        let config = try JSONDecoder().decode(AppConfig.self, from: Data("""
        {"recordingOptions":{"gifFPS":19,"showsCursor":false,"captureSystemAudio":true,
        "captureMicrophone":true,"mp4AudioTrackMode":"future"}}
        """.utf8))
        guard config.recordingOptions == RecordingOptions(gifFPS: 19, showsCursor: false, captureSystemAudio: true, captureMicrophone: true)
        else { ReleaseTranslationTests.fail("未知音轨模式重置了其他录屏配置") }

        let fm = FileManager.default
        let suite = "MSnipRecordingTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { ReleaseTranslationTests.fail("测试偏好不可用") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = fm.temporaryDirectory.appendingPathComponent("MSnipRecordingTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try checkCleanup(in: root, suite: suite, board: board)
        let saveDir = root.appendingPathComponent("saved", isDirectory: true)
        let recovery = root.appendingPathComponent("recovery", isDirectory: true)
        let blocked = root.appendingPathComponent("not-a-directory")
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try Data([42]).write(to: blocked)
        guard let context = CGContext(data: nil, width: 160, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { ReleaseTranslationTests.fail("录屏测试画布") }

        func record(_ format: RecordingFormat, reason: RecordingAutoStopReason?, failSave: Bool = false,
                    failRecovery: Bool = false) async throws {
            let sandbox = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let temp = TemporaryMedia.recordings.directory(in: sandbox)
            try fm.createDirectory(at: temp, withIntermediateDirectories: true)
            let source = temp.appendingPathComponent("MSnip-1700000000001.\(format.rawValue)")
            func prune() {
                ClipboardAndSave.pruneTemporaryMedia(in: sandbox, atLaunch: true, board: board,
                    defaults: UserDefaults(suiteName: suite)!, now: Date(timeIntervalSinceNow: 90000))
            }
            let session = RegionRecordingSession(recoveryDirectory: failRecovery ? blocked : recovery, recoveryDefaults: defaults)
            session.controlBar.format = format
            session.controlBar.isRecording = true
            session.saveDirHint = (failSave ? blocked : saveDir).path
            session.accumulatedActiveTime = 0.6
            let encoder = MediaClipEncoder(format: format, outputURL: source)
            session.encoder = encoder
            var results: [RegionRecordingSession.Outcome] = []
            session.onComplete = { results.append($0) }
            for i in 0..<6 {
                context.setFillColor(gray: CGFloat(i) / 6, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
                encoder.appendFrame(context.makeImage()!, at: Double(i) / 10)
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            guard encoder.capturedFrameCount > 0 else { ReleaseTranslationTests.fail("未写入合成帧") }
            if reason == .streamInterrupted { session.handleStreamError("test interrupt") }
            else if let reason { session.stopForAutoReason(reason) }
            else { session.finalizeRecording(saveMode: .quickSave) }
            session.handleStreamError("late callback")
            session.finalizeRecording(saveMode: .copy)
            for _ in 0..<500 {
                if session.closed { break }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            session.handleStreamError("after close")
            let scenario = "\(format.rawValue) \(reason?.savedNotice(for: format) ?? "manual") save=\(!failSave) recovery=\(!failRecovery) frames=\(encoder.capturedFrameCount)"
            guard session.closed else { ReleaseTranslationTests.fail("封装未按时结束 \(scenario)") }
            guard results.count == 1 else { ReleaseTranslationTests.fail("交付次数 \(results.count) \(scenario)") }
            guard case let .finished(url, actual, destination, notice) = results[0]
            else { ReleaseTranslationTests.fail("录制被取消 \(scenario)") }
            guard actual == format, url.pathExtension == format.rawValue
            else { ReleaseTranslationTests.fail("交付格式不符 \(actual.rawValue)/\(url.pathExtension) \(scenario)") }
            if failSave {
                let expected = failRecovery ? L("自动保存失败，%@ 仍在临时目录，请尽快另存", format.badgeTitle)
                    : L("自动保存失败，请另存 %@", format.badgeTitle)
                guard destination == .recovered, notice == expected,
                      url.deletingLastPathComponent().path == (failRecovery ? temp : recovery).path
                else { ReleaseTranslationTests.fail("自动保存失败必须报告恢复路径") }
                let stale = temp.appendingPathComponent("MSnip-1700000000002.mp4")
                let unrelated = temp.appendingPathComponent("keep.txt")
                try Data([1]).write(to: stale)
                try Data([2]).write(to: unrelated)
                prune()
                guard !fm.fileExists(atPath: stale.path), fm.fileExists(atPath: unrelated.path), try Data(contentsOf: blocked) == Data([42])
                else { ReleaseTranslationTests.fail("清理旧文件或保护原有文件") }
            } else {
                guard destination == .saved, url.deletingLastPathComponent().path == saveDir.path,
                      url.lastPathComponent.range(of: #"^MSnip-[0-9]{8}-[0-9]{6}-[0-9]{3}\.(gif|mp4)\z"#, options: .regularExpression) != nil,
                      notice == reason?.savedNotice(for: format), reason == nil || notice?.contains(format.badgeTitle) == true
                else { ReleaseTranslationTests.fail("手动快存或自动保存格式提示") }
            }
            guard await MediaClipExporter.extractFrame(from: url, format: format, at: 0.2) != nil
            else { ReleaseTranslationTests.fail("交付的 \(format.badgeTitle) 无法解码") }
            if failRecovery {
                try fm.moveItem(at: url, to: saveDir.appendingPathComponent(url.lastPathComponent))
                prune()
                try Data([1]).write(to: url)
                prune()
                guard !fm.fileExists(atPath: url.path) else { ReleaseTranslationTests.fail("已移走的录屏仍被标记为待恢复") }
            }
        }
        try await record(.mp4, reason: nil)
        try await record(.mp4, reason: .streamInterrupted)
        try await record(.mp4, reason: .lowDisk)
        try await record(.gif, reason: .streamInterrupted)
        try await record(.gif, reason: .systemSleep)
        try await record(.mp4, reason: .streamInterrupted, failSave: true)
        try await record(.gif, reason: .systemSleep, failSave: true, failRecovery: true)
        print("  ✓ 录屏偏好、封装防重入、自动保存、格式提示、失败恢复与临时文件清理")

        let session = RegionRecordingSession(recoveryDirectory: recovery, recoveryDefaults: defaults)
        session.saveDirHint = saveDir.path
        var result: RegionRecordingSession.Outcome?
        session.onComplete = { result = $0 }
        let file = root.appendingPathComponent("tracks.mp4")
        let saved = try fm.contentsOfDirectory(at: saveDir, includingPropertiesForKeys: nil)
        guard let video = saved.first(where: { $0.pathExtension == "mp4" }) else { ReleaseTranslationTests.fail("缺少已保存的 MP4") }
        try fm.copyItem(at: video, to: file)
        session.deliverRecording(file, format: .mp4, mode: .quickSave, autoStop: .lowDisk, mixResult: .keptOriginal)
        guard case .finished(_, .mp4, .saved, let notice) = result,
              notice?.contains(L("混音失败，已保留独立音轨")) == true, notice?.contains("MP4") == true
        else { ReleaseTranslationTests.fail("混音失败和自动保存应合并提醒") }
        guard RecordingControlBarView.formattedTrimDuration(60) == "01:00",
              RecordingControlBarView.formattedTrimDuration(60.5) == "01:00.5",
              RecordingControlBarView.formattedTrimDuration(59.98) == "01:00",
              RecordingControlBarView.formattedTrimDuration(3600.5) == "1:00:00.5"
        else { ReleaseTranslationTests.fail("剪辑分钟边界") }
        print("  ✓ 混音失败提示与剪辑时长显示")
    }
}

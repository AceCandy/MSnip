import AppKit
import MSnipCore

/// 使用合成帧和独立目录，走真实编码、封装和文件交付。无需抓屏、麦克风或休眠。
@MainActor
enum ReleaseRecordingTests {
    static func run() async throws {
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
            let temp = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: temp, withIntermediateDirectories: true)
            let source = temp.appendingPathComponent("MSnip-\(UUID().uuidString).\(format.rawValue)")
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
            guard results.count == 1, case let .finished(url, actual, destination, notice) = results[0],
                  actual == format, url.pathExtension == format.rawValue else { ReleaseTranslationTests.fail("封装中断或重复交付") }
            if failSave {
                let expected = failRecovery ? L("自动保存失败，%@ 仍在临时目录，请尽快另存", format.badgeTitle)
                    : L("自动保存失败，请另存 %@", format.badgeTitle)
                guard destination == .recovered, notice == expected,
                      url.deletingLastPathComponent().path == (failRecovery ? temp : recovery).path
                else { ReleaseTranslationTests.fail("自动保存失败必须报告恢复路径") }
                let stale = temp.appendingPathComponent("MSnip-old.mp4")
                let unrelated = temp.appendingPathComponent("keep.txt")
                try Data([1]).write(to: stale)
                try Data([2]).write(to: unrelated)
                let next = RegionRecordingSession(recoveryDirectory: recovery, recoveryDefaults: UserDefaults(suiteName: suite)!)
                next.pruneStaleTempClips(in: temp, maxAgeSeconds: -1)
                guard !fm.fileExists(atPath: stale.path), fm.fileExists(atPath: unrelated.path), try Data(contentsOf: blocked) == Data([42])
                else { ReleaseTranslationTests.fail("清理旧文件或保护原有文件") }
            } else {
                guard destination == .saved, url.deletingLastPathComponent().path == saveDir.path,
                      notice == reason?.savedNotice(for: format), reason == nil || notice?.contains(format.badgeTitle) == true
                else { ReleaseTranslationTests.fail("手动快存或自动保存格式提示") }
            }
            guard await MediaClipExporter.extractFrame(from: url, format: format, at: 0.2) != nil
            else { ReleaseTranslationTests.fail("交付的 \(format.badgeTitle) 无法解码") }
            if failRecovery {
                try fm.moveItem(at: url, to: saveDir.appendingPathComponent(url.lastPathComponent))
                session.pruneStaleTempClips(in: temp, maxAgeSeconds: -1)
                try Data([1]).write(to: url)
                session.pruneStaleTempClips(in: temp, maxAgeSeconds: -1)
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

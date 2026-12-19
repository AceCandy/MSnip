import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import MSnipCore

private func makeSolidFrame(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    // 画一条随颜色偏移的亮条，确保画面含真实变化且可验证帧提取
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: Int(r * CGFloat(width - 24)), y: 12, width: 20, height: height - 24))
    return ctx.makeImage()!
}

private func makeSineAudioSample(
    frequency: Double,
    amplitude: Float = 0.45,
    numSamples: Int = 1024,
    sampleRate: Double = 48_000,
    channels: UInt32 = 2,
    startSampleIndex: Int = 0
) -> CMSampleBuffer? {
    let bytesPerFrame = channels * 4
    var asbd = AudioStreamBasicDescription(
        mSampleRate: sampleRate,
        mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: bytesPerFrame,
        mFramesPerPacket: 1,
        mBytesPerFrame: bytesPerFrame,
        mChannelsPerFrame: channels,
        mBitsPerChannel: 32,
        mReserved: 0
    )
    var formatDesc: CMAudioFormatDescription?
    guard CMAudioFormatDescriptionCreate(
        allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
        magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &formatDesc
    ) == noErr, let desc = formatDesc else { return nil }

    let totalFloats = numSamples * Int(channels)
    var pcm = [Float](repeating: 0, count: totalFloats)
    if frequency > 0 && amplitude > 0 {
        let twoPiF = 2.0 * Double.pi * frequency / sampleRate
        for i in 0..<numSamples {
            let v = Float(sin(twoPiF * Double(startSampleIndex + i))) * amplitude
            for c in 0..<Int(channels) { pcm[i * Int(channels) + c] = v }
        }
    }
    let byteCount = totalFloats * MemoryLayout<Float>.size
    var blockBuf: CMBlockBuffer?
    guard CMBlockBufferCreateWithMemoryBlock(
        allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
        blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
        dataLength: byteCount, flags: 0, blockBufferOut: &blockBuf
    ) == noErr, let block = blockBuf else { return nil }
    let copySt = pcm.withUnsafeBytes { raw in
        CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount)
    }
    guard copySt == noErr else { return nil }

    var timing = CMSampleTimingInfo(
        duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)),
        presentationTimeStamp: .zero,
        decodeTimeStamp: .invalid
    )
    var sampleBuf: CMSampleBuffer?
    guard CMSampleBufferCreateReady(
        allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: desc,
        sampleCount: numSamples, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
        sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sampleBuf
    ) == noErr else { return nil }
    return sampleBuf
}

private func makeSilentAudioSample(numSamples: Int = 1024, sampleRate: Double = 48_000) -> CMSampleBuffer? {
    makeSineAudioSample(frequency: 0, amplitude: 0, numSamples: numSamples, sampleRate: sampleRate, channels: 2)
}

private func decodeMP4PCM(url: URL, sampleRate: Double = 48_000, channels: Int = 1) async -> [Float]? {
    let asset = AVURLAsset(url: url)
    guard let track = (try? await asset.loadTracks(withMediaType: .audio))?.first,
          let reader = try? AVAssetReader(asset: asset) else { return nil }
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: sampleRate,
        AVNumberOfChannelsKey: channels,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false
    ]
    let out = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
    guard reader.canAdd(out) else { return nil }
    reader.add(out)
    guard reader.startReading() else { return nil }
    var samples: [Float] = []
    while let sb = out.copyNextSampleBuffer() {
        guard let bb = CMSampleBufferGetDataBuffer(sb) else { continue }
        var len = 0
        var ptr: UnsafeMutablePointer<Int8>?
        if CMBlockBufferGetDataPointer(bb, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &len, dataPointerOut: &ptr) == noErr,
           let ptr, len >= 4 {
            let count = len / 4
            ptr.withMemoryRebound(to: Float.self, capacity: count) { fp in
                samples.append(contentsOf: UnsafeBufferPointer(start: fp, count: count))
            }
        }
    }
    return reader.status == .completed ? samples : nil
}

private func toneMagnitude(_ samples: [Float], sampleRate: Double, freq: Double) -> Double {
    guard samples.count > 256 else { return 0 }
    // 跳过编码器首尾 padding，取中段稳定区域做单频 DFT 幅值测定
    let start = samples.count / 5
    let count = min(samples.count - start - samples.count / 5, 24_000)
    guard count > 256 else { return 0 }
    let w = 2.0 * Double.pi * freq / sampleRate
    var re = 0.0, im = 0.0
    for i in 0..<count {
        let s = Double(samples[start + i])
        let angle = w * Double(i)
        re += s * cos(angle)
        im += s * sin(angle)
    }
    return 2.0 * hypot(re, im) / Double(count)
}

func testMediaClipEditingAndConversion() {
    // 1) MediaClipEditPlan：磁吸单轨片段模型（分割、删除自动磁吸、无损边缘拉伸、倍速、比例裁剪）
    var plan = MediaClipEditPlan(totalDuration: 10.0, sourceFormat: .mp4)
    check(plan.isIdentityExport, "初始方案应为无损原样直出")
    check(plan.isLosslessPassthroughEligible, "未改倍速/未静音/无多段切分的 MP4 应可走 Passthrough")
    check(abs(plan.outputDuration - 10.0) < 0.001, "初始导出时长应等于 10s")
    check(plan.clips.count == 1, "初始应为 1 个完整片段")

    plan.setOuterTrim(start: 1.0, end: 9.0)
    check(!plan.isIdentityExport && plan.isLosslessPassthroughEligible, "仅首尾裁切时仍应允许无损 Passthrough")
    check(abs(plan.outputDuration - 8.0) < 0.001, "1s→9s 首尾裁切后时长应为 8s")

    // 在磁吸时间轴 3.0s（源 4.0s）与 5.0s（源 6.0s）处分割两次 → 3 段 [1,4] [4,6] [6,9]
    let split1 = plan.split(atTimelineSeconds: 3.0)
    check(split1 == 1 && plan.clips.count == 2, "首次分割应切为 2 段并返回右段索引 1")
    let split2 = plan.split(atTimelineSeconds: 5.0)
    check(split2 == 2 && plan.clips.count == 3, "二次分割应切为 3 段并返回右段索引 2")

    // 删除中间片段 [4,6] → 磁吸拼紧为 [1,4] 与 [6,9]，源保留 6.0s
    let afterDel = plan.deleteClip(at: 1)
    check(afterDel == 1 && plan.clips.count == 2, "删除中间片段后应剩 2 段并自动选中右侧接续块")
    check(!plan.isLosslessPassthroughEligible, "多段磁吸拼接必须走重编码而非 Passthrough")
    let kept = plan.keptSegments()
    check(kept.count == 2 && abs(kept[0].start - 1.0) < 0.01 && abs(kept[0].end - 4.0) < 0.01 && abs(kept[1].start - 6.0) < 0.01 && abs(kept[1].end - 9.0) < 0.01,
          "删去中间段后应磁吸剩下 [1,4] 与 [6,9]，实际: \(kept)")
    check(abs(plan.sourceKeptDuration - 6.0) < 0.01, "源保留时长应为 6.0s")

    // 磁吸时间轴 ↔ 源时间双向映射 + 跨片段连播跳转
    let posInClip1 = plan.sourcePosition(forTimelineSeconds: 3.5)
    check(posInClip1.clipIndex == 1 && abs(posInClip1.sourceTime - 6.5) < 0.01, "时间轴 3.5s 应映射到第 2 段源 6.5s，实际: \(posInClip1)")
    let backToTL = plan.timelineSeconds(forSourceTime: 6.5, preferredClipIndex: 1)
    check(backToTL != nil && abs(backToTL! - 3.5) < 0.01, "源 6.5s 应映射回磁吸时间轴 3.5s，实际: \(String(describing: backToTL))")
    let crossNext = plan.nextPlayableSourcePosition(from: 4.05, currentClipIndex: 0)
    check(crossNext != nil && crossNext!.clipIndex == 1 && abs(crossNext!.sourceTime - 6.0) < 0.01,
          "第 1 段播至终点后应无缝跳至第 2 段 6.0s，实际: \(String(describing: crossNext))")
    check(plan.nextPlayableSourcePosition(from: 9.05, currentClipIndex: 1) == nil, "播至末段终点应返回 nil")

    // 无损边缘拉伸：将第 1 段右缘拉回至 4.5s（恢复被删掉的一部分），再收窄回 3.5s
    check(plan.trimClipEdge(at: 0, isStart: false, toSourceTime: 4.5), "无损右拉第 1 段应成功恢复 0.5s")
    check(abs(plan.clips[0].end - 4.5) < 0.01 && abs(plan.sourceKeptDuration - 6.5) < 0.01, "拉回后源保留时长应为 6.5s")
    check(plan.trimClipEdge(at: 0, isStart: false, toSourceTime: 7.0), "右拉超过下一段起点时应自动贴齐至 6.0s 不越界")
    check(abs(plan.clips[0].end - 6.0) < 0.01, "夹紧后第 1 段终点不应超过下一段起点 6.0s")
    check(plan.trimClipEdge(at: 0, isStart: false, toSourceTime: 4.0), "收回到 4.0s 应成功")

    // 不可删除最后 1 段
    var singlePlan = MediaClipEditPlan(totalDuration: 4.0, sourceFormat: .mp4)
    check(singlePlan.deleteClip(at: 0) == nil && singlePlan.clips.count == 1, "只剩 1 个片段时不可删除")

    // 倍速折算
    plan.speed = .double
    check(abs(plan.outputDuration - 3.0) < 0.01, "6.0s 保留片段在 2× 倍速下导出时长应为 3.0s")
    plan.speed = .half
    check(abs(plan.outputDuration - 12.0) < 0.01, "6.0s 保留片段在 0.5× 慢放时导出时长应为 12.0s")

    // 1b) MediaClipEditHistory：60 步 CoW 全局撤销 / 重做 / 拖拽事务合并 / 重置可撤回
    var history = MediaClipEditHistory(initial: MediaClipEditPlan(totalDuration: 10.0, sourceFormat: .mp4))
    check(!history.canUndo && !history.canRedo && !history.hasEdits, "初始历史应无撤销/重做且未改动")
    check(history.commit { p in p.split(atTimelineSeconds: 4.0) != nil }, "提交分割应压栈")
    check(history.canUndo && history.current.clips.count == 2 && history.hasEdits, "分割后应可撤销")
    history.beginTransaction()
    history.updateWithoutHistory { p in _ = p.trimClipEdge(at: 0, isStart: true, toSourceTime: 0.8) }
    history.updateWithoutHistory { p in _ = p.trimClipEdge(at: 0, isStart: true, toSourceTime: 1.5) }
    history.commitTransaction()
    check(abs(history.current.clips[0].start - 1.5) < 0.01, "拖拽事务终点应生效")
    check(history.undo() && abs(history.current.clips[0].start - 0.0) < 0.01 && history.current.clips.count == 2,
          "撤销 1 次应整笔回退整个拖拽事务，保留之前的分割")
    check(history.redo() && abs(history.current.clips[0].start - 1.5) < 0.01, "重做应恢复拖拽后的 1.5s 入点")
    check(history.resetAll() && !history.hasEdits && history.current.clips.count == 1, "重置应恢复原始单段状态")
    check(history.canUndo && history.undo() && history.current.clips.count == 2, "重置本身也应可按 ⌘Z 撤回")

    // 1c) 画面比例预设与归一化裁切像素对齐
    let squareCrop = CropAspectPreset.ratio1x1.centeredNormalizedRect(for: CGSize(width: 160, height: 120))
    check(squareCrop != nil && abs(squareCrop!.width - 0.75) < 0.001 && abs(squareCrop!.height - 1.0) < 0.001,
          "160×120 画面切 1:1 应居中取宽 0.75×高 1.0，实际: \(String(describing: squareCrop))")
    plan.normalizedCropRect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
    check(plan.hasCrop && !plan.isLosslessPassthroughEligible, "存在画面裁切时必须禁用 Passthrough 并走画面重编码")
    let pxCrop = plan.pixelCropRect(for: CGSize(width: 160, height: 120), evenAligned: true)
    check(pxCrop == CGRect(x: 40, y: 30, width: 80, height: 60), "中心 50% 画面裁切像素坐标应为 (40,30,80,60)，实际 \(pxCrop)")

    // 2) GIF 帧调度：首尾裁切 + 分割删除中间段 + 2× 加速
    var gifPlan = MediaClipEditPlan(totalDuration: 2.0, sourceFormat: .gif)
    gifPlan.setOuterTrim(start: 0.2, end: 1.8)
    _ = gifPlan.split(atTimelineSeconds: 0.6) // 源 0.8s
    _ = gifPlan.split(atTimelineSeconds: 1.0) // 源 1.2s
    _ = gifPlan.deleteClip(at: 1)             // 删去 [0.8, 1.2]，剩下 [0.2,0.8] + [1.2,1.8] = 1.2s
    gifPlan.speed = .double // 导出 0.6s
    let starts = (0..<20).map { Double($0) * 0.1 }
    let delays = Array(repeating: 0.1, count: 20)
    let framePlans = gifPlan.planGIFFrames(frameStartTimes: starts, frameDelays: delays)
    check(framePlans.count == 12, "20 帧 GIF 裁去头尾 0.4s 与中间 0.4s 后应保留 12 帧，实际 \(framePlans.count)")
    let gifOutDur = framePlans.reduce(0.0) { $0 + $1.delay }
    check(abs(gifOutDur - 0.6) < 0.05, "2× 倍速导出 GIF 总时长应接近 0.6s，实际 \(gifOutDur)")
    check(!framePlans.contains(where: { $0.sourceIndex == 9 || $0.sourceIndex == 10 }), "已删片段内的源帧不应出现在导出帧列表中")

    // 3) RecordingOptions 向后兼容反序列化（含 captureMicrophone / mp4AudioTrackMode）、时长策略与磁盘守卫阈值
    let legacyJSON = #"{"gifFPS":15,"gifMaxLongSide":1280,"mp4FPS":60,"mp4Resolution":"high","showsCursor":true,"captureSystemAudio":true}"#.data(using: .utf8)!
    let decodedLegacy = try? JSONDecoder().decode(RecordingOptions.self, from: legacyJSON)
    check(decodedLegacy != nil && decodedLegacy!.captureSystemAudio && !decodedLegacy!.captureMicrophone
          && decodedLegacy!.mp4AudioTrackMode == .mixed,
          "旧配置 JSON 缺少新字段时必须默认解码为混音单轨")
    let withMic = RecordingOptions(mp4AudioTrackMode: .separate, captureSystemAudio: true, captureMicrophone: true)
    let rtData = try? JSONEncoder().encode(withMic)
    let rtDecoded = rtData.flatMap { try? JSONDecoder().decode(RecordingOptions.self, from: $0) }
    check(rtDecoded == withMic && rtDecoded?.mp4AudioTrackMode == .separate,
          "MP4 双路音频模式编码/解码往返应保持一致")
    for value in [#""future""#, "123", "null"] {
        let json = """
        {"gifFPS":19,"showsCursor":false,"captureSystemAudio":true,"captureMicrophone":true,"mp4AudioTrackMode":\(value)}
        """
        let decoded = try? JSONDecoder().decode(RecordingOptions.self, from: Data(json.utf8))
        check(decoded == RecordingOptions(gifFPS: 19, showsCursor: false, captureSystemAudio: true, captureMicrophone: true),
              "未知或异常音轨配置只回退音轨模式，不应丢弃其余偏好 (\(value))")
    }
    check(withMic.maxDurationSeconds(for: .gif) == 30 && withMic.maxDurationSeconds(for: .mp4) == nil,
          "GIF 应固定 30s，MP4 应默认无感不限时")
    check(MediaClipExporter.maxGIFOutputDuration == 60.0, "MP4 转 GIF 导出上限应为 60s")
    for (duration, blocked) in [(59.95, false), (60.0, false), (60.04, false), (60.05, true), (60.5, true)] {
        let conversion = MediaClipEditPlan(totalDuration: duration, sourceFormat: .mp4, outputFormat: .gif)
        check(conversion.exceedsGIFDurationLimit == blocked, "转 GIF 判断应与显示到 0.1 秒的时长一致 (\(duration))")
    }
    var spedUp = MediaClipEditPlan(totalDuration: 121, sourceFormat: .mp4, outputFormat: .gif, speed: .double)
    check(spedUp.exceedsGIFDurationLimit, "倍速后 60.5 秒的片段仍超过 GIF 上限")
    _ = spedUp.split(atTimelineSeconds: 120)
    _ = spedUp.deleteClip(at: 1)
    check(!spedUp.exceedsGIFDurationLimit, "裁剪并加速至 60 秒可以导出")
    check(!MediaClipEditPlan(totalDuration: 121, sourceFormat: .mp4).exceedsGIFDurationLimit,
          "MP4 导出不受转 GIF 上限约束")

    let mb: Int64 = 1024 * 1024
    check(!RecordingDiskGuard.shouldStopForLowDisk(availableBytes: 600 * mb, currentFileBytes: 100 * mb, needsMixRemux: false),
          "600MB 可用且不混音时不应触发低磁盘保护")
    check(RecordingDiskGuard.shouldStopForLowDisk(availableBytes: 400 * mb, currentFileBytes: 100 * mb, needsMixRemux: false),
          "低于 512MB 底线必须触发低磁盘保护")
    check(!RecordingDiskGuard.shouldStopForLowDisk(availableBytes: 1100 * mb, currentFileBytes: 1000 * mb, needsMixRemux: false),
          "不混音时 1100MB 可用不应因 1GB 录屏提前停止")
    check(RecordingDiskGuard.shouldStopForLowDisk(availableBytes: 1100 * mb, currentFileBytes: 1000 * mb, needsMixRemux: true),
          "开启双轨混音时需预留 1GB+256MB 临时空间，1100MB 应提前触发保护")
    check(!RecordingDiskGuard.shouldStopForLowDisk(availableBytes: 1500 * mb, currentFileBytes: 1000 * mb, needsMixRemux: true),
          "1500MB 可用足以容纳 1GB 混音封装，不应误停")

    // 4) 端到端真实媒体导出：MP4 剪辑/中删/倍速/静音 + MP4→GIF + GIF 剪辑/倍速 + 静帧抓取
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MSnipEditTests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let sema = DispatchSemaphore(value: 0)
    var asyncErrors: [String] = []
    Task {
        // 4a) 构造真实 2.4s 带音频 MP4 与 1.6s GIF
        let srcMP4 = dir.appendingPathComponent("src.mp4")
        let mp4Enc = MediaClipEncoder(
            format: .mp4,
            outputURL: srcMP4,
            options: RecordingOptions(mp4Resolution: .native, captureSystemAudio: true),
            targetMP4FPS: 30
        )
        for i in 0..<24 {
            let t = Double(i) * 0.1
            let frac = CGFloat(i) / 24.0
            mp4Enc.appendFrame(makeSolidFrame(width: 160, height: 120, r: frac, g: 0.35, b: 1.0 - frac), at: t)
            if let audio = makeSilentAudioSample(numSamples: 4800) {
                mp4Enc.appendAudioSampleBuffer(audio, at: t)
            }
            try? await Task.sleep(nanoseconds: 12_000_000)
        }
        guard let readyMP4 = await mp4Enc.finish(finalTimestamp: 2.4) else {
            asyncErrors.append("生成测试源 MP4 失败")
            sema.signal()
            return
        }
        let srcMP4Dur = (try? await AVURLAsset(url: readyMP4).load(.duration)).map(CMTimeGetSeconds) ?? 0
        if srcMP4Dur < 2.0 {
            asyncErrors.append("测试源 MP4 时长不足: \(srcMP4Dur)s (written=\(mp4Enc.mp4FrameStatistics.written), bp=\(mp4Enc.mp4FrameStatistics.backpressureDrops))")
        }

        let hasAudioBefore = await MediaClipExporter.hasAudioTrack(url: readyMP4)
        if !hasAudioBefore { asyncErrors.append("测试源 MP4 应包含音频轨") }

        // 4b) MP4 首尾裁切 + 中删 + 画面空间裁切 + 2× 倍速 + 一键静音
        let editedMP4URL = dir.appendingPathComponent("edited.mp4")
        var mp4Plan = MediaClipEditPlan(
            totalDuration: 2.4,
            sourceFormat: .mp4,
            speed: .double,
            muteAudio: true,
            normalizedCropRect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        )
        mp4Plan.setOuterTrim(start: 0.2, end: 2.2)
        _ = mp4Plan.split(atTimelineSeconds: 0.7) // 源 0.9s
        _ = mp4Plan.split(atTimelineSeconds: 1.3) // 源 1.5s
        _ = mp4Plan.deleteClip(at: 1)             // 保留 1.4s → 2× 后约 0.7s
        if let outMP4 = await MediaClipExporter.export(sourceURL: readyMP4, plan: mp4Plan, outputURL: editedMP4URL) {
            let outAsset = AVURLAsset(url: outMP4)
            let outDur = (try? await outAsset.load(.duration)).map(CMTimeGetSeconds) ?? 0
            let hasAudioAfter = await MediaClipExporter.hasAudioTrack(url: outMP4)
            let outSize = await MediaClipExporter.videoPixelSize(url: outMP4) ?? .zero
            if hasAudioAfter { asyncErrors.append("开启一键静音后导出 MP4 不应包含音轨") }
            if outDur < 0.45 || outDur > 1.05 { asyncErrors.append("MP4 中删+2× 倍速后时长异常: \(outDur)s") }
            if Int(outSize.width) != 80 || Int(outSize.height) != 60 { asyncErrors.append("MP4 画面空间裁切输出尺寸应为 80×60，实际: \(outSize)") }
        } else {
            asyncErrors.append("MP4 剪辑+中删+画面裁切+倍速+静音导出失败")
        }

        // 4d) MP4 当前帧静图抽取（验证同步应用画面裁切）
        if let snapCropped = await MediaClipExporter.extractFrame(
            from: readyMP4, format: .mp4, at: 1.0,
            normalizedCropRect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        ) {
            if snapCropped.width != 80 || snapCropped.height != 60 {
                asyncErrors.append("MP4 裁切抽帧尺寸应为 80×60，实际: \(snapCropped.width)×\(snapCropped.height)")
            }
        } else {
            asyncErrors.append("MP4 裁切抽帧返回 nil")
        }

        // 4c) MP4 → GIF 互转
        let convertedGIFURL = dir.appendingPathComponent("converted.gif")
        var toGIFPlan = MediaClipEditPlan(totalDuration: 2.4, sourceFormat: .mp4, outputFormat: .gif, speed: .fast15)
        toGIFPlan.setOuterTrim(start: 0.2, end: 2.0)
        if let outGIF = await MediaClipExporter.export(sourceURL: readyMP4, plan: toGIFPlan, outputURL: convertedGIFURL, gifMaxLongSide: 320, gifFPS: 10),
           let track = MediaClipExporter.loadGIFTrack(from: outGIF) {
            if track.frameCount < 4 { asyncErrors.append("MP4 转 GIF 帧数过少: \(track.frameCount)") }
            if track.pixelSize.width < 100 || track.pixelSize.height < 80 { asyncErrors.append("MP4 转 GIF 尺寸异常: \(track.pixelSize)") }
            if abs(track.totalDuration - toGIFPlan.outputDuration) > 0.0051 {
                asyncErrors.append("倍速转 GIF 成品时长与剪辑不符: \(track.totalDuration)")
            }
        } else {
            asyncErrors.append("MP4 → GIF 导出或解析失败")
        }

        // 两段剪辑共 1 秒，切点不在 6 fps 的帧边界上。逐帧取整会多出 0.02 秒。
        var cut = MediaClipEditPlan(totalDuration: 2.4, sourceFormat: .mp4, outputFormat: .gif)
        _ = cut.split(atTimelineSeconds: 0.45)
        _ = cut.split(atTimelineSeconds: 1.85)
        _ = cut.deleteClip(at: 1)
        let cutURL = dir.appendingPathComponent("six-fps.gif")
        if let file = await MediaClipExporter.export(sourceURL: readyMP4, plan: cut, outputURL: cutURL, gifFPS: 6),
           let track = MediaClipExporter.loadGIFTrack(from: file) {
            if track.frameCount != 6 || abs(track.totalDuration - 1) > 0.0051 {
                asyncErrors.append("6 fps 多段 GIF 应保持 6 帧、1 秒，实际 \(track.frameCount) 帧、\(track.totalDuration) 秒")
            }
        } else {
            asyncErrors.append("多段 MP4 转 GIF 失败")
        }
        let longPlan = MediaClipEditPlan(totalDuration: 60.5, sourceFormat: .mp4, outputFormat: .gif)
        if await MediaClipExporter.export(sourceURL: readyMP4, plan: longPlan, outputURL: cutURL) != nil
            || !FileManager.default.fileExists(atPath: cutURL.path) {
            asyncErrors.append("超时的转 GIF 请求必须在更改目标文件前被拒绝")
        }

        // 6 / 12 / 15 fps 的帧间隔不能用百分之一秒精确表示。20 fps 正好落在采样门限。
        for fps in [6, 12, 15, 20] {
            let url = dir.appendingPathComponent("cadence-\(fps).gif")
            let enc = MediaClipEncoder(format: .gif, outputURL: url, options: RecordingOptions(gifFPS: fps))
            for i in 0..<(fps * 2) {
                let frame = makeSolidFrame(width: 80, height: 60, r: CGFloat(i % 10) / 10, g: 0.4, b: 0.7)
                enc.appendFrame(frame, at: Double(i) / Double(fps))
            }
            if let file = await enc.finish(finalTimestamp: 2), let track = MediaClipExporter.loadGIFTrack(from: file) {
                if track.frameCount != 2 * fps || abs(track.totalDuration - 2) > 0.0051 {
                    asyncErrors.append("\(fps) fps 录制两秒后帧数或时长错误：\(track.frameCount) 帧，\(track.totalDuration) 秒")
                }
            } else {
                asyncErrors.append("\(fps) fps GIF 录制失败")
            }
        }

        // 4d) MP4 当前帧静图抽取
        if let snapMP4 = await MediaClipExporter.extractFrame(from: readyMP4, format: .mp4, at: 1.0) {
            if snapMP4.width != 160 || snapMP4.height != 120 { asyncErrors.append("MP4 抽帧尺寸不匹配: \(snapMP4.width)×\(snapMP4.height)") }
        } else {
            asyncErrors.append("MP4 抽帧返回 nil")
        }

        // 4e) 真实 GIF 剪辑 + 中删 + 2× 倍速 + 抽帧
        let srcGIF = dir.appendingPathComponent("src.gif")
        let gifEnc = MediaClipEncoder(format: .gif, outputURL: srcGIF, options: RecordingOptions(gifFPS: 10, gifMaxLongSide: 480))
        for i in 0..<16 {
            let frac = CGFloat(i) / 16.0
            gifEnc.appendFrame(makeSolidFrame(width: 140, height: 100, r: frac, g: 0.6, b: 0.4), at: Double(i) * 0.1)
        }
        if let readyGIF = await gifEnc.finish(finalTimestamp: 1.6),
           let srcTrack = MediaClipExporter.loadGIFTrack(from: readyGIF) {
            var editGIFPlan = MediaClipEditPlan(totalDuration: srcTrack.totalDuration, sourceFormat: .gif, speed: .double)
            editGIFPlan.setOuterTrim(start: 0.2, end: srcTrack.totalDuration - 0.2)
            _ = editGIFPlan.split(atTimelineSeconds: 0.4)
            _ = editGIFPlan.split(atTimelineSeconds: 0.75)
            _ = editGIFPlan.deleteClip(at: 1)
            let editedGIFURL = dir.appendingPathComponent("edited.gif")
            if let outGIF = await MediaClipExporter.export(sourceURL: readyGIF, plan: editGIFPlan, outputURL: editedGIFURL),
               let outTrack = MediaClipExporter.loadGIFTrack(from: outGIF) {
                if outTrack.frameCount >= srcTrack.frameCount {
                    asyncErrors.append("GIF 裁切中删后帧数应减少: src=\(srcTrack.frameCount), out=\(outTrack.frameCount)")
                }
                if outTrack.totalDuration >= srcTrack.totalDuration * 0.7 {
                    asyncErrors.append("GIF 2× 倍速后时长应明显缩短: src=\(srcTrack.totalDuration), out=\(outTrack.totalDuration)")
                }
            } else {
                asyncErrors.append("GIF 剪辑导出失败")
            }

            if let snapGIF = await MediaClipExporter.extractFrame(from: readyGIF, format: .gif, at: 0.5) {
                if snapGIF.width != 140 || snapGIF.height != 100 {
                    asyncErrors.append("GIF 抽帧尺寸不匹配: \(snapGIF.width)×\(snapGIF.height)")
                }
            } else {
                asyncErrors.append("GIF 抽帧返回 nil")
            }
        } else {
            asyncErrors.append("生成测试源 GIF 失败")
        }

        // 4f) 双路音频独立双轨 (.separate)：48kHz 立体声系统音频 + 16kHz 单声道麦克风应保留 2 条音轨
        let sepURL = dir.appendingPathComponent("dual-separate.mp4")
        let sepEnc = MediaClipEncoder(
            format: .mp4,
            outputURL: sepURL,
            options: RecordingOptions(mp4Resolution: .native, mp4AudioTrackMode: .separate, captureSystemAudio: true, captureMicrophone: true),
            targetMP4FPS: 30
        )
        for i in 0..<12 {
            let t = Double(i) * 0.1
            sepEnc.appendFrame(makeSolidFrame(width: 160, height: 120, r: 0.2, g: 0.5, b: 0.8), at: t)
            if let sys = makeSineAudioSample(frequency: 440, numSamples: 4800, sampleRate: 48_000, channels: 2, startSampleIndex: i * 4800) {
                sepEnc.appendAudioSampleBuffer(sys, at: t)
            }
            if let mic = makeSineAudioSample(frequency: 880, numSamples: 1600, sampleRate: 16_000, channels: 1, startSampleIndex: i * 1600) {
                sepEnc.appendMicrophoneSampleBuffer(mic, at: t)
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        if let readySep = await sepEnc.finish(finalTimestamp: 1.2) {
            let sepTracks = (try? await AVURLAsset(url: readySep).loadTracks(withMediaType: .audio)) ?? []
            if sepTracks.count != 2 || sepEnc.audioMixResult != .notNeeded {
                asyncErrors.append("独立双轨模式应保留 2 条音轨，实际: \(sepTracks.count)")
            }
            // 在单独的只读目录中让混音临时文件创建失败，核对原片逐字节不变。
            let locked = dir.appendingPathComponent("read-only", isDirectory: true)
            let original = locked.appendingPathComponent("original.mp4")
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: locked, withIntermediateDirectories: true)
                try fm.copyItem(at: readySep, to: original)
                try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
                defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
                if !fm.isWritableFile(atPath: locked.path) {
                    let result = await MP4AudioTrackMixer.mixToSingleTrackIfNeeded(sourceURL: original)
                    if result != .keptOriginal || !fm.contentsEqual(atPath: original.path, andPath: readySep.path) {
                        asyncErrors.append("混音写入失败应报告保留原轨，原 MP4 内容不得变化")
                    }
                }
            } catch {
                asyncErrors.append("无法创建混音写入失败测试目录")
            }
        } else {
            asyncErrors.append("生成独立双轨 MP4 失败")
        }

        // 4g) 双路音频混音单轨 (.mixed)：视频直通不失真 + 48kHz 立体声 440Hz 与 16kHz 单声道 880Hz 混成单条立体声轨
        let mixURL = dir.appendingPathComponent("dual-mixed.mp4")
        let mixEnc = MediaClipEncoder(
            format: .mp4,
            outputURL: mixURL,
            options: RecordingOptions(mp4Resolution: .native, mp4AudioTrackMode: .mixed, captureSystemAudio: true, captureMicrophone: true),
            targetMP4FPS: 30
        )
        for i in 0..<14 {
            let t = Double(i) * 0.1
            let frac = CGFloat(i) / 14.0
            mixEnc.appendFrame(makeSolidFrame(width: 160, height: 120, r: frac, g: 0.6, b: 0.3), at: t)
            if let sys = makeSineAudioSample(frequency: 440, amplitude: 0.45, numSamples: 4800, sampleRate: 48_000, channels: 2, startSampleIndex: i * 4800) {
                mixEnc.appendAudioSampleBuffer(sys, at: t)
            }
            if let mic = makeSineAudioSample(frequency: 880, amplitude: 0.45, numSamples: 1600, sampleRate: 16_000, channels: 1, startSampleIndex: i * 1600) {
                mixEnc.appendMicrophoneSampleBuffer(mic, at: t)
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        if let readyMix = await mixEnc.finish(finalTimestamp: 1.4) {
            let mixAsset = AVURLAsset(url: readyMix)
            let audioTracks = (try? await mixAsset.loadTracks(withMediaType: .audio)) ?? []
            let videoSize = await MediaClipExporter.videoPixelSize(url: readyMix) ?? .zero
            let mixDur = (try? await mixAsset.load(.duration)).map(CMTimeGetSeconds) ?? 0
            if audioTracks.count != 1 || mixEnc.audioMixResult != .mixed {
                asyncErrors.append("混音单轨模式应合并为 1 条音轨，实际: \(audioTracks.count)")
            }
            if await MP4AudioTrackMixer.mixToSingleTrackIfNeeded(sourceURL: readyMix) != .notNeeded {
                asyncErrors.append("单轨 MP4 不需要混音，也不应报告混音失败")
            }
            if Int(videoSize.width) != 160 || Int(videoSize.height) != 120 {
                asyncErrors.append("混音直通后视频尺寸应保持 160×120，实际: \(videoSize)")
            }
            if mixDur < 1.0 {
                asyncErrors.append("混音直通后时长异常: \(mixDur)s")
            }
            if let pcm = await decodeMP4PCM(url: readyMix) {
                let peak = pcm.map { abs($0) }.max() ?? 0
                let mag440 = toneMagnitude(pcm, sampleRate: 48_000, freq: 440)
                let mag880 = toneMagnitude(pcm, sampleRate: 48_000, freq: 880)
                let mag660 = toneMagnitude(pcm, sampleRate: 48_000, freq: 660)
                if !peak.isFinite || peak < 0.2 {
                    asyncErrors.append("混音输出音频静音或异常: peak=\(peak)")
                }
                if mag440 < 0.12 || mag880 < 0.12 || mag660 > 0.05 {
                    asyncErrors.append(String(format: "混音频谱未同时包含 440Hz 与 880Hz (440=%.3f, 880=%.3f, 660=%.3f)", mag440, mag880, mag660))
                }
            } else {
                asyncErrors.append("解码混音 MP4 PCM 失败")
            }
        } else {
            asyncErrors.append("生成混音单轨 MP4 失败")
        }

        // 4h) 双开音频但系统音频无样本（仅麦克风有声）时，混音器应剔除空轨避免播放器默认选中静音轨 0
        let oneEmptyURL = dir.appendingPathComponent("dual-one-empty.mp4")
        let oneEmptyEnc = MediaClipEncoder(
            format: .mp4,
            outputURL: oneEmptyURL,
            options: RecordingOptions(mp4Resolution: .native, mp4AudioTrackMode: .mixed, captureSystemAudio: true, captureMicrophone: true),
            targetMP4FPS: 30
        )
        for i in 0..<10 {
            let t = Double(i) * 0.1
            oneEmptyEnc.appendFrame(makeSolidFrame(width: 160, height: 120, r: 0.4, g: 0.4, b: 0.8), at: t)
            if let mic = makeSineAudioSample(frequency: 880, amplitude: 0.45, numSamples: 1600, sampleRate: 16_000, channels: 1, startSampleIndex: i * 1600) {
                oneEmptyEnc.appendMicrophoneSampleBuffer(mic, at: t)
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        if let readyOne = await oneEmptyEnc.finish(finalTimestamp: 1.0) {
            let tracks = (try? await AVURLAsset(url: readyOne).loadTracks(withMediaType: .audio)) ?? []
            if tracks.count != 1 {
                asyncErrors.append("系统音频无样本时混音后应剔除空轨仅留 1 轨，实际: \(tracks.count)")
            }
            if let pcm = await decodeMP4PCM(url: readyOne) {
                let mag880 = toneMagnitude(pcm, sampleRate: 48_000, freq: 880)
                if mag880 < 0.12 {
                    asyncErrors.append(String(format: "剔除空轨后应保留 880Hz 麦克风音频，实际幅值=%.3f", mag880))
                }
            } else {
                asyncErrors.append("解码单活跃轨混音 MP4 失败")
            }
        } else {
            asyncErrors.append("生成单活跃轨混音 MP4 失败")
        }

        // 4i) 对双路大信号做真实 AAC 编解码，保留左右声道，避免单声道下混改变峰值。
        for (frequency, amplitude) in [(440.0, Float(0.89)), (880.0, Float(0.90))] {
            let loud = MediaClipEncoder(format: .mp4, outputURL: dir.appendingPathComponent("loud-\(frequency).mp4"),
                options: RecordingOptions(mp4Resolution: .native, captureSystemAudio: true, captureMicrophone: true))
            let frame = makeSolidFrame(width: 160, height: 120, r: 0.2, g: 0.3, b: 0.4)
            for i in 0..<15 {
                let t = Double(i) * 0.1
                loud.appendFrame(frame, at: t)
                if let sys = makeSineAudioSample(frequency: 440, amplitude: amplitude, numSamples: 4800, startSampleIndex: i * 4800),
                   let mic = makeSineAudioSample(frequency: frequency, amplitude: amplitude, numSamples: 4800, startSampleIndex: i * 4800) {
                    loud.appendAudioSampleBuffer(sys, at: t)
                    loud.appendMicrophoneSampleBuffer(mic, at: t)
                }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            guard let file = await loud.finish(finalTimestamp: 1.5), loud.audioMixResult == .mixed,
                  let samples = await decodeMP4PCM(url: file, channels: 2), samples.count > 96_000 else {
                asyncErrors.append("双路大信号混音或解码失败")
                continue
            }
            let stable = samples.dropFirst(samples.count / 5).dropLast(samples.count / 5)
            let peak = stable.reduce(Float.zero) { max($0, abs($1)) }
            if peak < 0.65 || !stable.allSatisfy({ $0.isFinite && abs($0) < 0.9999 }) {
                asyncErrors.append("混音过弱或发生削波：440 + \(frequency)Hz，峰值 \(peak)")
            }
        }
        sema.signal()
    }
    check(sema.wait(timeout: .now() + 25) == .success, "端到端媒体剪辑与转码测试应在 25 秒内完成")
    check(asyncErrors.isEmpty, "媒体剪辑与转码失败: \(asyncErrors.joined(separator: "; "))")
}

import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 动图元数据索引（只读帧时长与尺寸，不把整部 GIF 的位图常驻内存）
public struct GIFFrameTrack: Sendable {
    public let frameCount: Int
    public let startTimes: [Double]
    public let delays: [Double]
    public let totalDuration: Double
    public let pixelSize: CGSize

    public func frameIndex(at seconds: Double) -> Int {
        guard frameCount > 0 else { return 0 }
        let clamped = max(0, min(totalDuration, seconds))
        var lo = 0, hi = frameCount - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if startTimes[mid] <= clamped { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }
}

/// 纯原生 MP4 / GIF 统一后期剪辑、抽帧与转码管线（零 ffmpeg 依赖，全程流式释放内存）
public enum MediaClipExporter {
    /// 读取 GIF 时间轴元数据（按 ImageIO 规范优先取 UnclampedDelayTime，缺失时按 0.1s 兜底）
    public static func loadGIFTrack(from url: URL) -> GIFFrameTrack? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }

        var starts: [Double] = []
        var delays: [Double] = []
        starts.reserveCapacity(count)
        delays.reserveCapacity(count)
        var elapsed = 0.0
        var pixelSize = CGSize.zero

        for i in 0..<count {
            let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
            if i == 0, let props {
                let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
                let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
                pixelSize = CGSize(width: w, height: h)
            }
            let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let rawDelay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber)?.doubleValue
                ?? (gif?[kCGImagePropertyGIFDelayTime] as? NSNumber)?.doubleValue
                ?? 0.1
            let delay = max(0.02, rawDelay.isFinite && rawDelay > 0.001 ? rawDelay : 0.1)
            starts.append(elapsed)
            delays.append(delay)
            elapsed += delay
        }

        if pixelSize.width < 1 || pixelSize.height < 1,
           let first = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            pixelSize = CGSize(width: first.width, height: first.height)
        }
        return GIFFrameTrack(
            frameCount: count,
            startTimes: starts,
            delays: delays,
            totalDuration: max(0.1, elapsed),
            pixelSize: pixelSize
        )
    }

    /// 按需解码单帧 GIF（传入 `maxPixelSize` 时走缩略图快路径，供时间轴胶片条使用）
    public static func decodeGIFFrame(from source: CGImageSource, at index: Int, maxPixelSize: Int? = nil) -> CGImage? {
        guard index >= 0, index < CGImageSourceGetCount(source) else { return nil }
        if let limit = maxPixelSize {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: max(32, limit),
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, index, opts as CFDictionary)
        }
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        return CGImageSourceCreateImageAtIndex(source, index, opts as CFDictionary)
    }

    /// 检测 MP4 是否包含音轨
    /// 使用非废弃 ObjC 回调版 `loadTracks(withMediaType:completionHandler:)`，避免 Swift 并发 `load(.tracks)` 的 back-deployment 桩膨胀
    @inline(never)
    public static func loadTracks(_ asset: AVAsset, mediaType: AVMediaType) async -> [AVAssetTrack] {
        await withCheckedContinuation { cont in
            asset.loadTracks(withMediaType: mediaType) { tracks, _ in
                cont.resume(returning: tracks ?? [])
            }
        }
    }

    public static func hasAudioTrack(url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        return !(await loadTracks(asset, mediaType: .audio)).isEmpty
    }

    /// 读取视频原始像素尺寸（自动应用旋转矩阵）
    public static func videoPixelSize(url: URL) async -> CGSize? {
        let asset = AVURLAsset(url: url)
        guard let track = await loadTracks(asset, mediaType: .video).first,
              let natural = try? await track.load(.naturalSize),
              let tx = try? await track.load(.preferredTransform) else { return nil }
        let transformed = CGRect(origin: .zero, size: natural).applying(tx)
        return CGSize(width: abs(transformed.width), height: abs(transformed.height))
    }

    /// 精确抓取指定时间点的静帧（供「截当前帧」复制 PNG 或贴图使用；若存在画面裁剪同步生效）
    public static func extractFrame(
        from url: URL,
        format: RecordingFormat,
        at seconds: Double,
        normalizedCropRect: CGRect? = nil
    ) async -> CGImage? {
        let raw: CGImage?
        switch format {
        case .gif:
            raw = await Task.detached(priority: .userInitiated) {
                guard let track = loadGIFTrack(from: url),
                      let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return decodeGIFFrame(from: src, at: track.frameIndex(at: seconds))
            }.value
        case .mp4:
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.requestedTimeToleranceBefore = .zero
            gen.requestedTimeToleranceAfter = .zero
            let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
            if let img = try? await gen.image(at: target).image {
                raw = img
            } else {
                gen.requestedTimeToleranceBefore = CMTime(seconds: 0.15, preferredTimescale: 600)
                gen.requestedTimeToleranceAfter = CMTime(seconds: 0.15, preferredTimescale: 600)
                raw = try? await gen.image(at: target).image
            }
        }
        guard let image = raw else { return nil }
        return cropImageIfNeeded(image, normalizedCropRect: normalizedCropRect)
    }

    private static func cropImageIfNeeded(_ image: CGImage, normalizedCropRect: CGRect?) -> CGImage {
        guard let norm = MediaClipEditPlan.sanitizedCropRect(normalizedCropRect) else { return image }
        let x = max(0, min(image.width - 2, Int((norm.minX * Double(image.width)).rounded())))
        let y = max(0, min(image.height - 2, Int((norm.minY * Double(image.height)).rounded())))
        let w = max(2, min(image.width - x, Int((norm.width * Double(image.width)).rounded())))
        let h = max(2, min(image.height - y, Int((norm.height * Double(image.height)).rounded())))
        return image.cropping(to: CGRect(x: x, y: y, width: w, height: h)) ?? image
    }

    private static func scaleImageIfNeeded(_ image: CGImage, maxLongSide: Int) -> CGImage {
        let longSide = max(image.width, image.height)
        guard longSide > maxLongSide, maxLongSide >= 64 else { return image }
        let ratio = Double(maxLongSide) / Double(longSide)
        let outW = max(16, Int((Double(image.width) * ratio).rounded()) & ~1)
        let outH = max(16, Int((Double(image.height) * ratio).rounded()) & ~1)
        let cs = ColorSpaces.sRGB
        guard let ctx = CGContext(
            data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: outW * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        return ctx.makeImage() ?? image
    }

    /// 按统一剪辑方案导出成品（支持 MP4 剪辑/中删/画面裁剪/变速/静音、MP4 → GIF 互转、GIF 剪辑/裁剪/压缩/变速）
    public static func export(
        sourceURL: URL,
        plan: MediaClipEditPlan,
        outputURL: URL,
        gifMaxLongSide: Int? = nil,
        gifFPS: Int? = nil
    ) async -> URL? {
        guard !plan.exceedsGIFDurationLimit else { return nil }
        try? FileManager.default.removeItem(at: outputURL)
        let resolvedLongSide = gifMaxLongSide ?? plan.gifQuality.maxLongSide
        let resolvedFPS = gifFPS ?? plan.gifQuality.targetFPS
        switch (plan.sourceFormat, plan.outputFormat) {
        case (.mp4, .mp4):
            return await exportEditedMP4(sourceURL: sourceURL, plan: plan, outputURL: outputURL)
        case (.mp4, .gif):
            return await exportMP4ToGIF(
                sourceURL: sourceURL, plan: plan, outputURL: outputURL,
                gifMaxLongSide: resolvedLongSide, gifFPS: resolvedFPS
            )
        case (.gif, .gif), (.gif, .mp4):
            return await exportEditedGIF(
                sourceURL: sourceURL, plan: plan, outputURL: outputURL,
                maxLongSide: resolvedLongSide, targetFPS: resolvedFPS
            )
        }
    }

    // MARK: - MP4 剪辑（首尾裁切 / 多段中删 / 倍速 / 静音）

    private static func exportEditedMP4(sourceURL: URL, plan: MediaClipEditPlan, outputURL: URL) async -> URL? {
        let asset = AVURLAsset(url: sourceURL)
        let kept = plan.keptSegments()
        guard !kept.isEmpty else { return nil }

        // 纯首尾无损裁切：直接走 AVAssetExportPresetPassthrough 毫秒级直通
        if plan.isLosslessPassthroughEligible, let only = kept.first,
           let exp = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough)
               ?? AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) {
            exp.outputURL = outputURL
            exp.outputFileType = .mp4
            exp.timeRange = CMTimeRange(
                start: CMTime(seconds: only.start, preferredTimescale: 600),
                end: CMTime(seconds: only.end, preferredTimescale: 600)
            )
            if let done = await runExportSession(exp, outputURL: outputURL, logFailure: false) { return done }
        }

        guard let srcVideo = await loadTracks(asset, mediaType: .video).first else {
            MSnipLog.error(.recording, "MP4 edit export failed: missing video track")
            return nil
        }
        let srcAudios = plan.muteAudio ? [] : await loadTracks(asset, mediaType: .audio)
        let srcNatural = (try? await srcVideo.load(.naturalSize)) ?? CGSize(width: 640, height: 360)
        let srcTransform = (try? await srcVideo.load(.preferredTransform)) ?? .identity
        let srcFPS = (try? await srcVideo.load(.nominalFrameRate)) ?? Float(30.0)
        guard let exp = buildEditedExportSession(
            srcVideo: srcVideo, srcAudios: srcAudios,
            srcNatural: srcNatural, srcTransform: srcTransform, srcFPS: srcFPS,
            kept: kept, plan: plan, outputURL: outputURL
        ) else { return nil }
        return await runExportSession(exp, outputURL: outputURL, logFailure: true)
    }

    @inline(never)
    private static func runExportSession(_ exp: AVAssetExportSession, outputURL: URL, logFailure: Bool) async -> URL? {
        await exp.export()
        if exp.status == .completed, FileManager.default.fileExists(atPath: outputURL.path) { return outputURL }
        if logFailure { MSnipLog.error(.recording, "MP4 edit export failed (status=\(exp.status.rawValue))", error: exp.error) }
        try? FileManager.default.removeItem(at: outputURL)
        return nil
    }

    @inline(never)
    private static func buildEditedExportSession(
        srcVideo: AVAssetTrack,
        srcAudios: [AVAssetTrack],
        srcNatural: CGSize,
        srcTransform: CGAffineTransform,
        srcFPS: Float,
        kept: [MediaTimeRange],
        plan: MediaClipEditPlan,
        outputURL: URL
    ) -> AVAssetExportSession? {
        let composition = AVMutableComposition()
        guard let dstVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            return nil
        }
        dstVideo.preferredTransform = srcTransform
        let dstAudios: [(AVAssetTrack, AVMutableCompositionTrack)] = srcAudios.compactMap { srcA in
            composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid).map { (srcA, $0) }
        }

        var cursor = CMTime.zero
        for seg in kept {
            let range = CMTimeRange(
                start: CMTime(seconds: seg.start, preferredTimescale: 600),
                end: CMTime(seconds: seg.end, preferredTimescale: 600)
            )
            guard range.duration.seconds > 0.01 else { continue }
            do {
                try dstVideo.insertTimeRange(range, of: srcVideo, at: cursor)
                for (srcA, dstA) in dstAudios { try? dstA.insertTimeRange(range, of: srcA, at: cursor) }
                cursor = CMTimeAdd(cursor, range.duration)
            } catch {
                MSnipLog.error(.recording, "MP4 edit composition insert failed", error: error)
                return nil
            }
        }
        guard cursor.seconds > 0.02 else { return nil }

        if plan.speed != .normal {
            let scaled = CMTime(seconds: max(0.05, cursor.seconds / plan.speed.rawValue), preferredTimescale: 600)
            composition.scaleTimeRange(CMTimeRange(start: .zero, duration: cursor), toDuration: scaled)
        }

        guard let exp = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            MSnipLog.error(.recording, "MP4 edit export session unavailable")
            return nil
        }
        exp.outputURL = outputURL
        exp.outputFileType = .mp4
        exp.shouldOptimizeForNetworkUse = true
        if plan.hasCrop {
            let displayRect = CGRect(origin: .zero, size: srcNatural).applying(srcTransform)
            let cropPx = plan.pixelCropRect(for: CGSize(width: abs(displayRect.width), height: abs(displayRect.height)), evenAligned: true)
            let croppedTx = srcTransform
                .concatenating(CGAffineTransform(translationX: -displayRect.minX - cropPx.minX, y: -displayRect.minY - cropPx.minY))

            let comp = AVMutableVideoComposition()
            comp.frameDuration = CMTime(value: 1, timescale: Int32(max(24, min(60, Int((Double(srcFPS) * plan.speed.rawValue).rounded())))))
            comp.renderSize = cropPx.size
            let layerInst = AVMutableVideoCompositionLayerInstruction(assetTrack: dstVideo)
            layerInst.setTransform(croppedTx, at: .zero)
            let inst = AVMutableVideoCompositionInstruction()
            inst.timeRange = CMTimeRange(start: .zero, duration: composition.duration)
            inst.layerInstructions = [layerInst]
            comp.instructions = [inst]
            exp.videoComposition = comp
        }
        return exp
    }

    /// MP4 转 GIF 允许导出的最长成品时长（对应 360 帧下限 6fps，兼顾流畅度、体积与剪辑抽帧耗时）
    public static let maxGIFOutputDuration: TimeInterval = 60.0

    // MARK: - MP4 → GIF 互转（复用原生 LZ4 暂存池与 SparseGIF 变化矩形压缩）

    private static func exportMP4ToGIF(
        sourceURL: URL,
        plan: MediaClipEditPlan,
        outputURL: URL,
        gifMaxLongSide: Int,
        gifFPS: Int
    ) async -> URL? {
        let kept = plan.keptSegments()
        guard !kept.isEmpty else { return nil }

        let targetFPS = Double(min(15, max(6, gifFPS)))
        let totalOut = min(maxGIFOutputDuration, plan.outputDuration)
        let count = max(1, min(360, Int((totalOut * targetFPS).rounded())))
        let outStep = totalOut / Double(count)
        let srcStep = plan.sourceKeptDuration / Double(count)

        let clampedLongSide = min(1280, max(480, gifMaxLongSide))
        let spoolURL = outputURL.deletingLastPathComponent()
            .appendingPathComponent(".msnip-mp4togif-\(UUID().uuidString).bin")
        let spooler = GIFDiskSpooler(spoolFileURL: spoolURL, maxLongSide: clampedLongSide)
        defer { spooler.cleanup() }

        let asset = AVURLAsset(url: sourceURL)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        if !plan.hasCrop {
            gen.maximumSize = CGSize(width: clampedLongSide, height: clampedLongSide)
        }
        let tol = CMTime(seconds: min(0.08, srcStep * 0.45), preferredTimescale: 600)
        gen.requestedTimeToleranceBefore = tol
        gen.requestedTimeToleranceAfter = tol

        // 所有片段共用成品时间轴，切点不额外补一帧，也不挤掉最后一段。
        var segment = 0
        var segmentStart = 0.0
        for i in 0..<count {
            if Task.isCancelled { return nil }
            let t = Double(i) * srcStep
            while segment + 1 < kept.count, t >= segmentStart + kept[segment].duration - 1e-9 {
                segmentStart += kept[segment].duration
                segment += 1
            }
            let source = kept[segment].start + max(0, t - segmentStart)
            let cm = CMTime(seconds: source, preferredTimescale: 600)
            if let frame = try? await gen.image(at: cm).image {
                let cropped = cropImageIfNeeded(frame, normalizedCropRect: plan.normalizedCropRect)
                _ = spooler.append(cropped, elapsed: Double(i) * outStep)
            }
        }
        guard spooler.frameCount > 0 else {
            MSnipLog.error(.recording, "MP4 to GIF produced zero frames")
            return nil
        }
        return await Task.detached(priority: .userInitiated) {
            spooler.finalizeGIF(to: outputURL, totalElapsed: totalOut)
        }.value
    }

    // MARK: - GIF 剪辑（首尾裁切 / 多段中删 / 画面裁剪 / 画质压体积 / 倍速）

    private static func exportEditedGIF(
        sourceURL: URL,
        plan: MediaClipEditPlan,
        outputURL: URL,
        maxLongSide: Int,
        targetFPS: Int
    ) async -> URL? {
        return await Task.detached(priority: .userInitiated) {
            guard let track = loadGIFTrack(from: sourceURL),
                  let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
                MSnipLog.error(.recording, "GIF edit export failed: unreadable source")
                return nil
            }
            let minDelay = max(0.03, 1.0 / Double(max(6, min(20, targetFPS))))
            let framePlans = plan.planGIFFrames(
                frameStartTimes: track.startTimes,
                frameDelays: track.delays,
                minFrameDelay: minDelay
            )
            guard !framePlans.isEmpty else { return nil }

            guard let dest = CGImageDestinationCreateWithURL(
                outputURL as CFURL,
                UTType.gif.identifier as CFString,
                framePlans.count,
                nil
            ) else {
                MSnipLog.error(.recording, "GIF edit export failed: cannot create destination")
                return nil
            }

            let approxBytes = Int(track.pixelSize.width * track.pixelSize.height) * 4 * framePlans.count
            var gifProps: [CFString: Any] = [kCGImagePropertyGIFLoopCount: 0]
            if approxBytes > 16 * 1024 * 1024 {
                gifProps[kCGImagePropertyGIFHasGlobalColorMap] = false
            }
            CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: gifProps] as CFDictionary)

            var written = 0
            var elapsed = 0.0
            for item in framePlans {
                if Task.isCancelled {
                    try? FileManager.default.removeItem(at: outputURL)
                    return nil
                }
                let ok = autoreleasepool { () -> Bool in
                    guard let raw = decodeGIFFrame(from: src, at: item.sourceIndex) else { return false }
                    let cropped = cropImageIfNeeded(raw, normalizedCropRect: plan.normalizedCropRect)
                    let finalImg = scaleImageIfNeeded(cropped, maxLongSide: maxLongSide)
                    let next = elapsed + item.delay
                    CGImageDestinationAddImage(dest, finalImg, GIFDiskSpooler.frameTiming(from: elapsed, to: next))
                    elapsed = next
                    return true
                }
                if ok { written += 1 }
            }
            guard written > 0, CGImageDestinationFinalize(dest) else {
                MSnipLog.error(.recording, "GIF edit export finalize failed (written=\(written))")
                try? FileManager.default.removeItem(at: outputURL)
                return nil
            }
            return outputURL
        }.value
    }
}

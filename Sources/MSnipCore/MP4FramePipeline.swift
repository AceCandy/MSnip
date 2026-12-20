import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation

/// 编码器接收的视频帧统计。封装时补的尾帧单独处理，不重复计入。
public struct MP4FrameStatistics: Sendable, Equatable {
    public private(set) var received = 0
    public private(set) var written = 0
    public private(set) var backpressureDrops = 0
    public private(set) var failures = 0

    enum Outcome { case written, backpressure, failed }

    mutating func record(_ outcome: Outcome) {
        received += 1
        switch outcome {
        case .written: written += 1
        case .backpressure: backpressureDrops += 1
        case .failed: failures += 1
        }
    }
}

/// 长录屏磁盘安全守卫：实时判断是否接近低磁盘红线，开启双轨混音时额外预留重封装临时空间
public enum RecordingDiskGuard {
    public static func requiredAvailableBytes(currentFileBytes: Int64, needsMixRemux: Bool) -> Int64 {
        let minFloor: Int64 = 512 * 1024 * 1024
        let remuxNeed: Int64 = needsMixRemux ? (max(0, currentFileBytes) + 256 * 1024 * 1024) : 0
        return max(minFloor, remuxNeed)
    }

    public static func shouldStopForLowDisk(
        availableBytes: Int64,
        currentFileBytes: Int64,
        needsMixRemux: Bool
    ) -> Bool {
        availableBytes < requiredAvailableBytes(currentFileBytes: currentFileBytes, needsMixRemux: needsMixRemux)
    }

    public static func availableBytes(for directory: URL) -> Int64? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        guard let vals = try? directory.resourceValues(forKeys: keys) else { return nil }
        if let imp = vals.volumeAvailableCapacityForImportantUsage, imp > 0 { return imp }
        if let cap = vals.volumeAvailableCapacity { return Int64(cap) }
        return nil
    }
}

/// 原生 MP4 双轨音频混音封装器（视频压缩包零重编码直通 + Apple `AVAssetReaderAudioMixOutput` 自动重采样混音）：
/// 解决系统音频与麦克风分轨导致微信/IINA 等播放器只播第一条音轨的问题；任何失败均原样保留原文件，绝不丢录屏。
public enum MP4AudioTrackMixer {
    public enum Result: Sendable { case notNeeded, mixed, keptOriginal }

    public static func mixToSingleTrackIfNeeded(sourceURL: URL, activeTrackIndices: [Int]? = nil) async -> Result {
        let fm = FileManager.default
        let asset = AVURLAsset(url: sourceURL)
        let videoTracks = await MediaClipExporter.loadTracks(asset, mediaType: .video)
        guard let videoTrack = videoTracks.first else { return .keptOriginal }
        let allAudioTracks = await MediaClipExporter.loadTracks(asset, mediaType: .audio)
        guard allAudioTracks.count >= 2 else { return .notNeeded }

        let activeAudioTracks: [AVAssetTrack] = activeTrackIndices.map { indices in
            indices.compactMap { allAudioTracks.indices.contains($0) ? allAudioTracks[$0] : nil }
        } ?? allAudioTracks
        guard !activeAudioTracks.isEmpty else { return .notNeeded }

        let srcBytes = Int64((try? fm.attributesOfItem(atPath: sourceURL.path)[.size] as? NSNumber)?.int64Value ?? 0)
        if let avail = RecordingDiskGuard.availableBytes(for: sourceURL.deletingLastPathComponent()),
           avail < srcBytes + 64 * 1024 * 1024 {
            MSnipLog.warning(.recording, "Skipping MP4 audio mix due to low disk space (avail=\(avail), src=\(srcBytes))")
            return .keptOriginal
        }

        let videoHint = (try? await videoTrack.load(.formatDescriptions))?.first
        let videoTransform = (try? await videoTrack.load(.preferredTransform)) ?? .identity
        let stagedURL = sourceURL.deletingLastPathComponent()
            .appendingPathComponent(".msnip-mix-\(UUID().uuidString).mp4")
        defer { if fm.fileExists(atPath: stagedURL.path) { try? fm.removeItem(at: stagedURL) } }

        let mixed = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            executeMix(
                asset: asset, videoTrack: videoTrack,
                videoHint: videoHint, videoTransform: videoTransform,
                activeAudioTracks: activeAudioTracks, stagedURL: stagedURL
            ) { cont.resume(returning: $0) }
        }
        guard mixed, fm.fileExists(atPath: stagedURL.path) else { return .keptOriginal }
        do {
            _ = try fm.replaceItemAt(sourceURL, withItemAt: stagedURL)
            MSnipLog.info(.recording, "MP4 audio mixed \(activeAudioTracks.count) tracks into single AAC track")
            return .mixed
        } catch {
            MSnipLog.warning(.recording, "MP4 audio mix replaceItemAt failed; keeping dual-track original", error: error)
            return .keptOriginal
        }
    }

    @inline(never)
    private static func executeMix(
        asset: AVURLAsset,
        videoTrack: AVAssetTrack,
        videoHint: CMFormatDescription?,
        videoTransform: CGAffineTransform,
        activeAudioTracks: [AVAssetTrack],
        stagedURL: URL,
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        guard let reader = try? AVAssetReader(asset: asset),
              let writer = try? AVAssetWriter(outputURL: stagedURL, fileType: .mp4) else {
            completion(false); return
        }

        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        videoOut.alwaysCopiesSampleData = false
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: videoHint)
        videoIn.expectsMediaDataInRealTime = false
        videoIn.transform = videoTransform
        videoIn.mediaTimeScale = 60_000

        let pcmSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ]
        let audioOut = AVAssetReaderAudioMixOutput(audioTracks: activeAudioTracks, audioSettings: pcmSettings)
        audioOut.alwaysCopiesSampleData = false
        if activeAudioTracks.count >= 2 {
            // 即使各路满幅同相叠加，仍为 AAC 编解码的峰值波动留出余量。单路原音量直通。
            let gain = Float(0.95) / Float(activeAudioTracks.count)
            let mix = AVMutableAudioMix()
            mix.inputParameters = activeAudioTracks.map { track in
                let p = AVMutableAudioMixInputParameters(track: track)
                p.setVolume(gain, at: .zero)
                return p
            }
            audioOut.audioMix = mix
        }
        let aacSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000
        ]
        let audioIn = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings)
        audioIn.expectsMediaDataInRealTime = false

        guard reader.canAdd(videoOut), reader.canAdd(audioOut),
              writer.canAdd(videoIn), writer.canAdd(audioIn) else {
            completion(false); return
        }
        reader.add(videoOut); reader.add(audioOut)
        writer.add(videoIn); writer.add(audioIn)
        guard writer.startWriting(), reader.startReading() else {
            MSnipLog.warning(.recording, "MP4 audio mix start failed", error: writer.error ?? reader.error)
            writer.cancelWriting(); reader.cancelReading()
            completion(false); return
        }
        writer.startSession(atSourceTime: .zero)

        let group = DispatchGroup()
        nonisolated(unsafe) let uReader = reader
        nonisolated(unsafe) let uWriter = writer
        for (idx, (out, input)) in [(videoOut as AVAssetReaderOutput, videoIn), (audioOut as AVAssetReaderOutput, audioIn)].enumerated() {
            group.enter()
            nonisolated(unsafe) let uOut = out
            nonisolated(unsafe) let uIn = input
            nonisolated(unsafe) var done = false
            let q = DispatchQueue(label: "top.xy.msnip.mp4mix.\(idx)", qos: .userInitiated)
            uIn.requestMediaDataWhenReady(on: q) {
                guard !done else { return }
                while uIn.isReadyForMoreMediaData {
                    guard uWriter.status == .writing, uReader.status != .failed, uReader.status != .cancelled,
                          let sample = uOut.copyNextSampleBuffer(), uIn.append(sample) else {
                        done = true; uIn.markAsFinished(); group.leave(); return
                    }
                }
            }
        }
        group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
            guard uReader.status == .completed, uWriter.status == .writing else {
                MSnipLog.warning(.recording, "MP4 audio mix aborted (reader=\(uReader.status.rawValue), writer=\(uWriter.status.rawValue))", error: uWriter.error ?? uReader.error)
                uReader.cancelReading(); uWriter.cancelWriting()
                completion(false); return
            }
            uWriter.finishWriting {
                if uWriter.status != .completed {
                    MSnipLog.warning(.recording, "MP4 audio mix finishWriting failed", error: uWriter.error)
                }
                completion(uWriter.status == .completed)
            }
        }
    }
}

/// 同尺寸 BGRA 帧只复制一次到编码池，再直接在目标缓冲上画波纹、笔迹和按键角标。
/// SCStream 的源帧可能仍被 WindowServer 复用，始终只读锁定。
enum MP4FramePipeline {
    private static let sRGB = ColorSpaces.sRGB

    static func draw(_ overlay: RecordingOverlayCompositor.Overlay, ontoCopyOf source: CVPixelBuffer,
                     from pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let target = buffer else { return nil }
        let width = CVPixelBufferGetWidth(source), height = CVPixelBufferGetHeight(source)
        guard CVPixelBufferGetPixelFormatType(target) == kCVPixelFormatType_32BGRA,
              CVPixelBufferGetWidth(target) == width, CVPixelBufferGetHeight(target) == height else { return nil }
        guard CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard CVPixelBufferLockBaseAddress(target, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(target, []) }
        let srcStride = CVPixelBufferGetBytesPerRow(source), dstStride = CVPixelBufferGetBytesPerRow(target)
        let rowBytes = width * 4
        guard let src = CVPixelBufferGetBaseAddress(source), let dst = CVPixelBufferGetBaseAddress(target),
              srcStride >= rowBytes, dstStride >= rowBytes else { return nil }
        if srcStride == rowBytes && dstStride == rowBytes {
            dst.copyMemory(from: src, byteCount: rowBytes * height)
        } else {
            for row in 0..<height {
                dst.advanced(by: row * dstStride).copyMemory(from: src.advanced(by: row * srcStride), byteCount: rowBytes)
            }
        }
        CVBufferRemoveAllAttachments(target)
        CVBufferPropagateAttachments(source, target)
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(data: dst, width: width, height: height, bitsPerComponent: 8, bytesPerRow: dstStride,
                                  space: CVImageBufferGetColorSpace(source)?.takeUnretainedValue() ?? sRGB, bitmapInfo: bitmapInfo) else { return nil }
        RecordingOverlayCompositor.draw(overlay, in: ctx, width: width, height: height)
        return target
    }
}

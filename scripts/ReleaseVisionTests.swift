import AppKit
import MSnipCore

/// 用同一测试程序模拟子进程。识字回报进程和请求次数，扫码则一直阻塞，全程不加载模型。
@MainActor
enum ReleaseVisionTests {
    private static var marker: URL {
        Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("vision-worker-ready")
    }

    private static var gate: URL { marker.appendingPathExtension("wait") }
    private static var stopped: URL { marker.appendingPathExtension("stopped") }

    static func runWorker() -> Never {
        let input = FileHandle.standardInput
        var count = 0
        while let request = VisionWorkerRequestHeader.decode(input.readData(ofLength: VisionWorkerRequestHeader.byteSize)) {
            guard input.readData(ofLength: request.payloadLength).count == request.payloadLength else { exit(2) }
            if request.op == .barcodes {
                signal(SIGTERM, SIG_IGN)
                do { try Data([1]).write(to: marker, options: .withoutOverwriting) }
                catch { exit(3) }
                Thread.sleep(forTimeInterval: 5)
                exit(4)
            }
            count += 1
            do { try Data([UInt8(clamping: count)]).write(to: marker, options: .atomic) }
            catch { exit(3) }
            for _ in 0..<500 {
                if !FileManager.default.fileExists(atPath: gate.path) { break }
                Thread.sleep(forTimeInterval: 0.01)
            }
            let line = OCRLineObservation(box: CGRect(x: 0.25, y: 0.4, width: 0.5, height: 0.2),
                                          text: "ok", charEdges: request.includeCharBoxes ? [0.25, 0.5, 0.75] : [])
            FileHandle.standardOutput.write(VisionWorkerResponse(observations: [line]).encodeFrame())
        }
        do { try Data().write(to: stopped, options: .atomic) }
        catch { exit(3) }
        exit(0)
    }

    private static func waitFor(_ reason: String, _ condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        ReleaseTranslationTests.fail(reason)
    }

    private static func checkPreview(_ image: CGImage) async throws {
        let preview = HistoryPreviewController()
        let src = HistoryPreviewController.Source(title: nil, pixelWidth: image.width, pixelHeight: image.height,
                                                 scaleFactor: 1, loadImage: { image })
        preview.sources = [src, src]
        preview.ensureWindowCreated()
        guard preview.showEntry(at: 0, sizeWindow: true) else { ReleaseTranslationTests.fail("预览初始化失败") }
        var immediate = false
        preview.onOCRImage = { cg, _ in immediate = cg === image }
        preview.ocrCurrent()
        guard immediate else { ReleaseTranslationTests.fail("主动识字不应等悬停计时") }
        try await Task.sleep(nanoseconds: 550_000_000)
        guard !FileManager.default.fileExists(atPath: marker.path) else { ReleaseTranslationTests.fail("快速预览提前启动了识字") }
        try await waitFor("预览停留未启动识字") { preview.liveImageView?.isAnalysisSettled == true }
        _ = preview.showEntry(at: 1, sizeWindow: false)
        preview.ensureLiveTextAnalyzedIfNeeded()
        try await waitFor("预览切图未复用识别进程") {
            preview.liveImageView?.isAnalysisSettled == true && (try? Data(contentsOf: marker)) == Data([2])
        }
        _ = preview.showEntry(at: 0, sizeWindow: false)
        preview.window?.close()
        try await waitFor("切图后立即关窗，应释放上页用过的空闲识别进程") {
            FileManager.default.fileExists(atPath: stopped.path)
        }
        try FileManager.default.removeItem(at: stopped)
        try FileManager.default.removeItem(at: marker)
        print("  ✓ 主动识字立即执行，浏览延迟识别，切图复用，关窗释放")
    }

    private static func checkSharedWorker(_ image: CGImage) async throws {
        let preview = HistoryPreviewController()
        preview.ensureWindowCreated()
        preview.currentImage = image
        preview.ensureLiveTextAnalyzedIfNeeded()
        try await waitFor("关窗后未能重新启动识别进程") { preview.liveImageView?.isAnalysisSettled == true }
        // 另一个快速关闭的预览没有请求过识字，不应回收这个进程。
        let brief = HistoryPreviewController()
        brief.ensureWindowCreated()
        brief.window?.close()
        try Data().write(to: gate)
        let other = Task { await VisionWorkerClient.shared.request(op: .ocr, image: image) }
        try await waitFor("并行识字任务未开始") { (try? Data(contentsOf: marker)) == Data([2]) }
        preview.window?.close()
        try FileManager.default.removeItem(at: gate)
        guard await other.value.observations.first?.text == "ok" else { ReleaseTranslationTests.fail("关预览打断了其他识字") }
        try await waitFor("其他任务结束后未释放空闲进程") { FileManager.default.fileExists(atPath: stopped.path) }
        try FileManager.default.removeItem(at: stopped)
        try FileManager.default.removeItem(at: marker)
        print("  ✓ 识字进程可重新启动，关窗不打断共享任务")
    }

    private static func checkStrips() async throws {
        // 单边刚过上限，像素量仍小。首段阻塞时关预览，须等它正常读完再退出，不能启动下一段。
        let width = 16_385, height = 400
        let image = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
        let preview = HistoryPreviewController()
        preview.ensureWindowCreated()
        preview.currentImage = image
        try Data().write(to: gate)
        preview.ensureLiveTextAnalyzedIfNeeded()
        try await waitFor("超长图未分段交给子进程") { FileManager.default.fileExists(atPath: marker.path) }
        preview.window?.close()
        try FileManager.default.removeItem(at: gate)
        try await waitFor("关窗取消后未释放分段识别进程") { FileManager.default.fileExists(atPath: stopped.path) }
        guard try Data(contentsOf: marker) == Data([1]) else { ReleaseTranslationTests.fail("取消后仍发送了下一段") }
        try FileManager.default.removeItem(at: stopped)
        try FileManager.default.removeItem(at: marker)

        let client = VisionWorkerClient.shared
        let result = await client.request(op: .ocr, image: image, detectBarcodes: true, includeCharBoxes: true)
        let parts = OCRStripPlanner.transferStrips(width: width, height: height).strips
        guard parts.count > 1, result.observations.count == parts.count,
              zip(parts, result.observations).allSatisfy({ strip, line in
                  let x = (CGFloat(strip.range.lowerBound) + CGFloat(strip.range.count) / 2) / CGFloat(width)
                  return line.text == "ok" && line.charEdges.count == 3 && abs(CGFloat(line.charEdges[1]) - x) < 0.00001
              }) else { ReleaseTranslationTests.fail("横向分段遗漏或逐字坐标未换回整图") }
        client.releaseWhenIdle()
        try await waitFor("分段回收失败") { FileManager.default.fileExists(atPath: stopped.path) }
        try FileManager.default.removeItem(at: stopped)
        try FileManager.default.removeItem(at: marker)
        print("  ✓ 超限分段、关窗中断后续识别与横向逐字选区")
    }

    static func run() async throws {
        let client = VisionWorkerClient.shared
        defer {
            client.shutdown()
            for file in [marker, gate, stopped] { try? FileManager.default.removeItem(at: file) }
        }
        let image = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
        try await checkPreview(image)
        try await checkSharedWorker(image)
        try await checkStrips()
        let active = Task { await client.request(op: .barcodes, image: image) }
        try await waitFor("识字子进程未读到测试请求") { FileManager.default.fileExists(atPath: marker.path) }
        let queued = Task { await client.request(op: .barcodes, image: image) }
        await Task.yield()
        active.cancel()
        let start = ProcessInfo.processInfo.systemUptime
        client.shutdown()
        client.shutdown()
        let mainMS = Int((ProcessInfo.processInfo.systemUptime - start) * 1_000)
        _ = await active.value
        _ = await queued.value
        try FileManager.default.removeItem(at: marker)
        _ = await client.request(op: .barcodes, image: image)
        let totalMS = Int((ProcessInfo.processInfo.systemUptime - start) * 1_000)
        guard mainMS < 500, totalMS < 2_000, !FileManager.default.fileExists(atPath: marker.path),
              !client.isPreparationWaitActive else {
            ReleaseTranslationTests.fail("识字退出阻塞或重启。主线程 \(mainMS) ms，全部请求 \(totalMS) ms")
        }
        print("  ✓ 识字子进程阻塞时退出，主线程 \(mainMS) ms，全部请求 \(totalMS) ms")
    }
}

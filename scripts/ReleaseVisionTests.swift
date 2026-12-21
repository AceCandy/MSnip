import AppKit
import MSnipCore

/// 用同一测试程序模拟一个已读完请求、迟迟不返回的子进程，无需加载真实模型。
@MainActor
enum ReleaseVisionTests {
    private static var marker: URL {
        Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("vision-worker-ready")
    }

    static func runBlockedWorker() -> Never {
        let input = FileHandle.standardInput
        guard let request = VisionWorkerRequestHeader.decode(input.readData(ofLength: VisionWorkerRequestHeader.byteSize)),
              input.readData(ofLength: request.payloadLength).count == request.payloadLength else { exit(2) }
        signal(SIGTERM, SIG_IGN)
        do { try Data([1]).write(to: marker, options: .withoutOverwriting) }
        catch { exit(3) }
        Thread.sleep(forTimeInterval: 5)
        exit(4)
    }

    static func run() async throws {
        let client = VisionWorkerClient.shared
        defer { client.shutdown(); try? FileManager.default.removeItem(at: marker) }
        let image = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
        let active = Task { await client.request(op: .barcodes, image: image) }
        for _ in 0..<500 {
            if FileManager.default.fileExists(atPath: marker.path) { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard FileManager.default.fileExists(atPath: marker.path) else { ReleaseTranslationTests.fail("识字子进程未读到测试请求") }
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

#if DEBUG
import AppKit
import Foundation
import MSnipCore

/// 仅 Debug（`--debug-render-settings` 的一部分）：识字窗口左栏与贴图的实况文本对位检查。
/// 扁长截图按比例缩放进较高的栏位时上下会留白；若换算出错，高亮字块与拖选会偏进留白里。
/// 用一张文字靠上的合成图放进与识字窗口同款的视图：文字真实所在的位置必须命中文字，按铺满换算的位置不能命中。
@MainActor
enum LiveTextAlignmentAudit {
    private final class Box { var doc: LiveTextDocument?; var done = false }

    /// 返回 false 表示对位错误（调用方以退出码 4 结束）
    static func run(to dir: URL) -> Bool {
        let reportURL = dir.appendingPathComponent("livetext-report.txt")
        guard let image = sampleImage() else {
            try? "FAILED: Could not synthesize Live Text audit sample image.\n".write(to: reportURL, atomically: true, encoding: .utf8)
            return false
        }
        let box = Box()
        Task { @MainActor in
            let res = await VisionTextExtractor.analyzeLiveTextOffMain(cgImage: image, detectBarcodes: false)
            box.doc = res.document
            box.done = true
        }
        // 系统首次准备模型时按正式识字的上限等待。没有取到文档不能继续做几何判断。
        let deadline = Date().addingTimeInterval(Double(VisionWorkerTimeouts.preparationMs) / 1_000)
        while !box.done && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        guard box.done else {
            let message = "FAILED: Live Text analysis timed out before alignment checks.\n"
            try? message.write(to: reportURL, atomically: true, encoding: .utf8)
            print("[livetext-audit] " + message, terminator: "")
            return false
        }

        // 与识字窗口左栏相同：按比例缩放、居中；栏位 460×300，图片 1200×200 像素（逻辑 600×100）
        let paneSize = NSSize(width: 460, height: 300)
        let view = LiveTextImageView(scaling: .scaleProportionallyUpOrDown)
        view.frame = NSRect(origin: .zero, size: paneSize)
        view.setPreviewImageOnly(cgImage: image, logicalSize: NSSize(width: 600, height: 100))
        view.applyDocument(box.doc, highlightBlocks: true)
        view.layoutSubtreeIfNeeded()

        // 文字竖直中心在图片顶部往下 45/200 处；以下坐标都从栏位顶部量起
        let shownHeight = paneSize.width / 1200 * 200
        let realY = (paneSize.height - shownHeight) / 2 + shownHeight * 45 / 200
        let stretchedY = paneSize.height * 45 / 200
        let x = paneSize.width * 300 / 1200
        let hitsReal = view.debugHasText(atPointFromTop: CGPoint(x: x, y: realY))
        let hitsStretched = view.debugHasText(atPointFromTop: CGPoint(x: x, y: stretchedY))
        let pinFailure = pinSelectionFailure(image: image)

        // 同步校验贴图场景（非翻转窗口 + 拉伸铺满）：顶部文字的窗口坐标必须命中，底部镜像位置不能误命中
        let pinSize = NSSize(width: 600, height: 200)
        let pinWin = NSWindow(contentRect: NSRect(origin: .zero, size: pinSize), styleMask: .borderless, backing: .buffered, defer: false)
        let pinView = LiveTextImageView(scaling: .scaleAxesIndependently)
        pinView.frame = NSRect(origin: .zero, size: pinSize)
        pinWin.contentView?.addSubview(pinView)
        pinView.setPreviewImageOnly(cgImage: image, logicalSize: NSSize(width: 600, height: 100))
        pinView.applyDocument(box.doc, highlightBlocks: false)
        pinWin.contentView?.layoutSubtreeIfNeeded()
        // 文字位于顶部 45/200 处，AppKit 窗口坐标（底部为 0）中位于 y = 200 - 45 = 155
        let pinHitsTop = pinView.hasInteractiveItem(atWindowPoint: NSPoint(x: 150, y: 155))
        let pinHitsMirror = pinView.hasInteractiveItem(atWindowPoint: NSPoint(x: 150, y: 45))
        pinView.clearAll()

        let hasLines = (box.doc?.lines.isEmpty == false)
        let ok = hasLines && hitsReal && !hitsStretched && pinFailure == nil && pinHitsTop && !pinHitsMirror
        let report: String
        if !hasLines {
            report = "FAILED: Live Text worker analysis did not recognize sample text.\n"
        } else if let pinFailure {
            report = "FAILED: \(pinFailure)\n"
        } else if ok {
            report = "Live Text alignment, pin hit-testing, lazy selection and teardown passed.\n"
        } else {
            report = String(format: "MISALIGNED: letterbox(real=%@, stretched=%@) pin(top=%@, mirror=%@).\n",
                            hitsReal ? "hit" : "miss", hitsStretched ? "hit" : "miss",
                            pinHitsTop ? "hit" : "miss", pinHitsMirror ? "hit" : "miss")
        }
        try? report.write(to: reportURL, atomically: true, encoding: .utf8)
        print("[livetext-audit] " + report, terminator: "")
        return ok
    }

    /// 走贴图实际的异步识字路径，确认纯预览不会创建交互层，识字后能选字、关图后能彻底释放。
    private static func pinSelectionFailure(image: CGImage) -> String? {
        let size = NSSize(width: 600, height: 100)
        let view = LiveTextImageView(scaling: .scaleAxesIndependently)
        view.frame = NSRect(origin: .zero, size: size)
        view.setPreviewImageOnly(cgImage: image, logicalSize: size)
        view.applyDocument(nil, highlightBlocks: false)
        guard !view.debugHasOverlay else { return "Plain pin preview created a Live Text overlay." }

        view.configure(cgImage: image, logicalSize: size, highlightBlocks: true)
        let deadline = Date().addingTimeInterval(60)
        while !view.isAnalysisSettled && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        guard view.isAnalysisSettled else { return "Pin analysis timed out before selection checks." }
        guard view.debugHasOverlay, view.highlightBlocks, view.debugSelect(substring: "LAUNCH") else {
            return "Pin did not recognize and highlight the sample text."
        }
        guard view.hasSelection, view.selectedText.uppercased() == "LAUNCH" else {
            return "Cannot select recognized pin text."
        }
        view.clearAll()
        guard !view.debugHasOverlay, !view.hasSelection, view.selectedText.isEmpty, view.imageView.image == nil else {
            return "Pin retained its overlay, image or selection after closing."
        }
        return nil
    }

    /// 1200×200 白底黑字，一行英文靠近顶部（像素 y≈125–185，原点在左下）
    private static func sampleImage() -> CGImage? {
        guard let ctx = CGContext(data: nil, width: 1200, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: ColorSpaces.sRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 200))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        ("LAUNCH July 16 1969" as NSString).draw(at: NSPoint(x: 60, y: 125),
                                                  withAttributes: [.font: NSFont.systemFont(ofSize: 56, weight: .semibold),
                                                                   .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
}
#endif

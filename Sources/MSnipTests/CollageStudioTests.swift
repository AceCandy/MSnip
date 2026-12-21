import CoreGraphics
import Foundation
import ImageIO
import MSnipCore
import UniformTypeIdentifiers

func testCollageAlignmentAndAspectRatios() {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    func boxImg(_ w: Int, _ h: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }

    // 1) 原寸居中对齐：小图 (100x60) + 大图 (300x200) 横拼不应强拉小图宽度，总宽应严格等于 20*2 + 100 + 16 + 300 = 456，总高 = 20*2 + 200 = 240
    let small = boxImg(100, 60)
    let large = boxImg(300, 200)
    let origCenterOpts = CollageOptions(
        layout: .horizontal, gapPx: 16, padPx: 20, cornerRadiusPx: 8,
        scaleAlignment: .originalCenter, aspectPreset: .auto
    )
    if let res = ImageCollageStitcher.stitch(images: [small, large], options: origCenterOpts) {
        check(res.width == 456 && res.height == 240, "原寸居中横拼应保留各自原始宽高不强拉小图，实际: \(res.width)x\(res.height)")
    } else { check(false, "原寸居中横拼不应失败") }

    // 2) 画幅比例预设：细长横条启用 16:9 与 1:1 应自动上下留白居中扩展为目标比例
    let wide169Opts = CollageOptions(
        layout: .horizontal, gapPx: 16, padPx: 20,
        background: .gradient, gradientPreset: .sunset,
        scaleAlignment: .originalStart, aspectPreset: .widescreen
    )
    if let w169 = ImageCollageStitcher.stitch(images: [small, large], options: wide169Opts) {
        let ratio = Double(w169.width) / Double(w169.height)
        check(abs(ratio - 16.0 / 9.0) < 0.02, "16:9 画幅预设应输出精确 16:9 比例画布，实际: \(w169.width)x\(w169.height)")
    } else { check(false, "16:9 画幅拼图不应失败") }

    let sqOpts = CollageOptions(layout: .horizontal, gapPx: 16, padPx: 20, aspectPreset: .square)
    if let sq = ImageCollageStitcher.stitch(images: [small, large], options: sqOpts) {
        check(abs(sq.width - sq.height) <= 1, "1:1 画幅预设应输出正方形画布，实际: \(sq.width)x\(sq.height)")
    } else { check(false, "1:1 画幅拼图不应失败") }

    // 3) 拼图参数 JSON Codable 往返持久化与剪贴板 PNG 直写落盘盒验证
    let persisted = CollageOptions(
        layout: .grid, gridColumns: 3, gapPx: 18, padPx: 40, cornerRadiusPx: 12,
        background: .gradient, customBackgroundColor: RGBAColor(18, 34, 56),
        gradientPreset: .mint, scaleAlignment: .originalCenter, aspectPreset: .standard,
        cardShadow: false, badge: .beforeAfter, watermark: .tiled, watermarkText: "@MSnipStudio"
    )
    if let encoded = try? JSONEncoder().encode(persisted),
       let decoded = try? JSONDecoder().decode(CollageOptions.self, from: encoded) {
        check(decoded == persisted, "CollageOptions 序列化往返后应与原参数完全一致")
    } else {
        check(false, "CollageOptions JSON 编解码不应失败")
    }
    // 兼容旧配置：含历史 pdfPaper / pdfOrientation / pdfPageNumber 字段的 JSON 仍可无损解码
    if let rawData = try? JSONEncoder().encode(persisted),
       var dict = (try? JSONSerialization.jsonObject(with: rawData)) as? [String: Any] {
        dict["pdfPaper"] = 1; dict["pdfOrientation"] = 2; dict["pdfPageNumber"] = 2
        if let legacyData = try? JSONSerialization.data(withJSONObject: dict),
           let decoded = try? JSONDecoder().decode(CollageOptions.self, from: legacyData) {
            check(decoded == persisted, "旧配置里的历史 PDF 字段应被忽略并正常解码 CollageOptions")
        } else {
            check(false, "带历史 PDF 字段的旧 CollageOptions JSON 解码不应失败")
        }
    }

    if let pngData = ClipboardImagePromise.encodePNG(cgImage: small, scaleFactor: 2.0) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let box = ClipboardFileBox()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in _ = box.materializeURL(pngData: pngData, in: root) }
        let url = box.materializeURL(pngData: pngData, in: root)
        check(url != nil && FileManager.default.fileExists(atPath: url!.path), "ClipboardFileBox 应支持由已压缩 PNG Data 直接落盘复用")
        let files = try? FileManager.default.contentsOfDirectory(atPath: TemporaryMedia.clipboard.directory(in: root).path)
        check(files?.count == 1 && files?.first == url?.lastPathComponent, "多路并发索取路径时只保留一份临时 PNG")
    } else {
        check(false, "encodePNG 不应失败")
    }

    // 4) 顶部暂存架严格贴顶触发校验：离顶边差 4pt 不触发，真正抵住顶边 (maxY / maxY - 1) 才触发
    let testScr = CGRect(x: 0, y: 0, width: 1512, height: 982)
    check(!ShelfTriggerGeometry.hitsTopCenterTrigger(point: CGPoint(x: 756, y: 978), screenFrame: testScr, isDragging: false),
          "离屏幕顶边还有 4pt 时不应提前误触暂存架")
    check(ShelfTriggerGeometry.hitsTopCenterTrigger(point: CGPoint(x: 756, y: 981), screenFrame: testScr, isDragging: false),
          "光标真正抵住屏幕最顶边 1px 边界时应正常命中暂存架")

    // 5) 窗口内两张内缩圆角卡片之间的空白缝隙防幽灵框校验（模拟设置窗灰底上的两张白卡片）
    let winW = 400, winH = 340
    if let wCtx = CGContext(data: nil, width: winW, height: winH, bitsPerComponent: 8, bytesPerRow: winW * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        wCtx.setFillColor(CGColor(srgbRed: 0.12, green: 0.14, blue: 0.18, alpha: 1.0)) // 暗色背景终端
        wCtx.fill(CGRect(x: 0, y: 0, width: winW, height: winH))
        let winBox = CGRect(x: 40, y: 20, width: 320, height: 300)
        wCtx.setFillColor(CGColor(srgbRed: 0.95, green: 0.96, blue: 0.98, alpha: 1.0)) // 浅灰设置窗
        wCtx.addPath(CGPath(roundedRect: winBox, cornerWidth: 14, cornerHeight: 14, transform: nil)); wCtx.fillPath()
        wCtx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        wCtx.addPath(CGPath(roundedRect: CGRect(x: 60, y: 60, width: 280, height: 80), cornerWidth: 10, cornerHeight: 10, transform: nil)); wCtx.fillPath()
        wCtx.addPath(CGPath(roundedRect: CGRect(x: 60, y: 180, width: 280, height: 80), cornerWidth: 10, cornerHeight: 10, transform: nil)); wCtx.fillPath()
        if let simImg = wCtx.makeImage() {
            let sampler = PixelSampler(cgImage: simImg)
            // 光标停在两张卡片中间的 40px 灰色缝隙（y = 180 flipped -> CG y = 160 -> flipped top-down y = 180）：不应拼出宽 320 高 40 的幽灵缝隙条！
            let gapRects = VisualDetector.detectVisualRects(at: CGPoint(x: 200, y: 180), within: CGRect(x: 0, y: 0, width: 400, height: 340), sampler: sampler, scale: 1.0)
            let hasFakeGap = gapRects.contains { abs($0.width - 320) <= 6 && $0.height < 60 }
            check(!hasFakeGap, "两张内缩卡片之间的窗口背景缝隙绝不应误拼成横跨窗口的假矩形: \(gapRects)")
            let hasWholeWin = gapRects.contains { abs($0.minX - 40) <= 3 && abs($0.width - 320) <= 6 && abs($0.height - 300) <= 6 }
            check(hasWholeWin, "在设置窗两卡片空白处应精准探测出整个设置窗口外框: \(gapRects)")
        }
    }

    // 6) estimatedCanvasSize 应与实际 stitch 输出尺寸完全一致（供拼图顶栏显示真实导出尺寸）
    if let actual = ImageCollageStitcher.stitch(images: [small, large], options: wide169Opts, maxRefSide: 2400),
       let est = ImageCollageStitcher.estimatedCanvasSize(images: [small, large], options: wide169Opts, maxRefSide: 2400) {
        check(est.width == actual.width && est.height == actual.height,
              "estimatedCanvasSize 应与真实导出尺寸一致，期望 \(actual.width)x\(actual.height)，实际 \(est.width)x\(est.height)")
    } else {
        check(false, "estimatedCanvasSize 不应返回 nil")
    }

    // 7) EXIF 方向自动校正与缩略图降采样校验
    let rawLandscape = boxImg(240, 120)
    let tmpJPG = FileManager.default.temporaryDirectory.appendingPathComponent("msnip-exif-test-\(UUID().uuidString).jpg")
    if let dest = CGImageDestinationCreateWithURL(tmpJPG as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(dest, rawLandscape, [kCGImagePropertyOrientation: 6] as CFDictionary)
        CGImageDestinationFinalize(dest)
        if let oriented = ImageOrientationLoader.loadOrientedCGImage(from: tmpJPG) {
            check(oriented.width == 120 && oriented.height == 240,
                  "EXIF Orientation=6 (顺时针90°) 横图应自动扶正为 120x240 竖图，实际: \(oriented.width)x\(oriented.height)")
        } else {
            check(false, "ImageOrientationLoader 应成功加载带 EXIF 旋转的图片")
        }
        try? FileManager.default.removeItem(at: tmpJPG)
    }
    let thumb = ImageOrientationLoader.makeThumbnailNSImage(from: boxImg(1200, 600), maxPixelSize: 240)
    check(thumb.size.width <= 121 && thumb.size.height <= 61, "240px 降采样 @2x 缩略图逻辑尺寸应 ≤ 120×60pt，实际: \(thumb.size)")

    // 8) 刘海屏 38pt 动态菜单栏关闭带校验
    check(ShelfTriggerGeometry.hitsTopBarDismissBand(point: CGPoint(x: 300, y: 946), screenFrame: testScr, menuBarHeight: 38.0),
          "刘海屏 38pt 菜单栏区域点击应命中顶栏关闭带")
    check(!ShelfTriggerGeometry.hitsTopBarDismissBand(point: CGPoint(x: 300, y: 940), screenFrame: testScr, menuBarHeight: 38.0),
          "刘海屏 38pt 菜单栏下方 42pt 处不应误判为顶栏点击")
}

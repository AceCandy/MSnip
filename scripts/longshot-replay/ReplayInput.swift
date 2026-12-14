import CoreGraphics
import Foundation
import ImageIO
import MSnipCore

struct ReplayError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

struct Meta: Decodable {
    struct Region: Decodable { let topPx, heightPx: Int }
    struct Viewport: Decodable { let w, h: Int }
    struct Frame: Decodable { let file: String; let scrollY: Double; let offsetPx: Int }
    let name, url, traj: String
    let dpr: Int
    let viewport: Viewport
    let region: Region
    let frames: [Frame]
    /// 页面最大滚动位置（CSS 像素）；旧素材没有记录
    let maxScrollY: Double?

    /// 第 index 帧和上一帧都停在页顶或页底，且之前从别处滚来：相当于用户还在往外滚、画面不再移动。
    /// 返回停住的是哪一端（true 为页底）
    func pushesPastEdge(at index: Int) -> Bool? {
        guard index > 0, frames[index].offsetPx == frames[index - 1].offsetPx else { return nil }
        let offset = frames[index].offsetPx
        guard frames[..<index].contains(where: { $0.offsetPx != offset }) else { return nil }
        if offset == 0 { return false }
        // 版面有小数像素时，最大 scrollTop 可能比 scrollHeight - clientHeight 少不到 1 个 CSS 像素
        if let maxScrollY, abs(offset - Int((maxScrollY * Double(dpr)).rounded())) <= dpr { return true }
        return nil
    }

    var rulerType: String? {
        guard let u = URL(string: url), u.isFileURL, u.lastPathComponent == "ruler.html",
              let fragment = u.fragment, ["plain", "effects"].contains(fragment) else { return nil }
        return fragment
    }

    func validate(name expectedName: String, trajectory: String) throws {
        guard name == expectedName, traj == trajectory else { throw ReplayError("meta 与素材目录不一致") }
        guard (1...8).contains(dpr), (1...32_768).contains(viewport.w), (1...32_768).contains(viewport.h),
              region.heightPx > 0, region.heightPx <= viewport.h * dpr, region.topPx >= 0,
              region.topPx <= viewport.h * dpr - region.heightPx else { throw ReplayError("无效视口、倍数或滚动区域") }
        guard !frames.isEmpty else { throw ReplayError("空轨迹") }
        if name.hasPrefix("ruler-"), rulerType == nil { throw ReplayError("刻度素材缺少刻度页身份") }
        for f in frames {
            guard !f.file.contains("/"), f.file.hasSuffix(".png"),
                  (0...Int(Int32.max)).contains(f.offsetPx), f.scrollY.isFinite,
                  (f.scrollY * Double(dpr)).rounded() == Double(f.offsetPx) else {
                throw ReplayError("帧文件名或滚动坐标无效（\(f.file)）")
            }
        }
    }

    /// 采集脚本每帧之前调用一次 scrollTo，目标不变即这一帧没有输入。每帧约 150–200 ms，
    /// App 里 1 秒的操作窗口约合 5 帧：本帧或前 4 帧滚动过就算正在操作。
    func userScrolling(at index: Int) -> Bool {
        // 自动滚动期间 App 一律视为正在操作（LongShotInputGate.setAutoScrolling）
        if traj == "auto" || traj == "tail" { return true }
        let window = ScrollInputActivity.window, framesPerSecond = 5.0
        let span = max(1, Int((window * framesPerSecond).rounded()))
        guard index > 0 else { return true }
        return (max(1, index - span + 1)...index).contains { frames[$0].offsetPx != frames[$0 - 1].offsetPx }
    }

    func image(_ frame: Frame, in dir: URL) throws -> CGImage {
        let image = try readImage(dir.appendingPathComponent(frame.file))
        guard image.width == viewport.w * dpr, image.height == viewport.h * dpr else {
            throw ReplayError("\(frame.file) 尺寸与 meta.viewport × dpr 不符")
        }
        return image
    }
}

struct ReplayCrop {
    let plan: ScrollCapturePlan
    /// 均以原始视口顶边为零点。offsetPx 是滚动区域顶边的页面位置。
    let feed, selection: Range<Int>
    let region: Range<Int>
    let selectionInFeed: Range<Int>?
    var movingFeed: Range<Int> { feed.clamped(to: region) }

    init(meta: Meta, mode: String) throws {
        let scale = CGFloat(meta.dpr), height = meta.region.heightPx
        region = meta.region.topPx..<(meta.region.topPx + height)
        // short-top / short-bottom 模仿贴着窗口上沿或下沿拖出的矮选区。上沿常有约 64 点高的吸顶导航栏，
        // 用户会从它下面框起，离上沿 72 点；下沿离 8 点
        let selectedHeight = mode == "full" ? height : min(height, 120 * meta.dpr), spare = height - selectedHeight
        let selectedTop: Int
        switch mode {
        case "full", "short": selectedTop = region.lowerBound + spare / 2
        case "short-top": selectedTop = region.lowerBound + min(72 * meta.dpr, spare)
        case "short-bottom": selectedTop = region.lowerBound + spare - min(8 * meta.dpr, spare)
        default: throw ReplayError("未知选区模式 \(mode)")
        }
        selection = selectedTop..<(selectedTop + selectedHeight)
        // CDP 保存整个窗口视口的像素。和应用一样用窗口作扩展边界，容器外的固定行不提供滚动位置证据。
        let bounds = CGRect(x: 0, y: 0, width: meta.viewport.w, height: meta.viewport.h)
        let rect = CGRect(x: 0, y: CGFloat(selectedTop) / scale, width: bounds.width, height: CGFloat(selectedHeight) / scale)
        plan = ScrollCapturePlan(selection: rect, within: bounds, scale: scale)
        let y = Int((plan.captureRect.minY * scale).rounded()), h = Int((plan.captureRect.height * scale).rounded())
        feed = y..<(y + h)
        selectionInFeed = plan.selection.count == h ? nil : plan.selection
        let relative = selectionInFeed ?? 0..<h
        guard feed.lowerBound >= 0, feed.upperBound <= meta.viewport.h * meta.dpr,
              relative.lowerBound + y == selection.lowerBound, relative.upperBound + y == selection.upperBound else {
            throw ReplayError("共享几何返回的采集区与 PNG 选区不一致")
        }
    }
}

private let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func readImage(_ url: URL) throws -> CGImage {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          CGImageSourceGetStatus(src) == .statusComplete,
          let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
          CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete else {
        throw ReplayError("读图失败 \(url.lastPathComponent)")
    }
    return img
}

/// 拷贝成与应用采集相同的独立 BGRA 位图。
func copyRows(_ img: CGImage, _ rows: Range<Int>) throws -> CGImage {
    guard rows.lowerBound >= 0, rows.upperBound <= img.height, !rows.isEmpty,
          let part = img.cropping(to: CGRect(x: 0, y: rows.lowerBound, width: img.width, height: rows.count)),
          let ctx = CGContext(data: nil, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    else { throw ReplayError("无法裁出完整采集区") }
    ctx.interpolationQuality = .none
    ctx.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
    guard let image = ctx.makeImage() else { throw ReplayError("无法生成采集帧") }
    return image
}

struct Raster {
    let w, h: Int
    let px: [UInt8]
    init(_ img: CGImage) throws {
        let w = img.width, h = img.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        try bytes.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ReplayError("无法转换为 sRGB RGBA8") }
            ctx.interpolationQuality = .none
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        self.init(w: w, h: h, px: bytes)
    }
    init(w: Int, h: Int, px: [UInt8]) { self.w = w; self.h = h; self.px = px }
}

/// golden 和命名的复核记录均排他创建，两个回放进程同时运行也不能覆盖原证据。
func saveNew(_ data: Data, at url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .withoutOverwriting)
}

func savePNG(_ img: CGImage, at url: URL, replaceDump: Bool = false) throws {
    let data = NSMutableData()
    guard let dst = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { throw ReplayError("无法创建 PNG") }
    CGImageDestinationAddImage(dst, img, nil)
    guard CGImageDestinationFinalize(dst) else { throw ReplayError("PNG 编码失败") }
    if replaceDump { try (data as Data).write(to: url, options: .atomic) }
    else { try saveNew(data as Data, at: url) }
}

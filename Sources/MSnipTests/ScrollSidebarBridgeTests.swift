import CoreGraphics
import Foundation
import MSnipCore

private struct BridgePage {
    enum Contents { case pageAnchored, sidebar, forwardOnly, replacedSidebar, periodicArticle, equalPanes }
    let width = 338, height = 288
    let mirrored: Bool, upward: Bool, contents: Contents
    let article = [0, 169, 315]

    func ink(_ x: Int, _ row: Int) -> UInt8 {
        var hash = UInt32(row + 1) &* 0x9e3779b9 ^ UInt32(x / 3 + 1) &* 0x85ebca6b
        hash = (hash ^ (hash >> 13)) &* 0xc2b2ae35
        return UInt8(hash >> 25)
    }

    func pixel(_ x: Int, _ y: Int, frame: Int) -> UInt8 {
        // 分区不采样最右的滚动条。围绕实际内容的中线镜像，两个方向使用同一幅正文。
        let col = mirrored ? 319 - x : x, row = upward ? height - 1 - y : y
        let boundary = contents == .equalPanes ? 160 : 200
        guard col >= 0, col < 320 else { return 243 }
        let world = row + article[frame]
        if col < boundary {
            if world < height {
                guard col < 140, world % 14 < 9 else { return 243 }
                if contents == .periodicArticle { return ink(col, world % 14) }
            }
            return ink(col, world)
        }
        if contents == .pageAnchored { return ink(col, world) }
        let shifts = contents == .forwardOnly ? [0, 125, 180] : [0, 125, 85]
        let list = row + shifts[frame]
        guard (126..<372).contains(list), list % 23 < 8 else { return 243 }
        // 中间帧包含两组条目。第一帧只见第一组，第三帧只见第二组，两个相邻匹配不能拼成三帧证据。
        if contents == .replacedSidebar && (frame == 0 && list >= 220 || frame == 2 && list < 220) { return 243 }
        return ink(col, list + 500)
    }

    func image(_ frame: Int) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 4, p = pixel(x, y, frame: frame)
                bytes[i] = p; bytes[i + 1] = p; bytes[i + 2] = p
            }
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
}

func testScrollSidebarBridge() {
    for contents: BridgePage.Contents in [.sidebar, .forwardOnly, .replacedSidebar, .periodicArticle, .equalPanes] {
        for mirrored in [false, true] {
            for upward in [false, true] {
                let page = BridgePage(mirrored: mirrored, upward: upward, contents: contents)
                let stitcher = BidirectionalScrollStitcher()
                let name = "\(contents) mirror=\(mirrored) up=\(upward)"
                _ = stitcher.ingest(frame: page.image(0))
                let pending = stitcher.ingest(frame: page.image(1))
                check(pending == .mismatchLostOverlap && stitcher.totalHeightPx == page.height, "\(name) 首步歧义须暂停")
                let step = stitcher.ingest(frame: page.image(2))
                let top = stitcher.renderPreview(crossPx: 32, longPx: 40)?.viewStartPx.map { $0 - stitcher.prependedLengthPx }
                if contents == .sidebar {
                    check(step == .appended(addedPx: 315, totalHeightPx: page.height + 315) && top == (upward ? -315 : 315),
                          "\(name) 应补写两个有重叠的步长，实际位置 \(String(describing: top))、\(step)")
                    let output = stitcher.finishAndRender().map(PixelSampler.init(cgImage:))
                    let correct = (0..<(page.height + 315)).allSatisfy { row in
                        let logical = upward ? row - 315 : row
                        guard let index = page.article.indices.first(where: {
                            let y = logical - (upward ? -page.article[$0] : page.article[$0])
                            return (0..<page.height).contains(y)
                        }) else { return false }
                        let y = logical - (upward ? -page.article[index] : page.article[index])
                        return [25, 77, 124].allSatisfy {
                            let x = mirrored ? 319 - $0 : $0
                            return output?.sampleRGB(px: x, py: row).0 == Int(page.pixel(x, y, frame: index))
                        }
                    }
                    check(correct, "\(name) 两条接缝前后的正文行都要保留")
                } else {
                    check(step == .mismatchLostOverlap && top == nil && stitcher.totalHeightPx == page.height,
                          "\(name) 缺少独立正文或三帧侧栏证据，实际位置 \(String(describing: top))、\(step)")
                }
            }
        }
    }
    let page = BridgePage(mirrored: false, upward: false, contents: .sidebar)
    let limit = page.height + 83
    let capped = BidirectionalScrollStitcher(maxOutputPixels: page.width * limit)
    _ = capped.ingest(frame: page.image(0)); _ = capped.ingest(frame: page.image(1))
    check(capped.ingest(frame: page.image(2)) == .reachedHeightLimit && capped.totalHeightPx == limit,
          "暂存帧补写碰到像素上限时就停在该端点")
}

/// 同一套正文位移。目录随页时可核对整张图；独立换向时，正文位置本身不能授权补画目录。
func testScrollSidebarExposure() {
    for mirrored in [false, true] {
        for contents: BridgePage.Contents in [.pageAnchored, .sidebar] {
            let page = BridgePage(mirrored: mirrored, upward: false, contents: contents)
            let session = ScrollContextStitcher()
            let frames = page.article.indices.map { page.image($0) }
            let steps = frames.map { session.ingest(frame: $0) }
            let expected = contents == .pageAnchored ? page.height + page.article.last! : page.height
            if contents == .sidebar {
                check(steps[1] == .mismatchLostOverlap && steps[2] == .mismatchLostOverlap && !session.canUndoAppend,
                      "侧栏反向且没有去重后的同页曝光时应保留已确认端点")
            }
            guard let image = session.finishAndRender(), image.height == expected else {
                check(false, "侧栏 \(contents) 输出应为 \(expected) 行"); continue
            }
            let actual = EffectRaster(image), originals = frames.map(EffectRaster.init)
            let exact = (0..<expected).allSatisfy { y in
                let i = page.article.indices.first { (page.article[$0]..<(page.article[$0] + page.height)).contains(y) }!
                let dst = actual.i(0, y), src = originals[i].i(0, y - page.article[i]), bytes = page.width * 4
                return actual.px[dst..<(dst+bytes)].elementsEqual(originals[i].px[src..<(src+bytes)])
            }
            check(exact, "侧栏 \(contents) mirror=\(mirrored) 的整幅 RGBA 应与页面自然曝光一致")
        }
    }
}

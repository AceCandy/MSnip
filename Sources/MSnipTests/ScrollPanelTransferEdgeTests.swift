import CoreGraphics
import MSnipCore

/// 目录后来才出现在已知页面的另一端。早先的一条横线与后来的留白碰巧同色，不能把目录搬去横线上方。
func testScrollPanelTransferEdge() {
    let w = 384, h = 240, rail = 258, actualTop = 481, paper = CGColor(gray: 1, alpha: 1)
    var page = EffectRaster(width: w, height: 1060, background: paper)
    for y in 0..<page.height {
        for x in 12..<231 {
            let ink = UInt8((y * 47 + x / 7 * 19 + y / 9 * 23) % 170 + 25)
            page.set(x, y, ink, ink, ink)
        }
    }
    var menu = EffectRaster(width: w - rail, height: h, background: paper)
    for i in 0..<8 {
        let y = 53 + 21 * i
        menu.fill(6, y, 72 - 3 * i, 3, 40, 55, 67)
        menu.fill(14 + 3 * i, y + 5, 55 - 2 * i, 2, 80, 72, 30)
    }
    func frame(_ top: Int, panelAt offset: Int?) -> CGImage {
        var pixels = page.slice(top, h)
        if let offset {
            for y in offset..<h {
                let dst = pixels.i(rail, y), src = menu.i(0, y - offset), bytes = menu.width * 4
                pixels.px.replaceSubrange(dst..<(dst + bytes), with: menu.px[src..<(src + bytes)])
            }
        } else {
            // 最下面的深色横线有上边缘，锚点对应的位置却是完全均匀的白底。
            pixels.fill(rail, h - 9, w - rail, 2, 36, 53, 79)
        }
        return pixels.image()
    }
    for initial: Int? in [nil, 43, 0] {
        let stitcher = BidirectionalScrollStitcher()
        // 中间经过无目录的一段，首帧中的细线不应把后来的目录拉到错误的页面位置。
        for top in [0, 135, 268, 400, actualTop, actualTop + 31, actualTop + 65] {
            let picture: CGImage
            if top == 0 { picture = frame(top, panelAt: initial) }
            else if top < actualTop { picture = page.slice(top, h).image() }
            else { picture = frame(top, panelAt: 0) }
            _ = stitcher.ingest(frame: picture)
        }
        guard let image = stitcher.finishAndRender(), image.width == w, image.height == actualTop + 65 + h else {
            check(false, "右栏锚点测例须收齐所有正文")
            continue
        }
        let output = EffectRaster(image), firstItem = (initial ?? actualTop) + 53
        let matchesItem = (0..<8).allSatisfy { dy in
            let src = menu.i(0, 53 + dy), dst = output.i(rail, firstItem + dy)
            return output.px[dst..<(dst + menu.width * 4)].elementsEqual(menu.px[src..<(src + menu.width * 4)])
        }
        check(matchesItem, "右栏第一个条目应完整出现在页面第 \(firstItem) 行")
        if initial == nil {
            let clean = (240..<actualTop).allSatisfy { row in
                let start = output.i(rail, row)
                return output.px[start..<(start + menu.width * 4)].allSatisfy { $0 == 255 }
            }
            check(clean, "首帧深色横线不能在后来的一段空白里引出目录副本")
        }
    }
}

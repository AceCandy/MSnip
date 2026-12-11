import CoreGraphics
import Foundation
import MSnipCore

/// 每帧按页面坐标画正文，按视口坐标画底色和侧栏。测试只从公开预览读取定位，
/// 能区分「输出还没变长」与「已经错误地锁定了某个旧位置」。
private struct TrackerViewport {
    let width = 216, height: Int
    init(height: Int = 144) { self.height = height }

    func frame(at top: Int, _ pixel: (Int, Int, Int) -> UInt8) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let color = pixel(x, y, top + y), i = (y * width + x) * 4
                bytes[i] = color; bytes[i + 1] = color; bytes[i + 2] = color
            }
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    /// 相邻两行物理像素相同。窄列中每两行的图案来自页内行号，其他列留白。
    func narrowMarks(_ x: Int, _ pageY: Int) -> Bool {
        guard (67..<95).contains(x) else { return false }
        var bits = UInt32(pageY / 2 + 1) &* 0x9e3779b9
        bits = (bits ^ (bits >> 16)) &* 0x85ebca6b
        return (bits >> ((x - 67) / 2)) & 1 == 1
    }

    func sidebar(_ x: Int, _ y: Int) -> UInt8 {
        UInt8((x &* 37 ^ y &* 13 ^ (y >> 2)) & 127)
    }
}

private func trackerTop(_ stitcher: BidirectionalScrollStitcher) -> Int? {
    stitcher.renderPreview(crossPx: 32, longPx: 36)?.viewStartPx.map { $0 - stitcher.prependedLengthPx }
}

func testScrollViewTrackerEvidence() {
    let vp = TrackerViewport()
    let ruler = BidirectionalScrollStitcher()
    // 宽大的静止目录旁，唯一随页滚的窄列也能定准奇偶相位，透明底色随视口改变。
    let steps = [230, 170, 98, 25, 0, 77, 142, 239, 310, 398]
    for offset in steps {
        let image = vp.frame(at: offset) { x, y, pageY in
            if x < 54 { return vp.sidebar(x, y) }
            let wallpaper = UInt8(170 + (y * 3 + x / 4) % 63)
            return vp.narrowMarks(x, pageY) ? wallpaper / 5 : wallpaper
        }
        _ = ruler.ingest(frame: image)
        check(trackerTop(ruler) == offset - steps[0], "透明底色上的窄列快滚、折返后应有实测位置，页面行 \(offset)")
    }

    // 目录里大量独一无二的地标全在原地，正文全由同一行距重复。两张断点外的帧彼此有关联也不能续接。
    let periodic = BidirectionalScrollStitcher()
    func list(_ offset: Int) -> CGImage {
        vp.frame(at: offset) { x, y, pageY in
            if x < 65 { return vp.sidebar(x, y) }
            if pageY < 260, vp.narrowMarks(x, pageY) { return 25 }
            return pageY % 11 < 3 && (x / 7) % 3 == 0 ? 54 : 230
        }
    }
    for offset in [0, 64, 127] { _ = periodic.ingest(frame: list(offset)) }
    let height = periodic.totalHeightPx
    for offset in [551, 606, 621] {
        let r = periodic.ingest(frame: list(offset))
        check(r == .mismatchLostOverlap && trackerTop(periodic) == nil && periodic.totalHeightPx == height,
              "固定目录和周期列表不能掩盖跨屏断点，页面行 \(offset)")
    }
    _ = periodic.ingest(frame: list(85))
    check(trackerTop(periodic) == 85, "折返看到断点前的真实文字时应重新锁定")

    // 初始视口含很宽的固定目录。断点后另一段周期列表恰好完全同相；只有目录提供零位移地标。
    // 对照组在原列表里画上独特的正文，折返到同一张图时应能凭它重新定位。
    for hasText in [false, true] {
        let returnToList = BidirectionalScrollStitcher()
        func section(_ offset: Int, disconnected: Bool) -> CGImage {
            vp.frame(at: offset) { x, y, row in
                if x < 101 { return vp.sidebar(x, y) }
                if disconnected { return UInt8(30 + ((x / 3 + (row / 11) * 23) & 127)) }
                if hasText { return vp.sidebar(x, row) ^ UInt8((row * row >> 4) & 255) }
                return row % 11 < 4 && x % 13 < 8 ? 45 : 240
            }
        }
        _ = returnToList.ingest(frame: section(0, disconnected: false))
        let gap = returnToList.ingest(frame: section(400, disconnected: true))
        check(gap == .mismatchLostOverlap, "跨屏到另一段时应失步")
        _ = returnToList.ingest(frame: section(hasText ? 0 : 550, disconnected: false))
        check(trackerTop(returnToList) == (hasText ? 0 : nil), "失步后回到相同采样须有能与固定目录区分的正文")
    }

    // 两块正文各以不同的位移走。两边都有完整、唯一的纹理，单凭票数或上一步惯性不能择一写入。
    let split = BidirectionalScrollStitcher()
    for (left, right) in [(0, 0), (24, 24), (60, 78)] {
        let result = split.ingest(frame: vp.frame(at: left) { x, y, _ in
            let row = y + (x < vp.width / 2 ? left : right)
            return vp.sidebar(x, row) ^ UInt8((row * row >> 5) & 255)
        })
        if left == 60 {
            check(result == .mismatchLostOverlap && split.totalHeightPx == vp.height + 24 && trackerTop(split) == nil,
                  "正文里相互矛盾的两组位移应保持失步")
        }
    }

    // 正文上方一列是稀疏图标，下方大图取另一个位移。上面文字的有墨行和空行都与大图矛盾。
    let stacked = BidirectionalScrollStitcher()
    func sections(caption: Int, graphic: Int) -> CGImage {
        vp.frame(at: 0) { x, y, _ in
            let a = y + caption, b = y + graphic
            if (28..<45).contains(x), (30..<70).contains(a), a % 11 < 4 {
                return vp.sidebar(x, a)
            }
            if b >= 97 { return vp.sidebar(x, b) ^ UInt8((b * b >> 5) & 255) }
            return 248
        }
    }
    _ = stacked.ingest(frame: sections(caption: 0, graphic: 0))
    let mixed = stacked.ingest(frame: sections(caption: 9, graphic: 26))
    check(mixed == .mismatchLostOverlap && trackerTop(stacked) == nil && stacked.totalHeightPx == vp.height,
          "窄列与下方大图各按不同位移移动时，不能靠大图的票数写入")

    testVerticalEdgeEvidence()
    testOldAnchorAtMovingEdge()
}

/// 一条横栏和正文滚了不同的距离。把同一横栏移到正文中部，或翻到视口底端，区分证据的位置与滚动方向。
private func testVerticalEdgeEvidence() {
    let vp = TrackerViewport(height: 320), bodyShift = 96, barShift = 48
    func frame(scrolled: Bool, mirrored: Bool, bar: Range<Int>, dense: Bool) -> CGImage {
        vp.frame(at: 0) { x, viewY, _ in
            let y = mirrored ? vp.height - 1 - viewY : viewY
            let barY = y - (scrolled ? 0 : barShift)
            if bar.contains(barY) {
                let row = barY - bar.lowerBound
                if dense { return x < 42 || x >= 166 ? vp.sidebar(x + 71, row) : 248 }
                return row % 9 < 5 ? vp.sidebar(x + 71, row) : 248
            }
            let pageY = y + (scrolled ? bodyShift : 0)
            if pageY >= bar.lowerBound + bodyShift && (dense || pageY % 13 < 8) {
                return vp.sidebar(x, pageY) ^ UInt8((pageY * pageY >> 5) & 255)
            }
            return 248
        }
    }
    // 图像的每行都有笔画，要按具体笔画核对两个位移，单看墨行和空行无法区分。
    for (bar, inBody, dense) in [(3..<36, false, false), (70..<134, true, false), (70..<134, true, true)] {
        for mirrored in [false, true] {
            let a = frame(scrolled: false, mirrored: mirrored, bar: bar, dense: dense)
            let b = frame(scrolled: true, mirrored: mirrored, bar: bar, dense: dense)
            for reverse in [false, true] {
                let s = BidirectionalScrollStitcher()
                _ = s.ingest(frame: reverse ? b : a)
                let step = s.ingest(frame: reverse ? a : b)
                let dy = mirrored == reverse ? bodyShift : -bodyShift
                if inBody {
                    check(step == .mismatchLostOverlap && trackerTop(s) == nil && s.totalHeightPx == vp.height,
                          "两个正文区各自移动应失步，连续笔画 \(dense)，底端 \(mirrored)，倒放 \(reverse)")
                } else {
                    check(trackerTop(s) == dy && s.totalHeightPx == vp.height + abs(dy),
                          "边缘窄栏不能否决中央正文的实测位移 \(dy)，底端 \(mirrored)，倒放 \(reverse)")
                }
            }
        }
    }
}

/// 旧帧只看得到卡片。到达端点时正文露出，下一步卡片与正文走了不同的距离。
private func testOldAnchorAtMovingEdge() {
    let vp = TrackerViewport(height: 320)
    for mirrored in [false, true] {
        func frame(page: Int, card: Int) -> CGImage {
            vp.frame(at: 0) { x, viewY, _ in
                let y = mirrored ? vp.height - 1 - viewY : viewY
                let cardY = y + card, pageY = y + page
                if (4..<232).contains(cardY), (5..<211).contains(x) {
                    return vp.sidebar(x, cardY) ^ UInt8(truncatingIfNeeded: cardY * cardY >> 4)
                }
                if pageY >= vp.height + 4, pageY % 17 < 10, (12..<203).contains(x) {
                    return vp.sidebar(x + 19, pageY) ^ UInt8(truncatingIfNeeded: pageY * pageY >> 5)
                }
                return 248
            }
        }
        let s = BidirectionalScrollStitcher(), sign = mirrored ? -1 : 1
        _ = s.ingest(frame: frame(page: 0, card: 0))
        _ = s.ingest(frame: frame(page: 72, card: 72))
        check(trackerTop(s) == sign * 72, "正文和卡片同步时应定位到写入端")
        // 旧帧与卡片仍可精确对齐到 152，正文的实际位置是 104。
        let disputed = s.ingest(frame: frame(page: 104, card: 152))
        check(disputed == .mismatchLostOverlap && trackerTop(s) == nil && s.totalHeightPx == vp.height + 72,
              "旧帧命中卡片时，端点里两种实测位移应阻止扩展，向上 \(mirrored)")
        _ = s.ingest(frame: frame(page: 128, card: 128))
        check(trackerTop(s) == sign * 128 && s.totalHeightPx == vp.height + 128,
              "正文与卡片重新对齐后应从原端点续接，向上 \(mirrored)")
    }
}

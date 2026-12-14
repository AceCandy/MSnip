import CoreGraphics
import MSnipCore

/// 两段图文由页面坐标绘制。下面两行标题可以分别改变颜色和纵向位置。
/// 反例保持相同图案和留白，只改变哪些部分在动。
private func paragraphFrame(shifts: [Int], fading: Bool, reverse: Bool) -> EffectRaster {
    let w = 320, h = 400
    var image = EffectRaster(width: w, height: h, background: CGColor(gray: 1, alpha: 1))
    let bounds = [(9..<277, 90..<117), (208..<302, 159..<178), (28..<180, 279..<301), (43..<274, 329..<365)]
    for (i, box) in bounds.enumerated() {
        for (line, row) in box.1.enumerated() {
            let py = row - shifts[i], y = reverse ? h - 1 - py : py
            guard (0..<h).contains(y) else { continue }
            for x in box.0 {
                var key = UInt32(line * 151 + x / 5 * 73 + 19 * i)
                key = (key ^ (key >> 7)) &* 0x85ebca6b
                guard (key >> 24) & 3 != 0 else { continue }
                let ink = UInt8(20 + (key >> 25) % 140)
                let tone = fading && i >= 2 ? 200 + ink / 6 : ink
                image.set(x, y, tone, tone, tone)
            }
        }
    }
    return image
}

/// 两行窄正文与横向播放的图条。滚动只改变页面坐标，播放只改变图条内的横坐标。
private func testHorizontalMotion() {
    let h = 480, step = 76, edge = 24
    for reverse in [false, true] {
        func panel(text: Int, banner: Int, phase: Int, fixed: Bool = false) -> EffectRaster {
            var raster = EffectRaster(width: 512, height: h, background: CGColor(gray: 1, alpha: 1))
            for (i, rows) in [130..<153, 212..<230, 335..<392, 237..<254].enumerated() where i != 3 || fixed {
                for row in rows {
                    let y = row - (i == 2 ? banner : i == 3 ? min(text, edge) : text)
                    for x in 16..<(i == 2 ? 480 : 137) {
                        let u = i == 2 ? x + phase : x
                        let key = UInt32(row * 151 + u / 4 * 73)
                        let ink = (key ^ (key >> 7)) &* 0x85ebca6b
                        if (ink >> 24) & 3 == 0 || u % 74 < 11 { continue }
                        let tone = UInt8(20 + (ink >> 25))
                        raster.set(x, reverse ? h - 1 - y : y, tone, tone, tone)
                    }
                }
            }
            return raster
        }
        let first = panel(text: 0, banner: 0, phase: 0)
        let second = panel(text: edge, banner: edge, phase: 0)
        for (text, bar, phase) in [(step, step, 37), (step, step, -13), (0, 0, 37),
                                   (0, step, 37), (step, 0, 37), (step, step + 3, 37), (step, step + 1, 37), (0, 4, 0), (4, 4, 0)] {
            let s = BidirectionalScrollStitcher()
            _ = s.ingest(frame: first.image())
            _ = s.ingest(frame: second.image())
            let third = panel(text: edge + text, banner: edge + bar, phase: phase)
            let name = "横向动画 \(phase) 正文 \(text) 图条 \(bar) 反向 \(reverse)"
            let joins = text == bar && text != 0
            let total = h + edge + (joins ? text : 0)
            let result = s.ingest(frame: third.image())
            guard let image = s.finishAndRender() else { check(false, "\(name) 缺少结果"); continue }
            check(image.height == total, "\(name) 期望 \(total)，实得 \(image.height) \(result)")
            let input = [(0, first), (edge, second)] + (joins ? [(edge + text, third)] : [])
            let exposures = input.map { (reverse ? total - h - $0.0 : $0.0, $0.1) }
            check(firstUnwitnessedRow(EffectRaster(image), exposures: exposures) == nil, "\(name) 原图行不应错位")
        }
        let s = BidirectionalScrollStitcher()
        _ = s.ingest(frame: panel(text: 0, banner: 0, phase: 0, fixed: true).image())
        _ = s.ingest(frame: panel(text: edge, banner: edge, phase: 0, fixed: true).image())
        _ = s.ingest(frame: panel(text: edge + step, banner: edge + step, phase: 37, fixed: true).image())
        check(s.totalHeightPx == h + edge, "两处动效之间有原地文字，不能把页面延长，反向 \(reverse)")
    }
}

/// 浮窗只占一角，浮窗上方仍在滚动。先小步定位，再一次跨过整个选区。
private func testCornerPanel() {
    let w = 512, h = 640, travel = 405, panelX = 310
    var page = EffectRaster(width: w, height: h + travel, background: CGColor(gray: 1, alpha: 1))
    for y in 156..<page.height {
        for x in 10..<(y < 330 ? 372 : 284) {
            let key = UInt32(y * 433 + x / 5) &* 0x9e3779b9
            let c = UInt8(truncatingIfNeeded: (key >> 16) ^ key)
            page.set(x, y, c, c &* 67, c &* 53)
        }
    }
    for reverse in [false, true] {
        func orient(_ img: CGImage) -> CGImage {
            reverse ? ImageTransform.rotateClockwise90(ImageTransform.rotateClockwise90(img)!)! : img
        }
        let selection = 488..<596
        let s = ScrollContextStitcher()
        s.setSelection(rows: reverse ? (h - selection.upperBound)..<(h - selection.lowerBound) : selection)
        for offset in [0, 31, 68, 101, travel] {
            var frame = page.slice(offset, h)
            for y in 340..<h {
                let shade = UInt8(8 + (y * 173) % 121)
                frame.fill(panelX, y, w - panelX - 5, 1, shade, shade, shade)
            }
            _ = s.ingest(frame: orient(frame.image()))
        }
        let expected = page.slice(selection.lowerBound, selection.count + travel)
        let result = s.finishAndRender().map { EffectRaster(orient($0)) }
        check(result?.matches(expected, columns: 0..<panelX) == true,
              "固定浮窗不应截断下方选区的正文，反向 \(reverse)，实得高度 \(result?.height ?? 0)")
    }
}

/// 选区遇到一段加载画面，恢复后首步就滚过整个窄框。只允许接回原来那一页。
private func testAnimatedStart() {
    let h = 800, selection = 340..<460, step = 168
    func content(_ seed: Int) -> EffectRaster {
        var page = EffectRaster(width: 320, height: h * 2 + 240, background: CGColor(gray: 1, alpha: 1))
        for y in 0..<page.height {
            for x in 0..<page.width {
                var k = UInt32(y * 131 + x / 6) ^ UInt32(seed * 65537)
                k = (k ^ (k >> 7)) &* 0x85ebca6b
                let c = UInt8(truncatingIfNeeded: k >> 18)
                page.set(x, y, c, c &* 7, c &* 13)
            }
        }
        return page
    }
    let page = content(1)
    let window = CGRect(x: 0, y: 0, width: 320, height: h)
    let box = CGRect(x: 0, y: selection.lowerBound, width: 320, height: selection.count)
    let plan = ScrollCapturePlan(selection: box, within: window, scale: 1)
    // 第一跳只和完整窗口两端有重叠。重试时一旦扔掉当前帧，后两步就无法接回原点。
    let fast = ScrollContextStitcher(capture: plan)
    for y in [0, 729, 809, 903, 991] { _ = fast.ingest(frame: page.slice(y, h).image()) }
    check(equalPixels(fast.finishAndRender(), page.slice(selection.lowerBound, selection.count + 991).image()),
          "起步快滚必须保留重新定位用的第一跳")

    // 选区起初被加载动画遮住，两侧正文始终在滚。动画结束后，选区两边仍有动效，
    // 直接把定位带缩到中间一小段会丢掉最初的位移。另测局部动画和两个不同步的面板。
    let cover = content(7), loading = content(9).slice(0, h)
    for relativeStep in [40, 0, 24] {
        let session = ScrollContextStitcher(capture: plan)
        for (i, top) in [0, 0, 40, 80, 120, 160, 200].enumerated() {
            var frame = page.slice(top, h)
            if i == 1 { frame = loading }
            else {
                let source = i < 3 ? (i == 0 ? cover.slice(0, h) : content(8).slice(0, h)) : page.slice(top * relativeStep / 40, h)
                for y in 270..<530 {
                    let span = frame.i(8, y)..<frame.i(frame.width, y)
                    frame.px.replaceSubrange(span, with: source.px[span])
                }
                for y in [277, 498] { frame.fill(8, y, 312, 16, UInt8(i * 20), 25, 67) }
            }
            _ = session.ingest(frame: frame.image())
        }
        if relativeStep == 40 {
            let result = session.finishAndRender().map(EffectRaster.init)
            let expected = page.slice(selection.lowerBound, selection.count + 200)
            check(result?.matches(expected, columns: 0..<8) == true,
                  "加载期间选区受遮挡，恢复后须核准此前位移，实得 \(result?.height ?? 0)")
        } else {
            check(session.totalHeightPx == selection.count, "框外移动不能带动刚加载的独立面板，选区步长 \(relativeStep)")
        }
    }
    // 最后一跳只在原始窗口的两端重叠。有无加载动画，前两步都须核准同一滚动范围。
    let expected = page.slice(selection.lowerBound, selection.count + 784)
    for loadingFrames in [0, 1, 8] {
        for reverse in [false, true] {
            let capture = ScrollContextStitcher(capture: plan)
            let start = reverse ? 784 : 0
            _ = capture.ingest(frame: page.slice(start, h).image())
            for i in 0..<loadingFrames { _ = capture.ingest(frame: content(10 + i).slice(0, h).image()) }
            for y in [0, 28, 55, 784] { _ = capture.ingest(frame: page.slice(abs(start - y), h).image()) }
            check(equalPixels(capture.finishAndRender(), expected.image()),
                  "同窗两端应能核对快滚，加载帧数 \(loadingFrames)，反向 \(reverse)")
        }
    }
    for reverse in [false, true] {
        let start = reverse ? step * 2 : 0
        let s = ScrollContextStitcher()
        s.setSelection(rows: selection)
        _ = s.ingest(frame: page.slice(start, h).image())
        for i in 10..<18 { _ = s.ingest(frame: content(i).slice(start, h).image()) }
        check(s.totalHeightPx == selection.count, "加载动画不能接长首帧")
        _ = s.ingest(frame: page.slice(start, h).image())
        _ = s.ingest(frame: page.slice(step, h).image())
        _ = s.ingest(frame: page.slice(2 * step - start, h).image())
        let expected = page.slice(selection.lowerBound, selection.count + 2 * step)
        check(equalPixels(s.finishAndRender(), expected.image()), "加载消失后须保留首帧，接回同页正文，向上 \(reverse)")
    }
}

/// 首屏的图片从纯色占位框变成复杂纹理。只有正文与各处图框一起移动时才能接长。
private func testPlaceholderTransition() {
    let w = 640, h = 560, step = 64
    func frame(_ text: Int, _ boxes: Int, loaded: Bool) -> EffectRaster {
        var img = EffectRaster(width: w, height: h, background: CGColor(gray: 1, alpha: 1)) { ctx in
            for i in 0..<4 {
                effectTextLine(ctx, x: 200, y: 240 + 18 * i - text, chars: 26, seed: 83 + i, color: CGColor(gray: 0.12, alpha: 1))
            }
        }
        for (j, start) in [92, 355].enumerated() {
            for i in 0..<4 {
                let left = 11 + 160 * i, top = start + i * (j + 3) - boxes
                for y in top..<(top + 119 + 3 * i) {
                    for x in left..<(left + 138) {
                        let k = UInt32(y * 131 + x / 5) &* 0x85ebca6b
                        let c: UInt8 = loaded ? UInt8(truncatingIfNeeded: k >> 18) : 212
                        img.set(x, y, c, c, c)
                    }
                }
            }
        }
        return img
    }
    let initial = frame(0, 0, loaded: false)
    for reverse in [false, true] {
        func orient(_ image: CGImage) -> CGImage {
            reverse ? ImageTransform.rotateClockwise90(ImageTransform.rotateClockwise90(image)!)! : image
        }
        for shift in [0, step - 4, step] {
            let s = BidirectionalScrollStitcher()
            _ = s.ingest(frame: orient(initial.image()))
            let moved = frame(step, shift, loaded: true)
            _ = s.ingest(frame: orient(moved.image()))
            if shift == step {
                check(s.totalHeightPx == h + step, "图片加载时各处边界都随正文移动，反向 \(reverse)")
            } else {
                check(!s.canUndoAppend, "只移动标题或图框时不能认定整页移动，图框 \(shift)，反向 \(reverse)")
            }
        }
    }
}

/// 照片和标题一起滚，照片多走了一小段，停住后才回到正文位置。
/// 照片边缘不能替自己的纹理作证，回看缓存也不能把动画越过的几行补到末尾。
private func testSettlingPhoto(compact: Bool) {
    let w = 448, h = 580, target = 120
    var page = EffectRaster(width: w, height: h + target, background: CGColor(gray: 1, alpha: 1))
    page.fill(20, 346, w - 40, 124, 211, 225, 232)
    let title = compact ? (190..<208, 22..<132) : (190..<218, 22..<196)
    let picture = compact ? 146..<190 : 26..<70
    for (rows, columns) in [title, (370..<446, picture)] {
        for y in rows {
            for x in columns {
                let key = UInt32(y * 3557 + x / 4 * 97) &* 0x85ebca6b
                guard (key >> 24) & 3 != 0 else { continue }
                let shade = UInt8(20 + (key >> 25))
                page.set(x, y, shade, shade, shade)
            }
        }
    }
    for reverse in [false, true] {
        func orient(_ image: CGImage) -> CGImage {
            reverse ? ImageTransform.rotateClockwise90(ImageTransform.rotateClockwise90(image)!)! : image
        }
        for extra in compact ? [1, 24, -12] : [4, 12, -4] {
            let s = ScrollContextStitcher()
            for pos in [0, 24] { _ = s.ingest(frame: orient(page.slice(pos, h).image())) }
            var entering = page.slice(target, h)
            let start = entering.i(0, 200), end = entering.i(0, 400)
            let offset = (target + extra) * w * 4
            entering.px.replaceSubrange(start..<end, with: page.px[(start + offset)..<(end + offset)])
            _ = s.ingest(frame: orient(entering.image()))
            let position = reverse ? -target : target
            check(s.positionPx == nil || s.positionPx == position, "图片偏移 \(extra) 行不能移动正文坐标，反向 \(reverse)")
            _ = s.ingest(frame: orient(page.slice(target, h).image()))
            check(s.positionPx == position, "图片停稳后应恢复正文坐标，反向 \(reverse)")
            check(s.finishAndRender().map { EffectRaster(orient($0)).px } == page.px,
                  "图片回弹后导出不得多出动画中的条带，偏移 \(extra)，反向 \(reverse)")
        }
    }
}

func testScrollForegroundLayout() {
    testSettlingPhoto(compact: false)
    testSettlingPhoto(compact: true)
    testPlaceholderTransition()
    testAnimatedStart()
    testHorizontalMotion()
    testCornerPanel()
    let firstTop = 0, edge = 21, step = 48
    for reverse in [false, true] {
        let sign = reverse ? -1 : 1
        let start = paragraphFrame(shifts: Array(repeating: firstTop, count: 4), fading: true, reverse: reverse)
        let middle = paragraphFrame(shifts: Array(repeating: edge, count: 4), fading: true, reverse: reverse)
        let history = BidirectionalScrollStitcher()
        _ = history.ingest(frame: start.image()); _ = history.ingest(frame: middle.image())
        let previous = history.finishAndRender()
        for (name, deltas, shouldJoin) in [
            ("两段正文与两处入场标题", [step, step, step - 3, step + 5], true),
            ("上半部演示滚动，下面两段保持原样", [step, step, 0, 0], false),
            ("只有下面两行标题在动", [0, 0, step - 3, step + 5], false),
            ("上半部演示滚动，下面两行各自淡入", [step, step, -3, 5], false),
            ("局部动效和原地的说明", [step, step, step - 3, 0], false)
        ] {
            let next = paragraphFrame(shifts: deltas.map { edge + $0 }, fading: deltas[2] == 0 && deltas[3] == 0, reverse: reverse)
            let s = BidirectionalScrollStitcher()
            _ = s.ingest(frame: start.image())
            let edgeResult = s.ingest(frame: middle.image())
            check(edgeResult == .appended(addedPx: edge, totalHeightPx: start.height + edge), "\(name)预备帧应先锁定实际写入端")
            let result = s.ingest(frame: next.image())
            let preview = s.renderPreview(crossPx: 32, longPx: 36)
            let last = preview?.viewStartPx.map { $0 - s.prependedLengthPx }
            let oldH = start.height + edge
            let expected: ScrollStitchStepResult = shouldJoin ? .appended(addedPx: step, totalHeightPx: oldH + step) : .mismatchLostOverlap
            check(result == expected, "\(name)方向 \(sign) 应为 \(expected)，实得 \(result)")
            check(last == (shouldJoin ? sign * (edge + step) : nil), "\(name)预览只显示已核准的坐标")
            guard let output = s.finishAndRender() else { check(false, "\(name)缺少输出"); continue }
            if shouldJoin {
                let origin = reverse ? -(edge + step) : 0
                let inputs = [(-origin, start), (sign * edge - origin, middle), (sign * (edge + step) - origin, next)]
                check(firstUnwitnessedRow(EffectRaster(output), exposures: inputs) == nil, "\(name)导出的每一整行都要有同坐标原帧")
            } else {
                check(equalPixels(output, previous), "\(name)暂停后保留的画布应与动效前逐像素相同")
            }
        }
    }
}

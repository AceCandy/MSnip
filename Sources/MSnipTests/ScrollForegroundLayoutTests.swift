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

func testScrollForegroundLayout() {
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
            let expected: ScrollStitcher.StepResult = shouldJoin ? .appended(addedPx: step, totalHeightPx: oldH + step) : .mismatchLostOverlap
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

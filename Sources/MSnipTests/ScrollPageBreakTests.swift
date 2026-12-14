import CoreGraphics
import Foundation
import MSnipCore

func testScrollPageBreaks() {
    testStationaryInkAtBreak()
    testListBridge()
    testSplitRecoveryAndLimits()
    testDisconnectedPages()
    testConsecutiveGaps()
    testGapsOnBothEnds()
    testTransientChangesBetweenSteps()
    testTwoHoverChangesAtBreak()
    testFinishAtFirstOverlap()
    testReturnAtFirstOverlap()
    testThinBridgePixels()
    testBothOuterEdges()
    testConflictingThinOverlap()
    testFixedCornerAtBreak()
    testRevisitBetweenGaps()
    testRevisitAfterEviction()
    testAmbiguousRevisit()
    testSharedLabelAcrossGaps()
    testEdgeAfterGaps()
    testBarsBetweenGaps()
    testWideGap()
    testHighResolutionGap()
}

/// 一张 4K 画面连同行特征和地标超过 32 MiB。跨屏后仍须能核准新段，重复帧不能算第二步。
private func testHighResolutionGap() {
    let w = 3840, h = 2160
    func frame(_ top: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: ColorSpaces.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h + top))
        ctx.scaleBy(x: 2, y: -2)
        let ink = CGColor(gray: 0.12, alpha: 1)
        for i in (top / 36)...((top + h) / 36) {
            effectTextLine(ctx, x: 10 + (i * 13) % 40, y: i * 18 + 3, chars: 202 - i * 7 % 19, seed: i + 5200, color: ink)
        }
        return ctx.makeImage()!
    }
    for up in [false, true] {
        autoreleasepool {
            let s = ScrollContextStitcher()
            func send(_ pos: Int) {
                weak var borrowed: CGImage?
                autoreleasepool {
                    let image = frame(up ? 5040 - pos : pos)
                    borrowed = image
                    _ = s.ingest(frame: image)
                }
                check(borrowed == nil, "4K 分段不能占住采集帧，向上 \(up)，位置 \(pos)")
            }
            for pos in [0, 480, 960, 3600, 4080, 4080] { send(pos) }
            check(s.totalHeightPx == 3120, "4K 跨屏只有一步不能提前分段，向上 \(up)")
            for pos in [4560, 5040] { send(pos) }
            guard let output = s.finishAndRender(), output.width == w, output.height == 6722 else {
                check(false, "4K 失步后应保留两段正文和两行分隔线，向上 \(up)")
                return
            }
            let cut = up ? 3600 : 3120
            guard let data = output.dataProvider?.data, let pixels = CFDataGetBytePtr(data) else {
                check(false, "4K 分段导出后须有可读像素")
                return
            }
            defer { withExtendedLifetime(data) {} }
            check((0..<w * 2).allSatisfy { x in
                let p = pixels + (cut + x / w) * output.bytesPerRow + (x % w) * 4
                return p[0] == 128 && p[1] == 128 && p[2] == 128 && p[3] == 255
            }, "4K 缺口只有两行灰线")
            for (y, pos) in [(0, 0), (cut - h, cut - h), (cut + 2, cut + 480), (6722 - h, 5040)] {
                let sample = frame(pos), src = sample.dataProvider!.data!
                let matches = withExtendedLifetime(src) {
                    let first = CFDataGetBytePtr(src)!
                    return (0..<h).allSatisfy { row in
                        memcmp(pixels + (y + row) * output.bytesPerRow, first + row * sample.bytesPerRow, w * 4) == 0
                    }
                }
                check(matches, "4K 跨屏正文从第 \(y) 行起须和原帧对齐，向上 \(up)")
            }
        }
    }
}

/// 大块演示原地切换后继续播放。即使两侧画面都没有共同的整行，正文中间一条独有笔画
/// 若始终停在原来的行上，也不能据此断言滚过了一整屏，再复制一遍这条笔画。
private func testStationaryInkAtBreak() {
    let page = edgePage(height: 1500)
    for above in [true, false] {
        let s = BidirectionalScrollStitcher()
        func send(_ offset: Int) {
            var frame = page.slice(above ? 900 - offset : offset, 260)
            // 在一列区内画出穿过整个画面的静止轮廓。其余 15 列区仍然可以独立滚动。
            for y in 0..<260 {
                frame.fill(189, y, 19, 1, 248, 248, 248)
                frame.fill(190, y, 2 + (y * 37 + y / 13) % 14, 1, UInt8(y % 211), 36, 47)
            }
            _ = s.ingest(frame: frame.image())
        }
        for offset in [0, 80, 160] { send(offset) }
        let before = s.renderFinalImage()
        check(before?.height == 420, "有一列静止笔画仍能接上正常滚动的正文")
        for offset in [620, 690, 770] { send(offset) }
        check(equalPixels(s.finishAndRender(), before), "原位切换后只靠局部移动不能重复分段，向上 \(above)")
    }
}

/// 同一角落的阴影在不同停靠位置都不动。只有补拍帧给出无字底色，才可以让它覆盖旧阴影。
private func testFixedCornerAtBreak() {
    let page = edgePage(height: 1040)
    for above in [true, false] {
        enum Change: CaseIterable { case none, shadow, disappears, newInk, inkInsideShadow, coveredText }
        for change in Change.allCases {
            let s = BidirectionalScrollStitcher()
            for pos in [0, 80, 160, 500, 570, 670, 780] {
                var frame = page.slice(above ? 780 - pos : pos, 260)
                if pos == 500 || change != .disappears && pos > 500 {
                    for y in 0..<18 {
                        // 实测悬浮阴影的范围稳定，边缘的透明度会随停靠位置微调。
                        let delta = change != .none && pos > 500 && y % 5 == 0 ? 4 : 0
                        frame.fill(0, above ? 259 - y : y, 8, 1, UInt8(120 + y + delta), 150, 185)
                    }
                    if change == .shadow || change == .inkInsideShadow {
                        let edge: UInt8 = pos > 500 ? 225 : (change == .shadow ? 241 : 45)
                        frame.fill(3, above ? 252 : 7, 2, 1, edge, edge, edge)
                    }
                    if change == .newInk && pos == 500 { frame.fill(8, above ? 249 : 8, 2, 3, 15, 36, 21) }
                }
                _ = s.ingest(frame: frame.image())
            }
            let split = s.renderFinalImage()
            var bridge = page.slice(above ? 510 : 270, 260)
            if change == .coveredText { bridge.fill(4, above ? 20 : 238, 2, 3, 15, 36, 21) }
            _ = s.ingest(frame: bridge.image())
            let joins = change == .none || change == .shadow
            check(equalPixels(s.finishAndRender(), joins ? page.image() : split),
                  "断点角落有稳定遮挡时才用干净像素补齐，上接 \(above)，变化 \(change)")
        }
    }
}

/// 缺口另一端只有局部文字相同。不能用两行新文字覆盖过往的像素，或把相同部分画两次。
private func testConflictingThinOverlap() {
    let page = edgePage(height: 1040)
    for above in [true, false] {
        let s = BidirectionalScrollStitcher()
        func frame(_ pos: Int) -> EffectRaster { page.slice(above ? 780 - pos : pos, 260) }
        for pos in [0, 80, 160, 500, 570, 670, 780] { _ = s.ingest(frame: frame(pos).image()) }
        let split = s.renderFinalImage()
        var changed = frame(270)
        changed.fill(20, above ? 12 : 244, 20, 2, 173, 190, 212)
        _ = s.ingest(frame: changed.image())
        check(equalPixels(s.renderFinalImage(), split), "薄重叠含冲突像素时保留原先两段，不能猜接或重复 \(above)")
        _ = s.ingest(frame: frame(270).image())
        check(equalPixels(s.finishAndRender(), page.image()), "收到干净帧后应立即补齐，不沿用冲突像素 \(above)")
    }
}

/// 刚补拍到缺口另一端就完成。此时只重叠约十分之一屏，不能等下一步才去掉重复行。
private func testFinishAtFirstOverlap() {
    let page = edgePage(height: 1660), full = page.image()
    for above in [true, false] {
        for outerFirst in [true, false] {
            let st = BidirectionalScrollStitcher()
            func send(_ pos: Int) { _ = st.ingest(frame: page.slice(above ? 1400 - pos : pos, 260).image()) }
            for pos in [0, 80, 160, 500, 570, 670, 780, 1120, 1190, 1290, 1400] { send(pos) }
            send(outerFirst ? 890 : 270)
            let expected = outerFirst ? [0..<420, 500..<1660] : [0..<1040, 1120..<1660]
            let ranges = above ? expected.reversed().map { (1660 - $0.upperBound)..<(1660 - $0.lowerBound) } : expected
            let preview = st.renderPreview(crossPx: page.width, longPx: 2000)
            check(matchesSegments(st.renderFinalImage(), page: full, rows: ranges) &&
                  matchesSegments(preview?.image, page: full, rows: ranges),
                  "刚露出 30 行时，预览与成图都应立即去重，外段优先 \(outerFirst)，上接 \(above)，高 \(st.totalHeightPx)")
            send(outerFirst ? 270 : 890)
            check(equalPixels(st.finishAndRender(), full), "两个薄重叠都应即时消除，不能多出几行 \(above)")
        }
    }
}

/// 从远段倒着补齐。近段刚露出 30 行，另一端能整段核实。任一端有冲突都保留原图。
private func testReturnAtFirstOverlap() {
    let page = edgePage(height: 1660), full = page.image()
    for above in [false, true] {
        for outer in [false, true] {
            let s = BidirectionalScrollStitcher()
            func frame(_ pos: Int) -> EffectRaster { page.slice(above ? 1400 - pos : pos, 260) }
            for pos in [0, 80, 160, 500, 570, 670, 780, 1120, 1190, 1290, 1400] {
                _ = s.ingest(frame: frame(pos).image())
            }
            let before = s.renderFinalImage(), offset = outer ? 1010 : 390
            for y in [10, 238] {
                var changed = frame(offset)
                changed.fill(20, y, 100, 4, 50, 102, 134)
                _ = s.ingest(frame: changed.image())
                check(equalPixels(s.renderFinalImage(), before), "倒着补拍有冲突时不改写原图 \(above) \(outer) \(y)")
            }
            _ = s.ingest(frame: frame(offset).image())
            let parts = outer ? [0..<420, 500..<1660] : [0..<1040, 1120..<1660]
            let ranges = above ? parts.reversed().map { (1660 - $0.upperBound)..<(1660 - $0.lowerBound) } : parts
            check(matchesSegments(s.renderFinalImage(), page: full, rows: ranges), "从后往前刚露出 30 行就补齐 \(above) \(outer)")
            _ = s.ingest(frame: frame(outer ? 390 : 1010).image())
            check(equalPixels(s.finishAndRender(), full), "反向补拍两处缺口后逐行相同 \(above) \(outer)")
        }
    }
}

/// 每个地标分区宽 48 像素，偶数列没有被采样。断点处不能漏掉单像素笔画的变化。
private func testThinBridgePixels() {
    let page = EffectRaster(width: 810, height: 1040, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 4, to: 1026, by: 18).enumerated() {
            effectTextLine(ctx, x: 10 + i % 40, y: y, chars: 78, seed: 1337 + i, color: CGColor(gray: 0.12, alpha: 1))
        }
    }
    for offset in [350, 360, 390] {
        let s = BidirectionalScrollStitcher()
        for pos in [0, 80, 160, 500, 570, 670, 780] { _ = s.ingest(frame: page.slice(pos, 260).image()) }
        let original = s.renderFinalImage()
        // 近段结束在页面第 420 行之前，远段从 500 开始。两个重叠区的首尾都要逐像素核对。
        for y in [0, 11, 419 - offset, 500 - offset, 247, 259] {
            var conflict = page.slice(offset, 260)
            conflict.set(340, y, 60, 120, 170)
            _ = s.ingest(frame: conflict.image())
            check(equalPixels(s.renderFinalImage(), original), "短重叠不能漏掉未采样的原色冲突 \(offset) \(y)")
        }
        _ = s.ingest(frame: page.slice(offset, 260).image())
        check(equalPixels(s.finishAndRender(), page.image()), "补拍时可用两端的原始像素共同作证 \(offset)")
    }
}

private func testBothOuterEdges() {
    let page = edgePage(height: 3600), w = page.width
    let plan = ScrollCapturePlan(selection: CGRect(x: 0, y: 200, width: w, height: 440),
                                 within: CGRect(x: 0, y: 0, width: w, height: 840), scale: 1)
    for above in [true, false] {
        let s = ScrollContextStitcher(capture: plan)
        func send(_ offsets: [Int]) {
            for y in offsets { _ = s.ingest(frame: page.slice(above ? 2760 - y : y, 840).image()) }
        }
        send([1380, 1480, 1580, 2460, 2560, 2660, 2760])
        check(s.confirmEdge(atEnd: !above) == .reached(new: true), "确认第一端的外段 \(above)")
        send([1380, 1280, 1180, 300, 200, 100, 0])
        check(s.confirmEdge(atEnd: !above) == .stale, "另一端的分段不能提供这一端的到头证据 \(above)")
        check(s.confirmEdge(atEnd: above) == .reached(new: true), "确认第二端的外段 \(above)")
        let expected = [0..<940, 1380..<2220, 2660..<3600]
        check(s.edgeRows == (200, 200) && matchesSegments(s.finishAndRender(), page: page.image(), rows: expected),
              "两端分段后只在最外侧各补一次框外正文 \(above)")
    }
}

/// 同一停靠位置可能有很多帧。小块悬停既不能算成一次移动，也不应丢掉之前见到的候选正文。
private func testTransientChangesBetweenSteps() {
    let page = edgePage(height: 1660)
    for above in [false, true] {
        let s = BidirectionalScrollStitcher()
        func send(_ pos: Int, effect: Bool = false) {
            var frame = page.slice(above ? 1400 - pos : pos, 260)
            if effect { frame.fill(146, 63, 14, 18, 144, 186, 202) }
            _ = s.ingest(frame: frame.image())
        }
        for pos in [0, 80, 160, 500, 570] {
            send(pos)
            send(pos, effect: true)
            send(pos)
        }
        check(s.totalHeightPx == 420, "静止变化不能冒充第二次真实位移")
        for pos in [670, 780] { send(pos) }
        check(s.totalHeightPx == 962, "短暂悬停不能清空已核准的分段起点 \(above)")
        send(780, effect: true)
        check(s.renderPreview(crossPx: page.width, longPx: 1800)?.viewStartPx == (above ? 0 : 702),
              "已确认的独立段在原位悬停时保留定位框 \(above)")
        for pos in [1120, 1190, 1290, 1400] { send(pos) }
        let rows = above ? [0..<540, 620..<1160, 1240..<1660] : [0..<420, 500..<1040, 1120..<1660]
        check(matchesSegments(s.finishAndRender(), page: page.image(), rows: rows), "新段首尾的悬停不影响跨屏或正文原图 \(above)")
    }
}

/// 分段时两处小块会同时变色。它们不能算作滚动，也不能覆盖已看到的候选帧。
private func testTwoHoverChangesAtBreak() {
    let page = EffectRaster(width: 540, height: 1720, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 5, to: 1706, by: 18).enumerated() {
            effectTextLine(ctx, x: 15 + i % 29, y: y, chars: 53, seed: 1720 + i, color: CGColor(gray: 0.14, alpha: 1))
        }
    }
    for above in [true, false] {
        let s = BidirectionalScrollStitcher()
        func send(_ pos: Int, tint: UInt8? = nil) {
            var frame = page.slice(above ? 1400 - pos : pos, 320)
            if let tint {
                frame.fill(0, 0, 14, 16, tint, tint, tint)
                frame.fill(342, 194, 18, 20, tint, tint, tint)
            }
            _ = s.ingest(frame: frame.image())
        }
        for y in [0, 100, 200, 760, 840] {
            send(y)
            send(y, tint: 214)
            send(y, tint: 216)
        }
        check(s.totalHeightPx == 520, "原位的两处悬停不能提前确认分段")
        send(960)
        send(960, tint: 216)
        let preview = s.renderPreview(crossPx: page.width, longPx: 1500)
        check(preview?.viewStartPx == (above ? 0 : 722),
              "两处悬停后仍能跟踪最外段 \(above)")
        let rows = above ? [440..<960, 1200..<1720] : [0..<520, 760..<1280]
        check(matchesSegments(preview?.image, page: page.image(), rows: rows),
              "原尺寸预览应保留超过缩略图宽度的正文像素 \(above)")
        check(matchesSegments(s.finishAndRender(), page: page.image(), rows: rows),
              "悬停不应丢掉候选段，也不能写入临时颜色 \(above)")
    }
}

func matchesSplit(_ image: CGImage?, page: CGImage, first: Range<Int>, second: Range<Int>) -> Bool {
    matchesSegments(image, page: page, rows: [first, second])
}

/// 每段都必须保留原像素。缺口只容许两行等色的灰线，不把线计入页面坐标。
private func matchesSegments(_ image: CGImage?, page: CGImage, rows: [Range<Int>]) -> Bool {
    guard let image, image.width == page.width, !rows.isEmpty,
          image.height == rows.reduce(0, { $0 + $1.count }) + 2 * (rows.count - 1) else { return false }
    func crop(_ input: CGImage, _ y: Int, _ count: Int) -> CGImage? {
        input.cropping(to: CGRect(x: 0, y: y, width: input.width, height: count))
    }
    let sampler = PixelSampler(cgImage: image)
    var offset = 0
    for range in rows {
        if offset > 0 {
            let gray = sampler.sampleRGB(px: 0, py: offset)
            guard gray.0 == gray.1, gray.1 == gray.2, (64...192).contains(gray.0) else { return false }
            for y in offset..<(offset + 2) {
                for x in 0..<image.width where sampler.sampleRGB(px: x, py: y) != gray { return false }
            }
            offset += 2
        }
        guard equalPixels(crop(image, offset, range.count), crop(page, range.lowerBound, range.count)) else { return false }
        offset += range.count
    }
    return true
}

private func testDisconnectedPages() {
    let page = edgePage(height: 1500), full = page.image(), h = 260
    for axis in ScrollStitchAxis.allCases {
        for above in [false, true] {
            let st = BidirectionalScrollStitcher(axis: axis)
            func send(_ offset: Int) {
                let img = page.slice(above ? 900 - offset : offset, h).image()
                _ = st.ingest(frame: axis == .vertical ? img : ImageTransform.rotateCounterClockwise90(img)!)
            }
            func upright(_ image: CGImage?) -> CGImage? {
                axis == .vertical ? image : image.flatMap(ImageTransform.rotateClockwise90)
            }
            for o in [0, 80, 160] { send(o) }
            let before = st.renderFinalImage()
            for o in [620, 690, 690] { send(o) }
            check(equalPixels(st.renderFinalImage(), before), "只有一次位移或重复帧还不应分段")
            for o in [790, 900, 900] { send(o) }
            let split = upright(st.renderFinalImage()), preview = st.renderPreview(crossPx: page.width, longPx: 1500)
            let a = above ? 0..<540 : 0..<420, b = above ? 740..<1160 : 620..<1160
            check(matchesSplit(split, page: full, first: a, second: b), "断点分段 \(axis) 上接 \(above) 高 \(split?.height ?? -1)")
            check(equalPixels(split, upright(preview?.image)) && preview?.viewStartPx == (above ? 0 : 702),
                  "分段的预览、定位框和导出应一致 \(axis) 上接 \(above)")
            check(st.undoLastAppend() && equalPixels(st.finishAndRender(), before), "撤回独立段，前段应逐像素保留")
        }
    }
}

private func testSplitRecoveryAndLimits() {
    let page = edgePage(height: 1600), h = 260
    func send(_ positions: [Int], to st: BidirectionalScrollStitcher) {
        for pos in positions { _ = st.ingest(frame: page.slice(pos, h).image()) }
    }
    for above in [false, true] {
        let st = BidirectionalScrollStitcher()
        send([0, 80, 160, 500, 570, 670, 780, 160].map { above ? 780 - $0 : $0 }, to: st)
        check(st.totalHeightPx == 962, "回看旧位置时保留独立段，方向 \(above)")
        send([above ? 450 : 330], to: st)
        check(equalPixels(st.finishAndRender(), page.slice(0, 1040).image()), "只补拍缺口也应去掉线、保住整段，方向 \(above)")
    }
    let st = BidirectionalScrollStitcher(maxOutputPixels: 970 * page.width)
    send([200, 280, 360, 820, 890, 990, 1100, 200, 130], to: st)
    check(st.totalHeightPx <= 970 && st.finishAndRender()?.height ?? 0 >= 962, "分段后往另一端扩展仍须遵守总像素上限")
    let header = edgeBar(height: 26, seed: 8), footer = edgeBar(height: 24, seed: 314)
    let bars = BidirectionalScrollStitcher()
    for pos in [0, 60, 120, 440, 510, 580, 650] {
        _ = bars.ingest(frame: edgeFrame(page, offset: pos, top: header, bottom: footer))
    }
    let result = bars.finishAndRender().map(EffectRaster.init)
    let clean = result?.height == 802 && result?.slice(0, 26).px == header.px && result?.slice(778, 24).px == footer.px
        && result?.slice(26, 330).px == page.slice(0, 330).px && result?.slice(358, 420).px == page.slice(440, 420).px
    check(clean, "断点处不能重复顶底栏或覆盖正文，实际 \(result?.height ?? -1) 行")
}

/// 窄列清单的一帧同时覆盖断点两侧。两边分别只有三行文字，合起来能确定整个缺口。
private func testListBridge() {
    let list = EffectRaster(width: effectsWidth, height: 1280, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for i in 0..<32 {
            effectTextLine(ctx, x: 78, y: i * 40 + 15, chars: 17, seed: 1103 + i, color: CGColor(gray: 0.12, alpha: 1))
        }
    }
    for above in [false, true] {
        for conflict in [false, true] {
            let st = BidirectionalScrollStitcher()
            for o in [0, 120, 240, 640, 800, 960] {
                _ = st.ingest(frame: list.slice(above ? 960 - o : o, 320).image())
            }
            let before = st.renderFinalImage()
            let cut = above ? 640 : 560
            check(matchesSplit(before, page: list.image(), first: 0..<cut, second: (cut + 80)..<1280), "窄列清单应保留断点两侧")
            var bridge = list.slice(above ? 520 : 440, 320)
            if conflict { bridge.fill(78, above ? 15 : 215, 160, 10, 90, 90, 90) }
            let step = st.ingest(frame: bridge.image())
            if !conflict { check(step == .appended(addedPx: 78, totalHeightPx: 1280), "补齐 80 像素并移除两行灰线") }
            check(equalPixels(st.finishAndRender(), conflict ? before : list.image()),
                  "清单桥接须同时核准断点两侧，方向 \(above)，冲突 \(conflict)")
        }
    }
}

/// 两次跨过整屏，只允许实测正文和两条细线。任一缺口先补齐，另外两个片段都不能丢。
private func testConsecutiveGaps() {
    let page = edgePage(height: 1660), full = page.image(), h = 260
    let first = [0, 80, 160], second = [500, 570, 670, 780], third = [1120, 1190, 1290, 1400]
    for axis in ScrollStitchAxis.allCases {
        for above in [false, true] {
            let label = "\(axis) 上接 \(above)"
            func send(_ offsets: [Int], to st: BidirectionalScrollStitcher) {
                for o in offsets {
                    let img = page.slice(above ? 1400 - o : o, h).image()
                    _ = st.ingest(frame: axis == .vertical ? img : ImageTransform.rotateCounterClockwise90(img)!)
                }
            }
            func upright(_ image: CGImage?) -> CGImage? {
                axis == .vertical ? image : image.flatMap(ImageTransform.rotateClockwise90)
            }
            func matches(_ st: BidirectionalScrollStitcher, _ parts: [Range<Int>]) -> Bool {
                let rows = above ? parts.reversed().map { (1660 - $0.upperBound)..<(1660 - $0.lowerBound) } : parts
                return matchesSegments(upright(st.renderFinalImage()), page: full, rows: rows)
            }
            let st = BidirectionalScrollStitcher(axis: axis)
            send(first + second, to: st)
            let pair = st.renderFinalImage()
            send([1120, 1190, 1190], to: st)
            check(equalPixels(st.renderFinalImage(), pair), "第三段未核准不能改动已截内容 \(label)")
            send([1290, 1400, 1400], to: st)
            let triple = [0..<420, 500..<1040, 1120..<1660]
            let preview = st.renderPreview(crossPx: page.width, longPx: 1700)
            check(matches(st, triple), "连续两次跨屏要保留三段原文，实际 \(st.totalHeightPx) 行 \(label)")
            check(equalPixels(st.renderFinalImage(), preview?.image) && preview?.viewStartPx == (above ? 0 : 1244),
                  "预览框应在最新一段，且与导出逐像素相同 \(label)")
            check(st.prependedLengthPx == (above ? 1244 : 0), "向前累计长度应包含各段分隔线 \(label)")
            check(st.undoLastAppend() && equalPixels(st.renderFinalImage(), pair), "一次撤回只去掉最外段 \(label)")
            check(st.undoLastAppend() && matches(st, [0..<420]), "再撤回一段恢复到首段 \(label)")

            for outerFirst in [true, false] {
                let s = BidirectionalScrollStitcher(axis: axis)
                send(first + second + third, to: s)
                send([outerFirst ? 950 : 330], to: s)
                let expected = outerFirst ? [0..<420, 500..<1660] : [0..<1040, 1120..<1660]
                check(matches(s, expected), "只消去已补齐的断点，外侧优先 \(outerFirst) \(label)")
                send([outerFirst ? 330 : 950], to: s)
                check(equalPixels(upright(s.finishAndRender()), full), "先后补齐两个断点后等于完整原图 \(label)")
            }
        }
    }
    let st = BidirectionalScrollStitcher(maxOutputPixels: 1200 * page.width)
    for pos in first + second + third { _ = st.ingest(frame: page.slice(pos, h).image()) }
    check(matchesSplit(st.finishAndRender(), page: full, first: 0..<420, second: 500..<1040),
          "第三段超出总像素预算时不污染前两段")
}

/// 从中间先向一端跨屏，回到首屏再向另一端跨屏。两侧坐标各自独立，撤回仍按分段先后。
private func testGapsOnBothEnds() {
    let page = edgePage(height: 2800), full = page.image()
    for axis in ScrollStitchAxis.allCases {
        for reverse in [false, true] {
            let label = "\(axis) 先向上 \(reverse)"
            func send(_ positions: [Int], to s: BidirectionalScrollStitcher) {
                for p in positions {
                    let image = page.slice(reverse ? 2540 - p : p, 260).image()
                    _ = s.ingest(frame: axis == .vertical ? image : ImageTransform.rotateCounterClockwise90(image)!)
                }
            }
            func matches(_ image: CGImage?, _ ranges: [Range<Int>]) -> Bool {
                let rows = reverse ? ranges.reversed().map { (2800 - $0.upperBound)..<(2800 - $0.lowerBound) } : ranges
                return matchesSegments(axis == .vertical ? image : image.flatMap(ImageTransform.rotateClockwise90),
                                       page: full, rows: rows)
            }
            let start = [960, 1040, 1120, 1460, 1530, 1630, 1740, 960, 880, 800]
            let both = start + [460, 390, 290, 180]
            let split = [180..<720, 800..<1380, 1460..<2000]
            let s = BidirectionalScrollStitcher(axis: axis)
            send(start, to: s)
            let prior = s.renderFinalImage()
            send([460, 390], to: s)
            check(equalPixels(s.renderFinalImage(), prior), "第二端只走一步，保留原图 \(label)")
            send([290, 180], to: s)
            let preview = s.renderPreview(crossPx: page.width, longPx: 3000)
            check(matches(s.renderFinalImage(), split), "两端分段都保留 \(label)")
            check(matches(preview?.image, split) && preview?.viewStartPx == (reverse ? 1404 : 0)
                  && s.prependedLengthPx == 702, "两端分段的预览坐标 \(label)")
            check(s.undoLastAppend() && equalPixels(s.finishAndRender(), prior), "只撤回新的一端 \(label)")

            for topFirst in [false, true] {
                let st = BidirectionalScrollStitcher(axis: axis)
                send(both + [topFirst ? 630 : 1290], to: st)
                let partial = topFirst ? [180..<1380, 1460..<2000] : [180..<720, 800..<2000]
                check(matches(st.renderFinalImage(), partial), "先补一端只消去一条线 \(label) \(topFirst)")
                send([topFirst ? 1290 : 630], to: st)
                check(matches(st.finishAndRender(), [180..<2000]), "两端补齐后原图逐行一致 \(label) \(topFirst)")
            }

            let extended = BidirectionalScrollStitcher(axis: axis)
            send(both + [1740, 2080, 2150, 2250, 2360], to: extended)
            check(matches(extended.renderFinalImage(), split + [2080..<2620]), "回到较早的一端还能继续跨屏 \(label)")
            send([1910, 630, 1290], to: extended)
            check(matches(extended.finishAndRender(), [180..<2620]), "交替补齐三处缺口 \(label)")
        }
    }
}

private func testRevisitBetweenGaps() {
    let page = edgePage(height: 3200)
    let st = BidirectionalScrollStitcher()
    func send(_ positions: [Int]) {
        for pos in positions { _ = st.ingest(frame: page.slice(pos, 260).image()) }
    }
    send([0, 80, 160] + Array(stride(from: 500, through: 1580, by: 90)) + [2000, 2080, 2160])
    let original = st.renderFinalImage()
    check(matchesSegments(original, page: page.image(), rows: [0..<420, 500..<1840, 2000..<2420]),
          "三段之间独立保留实测行")
    // 第二段中间的内容与其两端均不重叠。只有首尾帧的历史记录会把它当成新的第四段。
    send([960, 1040, 1120])
    check(equalPixels(st.renderFinalImage(), original), "回看旧段中部，继续同向滚动不能重复接入")
    send([2160, 2240, 2640, 2720, 2800])
    check(matchesSegments(st.finishAndRender(), page: page.image(), rows: [0..<420, 500..<1840, 2000..<2500, 2640..<3060]),
          "回到最外端后还能继续接长、跨屏")
}

/// 首屏和最外端都看不到的旧段落。跟踪历史有内存上限，撤回也会清空它。
/// 回看时不能另起一段复制旧正文，重新回到端点后仍允许真正的跨屏。
private func testRevisitAfterEviction() {
    let page = edgePage(height: 18000)
    for up in [true, false] {
        for undo in [true, false] {
            let s = BidirectionalScrollStitcher()
            func send(_ p: Int, change: Bool = false) {
                var image = page.slice(up ? 17600 - p : p, 260)
                if change { image.fill(56, 10, 60, 32, 195, 230, 242) }
                _ = s.ingest(frame: image.image())
            }
            let end = undo ? 2400 : 14000
            for p in stride(from: 0, through: end, by: 100) { send(p) }
            if undo { check(s.undoLastAppend(), "撤回最后一步") }
            let at = undo ? end - 100 : end
            check(s.totalHeightPx == at + 260, "回看前已截完整的第一段")
            for p in [1000, 1090, 1180, 1270, 1360] { send(p, change: p == 1000 && undo) }
            let start = up ? 17600 - at : 0
            let initial = page.slice(start, at + 260).image()
            check(equalPixels(s.renderFinalImage(), initial), "历史淘汰后回看不得另接一份 \(up) \(undo)")
            let preview = s.renderPreview(crossPx: 160, longPx: 800)
            check(preview?.viewStartPx == (up ? at - 1360 : 1360), "整屏原文能重新定位，不能跳到图外 \(up) \(undo)")
            send(at)
            for p in [16640, 16730, 16820, 16910] { send(p) }
            let ranges = up ? [690..<1220, start..<17860] : [0..<(at + 260), 16640..<17170]
            check(matchesSegments(s.finishAndRender(), page: page.image(), rows: ranges),
                  "回看后真正的跨屏依然可接入 \(up) \(undo)")
        }
    }
}

/// 撤回后只剩端点地标。完全相同的两段和落在采样点之间的像素差都不能单凭行签名重定位。
private func testAmbiguousRevisit() {
    var page = EffectRaster(width: 810, height: 4100, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 4, to: 4086, by: 18).enumerated() {
            effectTextLine(ctx, x: 16 + i % 40, y: y, chars: 76, seed: 71771 + i, color: CGColor(gray: 0.14, alpha: 1))
        }
    }
    let rowStride = page.width * 4
    page.px[(2200 * rowStride)..<(2900 * rowStride)] = page.px[(1000 * rowStride)..<(1700 * rowStride)]
    let st = BidirectionalScrollStitcher()
    func send(_ y: Int, changedRow: Int? = nil) {
        var image = page.slice(y, 260)
        if let changedRow { image.set(340, changedRow, 25, 180, 80) }
        _ = st.ingest(frame: image.image())
    }
    for i in 0...38 { send(i * 100) }
    let original = st.renderFinalImage()
    for pos in [1000, 1090, 1180, 1270] { send(pos) }
    check(st.renderPreview(crossPx: 200, longPx: 720)?.viewStartPx == nil && equalPixels(st.renderFinalImage(), original),
          "地标仍在但命中两处旧正文时也不能另起新段")
    check(st.undoLastAppend() && st.totalHeightPx == 3960, "清空回看地标前先截全长图")
    let before = st.renderFinalImage()
    for pos in [1000, 1090, 1180, 1270] { send(pos) }
    check(st.renderPreview(crossPx: 200, longPx: 720)?.viewStartPx == nil && equalPixels(st.renderFinalImage(), before),
          "旧图里两处完全相同，不能猜回看位置或另起新段")
    for row in [0, 100, 259] {
        send(1800, changedRow: row)
        check(st.renderPreview(crossPx: 200, longPx: 720)?.viewStartPx == nil, "回看第 \(row) 行未采样列上的笔画改变也要拒绝重新定位")
    }
    send(1800)
    check(st.renderPreview(crossPx: 200, longPx: 720)?.viewStartPx == 1800 && equalPixels(st.finishAndRender(), before),
          "唯一的干净正文可以立即恢复位置")
}

/// 新段与已截的中段恰好有一行相同的标题。不能据几个相同行否决整个新段。
private func testSharedLabelAcrossGaps() {
    var page = edgePage(height: 2200)
    let w = page.width * 4
    page.px[(460 * w)..<(494 * w)] = page.px[(1150 * w)..<(1184 * w)]
    let st = BidirectionalScrollStitcher()
    for y in [960, 1040, 1120, 1460, 1530, 1630, 1740, 960, 880, 800, 460, 390, 290, 180] {
        _ = st.ingest(frame: page.slice(y, 260).image())
    }
    check(matchesSegments(st.finishAndRender(), page: page.image(), rows: [180..<720, 800..<1380, 1460..<2000]),
          "分段只共享中间一处短标题时，仍应保留两端的独立正文")
}

private func testEdgeAfterGaps() {
    let page = edgePage(height: 2920), w = page.width
    let plan = ScrollCapturePlan(selection: CGRect(x: 0, y: 200, width: w, height: 440),
                                 within: CGRect(x: 0, y: 0, width: w, height: 840), scale: 1)
    for above in [false, true] {
        let s = ScrollContextStitcher(capture: plan)
        for y in [0, 100, 200, 840, 940, 1040, 1140, 1780, 1880, 1980, 2080] {
            _ = s.ingest(frame: page.slice(above ? 2080 - y : y, 840).image())
        }
        check(s.totalHeightPx == 2124 && s.positionPx == nil, "独立片段不得伪造主图位置，当前高度 \(s.totalHeightPx)")
        check(s.confirmEdge(atEnd: above) == .stale, "分段后不能误认相反端")
        check(s.confirmEdge(atEnd: !above) == .reached(new: true), "最外段有连续位移证据也可确认到头 \(above)")
        let expected = above ? [0..<940, 1140..<1880, 2080..<2720] : [200..<840, 1040..<1780, 1980..<2920]
        check(s.edgeRows == (above ? (200, 0) : (0, 200)) && matchesSegments(s.finishAndRender(), page: page.image(), rows: expected),
              "多次跨屏后仅从最外端补足同窗正文 \(above)")
    }
}

private func testBarsBetweenGaps() {
    let page = edgePage(height: 1500)
    let top = edgeBar(height: 26, seed: 8), bottom = edgeBar(height: 24, seed: 314)
    let st = BidirectionalScrollStitcher()
    for pos in [0, 60, 120, 440, 510, 580, 650, 980, 1050, 1120] {
        _ = st.ingest(frame: edgeFrame(page, offset: pos, top: top, bottom: bottom))
    }
    guard let image = st.finishAndRender(), image.height == 1154 else {
        check(false, "三段固定栏只应保留最外侧的一份")
        return
    }
    let out = EffectRaster(image)
    check(out.slice(0, 26).px == top.px && out.slice(1130, 24).px == bottom.px
          && out.slice(26, 330).px == page.slice(0, 330).px
          && out.slice(358, 420).px == page.slice(440, 420).px
          && out.slice(780, 350).px == page.slice(980, 350).px, "断点内侧的固定栏不得遮挡或挤掉正文")
}

/// 第二个缺口比一个视口还长。从已确认的中间段续拍，主图赶上来时不能重排后段。
private func testWideGap() {
    let page = edgePage(height: 1920), full = page.image()
    for above in [true, false] {
        let st = BidirectionalScrollStitcher()
        func send(_ positions: [Int]) {
            for o in positions { _ = st.ingest(frame: page.slice(above ? 1660 - o : o, 260).image()) }
        }
        send([0, 80, 160, 500, 570, 670, 780, 1500, 1580, 1660])
        send([895, 1010])
        let partial = above ? [0..<420, 650..<1420, 1500..<1920] : [0..<420, 500..<1270, 1500..<1920]
        check(matchesSegments(st.renderFinalImage(), page: full, rows: partial),
              "比视口大的中间缺口应随补拍缩小，尚未核实的部分仍保留细线 \(above)")
        send([1125, 1240, 1370])
        let joined = above ? [0..<1420, 1500..<1920] : [0..<420, 500..<1920]
        check(matchesSegments(st.renderFinalImage(), page: full, rows: joined),
              "连续补拍后仅消去第二个断点 \(above)")
        send([330])
        check(equalPixels(st.renderFinalImage(), full), "两个缺口都补齐时不漏行 \(above)")
        send([480, 620, 760, 900, 1040, 1180, 1320, 1460, 1600, 1660])
        check(equalPixels(st.finishAndRender(), full), "主图覆盖中间段后，后续片段须换算到主图的正确位置 \(above)")
    }
}

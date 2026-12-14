import CoreGraphics
import MSnipCore

/// 同一张首帧分别经历卡片自行滚动、连同标题在内层面板滚动、整页滚动。
/// 单看卡片中的字迹，每一对都能得出相同位移。
func testScrollInsetPanel() {
    let width = 400, height = 360, start = 154, step = 91
    let paper = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.16, alpha: 1)
    let cardX = 48..<352, cardY = (start + 68)..<(start + 306)
    let article = EffectRaster(width: width, height: 700, background: paper) { ctx in
        for (i, y) in [22, 48, 90, start + 28, start + 316, start + 339, 548, 591, 623].enumerated() {
            effectTextLine(ctx, x: 71, y: y, chars: 23, seed: 40 + i, color: ink)
        }
        // 左右页边的短字属于外页，用来区分真正滚页和面板独动。
        for (i, y) in stride(from: 10, to: 680, by: 33).enumerated() {
            for x in [3, 368] { effectTextLine(ctx, x: x, y: y, chars: 3, seed: 121 + i + x, color: ink) }
        }
    }
    let demo = EffectRaster(width: cardX.count, height: 530, background: CGColor(gray: 0.89, alpha: 1)) { ctx in
        for (i, y) in stride(from: 17, to: 512, by: 17).enumerated() {
            effectTextLine(ctx, x: 24 + (i * 3) % 7, y: y, chars: 28 - i % 4, seed: 660 + i, color: ink)
        }
    }
    func page(phase: Int) -> EffectRaster {
        var sheet = article
        for y in cardY {
            let src = demo.i(0, y - cardY.lowerBound + phase), dst = sheet.i(cardX.lowerBound, y)
            sheet.px.replaceSubrange(dst..<(dst + cardX.count * 4), with: demo.px[src..<(src + cardX.count * 4)])
        }
        return sheet
    }
    let original = page(phase: 120), first = original.slice(start, height)
    let cardOnly = page(phase: 120 - step).slice(start, height)
    func movingPane(_ shift: Int) -> EffectRaster {
        var moved = first
        let pane = 42..<358
        for y in 0..<height {
            let oldY = y - shift
            guard (0..<height).contains(oldY) else {
                moved.fill(pane.lowerBound, y, pane.count, 1, 255, 255, 255)
                continue
            }
            let src = first.i(pane.lowerBound, oldY), dst = moved.i(pane.lowerBound, y)
            moved.px.replaceSubrange(dst..<(dst + pane.count * 4), with: first.px[src..<(src + pane.count * 4)])
        }
        return moved
    }
    let withCaption = movingPane(step)
    for (label, disputed) in [("卡片", cardOnly), ("标题和卡片", withCaption)] {
        for resume in [false, true] {
            let session = ScrollContextStitcher()
            _ = session.ingest(frame: first.image())
            for _ in 0..<2 {
                let result = session.ingest(frame: disputed.image())
                check(result == .mismatchLostOverlap && session.totalHeightPx == height && session.prependedLengthPx == 0,
                      "只有\(label)滚动时应停在首帧，实际 \(result)")
            }
            let preview = session.renderPreview(crossPx: width, longPx: height)
            check(preview?.viewStartPx == nil && preview.map { EffectRaster($0.image).px } == first.px,
                  "\(label)独动时预览应保留原像素并隐藏定位框")
            if resume {
                // 先回到已知视口，避免把先前的争议帧当成还没补写的前端。
                _ = session.ingest(frame: first.image())
                check(session.totalHeightPx == height, "重新锁定首帧时仍要核对缓存中的\(label)")
                for offset in [-38, 0, 47] { _ = session.ingest(frame: original.slice(start + offset, height).image()) }
                check(session.prependedLengthPx == 38 && session.totalHeightPx == height + 85,
                      "\(label)独动后整页上下滚动，应对齐两端")
                check(session.finishAndRender().map(EffectRaster.init)?.px == original.slice(start - 38, height + 85).px,
                      "\(label)暂停后双向导出的每个像素须来自同一页位置")
            } else {
                check(session.finishAndRender().map(EffectRaster.init)?.px == first.px, "只有\(label)滚动，立即导出应等于首帧")
            }
        }
    }
    // 选区完整落在演示内部，只有原始取景能看到卡片横边。检查两种播放方向和折返补写。
    let selection = 152..<204
    for (before, after) in [(first, cardOnly), (cardOnly, first), (first, withCaption), (withCaption, first)] {
        let short = ScrollContextStitcher()
        short.setSelection(rows: selection)
        _ = short.ingest(frame: before.image())
        let step = short.ingest(frame: after.image())
        check(step == .mismatchLostOverlap && short.totalHeightPx == selection.count,
              "上下文裁到卡片内部时须保住矮选区，实际 \(step)")
        for frame in [before, after, before] { _ = short.ingest(frame: frame.image()) }
        check(short.finishAndRender().map(EffectRaster.init)?.px == before.slice(selection.lowerBound, selection.count).px,
              "内层面板往返不能通过上下文重拼或缓存补写扩大矮选区")
    }
    let short = ScrollContextStitcher()
    short.setSelection(rows: selection)
    for offset in [0, -38, 0, 47] { _ = short.ingest(frame: original.slice(start + offset, height).image()) }
    check(short.prependedLengthPx == 38 && short.finishAndRender().map(EffectRaster.init)?.px == original.slice(start + selection.lowerBound - 38, selection.count + 85).px,
          "两侧正文随整页滚动时，矮选区也要接回真实范围")

    // 小步滚动时卡片上下的标题和说明都落在重叠区，只有外页两侧能区分是谁在动。
    for selected in [0..<height, selection] {
        let session = ScrollContextStitcher()
        session.setSelection(rows: selected)
        for phase in [0, 5, 18, 36, 74, step, 45, 0, -12, -35, 0] {
            _ = session.ingest(frame: movingPane(phase).image())
            check(session.prependedLengthPx == 0 && session.totalHeightPx == selected.count,
                  "标题、说明和卡片一起在面板内缓行或折返时保持首屏，相位 \(phase)")
        }
        check(session.finishAndRender().map(EffectRaster.init)?.px == first.slice(selected.lowerBound, selected.count).px,
              "内层面板缓行和折返后的导出应保留首选区像素")
    }

    let centered = EffectRaster(width: width, height: 700, background: paper) { ctx in
        for (i, y) in stride(from: 8, to: 680, by: 18).enumerated() {
            effectTextLine(ctx, x: 65, y: y, chars: 22 + i % 6, seed: 1700 + i, color: ink)
        }
    }
    let s = ScrollContextStitcher()
    for offset in [0, -step, 0, step] { _ = s.ingest(frame: centered.slice(start + offset, height).image()) }
    check(s.prependedLengthPx == step && s.finishAndRender().map(EffectRaster.init)?.px == centered.slice(start - step, height + 2 * step).px,
          "两侧全是白底的居中文章也能正常往返滚动")
}

import CoreGraphics
import Foundation
import MSnipCore

// 矮选区滚到页顶或页底：用户继续往外滚、画面不动时，这一端补上框外随正文移动的上下文，只框一条也能截全整页。
// 框外原地不动的工具栏、输入框不补；没到头、或到头后又接上新内容的一端仍按选区裁剪。

private let edgeWindow = 260

private func edgePage(height: Int) -> EffectRaster {
    EffectRaster(width: effectsWidth, height: height, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 4, to: height - 14, by: 18).enumerated() {
            effectTextLine(ctx, x: 10 + (i * 13) % 40, y: y, chars: 14 + (i * 7) % 15, seed: 5200 + i, color: CGColor(gray: 0.12, alpha: 1))
        }
    }
}

private func edgeBar(height: Int, seed: Int) -> EffectRaster {
    EffectRaster(width: effectsWidth, height: height, background: CGColor(gray: 0.93, alpha: 1)) { ctx in
        effectTextLine(ctx, x: 12, y: height / 2 - 5, chars: 18, seed: seed, color: CGColor(gray: 0.35, alpha: 1))
        ctx.setFillColor(CGColor(gray: 0.75, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: effectsWidth, height: 1))
    }
}

/// 窗口：上面 top 行是不动的工具栏，下面 bottom 行是不动的输入框，中间显示页面第 offset 行起的内容
private func edgeFrame(_ page: EffectRaster, offset: Int, top: EffectRaster, bottom: EffectRaster?) -> CGImage {
    var f = EffectRaster(width: effectsWidth, height: edgeWindow, background: CGColor(gray: 1, alpha: 1))
    let rb = effectsWidth * 4, below = bottom?.height ?? 0, rows = edgeWindow - top.height - below
    f.px.replaceSubrange(0..<(top.height * rb), with: top.px[0..<(top.height * rb)])
    f.px.replaceSubrange((top.height * rb)..<((top.height + rows) * rb), with: page.px[(offset * rb)..<((offset + rows) * rb)])
    if let bottom { f.px.replaceSubrange(((edgeWindow - below) * rb)..<(edgeWindow * rb), with: bottom.px[0..<(below * rb)]) }
    return f.image()
}

private func edgeRows(_ image: CGImage?, equal page: EffectRaster, from: Int) -> String? {
    guard let image else { return "没有输出" }
    let out = EffectRaster(image), rb = effectsWidth * 4
    guard from >= 0, from + out.height <= page.height else { return "高度 \(out.height) 超出页面" }
    let bad = (0..<out.height).filter { !out.px[($0 * rb)..<(($0 + 1) * rb)].elementsEqual(page.px[((from + $0) * rb)..<((from + $0 + 1) * rb)]) }
    return bad.isEmpty ? nil : "\(bad.count) 行与页面不一致（首 \(bad.first!)）"
}

func testScrollContextEdges() {
    let page = edgePage(height: 700), toolbar = edgeBar(height: 30, seed: 61), input = edgeBar(height: 40, seed: 62)
    let down = Array(stride(from: 0, through: 440, by: 40)) + [470]

    // 选区贴着工具栏下沿，从页顶滚到页底再往下滚。上下文边上核对不了的空白行不算（这一页最后一行是空白）
    var s = ScrollContextStitcher(); s.setSelection(rows: 30..<90)
    for o in down + [470] { _ = s.ingest(frame: edgeFrame(page, offset: o, top: toolbar, bottom: nil)) }
    check(s.edgeMark(atEnd: false) == nil, "画面不在长图开头时不记开头一端")
    let mark = s.edgeMark(atEnd: true), band = s.contextRows ?? 0..<0
    check(band.lowerBound == 30 && band.upperBound >= 256 && mark != nil && s.confirmEdge(mark!, atEnd: true),
          "滚到页底时认出下端，上下文不含工具栏：\(band)")
    let pageEnd = 470 + band.upperBound - 30
    let preview = s.renderPreview(crossPx: 160, longPx: 800)
    check(preview?.totalLengthPx == pageEnd && preview?.viewLengthPx == 60 && preview?.viewStartPx == 470,
          "预览同样补上框外的行，定位框仍是选区")
    let full = s.finishAndRender()
    check(full?.height == pageEnd && edgeRows(full, equal: page, from: 0) == nil,
          "只框一条也截全整页：高 \(full?.height ?? -1)，应为 \(pageEnd)，\(edgeRows(full, equal: page, from: 0) ?? "逐行一致")")

    // 没往外滚就结束：仍按选区裁剪
    s = ScrollContextStitcher(); s.setSelection(rows: 30..<90)
    for o in down { _ = s.ingest(frame: edgeFrame(page, offset: o, top: toolbar, bottom: nil)) }
    let cropped = s.finishAndRender()
    check(cropped?.height == 530 && edgeRows(cropped, equal: page, from: 0) == nil, "没到头时按选区裁剪，高 \(cropped?.height ?? -1)")

    // 聊天窗口：底部输入框原地不动，补到它上沿为止
    s = ScrollContextStitcher(); s.setSelection(rows: 30..<90)
    for o in Array(stride(from: 0, through: 480, by: 40)) + [510] { _ = s.ingest(frame: edgeFrame(page, offset: o, top: toolbar, bottom: input)) }
    if let m = s.edgeMark(atEnd: true) { s.confirmEdge(m, atEnd: true) }
    let chatBand = s.contextRows ?? 0..<0, chat = s.finishAndRender()
    check(chatBand.upperBound <= 220 && chatBand.upperBound >= 214 && chat?.height == 510 + chatBand.upperBound - 30
          && edgeRows(chat, equal: page, from: 0) == nil,
          "输入框不补进长图：上下文 \(chatBand)，高 \(chat?.height ?? -1)，\(edgeRows(chat, equal: page, from: 0) ?? "逐行一致")")

    // 选区在窗口中部，从页底往上滚到页顶：开头一端补上选区上方随正文移动的行，末尾一端没到头不补
    s = ScrollContextStitcher(); s.setSelection(rows: 100..<160)
    for o in down.reversed() { _ = s.ingest(frame: edgeFrame(page, offset: o, top: toolbar, bottom: nil)) }
    check(s.edgeMark(atEnd: true) == nil, "画面不在长图末尾时不记末尾一端")
    if let m = s.edgeMark(atEnd: false) { s.confirmEdge(m, atEnd: false) }
    let headBand = s.contextRows ?? 0..<0, head = s.finishAndRender(), headStart = headBand.lowerBound - 30
    check(headBand.lowerBound <= 34 && head?.height == 470 + 130 - headStart && edgeRows(head, equal: page, from: headStart) == nil,
          "滚到页顶时补上选区上方的行：上下文 \(headBand)，高 \(head?.height ?? -1)，\(edgeRows(head, equal: page, from: headStart) ?? "逐行一致")")

    // 页面加载出更多内容后又接上了：这一端回到按选区裁剪；撤回也清掉标记
    s = ScrollContextStitcher(); s.setSelection(rows: 30..<90)
    for o in down.prefix(6) { _ = s.ingest(frame: edgeFrame(page, offset: o, top: toolbar, bottom: nil)) }
    if let m = s.edgeMark(atEnd: true) { s.confirmEdge(m, atEnd: true) }
    let stale = s.edgeMark(atEnd: true)
    for o in down.dropFirst(6) { _ = s.ingest(frame: edgeFrame(page, offset: o, top: toolbar, bottom: nil)) }
    check(stale.map { !s.confirmEdge($0, atEnd: true) } ?? false, "这一端又变长后，之前记下的位置不能再认定到头")
    check(s.totalHeightPx == 530, "接上新内容后按选区裁剪，高 \(s.totalHeightPx)")
    if let m = s.edgeMark(atEnd: true) { s.confirmEdge(m, atEnd: true) }
    check(s.totalHeightPx == pageEnd && s.undoLastAppend() && s.totalHeightPx < 530, "撤回后不再保留框外的行")
}

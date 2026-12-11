import CoreGraphics
import Foundation
import MSnipCore

// 矮选区滚到页顶或页底：用户继续往外滚、画面不动时，这一端补上框外随正文移动的上下文，只框一条也能截全整页。
// 框外原地不动的工具栏、输入框不补；没到头、或到头后又接上新内容的一端仍按选区裁剪。
// 触控板回弹会把页面拉出页端再弹回，弹回后照样认定到头，回弹时多接的底色不进长图。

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

/// 窗口：上面 top 行是不动的工具栏，下面 bottom 行是不动的输入框，中间显示页面第 offset 行起的内容。
/// strip 列为窗口左侧之外的桌面（选区从屏幕边缘拖起，比窗口宽几点）；animated 时窗口第 100–219 行换成一块原地变化的动画
private func edgeFrame(_ page: EffectRaster, offset: Int, top: EffectRaster, bottom: EffectRaster?,
                       strip: Int = 0, animated phase: Int? = nil) -> CGImage {
    var f = EffectRaster(width: effectsWidth, height: edgeWindow, background: CGColor(gray: 1, alpha: 1))
    let rb = effectsWidth * 4, below = bottom?.height ?? 0, rows = edgeWindow - top.height - below
    f.px.replaceSubrange(0..<(top.height * rb), with: top.px[0..<(top.height * rb)])
    // 触控板回弹时页面会被拉出页顶、页底，露出的部分是底色
    for r in 0..<rows where (0..<page.height).contains(offset + r) {
        let y = top.height + r
        f.px.replaceSubrange((y * rb)..<((y + 1) * rb), with: page.px[((offset + r) * rb)..<((offset + r + 1) * rb)])
    }
    if let bottom { f.px.replaceSubrange(((edgeWindow - below) * rb)..<(edgeWindow * rb), with: bottom.px[0..<(below * rb)]) }
    for y in 0..<edgeWindow {
        for x in 0..<effectsWidth {
            var gray: UInt8?
            if x < strip { gray = 40 }
            if let phase, (100..<220).contains(y), x >= 20, x < 300 { gray = (x / 12 + y / 10 + phase) % 2 == 0 ? 30 : 220 }
            if let gray { f.px.replaceSubrange((y * rb + x * 4)..<(y * rb + x * 4 + 3), with: [gray, gray, gray]) }
        }
    }
    return f.image()
}

/// 逐行比对输出与页面（从页面第 from 行起），跳过左侧 skip 列
private func edgeRows(_ image: CGImage?, equal page: EffectRaster, from: Int, skip: Int = 0) -> String? {
    guard let image else { return "没有输出" }
    let out = EffectRaster(image), rb = effectsWidth * 4
    guard from >= 0, from + out.height <= page.height else { return "高度 \(out.height) 超出页面" }
    let bad = (0..<out.height).filter {
        !out.px[($0 * rb + skip * 4)..<(($0 + 1) * rb)].elementsEqual(page.px[((from + $0) * rb + skip * 4)..<((from + $0 + 1) * rb)])
    }
    return bad.isEmpty ? nil : "\(bad.count) 行与页面不一致（首 \(bad.first!)）"
}

/// 选区贴着窗口下沿，取景是整个窗口：顶部的页头随页面滚走、换成吸顶栏。第一步滚过整个选区，选区两次各拍到
/// 同一行按钮。页头那几行不跟着走，选区所在的一段仍须独立核准首步，不能让选区认下假重叠
private func testFirstFlingBelowChangingHeader() {
    let selection = 440..<520, jump = 200, repeatRows = 16, window = 560, header = 60
    var page = EffectRaster(width: effectsWidth, height: 1200, background: CGColor(gray: 1, alpha: 1))
    let rb = page.width * 4
    for y in 0..<page.height {
        for x in 0..<page.width {
            let i = y * rb + x * 4, ink = UInt8(truncatingIfNeeded: (x / 3 + y * 19) ^ (y * y >> 4))
            for c in i..<(i + 3) { page.px[c] = ink }
        }
    }
    let from = (selection.upperBound - repeatRows) * rb, to = (selection.lowerBound + jump) * rb
    page.px.replaceSubrange(to..<(to + repeatRows * rb), with: Array(page.px[from..<(from + repeatRows * rb)]))
    func frame(_ offset: Int) -> CGImage {
        var f = EffectRaster(width: effectsWidth, height: window, background: CGColor(gray: 1, alpha: 1))
        f.px.replaceSubrange(0..<(window * rb), with: page.px[(offset * rb)..<((offset + window) * rb)])
        for y in 0..<header {
            for x in 0..<effectsWidth {
                let ink = UInt8(truncatingIfNeeded: offset == 0 ? x / 5 + y * 7 : (x * 3) ^ (y * 11))
                for c in (y * rb + x * 4)..<(y * rb + x * 4 + 3) { f.px[c] = ink }
            }
        }
        return f.image()
    }
    for offsets in [[0, jump], [jump, 0]] {
        let s = ScrollContextStitcher(); s.setSelection(rows: selection)
        for o in offsets { _ = s.ingest(frame: frame(o)) }
        let out = s.finishAndRender()
        check(out?.height == jump + selection.count && edgeRows(out, equal: page, from: selection.lowerBound) == nil,
              "页头换成吸顶栏时首步仍由正文核准 \(offsets)：高 \(out?.height ?? -1)，\(edgeRows(out, equal: page, from: selection.lowerBound) ?? "逐行一致")")
    }
}

/// 选区上端压在不动的工具栏下，每步滚过半个选区以上，选区自己找到的位移要经整帧核准。工具栏那几行在整帧里不参与对齐，
/// 不能当成对不上，否则每一步都被否决
private func testLongStepsUnderToolbar(page: EffectRaster) {
    let toolbar = edgeBar(height: 50, seed: 63), selection = 10..<150, offsets = Array(stride(from: 0, through: 432, by: 72))
    let s = ScrollContextStitcher(); s.setSelection(rows: selection)
    for o in offsets { _ = s.ingest(frame: edgeFrame(page, offset: o, top: toolbar, bottom: nil)) }
    let out = s.finishAndRender(), bar = toolbar.height - selection.lowerBound
    let body = out.flatMap { $0.cropping(to: CGRect(x: 0, y: bar, width: $0.width, height: $0.height - bar)) }
    check(out?.height == selection.count + offsets.last! && edgeRows(body, equal: page, from: 0) == nil,
          "选区压着工具栏时长步照样接上：高 \(out?.height ?? -1)，\(edgeRows(body, equal: page, from: 0) ?? "逐行一致")")
}

func testScrollContextEdges() {
    testFirstFlingBelowChangingHeader()
    let page = edgePage(height: 700), toolbar = edgeBar(height: 30, seed: 61), input = edgeBar(height: 40, seed: 62)
    testLongStepsUnderToolbar(page: page)
    let down = Array(stride(from: 0, through: 440, by: 40)) + [470]
    func session(_ rows: Range<Int>, _ offsets: [Int], bottom: EffectRaster? = nil, strip: Int = 0) -> ScrollContextStitcher {
        let s = ScrollContextStitcher(); s.setSelection(rows: rows)
        for o in offsets { _ = s.ingest(frame: edgeFrame(page, offset: o, top: toolbar, bottom: bottom, strip: strip)) }
        return s
    }

    // 选区贴着工具栏下沿，从页顶滚到页底再往下滚。上下文边上核对不了的空白行不算（这一页最后一行是空白）
    var s = session(30..<90, down + [470])
    check(s.edgeMark(atEnd: false) == nil, "画面不在长图开头时不记开头一端")
    let band = s.contextRows ?? 0..<0
    check(band.lowerBound == 30 && band.upperBound >= 256 && s.confirmEdge(atEnd: true) == .reached(new: true),
          "滚到页底时认出下端，上下文不含工具栏：\(band)")
    check(s.confirmEdge(atEnd: true) == .reached(new: false), "同一端再推一次不算新认定，不重复记日志")
    let pageEnd = 470 + band.upperBound - 30
    let preview = s.renderPreview(crossPx: 160, longPx: 800)
    check(preview?.totalLengthPx == pageEnd && preview?.viewLengthPx == 60 && preview?.viewStartPx == 470,
          "预览同样补上框外的行，定位框仍是选区")
    let full = s.finishAndRender()
    check(full?.height == pageEnd && edgeRows(full, equal: page, from: 0) == nil,
          "只框一条也截全整页：高 \(full?.height ?? -1)，应为 \(pageEnd)，\(edgeRows(full, equal: page, from: 0) ?? "逐行一致")")

    // 选区从屏幕边缘拖起，左边几列是窗口外原地不动的桌面：照样认出上下文
    s = session(30..<90, down + [470], strip: 7)
    let stripBand = s.contextRows ?? 0..<0, stripped = s.confirmEdge(atEnd: true) == .reached(new: true) ? s.finishAndRender() : nil
    check(stripBand.lowerBound == 30 && stripBand.upperBound >= band.upperBound && stripped?.height == 470 + stripBand.upperBound - 30
          && edgeRows(stripped, equal: page, from: 0, skip: 8) == nil,
          "左侧有桌面竖条时上下文 \(stripBand)、高 \(stripped?.height ?? -1)，\(edgeRows(stripped, equal: page, from: 0, skip: 8) ?? "逐行一致")")

    // 没往外滚就结束：仍按选区裁剪
    s = session(30..<90, down)
    let cropped = s.finishAndRender()
    check(cropped?.height == 530 && edgeRows(cropped, equal: page, from: 0) == nil, "没到头时按选区裁剪，高 \(cropped?.height ?? -1)")

    // 聊天窗口：底部输入框原地不动，补到它上沿为止
    s = session(30..<90, Array(stride(from: 0, through: 480, by: 40)) + [510], bottom: input)
    s.confirmEdge(atEnd: true)
    let chatBand = s.contextRows ?? 0..<0, chat = s.finishAndRender()
    check(chatBand.upperBound <= 220 && chatBand.upperBound >= 214 && chat?.height == 510 + chatBand.upperBound - 30
          && edgeRows(chat, equal: page, from: 0) == nil,
          "输入框不补进长图：上下文 \(chatBand)，高 \(chat?.height ?? -1)，\(edgeRows(chat, equal: page, from: 0) ?? "逐行一致")")

    // 选区在窗口中部，从页底往上滚到页顶：开头一端补上选区上方随正文移动的行，末尾一端没到头不补
    s = session(100..<160, down.reversed())
    check(s.edgeMark(atEnd: true) == nil, "画面不在长图末尾附近时不记末尾一端")
    s.confirmEdge(atEnd: false)
    let headBand = s.contextRows ?? 0..<0, head = s.finishAndRender(), headStart = headBand.lowerBound - 30
    check(headBand.lowerBound <= 34 && head?.height == 470 + 130 - headStart && edgeRows(head, equal: page, from: headStart) == nil,
          "滚到页顶时补上选区上方的行：上下文 \(headBand)，高 \(head?.height ?? -1)，\(edgeRows(head, equal: page, from: headStart) ?? "逐行一致")")

    // 页面加载出更多内容后又接上了：这一端回到按选区裁剪，之前记下的推动作废；撤回也清掉这一端
    s = session(30..<90, Array(down.prefix(6)))
    s.confirmEdge(atEnd: true)
    let stale = s.edgeMark(atEnd: true)
    for o in down.dropFirst(6) { _ = s.ingest(frame: edgeFrame(page, offset: o, top: toolbar, bottom: nil)) }
    check(stale.map { s.checkEdge($0) == .stale } ?? false, "这一端又变长后，之前记下的推动不能再认定到头")
    check(s.totalHeightPx == 530, "接上新内容后按选区裁剪，高 \(s.totalHeightPx)")
    s.confirmEdge(atEnd: true)
    check(s.totalHeightPx == pageEnd && s.undoLastAppend() && s.totalHeightPx < 530, "撤回后不再保留框外的行")

    // 撤回一端的扩展，另一端认定的页顶照旧保留
    s = session(100..<160, [200, 160, 120, 80, 40, 0])
    s.confirmEdge(atEnd: false)
    for o in down.dropFirst() { _ = s.ingest(frame: edgeFrame(page, offset: o, top: toolbar, bottom: nil)) }
    s.confirmEdge(atEnd: true)
    let both = s.edgeRows
    check(both.top > 0 && both.bottom > 0 && s.undoLastAppend() && s.edgeRows.top == both.top && s.edgeRows.bottom == 0,
          "撤回末尾一段只清末尾：撤回前 \(both)，撤回后 \(s.edgeRows)")

    // 触控板回弹：推到页底后页面被拉出 32 行再弹回。按弹回后的画面截齐，露出的底色不进长图
    for start in [470, 440] {
        s = session(30..<90, Array(down.prefix(while: { $0 <= start })))
        let mark = s.edgeMark(atEnd: true)
        var checks: [ScrollContextStitcher.EdgeCheck] = []
        for o in (start == 470 ? [] : [470]) + [478, 490, 502] { _ = s.ingest(frame: edgeFrame(page, offset: o, top: toolbar, bottom: nil)) }
        if let mark { checks.append(s.checkEdge(mark)) }
        for o in [496, 484, 474, 470, 470] { _ = s.ingest(frame: edgeFrame(page, offset: o, top: toolbar, bottom: nil)) }
        if let mark { checks += [s.checkEdge(mark), s.checkEdge(mark)] }
        let bounced = s.finishAndRender()
        check(checks == [.waiting, .waiting, .reached(new: true)] && bounced?.height == pageEnd && edgeRows(bounced, equal: page, from: 0) == nil,
              "从 \(start) 推到页底回弹：\(checks)，高 \(bounced?.height ?? -1)，应为 \(pageEnd)")
    }

    // 页面停在页底，画面中部却在原地播放动画（滚动驱动的动效）：不算到头
    s = session(30..<90, down)
    if let mark = s.edgeMark(atEnd: true) {
        for phase in 0..<4 { _ = s.ingest(frame: edgeFrame(page, offset: 470, top: toolbar, bottom: nil, animated: phase)) }
        let first = s.checkEdge(mark), second = s.checkEdge(mark)
        check(first != .reached(new: true) && second != .reached(new: true) && s.totalHeightPx == 530,
              "原地动画不算到头：\(first)、\(second)，高 \(s.totalHeightPx)")
    } else { check(false, "页底应能记下推动") }
}

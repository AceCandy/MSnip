import CoreGraphics
import Foundation
import MSnipCore

// 开始截图后、动手滚动前，广告位撑开会把下方正文推下去。只看两帧，这和「吸顶栏 + 往上滚」一模一样。
// 用户闲置时的变化不能写进长图，恢复操作后照常续接。

/// 第 insertAt 行起插入 gap 行空白，下方内容整体下移（广告位撑开）
private func reflowed(_ frame: EffectRaster, insertAt: Int, gap: Int) -> EffectRaster {
    var out = frame
    let rb = frame.width * 4
    out.px.replaceSubrange((insertAt * rb)..<((insertAt + gap) * rb), with: repeatElement(UInt8(255), count: gap * rb))
    out.px.replaceSubrange(((insertAt + gap) * rb)..<(frame.height * rb),
                           with: frame.px[(insertAt * rb)..<((frame.height - gap) * rb)])
    return out
}

private func testIdleReflowIsIgnored() {
    let page = effectArticle(height: 1200), h = 300
    for selection in [nil, 120..<180] as [Range<Int>?] {
        let label = selection == nil ? "整块" : "矮选区"
        let s = ScrollContextStitcher()
        s.setSelection(rows: selection)
        check(s.ingest(frame: page.slice(0, h).image(), userScrolling: false) != .unchanged && s.totalHeightPx > 0,
              "\(label)：首帧在用户动手之前到达，也要照常初始化")
        let kept = s.totalHeightPx
        let ad = reflowed(page.slice(0, h), insertAt: 90, gap: 36).image()
        check(s.ingest(frame: ad, userScrolling: false) == .unchanged && s.totalHeightPx == kept && s.prependedLengthPx == 0,
              "\(label)：闲置时广告撑开推下正文，不能当成往上滚")
        // 广告随后收起（或只是闲置时的一闪），用户开始往下滚：仍和闲置前的帧比较，长图与整页一致
        for offset in stride(from: 40, through: 600, by: 40) { _ = s.ingest(frame: page.slice(offset, h).image(), userScrolling: true) }
        let rows = selection ?? 0..<h
        check(equalPixels(s.finishAndRender(), page.slice(rows.lowerBound, rows.count + 600).image()),
              "\(label)：闲置帧被跳过后，恢复操作照常续接")
    }
}

/// 广告撑开后不再收起，用户接着往下滚：新帧只和撑开后的画面对得上，长图应是撑开后的整页
private func testPersistentIdleReflow() {
    let page = effectArticle(height: 1200), h = 300
    let after = reflowed(page, insertAt: 90, gap: 36)
    for selection in [nil, 120..<180] as [Range<Int>?] {
        let label = selection == nil ? "整块" : "矮选区"
        let s = ScrollContextStitcher()
        s.setSelection(rows: selection)
        _ = s.ingest(frame: page.slice(0, h).image(), userScrolling: false)
        _ = s.ingest(frame: after.slice(0, h).image(), userScrolling: false)
        _ = s.ingest(frame: after.slice(0, h).image(), userScrolling: false)
        for offset in stride(from: 40, through: 600, by: 40) { _ = s.ingest(frame: after.slice(offset, h).image(), userScrolling: true) }
        let rows = selection ?? 0..<h
        check(equalPixels(s.finishAndRender(), after.slice(rows.lowerBound, rows.count + 600).image()),
              "\(label)：闲置时改了样的页面，开始滚动后应从改样后的画面起拼")
    }
}

/// 闲置时弹出的窗口不能顶替首帧：用户点掉弹窗后往下滚，长图里不应出现弹窗
private func testIdleModalNotAdopted() {
    let page = effectArticle(height: 1200), h = 300
    var modal = page.slice(0, h)
    modal.fill(60, 70, 200, 150, 40, 40, 48)
    for selection in [nil, 120..<180] as [Range<Int>?] {
        let label = selection == nil ? "整块" : "矮选区"
        let s = ScrollContextStitcher()
        s.setSelection(rows: selection)
        _ = s.ingest(frame: page.slice(0, h).image(), userScrolling: false)
        _ = s.ingest(frame: modal.image(), userScrolling: false)
        _ = s.ingest(frame: page.slice(0, h).image(), userScrolling: true)   // 点掉弹窗
        for offset in stride(from: 40, through: 600, by: 40) { _ = s.ingest(frame: page.slice(offset, h).image(), userScrolling: true) }
        let rows = selection ?? 0..<h
        check(equalPixels(s.finishAndRender(), page.slice(rows.lowerBound, rows.count + 600).image()),
              "\(label)：闲置时出现又被点掉的弹窗不能画进长图")
    }
}

private func testInputActivityPolicy() {
    typealias A = ScrollInputActivity
    check(A.isActive(secondsSinceInput: 0.4, secondsSinceStart: 10, autoScrolling: false), "1 秒内有输入算正在操作")
    check(!A.isActive(secondsSinceInput: A.window + 0.2, secondsSinceStart: 10, autoScrolling: false), "超过 1 秒没有输入算闲置")
    check(!A.isActive(secondsSinceInput: 0.5, secondsSinceStart: 0.3, autoScrolling: false),
          "开始截图那次点击或快捷键不算操作")
    check(A.isActive(secondsSinceInput: 30, secondsSinceStart: 40, autoScrolling: true), "自动滚动期间一律算正在操作")
    check(A.isActive(secondsSinceInput: .infinity, secondsSinceStart: 5, autoScrolling: false)
          && A.isActive(secondsSinceInput: -1, secondsSinceStart: 5, autoScrolling: false), "读数无效时不拦截")
    check(A.clockAvailable(secondsSinceInputAtStart: 0.2) && !A.clockAvailable(secondsSinceInputAtStart: 600)
          && !A.clockAvailable(secondsSinceInputAtStart: .nan) && !A.clockAvailable(secondsSinceInputAtStart: -3),
          "开始截图时刚有过输入才算读得到输入时间")
    check(!A.clockAvailable(secondsSinceInputAtStart: 30), "上一轮自动滚动的输入时间不能证明新会话能收到手动输入")
}

func testScrollInputActivity() {
    testInputActivityPolicy()
    testIdleReflowIsIgnored()
    testPersistentIdleReflow()
    testIdleModalNotAdopted()
}

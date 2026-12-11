import Foundation
import MSnipCore

// 自动滚动按「滚一步、等停稳、看进度」推进。用模拟页面驱动：滚轮单位换算成像素的比例因应用而异，
// 拼接器隔几次事件才处理一帧，两次处理之间滚过太远就跟丢，回到已知内容里才重新对齐。

private struct SimulatedPage {
    let height: Int, window: Int
    /// 拼接器两次处理之间最多能接受的位移
    var overlapLimit: Double
    var relocks = true
    var pos = 0.0, trackedPos = 0.0
    var seenMax: Int
    var tracked = true
    var lostCount = 0

    init(height: Int, window: Int) {
        self.height = height; self.window = window
        overlapLimit = Double(window) * 0.6
        seenMax = window
    }

    mutating func scroll(px: Double) {
        pos = min(Double(height - window), max(0, pos + px))
    }

    /// 拼接器处理一帧，返回会话会告诉自动滚动的信号
    mutating func process() -> ScrollAutoPilot.Signal? {
        if tracked {
            let d = pos - trackedPos
            if abs(d) > overlapLimit { tracked = false; lostCount += 1; return .lost }
            guard d != 0 else { return nil }
            trackedPos = pos
            seenMax = max(seenMax, Int(pos) + window)
            return .moved
        }
        // 回到已知内容里、重叠够多才重新对齐
        guard relocks, Double(seenMax) - pos >= Double(window) * 0.4 else { return nil }
        tracked = true; trackedPos = pos
        return .realigned
    }
}

/// 返回结束方式、模拟页面和所用的 tick 数。toPx 把一次滚轮单位换成像素，frameEvery 是拼接器隔几个 tick 处理一帧
private func runPilot(_ page: inout SimulatedPage, pxPerUnitGuess: Double = 2, frameEvery: Int = 2,
                      maxTicks: Int = 40_000, toPx: (Int) -> Double) -> (ScrollAutoPilot.End?, Int) {
    var pilot = ScrollAutoPilot(windowPx: page.window, pxPerUnit: pxPerUnitGuess)
    for tick in 0..<maxTicks {
        let now = Double(tick) / 60
        switch pilot.next(now: now, totalPx: page.seenMax) {
        case .scroll(let u): page.scroll(px: toPx(u))
        case .wait: break
        case .finish(let end): return (end, tick)
        }
        if tick % frameEvery == 0, let signal = page.process() { pilot.note(signal, now: now) }
    }
    return (nil, maxTicks)
}

private func testAutoPilotOrdinaryPage() {
    var page = SimulatedPage(height: 20_000, window: 1600)
    let (end, ticks) = runPilot(&page) { Double($0) * 2 }
    check(end == .bottom && page.seenMax == page.height && page.lostCount == 0,
          "普通页面：应一路接到底、不跟丢（结束 \(String(describing: end))，接到 \(page.seenMax)，跟丢 \(page.lostCount)）")
    // 每一步留足重叠的前提下，速度不能比原先连续滚动（约 660 px/s）慢太多
    let seconds = Double(ticks) / 60, speed = Double(page.height - page.window) / seconds
    check(speed > 500, "普通页面：自动滚动速度 \(Int(speed)) px/s 太慢")
}

private func testAutoPilotAmplifiedWheel() {
    // 滚轮被放大 16 倍、拼接器又慢：会跟丢，但应自己往回找、减小步长，最后接到底
    var page = SimulatedPage(height: 16_000, window: 1600)
    let (end, _) = runPilot(&page, frameEvery: 8) { Double($0) * 16 }
    check(end == .bottom && page.seenMax == page.height,
          "放大的滚轮：应自动找回并接到底（结束 \(String(describing: end))，接到 \(page.seenMax)，跟丢 \(page.lostCount) 次）")
}

private func testAutoPilotLineJumps() {
    // 终端按整行跳：每个事件至少滚一行
    var page = SimulatedPage(height: 9000, window: 1400)
    let (end, _) = runPilot(&page) { max(34, Double($0) * 2).rounded() * ($0 < 0 ? -1 : 1) }
    check(end == .bottom && page.seenMax == page.height, "整行跳的终端：应接到底（结束 \(String(describing: end))，接到 \(page.seenMax)）")
}

private func testAutoPilotEnds() {
    var still = SimulatedPage(height: 5000, window: 1600)
    let (end, ticks) = runPilot(&still) { _ in 0 }
    check(end == .notScrolling, "页面不滚动：应报告没有滚动（结束 \(String(describing: end))）")
    check(Double(ticks) / 60 < 4, "页面不滚动：应在几秒内结束，实际 \(Double(ticks) / 60) s")

    var stuck = SimulatedPage(height: 20_000, window: 1600)
    stuck.relocks = false
    let (lost, _) = runPilot(&stuck, frameEvery: 8) { Double($0) * 16 }
    check(lost == .lost, "跟丢后对不回来：两次往回找不成应交给用户（结束 \(String(describing: lost))）")

    // 到底后不应立刻结束：滚到底再加载的列表要等一会儿
    var pilot = ScrollAutoPilot(windowPx: 1600, pxPerUnit: 2)
    var tick = 0, finishedAt: Double?
    pilot.note(.moved, now: 0)
    while tick < 2000, finishedAt == nil {
        let now = Double(tick) / 60
        if case .finish = pilot.next(now: now, totalPx: 1600) { finishedAt = now }
        tick += 1
    }
    check((finishedAt ?? 0) >= 1.5, "到底后至少等 1.5 s 没有新内容才结束，实际 \(finishedAt ?? -1) s")
}

private func testAutoPilotTransientLoss() {
    // 滚动途中一时对不上、停稳后又对齐（出场动画）：不往回滚，接着向前
    var pilot = ScrollAutoPilot(windowPx: 1600, pxPerUnit: 2)
    var sent: [Int] = [], tick = 0, total = 1600
    var lostAt: Int?
    while tick < 600 {
        let now = Double(tick) / 60
        switch pilot.next(now: now, totalPx: total) {
        case .scroll(let u): sent.append(u)
        case .wait: break
        case .finish: tick = 600; continue
        }
        if tick == 10 { pilot.note(.moved, now: now); total += 40 }
        if tick == 14 { pilot.note(.lost, now: now); lostAt = sent.count }
        if tick == 40 { pilot.note(.realigned, now: now); total += 200 }
        if tick > 60, tick % 20 == 0 { pilot.note(.moved, now: now); total += 100 }
        tick += 1
    }
    check(!sent.contains(where: { $0 < 0 }), "停稳前已重新对齐：不应往回滚")
    check(sent.count > (lostAt ?? 0) + 10, "重新对齐后应继续向前滚")
    // 停稳后仍对不上才往回找
    var stuck = ScrollAutoPilot(windowPx: 1600, pxPerUnit: 2)
    var backAt: Int?
    for t in 0..<300 where backAt == nil {
        let now = Double(t) / 60
        if case .scroll(let u) = stuck.next(now: now, totalPx: 1600), u < 0 { backAt = t }
        if t == 5 { stuck.note(.lost, now: now) }
    }
    // 第 5 帧跟丢，至少等 0.8 s（48 帧）才往回滚
    check((backAt ?? 0) >= 5 + 48, "停稳后仍对不上才往回找，实际第 \(backAt ?? -1) 帧")
}

func testScrollAutoPilot() {
    testAutoPilotTransientLoss()
    testAutoPilotOrdinaryPage()
    testAutoPilotAmplifiedWheel()
    testAutoPilotLineJumps()
    testAutoPilotEnds()
}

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

    mutating func report(to pilot: inout ScrollAutoPilot, now: Double) {
        let previous = trackedPos
        guard let signal = process() else { return }
        pilot.note(signal, now: now, movementPx: Int(trackedPos - previous))
    }

    private mutating func process() -> ScrollAutoPilot.Signal? {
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
        if tick % frameEvery == 0 { page.report(to: &pilot, now: now) }
    }
    return (nil, maxTicks)
}

private func testAutoPilotOrdinaryPage() {
    var page = SimulatedPage(height: 20_000, window: 1600)
    let (end, ticks) = runPilot(&page) { Double($0) * 2 }
    check(end == .edge && page.seenMax == page.height && page.lostCount == 0,
          "普通页面：应一路接到底、不跟丢（结束 \(String(describing: end))，接到 \(page.seenMax)，跟丢 \(page.lostCount)）")
    // 每一步留足重叠的前提下，速度不能比原先连续滚动（约 660 px/s）慢太多
    let seconds = Double(ticks) / 60, speed = Double(page.height - page.window) / seconds
    check(speed > 500, "普通页面：自动滚动速度 \(Int(speed)) px/s 太慢")
}

private func testAutoPilotAmplifiedWheel() {
    // 滚轮被放大 16 倍、拼接器又慢：会跟丢，但应自己往回找、减小步长，最后接到底
    var page = SimulatedPage(height: 16_000, window: 1600)
    let (end, _) = runPilot(&page, frameEvery: 8) { Double($0) * 16 }
    check(end == .edge && page.seenMax == page.height,
          "放大的滚轮：应自动找回并接到底（结束 \(String(describing: end))，接到 \(page.seenMax)，跟丢 \(page.lostCount) 次）")
}

private func testAutoPilotLineJumps() {
    // 终端按整行跳：每个事件至少滚一行
    var page = SimulatedPage(height: 9000, window: 1400)
    let (end, _) = runPilot(&page) { max(34, Double($0) * 2).rounded() * ($0 < 0 ? -1 : 1) }
    check(end == .edge && page.seenMax == page.height, "整行跳的终端：应接到底（结束 \(String(describing: end))，接到 \(page.seenMax)）")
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

private func testAutoPilotBeforeWheel() {
    // 鼠标悬停或两步之间才开始的加载动画可能先于下一条滚轮触发失步。
    for (started, relocks) in [(false, true), (false, false), (true, true), (true, false)] {
        var pilot = ScrollAutoPilot(windowPx: 800, pxPerUnit: 1)
        if started {
            var sent = 0
            while case .scroll(let u) = pilot.next(now: 0, totalPx: 800) { sent += u }
            pilot.note(.moved, now: 0.1, movementPx: sent)
            _ = pilot.next(now: 0.6, totalPx: 800 + sent)
        }
        let total = started ? 1000 : 800
        pilot.note(.lost, now: 0.7)
        var forward: [Int] = [], reversed = 0, end: ScrollAutoPilot.End?
        for tick in 1...500 where end == nil {
            let now = 0.7 + Double(tick) / 60
            switch pilot.next(now: now, totalPx: total) {
            case .scroll(let u) where u > 0:
                forward.append(u)
                if relocks && forward.count == 1 { pilot.note(.realigned, now: now, movementPx: u) }
            case .scroll(let u): reversed -= u
            case .finish(let result): end = result
            case .wait: break
            }
        }
        if relocks {
            check(forward.count > 1 && reversed == 0 && end == .edge, "本步滚动前失步，试滚对齐后应继续向前，已滚动 \(started)")
        } else {
            check(forward.count == 1 && reversed == forward.first && reversed <= 12 && end == .lost,
                  "本步滚动前失步，只试一次小步，对不齐退回本步后停止，已滚动 \(started)")
        }
    }
}

// 完整一步已被正文核准，随后静止画面变了。试探失败时只撤回试探，不能倒回已拼好的一步。
private func testAutoPilotLossAfterConfirmedStep() {
    for motion in [200, -200, 120] {
        let forward = motion > 0
        var pilot = ScrollAutoPilot(windowPx: 800, pxPerUnit: 1, towardEnd: forward)
        var sent = 0, extra = 0, back = 0, end: ScrollAutoPilot.End?
        for tick in 0..<500 where end == nil {
            let now = Double(tick) / 60
            switch pilot.next(now: now, totalPx: 800 + (sent == 200 ? abs(motion) : 0)) {
            case .scroll(let u) where u < 0: back -= u
            case .scroll(let u) where sent == 200: extra += u
            case .scroll(let u):
                sent += u
                if sent == 200 {
                    pilot.note(.moved, now: now, movementPx: motion)
                    pilot.note(.lost, now: now)
                }
            case .wait: break
            case .finish(let reason): end = reason
            }
        }
        if abs(motion) == 200 {
            check(extra > 0 && extra <= 100 && back == extra && end == .lost, "整步已接上，补探失败只退回新增位移，方向 \(motion)")
        } else {
            check(extra == 0 && back == 200 && end == .lost, "整步位移没有核准，不能继续向前试探")
        }
    }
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

private func testAutoPilotTargetPointsAndFallback() {
    // 三栏窗口 (1200×800)：左侧栏 0..260，中央正文 260..880，右侧目录/Minimap 880..1200；选区左缘略超窗口 10pt
    let window = CGRect(x: 10, y: 30, width: 1200, height: 800)
    let selection = CGRect(x: 0, y: 30, width: 1210, height: 800)
    let pts = ScrollAutoPilot.targetPoints(selection: selection, window: window)
    check(pts.count == 3, "宽选区应生成主正文列与左右两个备选探测点")
    check(pts[0].x >= 10 + 260 && pts[0].x <= 10 + 880,
          "首选自动滚轮落点 (\(pts[0].x)) 必须落在中央主正文区，避开右侧目录栏与 Minimap (>890)")
    check(pts.allSatisfy { window.contains($0) }, "选区略超窗口边缘时，所有自动滚轮候选点均应收进窗口内")
    check(pts == ScrollAutoPilot.targetPoints(selection: window), "选区只越过边框几处时按窗口内侧定位")

    // 置顶窗口下还有一个小窗口覆盖选区中心。把选区裁到它的宽度会让三个落点都留在静止栏。
    let wide = CGRect(x: 100, y: 217, width: 1303, height: 540)
    let behind = CGRect(x: 0, y: 140, width: 810, height: 572)
    let targets = ScrollAutoPilot.targetPoints(selection: wide, window: behind)
    check(targets == ScrollAutoPilot.targetPoints(selection: wide) && targets[0].x >= wide.minX + 619,
          "只覆盖选区中心的窗口不能把滚轮落点全部挤到左侧")
    let underneath = CGRect(x: 0, y: 160, width: 1512, height: 360)
    check(ScrollAutoPilot.targetPoints(selection: wide, window: underneath) == targets,
          "横向滚动同样不能按背后较矮的窗口压缩选区")

    // 左右分屏：首选点 (probe 0) 落在右侧静态预览不动，自动换到左半屏备选点 (probe 1) 后应一路滚到底
    var page = SimulatedPage(height: 12_000, window: 1600)
    var pilot = ScrollAutoPilot(windowPx: page.window, pxPerUnit: 2, probeCount: 3)
    var end: ScrollAutoPilot.End?
    var switchedToLeftPane = false
    for tick in 0..<40_000 where end == nil {
        let now = Double(tick) / 60
        if pilot.probeIndex == 1 { switchedToLeftPane = true }
        switch pilot.next(now: now, totalPx: page.seenMax) {
        case .scroll(let u):
            if pilot.probeIndex == 1 { page.scroll(px: Double(u) * 2) }
        case .wait: break
        case .finish(let e): end = e
        }
        if tick % 2 == 0 { page.report(to: &pilot, now: now) }
    }
    check(switchedToLeftPane && end == .edge && page.seenMax == page.height,
          "首选落点滚不动时应自动换点探测并拼完可滚分栏：换点=\(switchedToLeftPane) 结束=\(String(describing: end)) 高度=\(page.seenMax)")

    // 全部 3 个候选点都滚不动时仍应正常结束并报告 notScrolling
    var dead = ScrollAutoPilot(windowPx: 1600, pxPerUnit: 2, probeCount: 3)
    var deadEnd: ScrollAutoPilot.End?
    for tick in 0..<1000 where deadEnd == nil {
        if case .finish(let e) = dead.next(now: Double(tick) / 60, totalPx: 1600) { deadEnd = e }
    }
    check(deadEnd == .notScrolling && dead.probeIndex == 2, "全部候选点均不滚动时应测遍备选点后报告 notScrolling")

    // 每次尝试都触发短暂的悬停变化。原位重定位不能延长等待，也不能算已滚到底。
    var still = ScrollAutoPilot(windowPx: 540, pxPerUnit: 1, probeCount: 3)
    var status: ScrollAutoPilot.End?
    for tick in 0..<500 where status == nil {
        let now = Double(tick) / 60
        if case .finish(let end) = still.next(now: now, totalPx: 540) { status = end }
        if tick % 30 == 2 { still.note(.lost, now: now) }
        if tick % 30 == 4 { still.note(.realigned, now: now, movementPx: 0) }
    }
    check(status == .notScrolling && still.probeIndex == 2, "原位重定位没有滚动，不能触发页端补行或跳过备用落点")
}

private func testAutoPilotDirectionsAndRetryBudget() {
    for axis in ScrollStitchAxis.allCases {
        for forward in [true, false] {
            var pilot = ScrollAutoPilot(windowPx: 1200, pxPerUnit: 2, axis: axis, towardEnd: forward)
            let delta: Int32 = forward ? -9 : 9
            let wheel = pilot.wheelDeltas(units: 9)
            check(wheel.x == (axis == .horizontal ? delta : 0) && wheel.y == (axis == .vertical ? delta : 0),
                  "自动推进只发送所选轴的事件")
            let back = pilot.wheelDeltas(units: -9)
            check(back.x == -wheel.x && back.y == -wheel.y, "找回时须沿同一轴反向")
            _ = pilot.next(now: 0, totalPx: 1200)
            pilot.note(.moved, now: 0.01, movementPx: forward ? -10 : 10)
            check(pilot.inverted && pilot.wheelDeltas(units: 9) == back, "走反时纠正第三方滚轮工具的反转")
        }
    }
    var pilot = ScrollAutoPilot(windowPx: 1200, pxPerUnit: 2)
    var advanced = 0, reversed = 0, end: ScrollAutoPilot.End?
    for tick in 0..<500 where end == nil {
        let now = Double(tick) / 60
        switch pilot.next(now: now, totalPx: 1200) {
        case .scroll(let units) where units > 0: advanced += units
        case .scroll(let units): reversed -= units
        case .finish(let reason): end = reason
        case .wait: break
        }
        if tick == 6 { pilot.note(.lost, now: now) }
    }
    check(end == .lost && advanced > 0 && reversed == advanced, "自动寻回最多退回本步起点，不额外滚过已截内容")

    // 单帧反向惯性/回弹误触发反转时，若下一步验证没有正向推进，应自动恢复正常方向且不确认反转
    var falseFlip = ScrollAutoPilot(windowPx: 800, pxPerUnit: 1, probeCount: 3)
    _ = falseFlip.next(now: 0, totalPx: 800)
    falseFlip.note(.moved, now: 0.02, movementPx: -20)
    check(falseFlip.inverted && !falseFlip.invertedConfirmed, "首帧反向仅临时试探，尚未核准跨会话反转")
    var revertedTick: Int?
    for tick in 1..<400 where revertedTick == nil {
        _ = falseFlip.next(now: Double(tick) / 60, totalPx: 800)
        if !falseFlip.inverted { revertedTick = tick }
    }
    check(revertedTick != nil && !falseFlip.inverted && !falseFlip.invertedConfirmed, "反转验证步未正向推进时应自动恢复正常方向")

    // 继承自旧会话的反转标记在页顶完全滚不动时，应自动退回正常方向并重新从首点开始探测
    var staleInv = ScrollAutoPilot(windowPx: 800, pxPerUnit: 1, probeCount: 3, inverted: true)
    var recoveredNormal = false
    for tick in 0..<800 {
        let now = Double(tick) / 60
        if case .scroll(let u) = staleInv.next(now: now, totalPx: 800) {
            // 正常方向（向下 delta < 0）才会滚动，反转方向（向上 delta > 0）顶住页顶不动
            if staleInv.wheelDeltas(units: u).y < 0 {
                staleInv.note(.moved, now: now, movementPx: u)
                recoveredNormal = true
                break
            }
        }
    }
    check(recoveredNormal && !staleInv.inverted && staleInv.probeIndex == 0, "继承的反转方向在页顶无响应时应自动回退正常方向")
}

/// 键盘、滚动条或网页自身可能直接改变位置，系统没有发出滚轮事件。
private func testAutoPilotYieldsOnReversal() {
    for axis in ScrollStitchAxis.allCases {
        for towardEnd in [true, false] {
            let sign = towardEnd ? 1 : -1
            var pilot = ScrollAutoPilot(windowPx: 1200, pxPerUnit: 1, axis: axis, towardEnd: towardEnd)
            _ = pilot.next(now: 0, totalPx: 2300)
            pilot.note(.moved, now: 0.1, movementPx: -sign * 300, viewportPx: 600)
            check(!pilot.shouldYield && pilot.inverted, "第一步反向应校正滚轮工具，不能直接退出")
            pilot.note(.moved, now: 0.2, movementPx: sign * 120)
            pilot.note(.moved, now: 0.3, movementPx: -sign * 200)
            check(!pilot.shouldYield, "三分之一视口内的回弹应交给页端判定")
            var interrupted = pilot
            interrupted.note(.lost, now: 0.31)
            interrupted.note(.realigned, now: 0.34, movementPx: -sign * 12)
            check(interrupted.shouldYield, "自动回退前短暂失配不能清掉已经实测的反向位移")
            var resumed = pilot
            resumed.note(.lost, now: 0.31)
            resumed.note(.realigned, now: 0.34, movementPx: sign * 12)
            resumed.note(.moved, now: 0.36, movementPx: -sign * 12)
            check(!resumed.shouldYield, "重新定位后向前推进时，不能把两次短暂回弹相加")
            pilot.note(.moved, now: 0.4, movementPx: sign * 60)
            pilot.note(.moved, now: 0.5, movementPx: -sign * 80)
            check(!pilot.shouldYield, "两次回弹之间有前进时不能累计为手动接管")
            var recovery = pilot
            pilot.note(.moved, now: 0.6, movementPx: -sign * 130)
            check(pilot.shouldYield, "已确认的反向移动超过回弹范围应交还控制权 \(axis) 末端 \(towardEnd)")
            // 实测 Chrome 向上接管后，已经发出的 4 次小步仍可能各向下走 12 px。
            var resume = ScrollAutoPilot.Direction(towardEnd: towardEnd)
            resume.stopped(at: 1)
            resume.moved(-402 * sign, at: 1)
            for tick in 1...4 { resume.moved(12 * sign, at: 1 + Double(tick) / 60) }
            check(resume.towardEnd != towardEnd, "不能被接管后残留的小步改回原方向")
            resume.moved(sign, at: 1.4)
            check(resume.towardEnd == towardEnd, "停稳后的小步折返应改变方向")
            resume.stopped(at: 2)
            resume.wheel(towardEnd: !towardEnd, at: 2)
            resume.moved(48 * sign, at: 2.08)
            check(resume.towardEnd != towardEnd, "接管滚轮优先于滞后的画面")
            resume.wheel(towardEnd: towardEnd, at: 2.1)
            check(resume.towardEnd == towardEnd, "用户再次主动折返时立即改方向")
            recovery.note(.lost, now: 0.6)
            _ = recovery.next(now: 1.5, totalPx: 2300)
            recovery.note(.realigned, now: 1.6, movementPx: -sign * 280)
            check(!recovery.shouldYield, "自动找回位置时不应误判用户接管")
        }
    }
}

private func testPilotUsesViewportMotion() {
    // 先在已有内容内回看：长图既可能完全没长，也可能因为补齐页端变长。
    // 跨段重新定位时，已知成图长度变化，但两段之间的位移未知，不能重新估算滚轮倍率。
    for (growth, newSegment) in [(0, false), (1200, false), (1202, true)] {
        var pilot = ScrollAutoPilot(windowPx: 800, pxPerUnit: 2, towardEnd: false)
        var first = 0, second = 0, waiting = false
        steps: for tick in 0...90 {
            let time = Double(tick) / 60
            switch pilot.next(now: time, totalPx: 2400 + (waiting ? growth : 0)) {
            case .scroll(let u):
                if waiting { second += u }
                else {
                    first += u
                    pilot.note(newSegment ? .realigned : .moved, now: time, movementPx: newSegment ? 0 : -4 * u, viewportPx: 360)
                }
            case .wait:
                if second > 0 { break steps }
                waiting = true
            case .finish: break steps
            }
        }
        check(first == 100 && second == (newSegment ? 72 : 48) && pilot.pxPerUnit == (newSegment ? 2 : 3),
              "折返按真实移动校准，下一步按正文长度走。\(first) / \(second) / \(pilot.pxPerUnit)")
    }
}

func testScrollAutoPilot() {
    testAutoPilotYieldsOnReversal()
    testAutoPilotLossAfterConfirmedStep()
    testAutoPilotBeforeWheel()
    testPilotUsesViewportMotion()
    testAutoPilotDirectionsAndRetryBudget()
    testAutoPilotTargetPointsAndFallback()
    testAutoPilotTransientLoss()
    testAutoPilotOrdinaryPage()
    testAutoPilotAmplifiedWheel()
    testAutoPilotLineJumps()
    testAutoPilotEnds()
}

import CoreGraphics

/// 自动滚动的节奏：滚一步、等画面停稳、看拼接进度再滚。四个方向共用同一套恢复逻辑。
/// 只做决定、不发事件：`AutoScroller` 每 1/60 s 调一次 `next`，按返回的指令发合成滚轮，
/// 会话把拼接结果用 `note` 告诉它。不同应用一个滚轮单位滚动的距离差别很大（滚轮工具放大、终端按整行跳），
/// 所以按实际视口位移校准，再按排除固定栏后的正文长度定配额。
/// 滚动途中一时对不上（随滚动出场的动画、懒加载）很常见：先停止推进、等画面停稳，停稳后仍没对齐才往回找。
public struct ScrollAutoPilot: Sendable {
    public enum Command: Equatable, Sendable {
        /// 发一次滚轮：正数向前（长图变长的方向），负数往回。单位是滚轮的像素单位
        case scroll(Int)
        case wait
        case finish(End)
    }

    public enum End: String, Equatable, Sendable {
        /// 沿选定方向移动过，之后连续两步没有进展。
        case edge
        /// 从开始就没有滚动
        case notScrolling
        /// 跟丢后两次往回找都没有对齐
        case lost
    }

    public enum Signal: Sendable {
        /// 接上了新内容，或在已有内容里移动
        case moved
        /// 拼接器跟丢
        case lost
        /// 跟丢后重新对齐
        case realigned
    }

    /// 首步取采集帧高的 25%，之后 40%：两帧之间始终留一半以上的重叠
    static let firstTarget = 0.25, target = 0.40
    /// 每次事件最多滚过采集帧高的 5%，拼接器处理慢、隔几帧才看一次时也不会滚过头
    static let tickTarget = 0.05, maxChunk = 12
    /// 发完一步后至少等 0.25 s，且连续 0.18 s 没有进展才算停稳；最多等 1.2 s
    static let minSettle = 0.25, minQuiet = 0.18, maxSettle = 1.2
    /// 连续两步没有进展、且最近 1.5 s 没有移动才算到底：给「滚到底再加载」的列表留出时间
    static let idleSteps = 2, idleTime = 1.5
    /// 先找回本步的七成，再找剩下的三成，不越过本次发送的总量。
    static let backRatio = 0.7, recoverWait = 1.5
    /// 滚动途中跟丢后先等 0.8 s：出场动画一般 0.5–1 s 演完，停稳的帧往往能自己对齐
    static let lostSettle = 0.8

    /// 交还控制权时，已发出的滚轮事件仍可能晚几帧才出现在画面里。
    /// 这段时间有用户滚轮就按它的方向，否则看净位移。停稳后每次折返都可以改变方向。
    package struct Direction {
        package private(set) var towardEnd: Bool
        private var settleUntil = -Double.infinity
        private var netPx: Int?

        package init(towardEnd: Bool = true) { self.towardEnd = towardEnd }

        package mutating func stopped(at now: Double) {
            settleUntil = now + ScrollAutoPilot.minSettle
            netPx = 0
        }

        package mutating func wheel(towardEnd: Bool, at now: Double) {
            guard now < settleUntil else { return }
            self.towardEnd = towardEnd
            netPx = nil
        }

        package mutating func moved(_ delta: Int, at now: Double) {
            guard delta != 0 else { return }
            if now >= settleUntil {
                towardEnd = delta > 0
            } else if let netPx {
                let total = netPx + delta
                self.netPx = total
                if total != 0 { towardEnd = total > 0 }
            }
        }
    }

    private enum Phase: Sendable {
        case moving(quota: Int)
        case settling(since: Double)
        case backing(left: Int)
        case awaiting(since: Double)
    }

    public let axis: ScrollStitchAxis
    public let towardEnd: Bool
    public private(set) var inverted: Bool
    /// 反转方向须经实际正向推进核准后才跨会话记忆，避免单帧惯性/回弹误翻后把后续页面卡死在反方向
    package private(set) var invertedConfirmed = false
    private var directionChecked = false
    private var verifyInvertedStep = 0
    private var uninvertTried = false
    /// 真实滚轮由会话立即接管。页面直接改变位置时，只在已经按预期移动后核对反向距离。
    private var reversePx: Int?
    package var shouldYield: Bool { (reversePx ?? 0) > windowPx / 3 }
    private var windowPx: Int
    private let probeCount: Int
    public private(set) var pxPerUnit: Double
    public private(set) var probeIndex = 0
    private var phase = Phase.moving(quota: 0)
    private var quota = 0
    private var stepSent = 0, backRemaining = 0
    private var stepMotion = 0
    private var stepStartPx = 0
    private var lastMotion = -Double.infinity
    private var progressed = false, everMoved = false
    private var lostAt: Double?
    private var idle = 0
    private var recoveryTotal: Int?, stalledRecoveries = 0

    /// - Parameters:
    ///   - windowPx: 沿滚动轴的采集长度（纵向取高度，横向取宽度）
    ///   - pxPerUnit: 一个滚轮单位预计滚动的像素，通常取屏幕缩放倍数
    ///   - probeCount: 候选落点数；首步完全未触发页面滚动时依次换点探测，全部滚不动再结束
    public init(windowPx: Int, pxPerUnit: Double, probeCount: Int = 1, axis: ScrollStitchAxis = .vertical,
                towardEnd: Bool = true, inverted: Bool = false) {
        self.axis = axis
        self.towardEnd = towardEnd
        self.inverted = inverted
        self.windowPx = max(1, windowPx)
        self.probeCount = max(1, probeCount)
        self.pxPerUnit = min(20, max(0.2, pxPerUnit))
        quota = units(Self.firstTarget)
        phase = .moving(quota: quota)
    }

    /// 正数沿用户选择的方向走，负数仅用来重新定位。Quartz 向下、向右都是负值。
    public func wheelDeltas(units: Int) -> (x: Int32, y: Int32) {
        let value = Int32(clamping: units)
        let delta = towardEnd != inverted ? 0 &- value : value
        return axis == .horizontal ? (delta, 0) : (0, delta)
    }

    /// 计算选区内的自动滚轮候选落点（与选区同一左上角逻辑坐标系）：
    /// - 选区略超所属窗口边缘时先收进窗口内；
    /// - 首选偏中右正文列 (56%, 55%)，同时避开左侧固定目录 (<28%)、右侧目录/检查器/Minimap/滚动条 (>72%) 与正中播放控件；
    /// - 备选左半 (30%, 52%) 与右半 (78%, 52%)，兼容可滚区在一侧的分屏窗口。
    public static func targetPoints(selection: CGRect, window: CGRect? = nil) -> [CGPoint] {
        var box = selection
        if let window, ScrollContextGeometry.fits(selection, in: window) {
            box = selection.intersection(window)
        }
        guard box.width >= 120 else {
            return [CGPoint(x: box.midX, y: box.minY + box.height * 0.55)]
        }
        return [
            CGPoint(x: box.minX + box.width * 0.56, y: box.minY + box.height * 0.55),
            CGPoint(x: box.minX + box.width * 0.30, y: box.minY + box.height * 0.52),
            CGPoint(x: box.minX + box.width * 0.78, y: box.minY + box.height * 0.52)
        ]
    }

    private func units(_ fraction: Double) -> Int {
        max(1, min(4000, Int((Double(windowPx) * fraction / pxPerUnit).rounded())))
    }

    private var chunk: Int { max(1, min(Self.maxChunk, units(Self.tickTarget))) }

    private var recovering: Bool {
        switch phase {
        case .backing, .awaiting: return true
        default: return false
        }
    }

    public mutating func note(_ signal: Signal, now: Double, movementPx: Int = 0, viewportPx: Int = 0) {
        if viewportPx > 0 { windowPx = viewportPx }
        if signal == .moved || (signal == .realigned && movementPx != 0) {
            lastMotion = now
            if movementPx != 0 { progressed = true; everMoved = true }
            // 自动回退前重新对齐，位移仍是相对最后一次锁定的位置。短暂失配不能吞掉用户的折返。
            if !recovering {
                let progress = towardEnd ? movementPx : -movementPx
                if progress > 0 { reversePx = 0 }
                else if let reversePx { self.reversePx = reversePx - progress }
            }
        }
        switch signal {
        case .moved:
            stepMotion += movementPx
            let forward = towardEnd ? movementPx > 0 : movementPx < 0
            if inverted, forward {
                invertedConfirmed = true
                verifyInvertedStep = 0
            }
            // 只用第一次主动推进的实际位移检测第三方滚轮反转。找回位置时的反向移动不算。
            if !directionChecked, stepSent > 0, movementPx != 0 {
                directionChecked = true
                if !forward {
                    inverted.toggle()
                    verifyInvertedStep = inverted ? 1 : 0
                    if !inverted { invertedConfirmed = false }
                }
            }
        case .lost:
            guard !recovering else { return }
            if lostAt == nil { lostAt = now }
            if case .moving = phase {
                // 悬停或加载动画可能先于本步的首个滚轮事件。只试一次小步，失败只退回试探量。
                phase = stepSent == 0
                    ? .moving(quota: min(chunk, quota))
                    : .settling(since: now)
            }
        case .realigned:
            lostAt = nil
            guard recovering else { stepMotion += movementPx; return }
            quota = max(1, quota / 2)
            idle = 0
            beginStep()
        }
    }

    private mutating func beginStep() {
        stepSent = 0; stepMotion = 0; progressed = false
        if verifyInvertedStep == 1 { verifyInvertedStep = 2 }
        phase = .moving(quota: quota)
    }

    /// totalPx：长图当前的总像素长度
    public mutating func next(now: Double, totalPx: Int) -> Command {
        switch phase {
        case .moving(let target):
            if stepSent == 0 { stepStartPx = totalPx }
            guard stepSent < target else {
                phase = .settling(since: now)
                return .wait
            }
            let c = min(chunk, target - stepSent)
            stepSent += c
            return .scroll(c)
        case .settling(let since):
            let settled = now - since >= Self.minSettle && now - lastMotion >= Self.minQuiet
            guard settled || now - since >= Self.maxSettle else { return .wait }
            if let lostAt {
                // 即使接近停稳超时才失步，也等足动画结束的时间。
                guard now - lostAt >= Self.lostSettle else { return .wait }
                // 完整一步的视口位移已核准，停住后才出现的变化不应导致整步倒退。
                // 单独试滚 1/8 屏，保留失步状态。仍对不齐只退回试滚量，短步不能再次触发。
                let moved = towardEnd ? stepMotion : -stepMotion
                let expected = Double(stepSent) * pxPerUnit
                if stepSent == quota, moved >= windowPx / 5, moved <= windowPx / 2,
                   abs(Double(moved) - expected) <= expected * 0.02 {
                    quota = units(Self.firstTarget / 2)
                    beginStep()
                    self.lostAt = now
                    return .wait
                }
                self.lostAt = nil
                if let recoveryTotal, totalPx <= recoveryTotal { stalledRecoveries += 1 }
                else { recoveryTotal = totalPx; stalledRecoveries = 0 }
                // 同一处反复失步又找回时不无限来回滚。
                guard stepSent > 0, stalledRecoveries < 2 else { return .finish(.lost) }
                directionChecked = true
                reversePx = nil
                let first = max(1, Int(Double(stepSent) * Self.backRatio))
                backRemaining = stepSent - first
                phase = .backing(left: first)
                return .wait
            }
            // 若上一步误判了第三方滚轮反转，验证步没有正向推进时立即恢复正常方向。
            if verifyInvertedStep == 2 {
                verifyInvertedStep = 0
                if inverted, !invertedConfirmed {
                    inverted = false
                    uninvertTried = true
                    idle = 0
                    beginStep()
                    return .wait
                }
            }
            // 原位重新锁定不表示页面动过。跨段定位没有可比坐标，但确实接到了新的内容。
            if progressed || (stepStartPx > 0 && totalPx > stepStartPx) {
                if !progressed { lastMotion = now }
                everMoved = true
                idle = 0
                // 跨段、补行和回弹都会改写总长度。只有同一坐标系里的实测位移可以校准滚轮。
                if stepMotion != 0, stepSent > 0 {
                    let measured = Double(abs(stepMotion)) / Double(stepSent)
                    pxPerUnit = min(20, max(0.2, (pxPerUnit + measured) / 2))
                }
                quota = units(Self.target)
            } else if !everMoved, probeIndex + 1 < probeCount {
                probeIndex += 1
            } else if !everMoved, inverted, !uninvertTried {
                // 继承自上一会话的反转标志若导致全候选点无响应，自动回退正常方向重试
                inverted = false
                invertedConfirmed = false
                uninvertTried = true
                directionChecked = false
                probeIndex = 0
                idle = 0
            } else {
                idle += 1
                if idle >= Self.idleSteps && now - lastMotion >= Self.idleTime {
                    return .finish(everMoved ? .edge : .notScrolling)
                }
            }
            beginStep()
            return .wait
        case .backing(let left):
            guard left > 0 else {
                phase = .awaiting(since: now)
                return .wait
            }
            let c = min(chunk, left)
            phase = .backing(left: left - c)
            return .scroll(-c)
        case .awaiting(let since):
            guard now - since >= Self.recoverWait else { return .wait }
            guard backRemaining > 0 else { return .finish(.lost) }
            phase = .backing(left: backRemaining)
            backRemaining = 0
            return .wait
        }
    }
}

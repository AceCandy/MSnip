/// 自动滚动的节奏：滚一步、等画面停稳、看拼接进度再滚；跟丢时先往回找，找不回才交给用户。
/// 只做决定、不发事件：`AutoScroller` 每 1/60 s 调一次 `next`，按返回的指令发合成滚轮，
/// 会话把拼接结果用 `note` 告诉它。不同应用一个滚轮单位滚动的距离差别很大（滚轮工具放大、终端按整行跳），
/// 所以按每一步实际接上的像素估计换算比例，下一步据此定配额，始终让相邻两帧有足够的重叠。
/// 滚动途中一时对不上（随滚动出场的动画、懒加载）很常见：先停止推进、等画面停稳，停稳后仍没对齐才往回找。
public struct ScrollAutoPilot: Sendable {
    public enum Command: Equatable, Sendable {
        /// 发一次滚轮：正数向前（长图变长的方向），负数往回。单位是滚轮的像素单位
        case scroll(Int)
        case wait
        case finish(End)
    }

    public enum End: Equatable, Sendable {
        /// 滚动过，之后连续两步没有进展
        case bottom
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
    /// 跟丢后往回滚本步已发送量的 70%，每次最多等 1.5 s 对齐，两次不成就放弃
    static let backRatio = 0.7, recoverWait = 1.5, maxRetries = 2
    /// 滚动途中跟丢后先等 0.8 s：出场动画一般 0.5–1 s 演完，停稳的帧往往能自己对齐
    static let lostSettle = 0.8

    private enum Phase: Sendable {
        case moving(sent: Int, quota: Int)
        case settling(since: Double)
        case backing(left: Int)
        case awaiting(since: Double)
    }

    private let windowPx: Int
    public private(set) var pxPerUnit: Double
    private var phase: Phase
    private var quota: Int
    private var stepStartTotal: Int?
    private var stepSent = 0, backAmount = 0
    private var lastMotion = -Double.infinity
    private var progressed = false, everMoved = false
    private var lostAt: Double?
    private var idle = 0, retries = 0

    /// - Parameters:
    ///   - windowPx: 采集帧高（像素）
    ///   - pxPerUnit: 一个滚轮单位预计滚动的像素，通常取屏幕缩放倍数
    public init(windowPx: Int, pxPerUnit: Double) {
        self.windowPx = max(1, windowPx)
        self.pxPerUnit = min(20, max(0.2, pxPerUnit))
        quota = 0
        phase = .moving(sent: 0, quota: 0)
        quota = units(Self.firstTarget)
        phase = .moving(sent: 0, quota: quota)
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

    public mutating func note(_ signal: Signal, now: Double) {
        switch signal {
        case .moved:
            lastMotion = now; progressed = true; everMoved = true
        case .lost:
            guard !recovering else { return }
            if lostAt == nil { lostAt = now }
            if case .moving = phase { phase = .settling(since: now) }
        case .realigned:
            lastMotion = now; everMoved = true; lostAt = nil
            guard recovering else { progressed = true; return }
            quota = max(1, quota / 2)
            retries = 0
            beginStep()
        }
    }

    private mutating func beginStep() {
        stepStartTotal = nil; stepSent = 0; progressed = false
        phase = .moving(sent: 0, quota: quota)
    }

    /// totalPx：长图当前的总像素长度
    public mutating func next(now: Double, totalPx: Int) -> Command {
        if stepStartTotal == nil { stepStartTotal = totalPx }
        switch phase {
        case .moving(let sent, let q):
            guard sent < q else {
                phase = .settling(since: now)
                return .wait
            }
            let c = min(chunk, q - sent)
            phase = .moving(sent: sent + c, quota: q)
            stepSent += c
            return .scroll(c)
        case .settling(let since):
            let settled = now - since >= Self.minSettle && now - lastMotion >= Self.minQuiet
                && lostAt.map({ now - $0 >= Self.lostSettle }) ?? true
            guard settled || now - since >= Self.maxSettle else { return .wait }
            if lostAt != nil {
                lostAt = nil
                backAmount = max(chunk, Int(Double(stepSent) * Self.backRatio))
                phase = .backing(left: backAmount)
                return .wait
            }
            if progressed {
                idle = 0
                let grown = totalPx - (stepStartTotal ?? totalPx)
                if grown > 0, stepSent > 0 {
                    let measured = Double(grown) / Double(stepSent)
                    pxPerUnit = min(20, max(0.2, (pxPerUnit + measured) / 2))
                }
                quota = units(Self.target)
            } else {
                idle += 1
                if idle >= Self.idleSteps && now - lastMotion >= Self.idleTime {
                    return .finish(everMoved ? .bottom : .notScrolling)
                }
            }
            beginStep()
            stepStartTotal = totalPx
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
            retries += 1
            if retries >= Self.maxRetries { return .finish(.lost) }
            phase = .backing(left: backAmount)
            return .wait
        }
    }
}

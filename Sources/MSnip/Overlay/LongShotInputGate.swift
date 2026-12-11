import CoreGraphics
import Foundation
import MSnipCore

/// 判断用户是否正在操作，规则见 `ScrollInputActivity`。
/// 系统只给出最近一次某类输入距今的秒数，不含按了什么键、滚了多少，也不需要额外权限。
/// 取景帧在后台线程到达，状态用锁保护。
final class LongShotInputGate: @unchecked Sendable {
    /// 触控板和滚轮（含惯性）、键盘翻页、拖动滚动条或点按钮都会让页面移动
    private static let inputTypes: [CGEventType] = [
        .scrollWheel, .keyDown, .leftMouseDown, .leftMouseDragged,
        .rightMouseDown, .otherMouseDown, .otherMouseDragged,
    ]

    private let lock = NSLock()
    private var startUptime: TimeInterval = 0
    private var enabled = false
    private var autoScrolling = false

    private static func secondsSinceInput() -> Double {
        inputTypes.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? .infinity
    }

    /// 开始取景时调用。读不到可信的输入时间时，本次会话把每一帧都当作正在操作。
    func begin() {
        let available = ScrollInputActivity.clockAvailable(secondsSinceInputAtStart: Self.secondsSinceInput())
        if !available { MSnipLog.info(.capture, "Long screenshot: input clock unavailable, idle gating off") }
        lock.withLock {
            startUptime = ProcessInfo.processInfo.systemUptime
            enabled = available
            autoScrolling = false
        }
    }

    func setAutoScrolling(_ running: Bool) {
        lock.withLock { autoScrolling = running }
    }

    var userScrolling: Bool {
        let (start, on, auto) = lock.withLock { (startUptime, enabled, autoScrolling) }
        guard on else { return true }
        return ScrollInputActivity.isActive(secondsSinceInput: Self.secondsSinceInput(),
                                            secondsSinceStart: ProcessInfo.processInfo.systemUptime - start,
                                            autoScrolling: auto)
    }
}

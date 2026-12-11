import AppKit
import MSnipCore
import ApplicationServices
import CoreGraphics
import Foundation

/// 长截图自动滚轮控制器：
/// 启动时自动将光标移至选区内侧安静边缘（避免点完按钮光标留在选区外导致滚不动，也避开中央内容 Hover 高亮），
/// 以 60Hz 按 `ScrollAutoPilot` 的指令投递像素级滚轮事件：滚一步、等画面停稳、看拼接进度再滚，跟丢时先往回找。
/// 结束时若用户未挪动鼠标则礼貌还原原光标位，用户自己往上拨滚轮时立即中断。
///
/// 事件带 `scrollCount`：Mos 这类滚轮工具据此把它当作触控板事件放行。不带时，开了「反转方向」的 Mos 会把
/// 「向下」翻成向上，还按平滑设置放大约 8 倍（实测往上滚了 134 行）。其他工具若仍把方向翻转，
/// 长截图会话发现内容接到了开头就调用 `reverseDirection()`，本次运行期间都按反方向发送。
@MainActor
final class AutoScroller {
    var onStateChanged: ((Bool) -> Void)?
    /// 节奏控制器决定结束时调用（在 onStateChanged(false) 之后）
    var onFinished: ((ScrollAutoPilot.End) -> Void)?
    /// 长图当前的总像素长度，由会话按拼接结果缓存，不在定时器里等拼接器的锁
    var progress: () -> Int = { 0 }

    private var timer: Timer?
    private var pilot: ScrollAutoPilot?
    private var wheelMonitor: Any?
    private var savedCursorQuartz: CGPoint?
    private var warpedCursorQuartz: CGPoint?
    private(set) var isRunning = false
    /// 向前（往下）滚动时滚轮值的符号：负数为向下。被其他工具翻转方向时取反，App 运行期间保持
    private static var forwardSign: Int32 = -1
    /// 自己发出的滚轮事件带这个标记：方向被别的工具翻转后，不能被当成用户往上拨而停下
    private static let syntheticTag: Int64 = 0x4D53_6E70

    /// 实际滚动方向与预期相反（内容接到了开头）时调用，之后都按反方向发送
    func reverseDirection() {
        Self.forwardSign = -Self.forwardSign
    }

    /// - Parameters:
    ///   - windowPx: 采集帧高（像素），决定每一步滚多远
    ///   - pxPerUnit: 一个滚轮单位预计滚动的像素（屏幕缩放倍数），之后按实际接上的长度修正
    func toggle(targetQuartzPoint: CGPoint, windowPx: Int, pxPerUnit: Double, onRequireAccessibility: () -> Void) {
        if isRunning {
            stop()
        } else {
            start(targetQuartzPoint: targetQuartzPoint, windowPx: windowPx, pxPerUnit: pxPerUnit,
                  onRequireAccessibility: onRequireAccessibility)
        }
    }

    /// 会话把拼接结果告诉节奏控制器
    func note(_ signal: ScrollAutoPilot.Signal) {
        pilot?.note(signal, now: ProcessInfo.processInfo.systemUptime)
    }

    func start(targetQuartzPoint: CGPoint, windowPx: Int, pxPerUnit: Double, onRequireAccessibility: () -> Void) {
        guard !isRunning else { return }
        guard AXIsProcessTrusted() else {
            onRequireAccessibility()
            return
        }

        // 记录原始光标并将光标落入目标可滚区域内部，确保 macOS 将 HID 滚轮事件准确路由到目标滚动视图
        savedCursorQuartz = CGEvent(source: nil)?.location
        CGWarpMouseCursorPosition(targetQuartzPoint)
        CGAssociateMouseAndMouseCursorPosition(1)
        warpedCursorQuartz = targetQuartzPoint

        isRunning = true
        pilot = ScrollAutoPilot(windowPx: windowPx, pxPerUnit: pxPerUnit)
        onStateChanged?(true)

        // 若用户自己向上拨动滚轮，立即礼貌停止自动滚动，不与手指抢控制权
        wheelMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] ev in
            if ev.scrollingDeltaY > 4.0, ev.cgEvent?.getIntegerValueField(.eventSourceUserData) != Self.syntheticTag {
                Task { @MainActor [weak self] in self?.stop() }
            }
        }

        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, var pilot = self.pilot else { return }
                let command = pilot.next(now: ProcessInfo.processInfo.systemUptime, totalPx: self.progress())
                self.pilot = pilot
                switch command {
                case .scroll(let units): Self.post(units: units, at: targetQuartzPoint)
                case .wait: break
                case .finish(let end):
                    self.stop()
                    self.onFinished?(end)
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// units 为正向前、为负往回
    private static func post(units: Int, at point: CGPoint) {
        guard let ev = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: Int32(clamping: units) * forwardSign,
            wheel2: 0,
            wheel3: 0
        ) else { return }
        ev.setIntegerValueField(.scrollWheelEventScrollCount, value: 1)
        ev.setIntegerValueField(.eventSourceUserData, value: syntheticTag)
        ev.location = point
        ev.post(tap: .cghidEventTap)
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        pilot = nil
        timer?.invalidate()
        timer = nil
        if let m = wheelMonitor {
            NSEvent.removeMonitor(m)
            wheelMonitor = nil
        }
        // 仅当用户未自行挪动鼠标时还原光标到原按钮位置，绝不与用户抢光标
        if let saved = savedCursorQuartz, let warped = warpedCursorQuartz,
           let cur = CGEvent(source: nil)?.location,
           hypot(cur.x - warped.x, cur.y - warped.y) <= 18.0 {
            CGWarpMouseCursorPosition(saved)
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        savedCursorQuartz = nil
        warpedCursorQuartz = nil
        onStateChanged?(false)
    }
}

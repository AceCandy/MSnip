import AppKit
import MSnipCore
import ApplicationServices
import CoreGraphics
import Foundation

/// 长截图自动滚轮控制器：
/// 启动时自动将光标移至选区内侧安静边缘（避免点完按钮光标留在选区外导致滚不动，也避开中央内容 Hover 高亮），
/// 以 60Hz 按 `ScrollAutoPilot` 的指令投递像素级滚轮事件：滚一步、等画面停稳、看拼接进度再滚，跟丢时先往回找。
/// 用户接管时把光标留在原处；正常结束时若用户未挪动鼠标则还原位置。
///
/// 事件带 `scrollCount`：Mos 这类滚轮工具据此把它当作触控板事件放行。不带时，开了「反转方向」的 Mos 会把
/// 「向下」翻成向上，还按平滑设置放大约 8 倍（实测往上滚了 134 行）。其他工具若仍把方向翻转，
/// 用第一步实际位移校准，纵横轴分开记忆。
@MainActor
final class AutoScroller {
    var onStateChanged: ((Bool) -> Void)?
    /// 节奏控制器决定结束时调用（在 onStateChanged(false) 之后）
    var onFinished: ((ScrollAutoPilot.End) -> Void)?
    /// 长图当前的总像素长度，由会话按拼接结果缓存，不在定时器里等拼接器的锁
    var progress: () -> Int = { 0 }

    private var timer: Timer?
    private var pilot: ScrollAutoPilot?
    private var savedCursorQuartz: CGPoint?
    private var warpedCursorQuartz: CGPoint?
    var isRunning: Bool { pilot != nil }
    private static var inverted = (vertical: false, horizontal: false)
    private static let syntheticTag: Int64 = 0x4D53_6E70

    static func isSynthetic(_ event: NSEvent) -> Bool {
        event.cgEvent?.getIntegerValueField(.eventSourceUserData) == syntheticTag
    }

    func note(_ signal: ScrollAutoPilot.Signal, movementPx: Int = 0, viewportPx: Int = 0) {
        guard var pilot else { return }
        let previous = pilot.inverted
        pilot.note(signal, now: ProcessInfo.processInfo.systemUptime, movementPx: movementPx, viewportPx: viewportPx)
        if pilot.shouldYield {
            stop(restoreCursor: false)
            return
        }
        self.pilot = pilot
        if pilot.inverted != previous {
            if pilot.axis == .vertical { Self.inverted.vertical = pilot.inverted }
            else { Self.inverted.horizontal = pilot.inverted }
            MSnipLog.info(.capture, "Auto-scroll corrected wheel direction")
        }
    }

    func start(targetQuartzPoints: [CGPoint], selectionQuartzRect: CGRect, windowPx: Int, pxPerUnit: Double,
               axis: ScrollStitchAxis, towardEnd: Bool, onRequireAccessibility: () -> Void) {
        guard !isRunning, let initialPoint = targetQuartzPoints.first else { return }
        guard AXIsProcessTrusted() else {
            onRequireAccessibility()
            return
        }

        // 记录原始光标并将光标落入目标可滚区域内部，确保 macOS 将 HID 滚轮事件准确路由到目标滚动视图
        savedCursorQuartz = CGEvent(source: nil)?.location
        CGWarpMouseCursorPosition(initialPoint)
        CGAssociateMouseAndMouseCursorPosition(1)
        warpedCursorQuartz = initialPoint

        var activeProbeIndex = 0
        pilot = ScrollAutoPilot(windowPx: windowPx, pxPerUnit: pxPerUnit, probeCount: targetQuartzPoints.count,
                                axis: axis, towardEnd: towardEnd,
                                inverted: axis == .vertical ? Self.inverted.vertical : Self.inverted.horizontal)
        onStateChanged?(true)

        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, var pilot = self.pilot else { return }
                let command = pilot.next(now: ProcessInfo.processInfo.systemUptime, totalPx: self.progress())
                let probeIdx = min(pilot.probeIndex, targetQuartzPoints.count - 1)
                self.pilot = pilot
                let userMovedCursor: CGPoint? = {
                    guard let warped = self.warpedCursorQuartz, let cur = CGEvent(source: nil)?.location,
                          hypot(cur.x - warped.x, cur.y - warped.y) > 18.0 else { return nil }
                    return selectionQuartzRect.insetBy(dx: 4, dy: 4).contains(cur) ? cur : nil
                }()
                if probeIdx != activeProbeIndex {
                    activeProbeIndex = probeIdx
                    if userMovedCursor == nil {
                        let nextPt = targetQuartzPoints[probeIdx]
                        CGWarpMouseCursorPosition(nextPt)
                        CGAssociateMouseAndMouseCursorPosition(1)
                        self.warpedCursorQuartz = nextPt
                    }
                }
                switch command {
                case .scroll(let units):
                    Self.post(pilot.wheelDeltas(units: units), at: userMovedCursor ?? targetQuartzPoints[probeIdx])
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

    private static func post(_ delta: (x: Int32, y: Int32), at point: CGPoint) {
        guard let ev = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: delta.x == 0 ? 1 : 2,
            wheel1: delta.y,
            wheel2: delta.x,
            wheel3: 0
        ) else { return }
        ev.setIntegerValueField(.scrollWheelEventScrollCount, value: 1)
        ev.setIntegerValueField(.eventSourceUserData, value: syntheticTag)
        ev.location = point
        ev.post(tap: .cghidEventTap)
    }

    func stop(restoreCursor: Bool = true) {
        guard isRunning else { return }
        pilot = nil
        timer?.invalidate()
        timer = nil
        // 仅当用户未自行挪动鼠标时还原光标到原按钮位置，绝不与用户抢光标
        if restoreCursor, let saved = savedCursorQuartz, let warped = warpedCursorQuartz,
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

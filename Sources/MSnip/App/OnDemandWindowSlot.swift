import AppKit

/// 关窗即释放的窗口控制器：窗口关闭后由 `OnDemandWindowSlot` 丢弃整个控制器（视图树、布局约束与图层），下次打开再重建
@MainActor
protocol ReleasableWindowOwner: AnyObject, Sendable {
    /// 在 `windowWillClose` 的最后一行调用
    var onWindowClosed: (() -> Void)? { get set }
    /// 窗口是否仍在屏幕上（关闭后又被立刻重新打开时不应释放）
    var isWindowVisible: Bool { get }
}

/// 按需创建、关窗释放的控制器槽。
///
/// 设置、拼图、识字、公式与权限引导这类窗口首次打开要建大量视图与布局约束，常驻十几 MB，
/// 而日常只偶发打开、重建只需几十毫秒，因此关闭后不再常驻。
@MainActor
final class OnDemandWindowSlot<Owner: ReleasableWindowOwner> {
    private var owner: Owner?
    private let factory: () -> Owner

    init(_ factory: @escaping () -> Owner) { self.factory = factory }

    /// 取用控制器，不存在时新建
    var value: Owner {
        if let owner { return owner }
        let created = factory()
        bindOnDemandRelease(to: created) { [weak self, weak created] in
            guard let self, let created, self.owner === created, !created.isWindowVisible else { return false }
            self.owner = nil
            return true
        }
        owner = created
        return created
    }

    /// 只在已创建时返回，用于同步状态而不触发建窗
    var loaded: Owner? { owner }
}

/// 合并节流的堆页回收调度器：在截图覆盖层、长截图、录屏、贴图或重型窗口关闭后统一把空闲 malloc 页还给系统
@MainActor
enum MemoryRelief {
    private static var pendingWork: DispatchWorkItem?
    private static var pendingTrimSymbols = false

    static func schedule(delay: TimeInterval = 0.55, trimSymbols: Bool = false) {
        if trimSymbols { pendingTrimSymbols = true }
        pendingWork?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                pendingWork = nil
                let shouldTrim = pendingTrimSymbols
                pendingTrimSymbols = false
                if shouldTrim, !NSApp.windows.contains(where: { $0.isVisible && $0.className != "NSStatusBarWindow" && $0.frame.height > 8 }) {
                    GeekTheme.trimSymbolCache()
                }
                _ = malloc_zone_pressure_relief(nil, 0)
            }
        }
        pendingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

/// 非泛型关窗释放调度，避免每个控制器类型各特化一份 Swift Concurrency Task 状态机
@MainActor
private func bindOnDemandRelease(to owner: ReleasableWindowOwner, clear: @escaping @MainActor () -> Bool) {
    owner.onWindowClosed = {
        // 等关闭流程走完的下一轮主线程再释放，避免在 windowWillClose 中途销毁窗口；期间若被重新打开则保留
        DispatchQueue.main.async {
            let released = MainActor.assumeIsolated { clear() }
            guard released else { return }
            // 视图树销毁后把分配器里空出的整页还给系统，否则要等系统内存紧张才回收，活动监视器里会一直偏高
            MemoryRelief.schedule(delay: 0.5, trimSymbols: true)
        }
    }
}

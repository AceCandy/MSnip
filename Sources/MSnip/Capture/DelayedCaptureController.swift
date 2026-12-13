import AppKit
import CoreGraphics
import Foundation
import MSnipCore
import QuartzCore

/// 延时冻结截屏悬浮倒计时控制器：
/// - 顶部居中紧凑胶囊不遮挡屏幕操作区，支持拖拽挪位；
/// - 到点立刻冻结当前屏幕（含右键菜单与悬停态）并进入框选，可点「立即冻结」提前抓屏，或点关闭 / 右键 / Esc 取消。
@MainActor
final class DelayedCaptureController {
    private var panel: NSPanel?
    private var capsuleView: DelayedCountdownCapsuleView?
    private var timer: Timer?
    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var totalSeconds: TimeInterval = 3.0
    private var startedAt: TimeInterval = 0
    private var onFire: (@MainActor () -> Void)?

    var isRunning: Bool { panel != nil }

    func start(seconds: Int, onFire: @escaping @MainActor () -> Void) {
        cancel()
        let secs = DelayedCaptureSettings.clampedSeconds(seconds)
        self.totalSeconds = TimeInterval(secs)
        self.startedAt = CACurrentMediaTime()
        self.onFire = onFire

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let view = DelayedCountdownCapsuleView()
        view.remainingSeconds = secs
        view.progress = 1.0
        view.onTriggerNow = { [weak self] in self?.fireNow() }
        view.onCancel = { [weak self] in self?.cancel(showToast: true) }

        let sz = view.preferredSize
        view.frame = NSRect(origin: .zero, size: sz)
        let origin = NSPoint(x: round(vf.midX - sz.width * 0.5), y: round(vf.maxY - sz.height - 14))

        let p = NSPanel(
            contentRect: NSRect(origin: origin, size: sz),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.animationBehavior = .none
        p.isFloatingPanel = true
        p.level = NSWindow.Level(rawValue: max(NSWindow.Level.screenSaver.rawValue, Int(CGShieldingWindowLevel())))
        p.becomesKeyOnlyIfNeeded = true
        p.hidesOnDeactivate = false
        p.acceptsMouseMovedEvents = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        AppAppearanceCoordinator.bindFloatingPanelAppearance(p)
        view.isHostedOverGlassBackdrop = true
        p.contentView = MSnipGlassPanelHostView(
            frame: NSRect(origin: .zero, size: sz),
            content: view,
            cardRectProvider: { [weak view] in view?.bounds ?? .zero },
            radiusProvider: { sz.height * 0.5 }
        )
        p.orderFrontRegardless()

        self.panel = p
        self.capsuleView = view
        installKeyMonitors()

        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        self.timer = t
    }

    func cancel(showToast: Bool = false) {
        let wasRunning = (panel != nil || timer != nil)
        teardown()
        if showToast && wasRunning {
            ToastHUD.show(message: L("已取消延时截图"))
        }
    }

    private func tick() {
        let elapsed = max(0, CACurrentMediaTime() - startedAt)
        let left = max(0, totalSeconds - elapsed)
        if left <= 0.01 {
            fireNow()
            return
        }
        capsuleView?.remainingSeconds = max(1, Int(ceil(left)))
        capsuleView?.progress = CGFloat(left / max(0.1, totalSeconds))
    }

    private func fireNow() {
        let callback = onFire
        teardown()
        // 留出 50ms 确保倒计时悬浮窗从合成器彻底消失后再冻结抓屏，画面绝不残影
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            callback?()
        }
    }

    private func teardown() {
        timer?.invalidate(); timer = nil
        if let lm = localKeyMonitor { NSEvent.removeMonitor(lm); localKeyMonitor = nil }
        if let gm = globalKeyMonitor { NSEvent.removeMonitor(gm); globalKeyMonitor = nil }
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        capsuleView = nil
        onFire = nil
    }

    private func installKeyMonitors() {
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            if ev.keyCode == 53 { self?.cancel(showToast: true); return nil }
            return ev
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            if ev.keyCode == 53 {
                Task { @MainActor [weak self] in self?.cancel(showToast: true) }
            }
        }
    }
}

private final class DelayedCountdownCapsuleView: NSView {
    private static let capsuleHeight: CGFloat = 44
    private static let labelAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12.5, weight: .medium)
    ]
    private static let nowAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold)
    ]

    private final class Layout {
        let ringCenter: CGPoint
        let labelOrigin: CGPoint
        let labelText: NSString
        let sepX: CGFloat
        let nowRect: CGRect
        let nowText: NSString
        let closeRect: CGRect
        let totalWidth: CGFloat

        init(ringCenter: CGPoint, labelOrigin: CGPoint, labelText: NSString, sepX: CGFloat,
             nowRect: CGRect, nowText: NSString, closeRect: CGRect, totalWidth: CGFloat) {
            self.ringCenter = ringCenter; self.labelOrigin = labelOrigin; self.labelText = labelText
            self.sepX = sepX; self.nowRect = nowRect; self.nowText = nowText
            self.closeRect = closeRect; self.totalWidth = totalWidth
        }
    }

    var remainingSeconds: Int = 3 { didSet { if oldValue != remainingSeconds { needsDisplay = true } } }
    var progress: CGFloat = 1.0 { didSet { needsDisplay = true } }
    var onTriggerNow: (() -> Void)?
    var onCancel: (() -> Void)?
    var isHostedOverGlassBackdrop = false

    private var hoverNow = false
    private var hoverClose = false
    private var dragStartScreen: NSPoint?
    private var dragWindowOrigin: NSPoint?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var preferredSize: NSSize {
        NSSize(width: computeLayout().totalWidth, height: Self.capsuleHeight)
    }

    private func computeLayout() -> Layout {
        let h = Self.capsuleHeight
        let midY = h * 0.5
        let ringCenter = CGPoint(x: 23, y: midY)
        let labelText = L("即将冻结画面") as NSString
        let labelSz = labelText.size(withAttributes: Self.labelAttrs)
        let labelX: CGFloat = 45
        let labelOrigin = CGPoint(x: labelX, y: round(midY - labelSz.height * 0.5))

        let sepX = round(labelX + ceil(labelSz.width) + 10)

        let nowText = L("立即冻结") as NSString
        let nowSz = nowText.size(withAttributes: Self.nowAttrs)
        let nowW = ceil(nowSz.width) + 20
        let nowH: CGFloat = 26
        let nowRect = CGRect(x: sepX + 9, y: round(midY - nowH * 0.5), width: nowW, height: nowH)

        let closeSize: CGFloat = 24
        let closeRect = CGRect(x: nowRect.maxX + 6, y: round(midY - closeSize * 0.5), width: closeSize, height: closeSize)
        let totalWidth = ceil(closeRect.maxX + 8)
        return Layout(
            ringCenter: ringCenter,
            labelOrigin: labelOrigin,
            labelText: labelText,
            sepX: sepX,
            nowRect: nowRect,
            nowText: nowText,
            closeRect: closeRect,
            totalWidth: totalWidth
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackingArea { removeTrackingArea(ta) }
        let ta = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(ta)
        trackingArea = ta
    }

    private func updateHover(at point: CGPoint?) {
        let layout = computeLayout()
        let nextNow = point.map { layout.nowRect.contains($0) } ?? false
        let nextClose = point.map { layout.closeRect.contains($0) } ?? false
        if nextNow != hoverNow || nextClose != hoverClose {
            hoverNow = nextNow
            hoverClose = nextClose
            needsDisplay = true
        }
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        updateHover(at: nil)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let layout = computeLayout()
        if layout.nowRect.contains(p) {
            onTriggerNow?()
            return
        }
        if layout.closeRect.contains(p) {
            onCancel?()
            return
        }
        dragStartScreen = NSEvent.mouseLocation
        dragWindowOrigin = window?.frame.origin
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStartScreen, let orig = dragWindowOrigin, let win = window else { return }
        let cur = NSEvent.mouseLocation
        win.setFrameOrigin(NSPoint(x: round(orig.x + cur.x - start.x), y: round(orig.y + cur.y - start.y)))
    }

    override func mouseUp(with event: NSEvent) {
        dragStartScreen = nil
        dragWindowOrigin = nil
    }

    override func rightMouseDown(with event: NSEvent) { onCancel?() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let layout = computeLayout()
        let radius = Self.capsuleHeight * 0.5
        if !(isHostedOverGlassBackdrop && GeekTheme.usesGlassSurface) {
            MSnipUITheme.drawPorcelainBar(ctx: ctx, bounds: bounds, radius: radius)
        }

        // 1) 紧凑进度圆环 + 等宽倒计时数字
        let ringRadius: CGFloat = 11.5
        ctx.setStrokeColor(MSnipUITheme.borderStrong.cgColor)
        ctx.setLineWidth(2.5)
        ctx.addArc(center: layout.ringCenter, radius: ringRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        let startA = -CGFloat.pi / 2.0
        let endA = startA + CGFloat.pi * 2.0 * max(0, min(1, progress))
        ctx.setStrokeColor(MSnipUITheme.accent.cgColor)
        ctx.setLineWidth(2.5)
        ctx.setLineCap(.round)
        ctx.addArc(center: layout.ringCenter, radius: ringRadius, startAngle: startA, endAngle: endA, clockwise: false)
        ctx.strokePath()

        let numFontSize: CGFloat = remainingSeconds >= 10 ? 10.5 : 12.5
        GeekTheme.drawText(
            "\(remainingSeconds)",
            in: CGRect(x: layout.ringCenter.x - ringRadius, y: layout.ringCenter.y - ringRadius, width: ringRadius * 2, height: ringRadius * 2),
            font: .monospacedDigitSystemFont(ofSize: numFontSize, weight: .bold),
            color: MSnipUITheme.inkPrimary,
            align: .center
        )

        // 2) 明确提示「即将冻结画面」
        GeekTheme.drawText(
            layout.labelText as String,
            in: CGRect(x: layout.labelOrigin.x, y: 0, width: layout.sepX - layout.labelOrigin.x - 6, height: Self.capsuleHeight),
            font: .systemFont(ofSize: 12.5, weight: .medium),
            color: MSnipUITheme.inkPrimary
        )

        // 3) 分隔线
        ctx.setFillColor(MSnipUITheme.borderHairline.cgColor)
        ctx.fill(CGRect(x: layout.sepX, y: round((Self.capsuleHeight - 18) * 0.5), width: 1, height: 18))

        // 4) 「立即冻结」主动作胶囊
        MSnipUITheme.drawPrimaryCTA(ctx: ctx, rect: layout.nowRect, radius: layout.nowRect.height * 0.5, hovered: hoverNow)
        GeekTheme.drawText(
            layout.nowText as String,
            in: layout.nowRect,
            font: .systemFont(ofSize: 11.5, weight: .semibold),
            color: .white,
            align: .center
        )

        // 5) 取消按钮 (Esc)
        if hoverClose {
            let p = CGPath(ellipseIn: layout.closeRect, transform: nil)
            ctx.setFillColor(MSnipUITheme.hoverFill.cgColor)
            ctx.addPath(p); ctx.fillPath()
        }
        let cx = layout.closeRect.midX
        let cy = layout.closeRect.midY
        let d: CGFloat = 4.0
        ctx.setStrokeColor((hoverClose ? MSnipUITheme.inkPrimary : MSnipUITheme.inkSecondary).cgColor)
        ctx.setLineWidth(1.5)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: cx - d, y: cy - d)); ctx.addLine(to: CGPoint(x: cx + d, y: cy + d))
        ctx.move(to: CGPoint(x: cx + d, y: cy - d)); ctx.addLine(to: CGPoint(x: cx - d, y: cy + d))
        ctx.strokePath()
    }
}

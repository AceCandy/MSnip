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
    private static let capsuleHeight: CGFloat = 44
    private var panel: NSPanel?
    private var capsuleView: GeekCustomDrawView?
    private var timer: Timer?
    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var totalSeconds: TimeInterval = 3.0
    private var startedAt: TimeInterval = 0
    private var remainingSeconds: Int = 3
    private var progress: CGFloat = 1.0
    private var onFire: (@MainActor () -> Void)?

    var isRunning: Bool { panel != nil }

    func start(seconds: Int, onFire: @escaping @MainActor () -> Void) {
        cancel()
        let secs = DelayedCaptureSettings.clampedSeconds(seconds)
        self.totalSeconds = TimeInterval(secs)
        self.startedAt = CACurrentMediaTime()
        self.remainingSeconds = secs
        self.progress = 1.0
        self.onFire = onFire

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let h = Self.capsuleHeight
        let midY = h * 0.5
        let ringCenter = CGPoint(x: 23, y: midY)
        let labelText = L("即将冻结画面")
        let labelFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        let labelX: CGFloat = 45
        let sepX = round(labelX + ceil(GeekTheme.measureTextWidth(labelText, font: labelFont)) + 10)
        let nowText = L("立即冻结")
        let nowFont = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        let nowW = ceil(GeekTheme.measureTextWidth(nowText, font: nowFont)) + 20
        let nowRect = CGRect(x: sepX + 9, y: round(midY - 13), width: nowW, height: 26)
        let closeRect = CGRect(x: nowRect.maxX + 6, y: round(midY - 12), width: 24, height: 24)
        let sz = NSSize(width: ceil(closeRect.maxX + 8), height: h)

        let view = GeekCustomDrawView(frame: NSRect(origin: .zero, size: sz), flipped: true, allowWindowDrag: true) { [weak self] _, ctx, bounds in
            guard let self else { return }
            if !GeekTheme.usesGlassSurface {
                MSnipUITheme.drawPorcelainBar(ctx: ctx, bounds: bounds, radius: h * 0.5)
            }
            let ringR: CGFloat = 11.5
            ctx.setStrokeColor(MSnipUITheme.borderStrong.cgColor)
            ctx.setLineWidth(2.5)
            ctx.addArc(center: ringCenter, radius: ringR, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()

            let startA = -CGFloat.pi / 2.0
            let endA = startA + CGFloat.pi * 2.0 * max(0, min(1, self.progress))
            ctx.setStrokeColor(MSnipUITheme.accent.cgColor)
            ctx.setLineWidth(2.5)
            ctx.setLineCap(.round)
            ctx.addArc(center: ringCenter, radius: ringR, startAngle: startA, endAngle: endA, clockwise: false)
            ctx.strokePath()

            let numFontSize: CGFloat = self.remainingSeconds >= 10 ? 10.5 : 12.5
            GeekTheme.drawText("\(self.remainingSeconds)",
                               in: CGRect(x: ringCenter.x - ringR, y: ringCenter.y - ringR, width: ringR * 2, height: ringR * 2),
                               font: .monospacedDigitSystemFont(ofSize: numFontSize, weight: .bold),
                               color: MSnipUITheme.inkPrimary, align: .center)
            GeekTheme.drawText(labelText, in: CGRect(x: labelX, y: 0, width: sepX - labelX - 6, height: h),
                               font: labelFont, color: MSnipUITheme.inkPrimary)
            ctx.setFillColor(MSnipUITheme.borderHairline.cgColor)
            ctx.fill(CGRect(x: sepX, y: round((h - 18) * 0.5), width: 1, height: 18))
        }
        view.onMouseDown = { [weak view] in
            if let ev = NSApp.currentEvent { view?.window?.performDrag(with: ev) }
        }
        view.onRightClick = { [weak self] in self?.cancel(showToast: true) }

        let nowBtn = GeekCustomDrawView(frame: nowRect, flipped: true, allowWindowDrag: false, tracksHover: true, pointingHandCursor: true) { btn, ctx, b in
            MSnipUITheme.drawPrimaryCTA(ctx: ctx, rect: b, radius: b.height * 0.5, hovered: btn.isHovered)
            GeekTheme.drawText(nowText, in: b, font: nowFont, color: .white, align: .center)
        }
        nowBtn.onClick = { [weak self] in self?.fireNow() }
        nowBtn.onRightClick = { [weak self] in self?.cancel(showToast: true) }
        view.addSubview(nowBtn)

        let closeBtn = GeekCustomDrawView(frame: closeRect, flipped: true, allowWindowDrag: false, tracksHover: true, pointingHandCursor: true) { btn, ctx, b in
            if btn.isHovered {
                ctx.setFillColor(MSnipUITheme.hoverFill.cgColor)
                ctx.fillEllipse(in: b)
            }
            let cx = b.midX, cy = b.midY, d: CGFloat = 4.0
            ctx.setStrokeColor((btn.isHovered ? MSnipUITheme.inkPrimary : MSnipUITheme.inkSecondary).cgColor)
            ctx.setLineWidth(1.5); ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: cx - d, y: cy - d)); ctx.addLine(to: CGPoint(x: cx + d, y: cy + d))
            ctx.move(to: CGPoint(x: cx + d, y: cy - d)); ctx.addLine(to: CGPoint(x: cx - d, y: cy + d))
            ctx.strokePath()
        }
        closeBtn.onClick = { [weak self] in self?.cancel(showToast: true) }
        closeBtn.onRightClick = { [weak self] in self?.cancel(showToast: true) }
        view.addSubview(closeBtn)

        let origin = NSPoint(x: round(vf.midX - sz.width * 0.5), y: round(vf.maxY - sz.height - 14))
        let p = NSPanel(
            contentRect: NSRect(origin: origin, size: sz),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.animationBehavior = .none
        p.isFloatingPanel = true
        p.isMovableByWindowBackground = true
        p.level = NSWindow.Level(rawValue: max(NSWindow.Level.screenSaver.rawValue, Int(CGShieldingWindowLevel())))
        p.becomesKeyOnlyIfNeeded = true
        p.hidesOnDeactivate = false
        p.acceptsMouseMovedEvents = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        AppAppearanceCoordinator.bindFloatingPanelAppearance(p)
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
        remainingSeconds = max(1, Int(ceil(left)))
        progress = CGFloat(left / max(0.1, totalSeconds))
        capsuleView?.needsDisplay = true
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
                runOnMain { [weak self] in self?.cancel(showToast: true) }
            }
        }
    }
}

import AppKit
import Foundation
import MSnipCore

/// OCR 与 LaTeX 双栏窗口自适应深浅色调色板（浅色 Daylight Porcelain / 深色 Carbon Dark）
enum ResultTheme {
    private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { app in
            app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    static let canvasBg       = dynamic(light: MSnipUITheme.canvasBg, dark: NSColor(srgbRed: 0.075, green: 0.086, blue: 0.106, alpha: 1.0))
    static let sidebarBg      = dynamic(light: MSnipUITheme.sidebarBg, dark: NSColor(srgbRed: 0.125, green: 0.145, blue: 0.180, alpha: 1.0))
    static let cardSolid      = dynamic(light: MSnipUITheme.cardSolid, dark: NSColor(srgbRed: 0.106, green: 0.122, blue: 0.153, alpha: 1.0))
    static let subtleFill     = dynamic(light: MSnipUITheme.subtleFill, dark: NSColor(srgbRed: 0.137, green: 0.157, blue: 0.196, alpha: 1.0))
    static let transWellFill  = dynamic(light: MSnipUITheme.transWellFill, dark: NSColor(srgbRed: 0.094, green: 0.125, blue: 0.180, alpha: 1.0))
    static let activeSoftFill = dynamic(light: MSnipUITheme.activeSoftFill, dark: NSColor(srgbRed: 0.140, green: 0.480, blue: 0.980, alpha: 0.22))
    static let borderHairline = dynamic(light: MSnipUITheme.borderHairline, dark: NSColor.white.withAlphaComponent(0.09))
    static let borderStrong   = dynamic(light: MSnipUITheme.borderStrong, dark: NSColor.white.withAlphaComponent(0.16))
    static let inkPrimary     = dynamic(light: MSnipUITheme.inkPrimary, dark: NSColor(srgbRed: 0.933, green: 0.949, blue: 0.973, alpha: 1.0))
    static let inkSecondary   = dynamic(light: MSnipUITheme.inkSecondary, dark: NSColor(srgbRed: 0.650, green: 0.695, blue: 0.765, alpha: 1.0))
    static let inkMuted       = dynamic(light: MSnipUITheme.inkMuted, dark: NSColor(srgbRed: 0.490, green: 0.540, blue: 0.615, alpha: 1.0))
    static let inkTrans       = dynamic(light: MSnipUITheme.inkTrans, dark: NSColor(srgbRed: 0.815, green: 0.895, blue: 1.000, alpha: 1.0))
    static let accent         = dynamic(light: MSnipUITheme.accent, dark: NSColor(srgbRed: 0.290, green: 0.610, blue: 1.000, alpha: 1.0))

    static func cgColor(_ color: NSColor, dark: Bool) -> CGColor {
        let app = NSAppearance(named: dark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()
        var resolved: CGColor = color.cgColor
        app.performAsCurrentDrawingAppearance { resolved = color.cgColor }
        return resolved
    }
}

/// OCR 与 LaTeX 双栏对照窗口的持久化外观配置（默认顶层悬浮高于贴图，可一键切换常规层级与深浅外观，并记忆窗口位置与尺寸）
enum ResultWindowKind: String {
    case ocr
    case latex
    case textTranslate

    private var frameKey: String { "MSnip.ResultWindow.frame.\(rawValue)" }
    private var pinKey: String {
        self == .ocr
            ? "MSnip.ResultWindow.alwaysOnTop.v3.\(rawValue)"
            : "MSnip.ResultWindow.alwaysOnTop.v2.\(rawValue)"
    }

    var isAlwaysOnTop: Bool {
        get {
            guard UserDefaults.standard.object(forKey: pinKey) != nil else { return self == .latex }
            return UserDefaults.standard.bool(forKey: pinKey)
        }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: pinKey) }
    }

    /// 记忆纯文本翻译浮窗的宽和高（未固定时每次跟光标弹出，但保留用户习惯尺寸）
    var savedSize: NSSize? {
        guard let raw = UserDefaults.standard.string(forKey: frameKey) else { return nil }
        let r = NSRectFromString(raw)
        guard r.width >= 360, r.height >= 260 else { return nil }
        return r.size
    }

    @MainActor
    func resolveInitialFrame(defaultSize: NSSize, minSize: NSSize, on screen: NSScreen) -> NSRect {
        let saved = UserDefaults.standard.string(forKey: frameKey).map(NSRectFromString)
        return WindowPlacementGeometry.resolveFrame(
            saved: saved,
            defaultSize: defaultSize,
            minSize: minSize,
            targetVisibleFrame: screen.visibleFrame
        )
    }

    /// 首次弹出按目标屏幕落位（同屏恢复记忆坐标，跨屏保留习惯尺寸并居中）；已打开但停在另一块屏幕时自动迁回当前焦点屏
    @MainActor
    func place(_ window: NSWindow, defaultSize: NSSize, on screen: NSScreen) {
        if !window.isVisible {
            let frame = resolveInitialFrame(defaultSize: defaultSize, minSize: window.minSize, on: screen)
            window.setFrame(frame, display: true)
        } else if let moved = WindowPlacementGeometry.repositionVisibleFrame(window.frame, onto: screen.visibleFrame) {
            window.setFrame(moved, display: true)
        }
    }

    func saveFrame(_ frame: NSRect) {
        guard frame.width >= 300, frame.height >= 200 else { return }
        UserDefaults.standard.set(NSStringFromRect(frame), forKey: frameKey)
    }
}

/// OCR / LaTeX 对照窗口共用标题栏置顶按钮、深浅色外观切换、窗口层级控制与卡片工厂
enum ResultWindowChrome {
    private static let appearanceKey = "MSnip.ResultWindow.appearanceMode"

    @MainActor
    static var prefersDarkAppearance: Bool {
        get {
            if let raw = UserDefaults.standard.string(forKey: appearanceKey) {
                return raw == "dark"
            }
            return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        set {
            UserDefaults.standard.set(newValue ? "dark" : "light", forKey: appearanceKey)
        }
    }

    @MainActor
    static func applyAppearance(to window: NSWindow, dark: Bool) {
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let glass = GeekTheme.usesGlassSurface
        window.isOpaque = !glass
        window.backgroundColor = glass ? .clear : ResultTheme.canvasBg
        if let root = window.contentView {
            MSnipGlassBackdropView.syncWindowBackdrop(in: root, active: glass)
            root.layer?.backgroundColor = glass ? nil : ResultTheme.cgColor(ResultTheme.canvasBg, dark: dark)
        }
    }

    /// 高于置顶贴图（.floating=3）与贴图操作/编辑条（.floating+1=4），低于系统模态弹窗（.modalPanel=8）与菜单栏（.mainMenu=24）
    private static let abovePinsLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)

    /// 置顶：始终浮在最上层。常规层级：MSnip 在前台时仍高于贴图（自己的贴图不该挡住刚打开的双栏），
    /// 切到别的 App 后回到普通层级，不压住其他 App。前后台切换由 `observeAppActivation` 重新套用
    @MainActor
    static func applyWindowLevel(to window: NSWindow, alwaysOnTop: Bool) {
        window.hidesOnDeactivate = false
        if alwaysOnTop {
            window.level = abovePinsLevel
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        } else {
            window.level = NSApp.isActive ? abovePinsLevel : .normal
            window.collectionBehavior = [.moveToActiveSpace]
        }
    }

    /// 常规层级的窗口跟着 App 前后台切换层级；返回的观察者在关窗时移除
    @MainActor
    static func observeAppActivation(of window: NSWindow, kind: ResultWindowKind) -> [NSObjectProtocol] {
        [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated {
                    guard let window, window.isVisible else { return }
                    applyWindowLevel(to: window, alwaysOnTop: kind.isAlwaysOnTop)
                }
            }
        }
    }

    @MainActor
    static func syncPinButton(_ button: OCRPillButton, alwaysOnTop: Bool) {
        button.isToggledOn = alwaysOnTop
        button.symbolName = alwaysOnTop ? "pin.fill" : "pin"
        button.toolTip = alwaysOnTop
            ? L("当前已置顶浮于其他窗口上方（点击取消置顶）")
            : L("置顶此窗口（当前为常规层级：使用 MSnip 时仍在贴图上方，切到其他应用后不再浮在上面；点击恢复始终置顶）")
    }

    @MainActor
    static func syncThemeButton(_ button: OCRPillButton, dark: Bool) {
        button.symbolName = dark ? "sun.max" : "moon"
        button.toolTip = dark ? L("当前深色外观（点击切换为浅色瓷白外观）") : L("当前浅色外观（点击切换为深色极客外观）")
        button.needsDisplay = true
    }

    @MainActor
    static func makePinButton(kind: ResultWindowKind, windowProvider: @escaping () -> NSWindow?) -> OCRPillButton {
        let initial = kind.isAlwaysOnTop
        let btn = OCRPillButton(title: "", symbol: initial ? "pin.fill" : "pin")
        syncPinButton(btn, alwaysOnTop: initial)
        btn.onClick = { [weak btn] in
            let next = !kind.isAlwaysOnTop
            kind.isAlwaysOnTop = next
            if let btn { syncPinButton(btn, alwaysOnTop: next) }
            if let win = windowProvider() { applyWindowLevel(to: win, alwaysOnTop: next) }
        }
        return btn
    }

    @MainActor
    static func makeThemeButton(onToggle: @escaping (Bool) -> Void) -> OCRPillButton {
        let initial = prefersDarkAppearance
        let btn = OCRPillButton(title: "", symbol: initial ? "sun.max" : "moon")
        syncThemeButton(btn, dark: initial)
        btn.onClick = {
            AppAppearanceCoordinator.shared.toggleDarkLight()
        }
        return btn
    }

    static func makeLabel(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = NSFont.systemFont(ofSize: size, weight: weight)
        lbl.textColor = color
        return lbl
    }

    static func makeCardContainer(cornerRadius: CGFloat = 11) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.cornerRadius = cornerRadius
        v.layer?.cornerCurve = .continuous
        v.layer?.borderWidth = 1.0
        return v
    }

    static func styleCardLayer(_ view: NSView?, dark: Bool) {
        switch GeekTheme._effectiveSurfaceStyle {
        case .classic:
            view?.layer?.backgroundColor = ResultTheme.cgColor(ResultTheme.cardSolid, dark: dark)
            view?.layer?.borderColor = ResultTheme.cgColor(ResultTheme.borderHairline, dark: dark)
        case .frosted:
            let fill = dark ? NSColor(white: 1.0, alpha: 0.105) : NSColor(white: 1.0, alpha: 0.58)
            let border = dark ? NSColor.white.withAlphaComponent(0.16) : NSColor(srgbRed: 0.06, green: 0.10, blue: 0.18, alpha: 0.115)
            view?.layer?.backgroundColor = fill.cgColor
            view?.layer?.borderColor = border.cgColor
        case .liquidGlass:
            let fill = dark ? NSColor(white: 1.0, alpha: 0.065) : NSColor(white: 1.0, alpha: 0.32)
            let border = dark ? NSColor.white.withAlphaComponent(0.24) : NSColor(srgbRed: 0.06, green: 0.10, blue: 0.18, alpha: 0.135)
            view?.layer?.backgroundColor = fill.cgColor
            view?.layer?.borderColor = border.cgColor
        }
    }

    @MainActor
    static func invalidateSubtree(_ view: NSView) {
        (view as? SurfaceRefreshable)?.refreshSurfaceAppearance()
        view.needsDisplay = true
        for sub in view.subviews { invalidateSubtree(sub) }
    }

    /// 将无标题栏（`fullSizeContentView`）窗口的原生交通灯垂直居中到自定义顶栏高度 `barHeight`
    @MainActor
    static func alignTrafficLights(in window: NSWindow?, barHeight: CGFloat, customX: [CGFloat]? = nil) {
        guard let window else { return }
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for (i, kind) in kinds.enumerated() {
            guard let btn = window.standardWindowButton(kind), let sup = btn.superview else { continue }
            let cy = max(0, round(sup.bounds.height - barHeight * 0.5 - btn.frame.height * 0.5))
            let x = (customX?.indices.contains(i) == true) ? customX![i] : btn.frame.origin.x
            btn.setFrameOrigin(NSPoint(x: x, y: cy))
        }
    }

    /// 在非翻转（`isFlipped == false`）容器内将单行 `NSTextField` 按真实文字高度垂直居中到 `centerY`
    @MainActor
    static func placeCenteredNonFlipped(_ field: NSTextField, x: CGFloat, width: CGFloat, centerY: CGFloat) {
        let naturalH = ceil(field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 600, height: 40)).height ?? 16)
        field.frame = NSRect(x: x, y: GeekTheme.snap(centerY - naturalH * 0.5), width: width, height: naturalH)
    }
}
